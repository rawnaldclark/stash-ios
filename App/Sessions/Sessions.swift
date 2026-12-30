import Foundation
import Observation
import StashKit

/// Listening together, as the screens see it (Android's ListenTogetherController): the session this phone is in, and what happened there last.
@MainActor @Observable
final class Sessions {
    private(set) var stage = RoomStage.idle
    var now: RoomNow? { stage.now }
    var isConnecting: Bool { if case .connecting = stage { true } else { false } }
    private(set) var feed = RoomFeed()
    /// Everything since this phone came in, for whoever hosts.
    private(set) var log = RoomLog()
    /// Faces that rise over the cover now.
    private(set) var rising: [Rising] = []
    struct Rising: Identifiable, Equatable { let id: Int, face: String, from: String }
    /// A session that was opened by its code or its invite, before the listener joins it.
    var joining: Invite?
    struct Invite: Identifiable, Equatable { let code: String; var id: String { code } }

    /// What the room opened over the app.
    var sheet: SessionSheet?
    /// The room is pulled up over the player.
    var isUp = false
    /// Asks first: a host who leaves, and one who ends it for the others too.
    var asks: Ask?
    enum Ask { case leave, end }
    /// The listener just went in: the player comes up.
    var wantsPlayer = false
    /// Why a session didn't begin, while its sheet is still open.
    private(set) var trouble: String?

    /// "Let guests add songs", as this phone remembers it.
    var guestsAdd: Bool {
        didSet {
            guard guestsAdd != oldValue else { return }
            defaults.set(guestsAdd, forKey: "sessionGuestsAdd")
            session.letGuestsAdd(guestsAdd)
        }
    }
    /// The listener's own station: requests go straight into the queue, in every session.
    var takesAll: Bool {
        didSet {
            guard takesAll != oldValue else { return }
            defaults.set(takesAll, forKey: "sessionTakesAll")
            session.takeAll(takesAll)
        }
    }
    static let longestName = 40
    /// What the others see. The same that Share mix and Community use.
    var name: String {
        get { defaults.string(forKey: "shareName") ?? "" }
        set {
            let name = String(newValue.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.longestName))
            defaults.set(name.isEmpty ? nil : name, forKey: "shareName")
        }
    }

    @ObservationIgnored let session: RoomSession
    @ObservationIgnored let site: RoomSite
    @ObservationIgnored private let shelf: RoomShelf
    @ObservationIgnored private let library: Library
    @ObservationIgnored private let player: Player
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var risen = 0
    /// The session this phone is in now, or nil; and one that the listener leaves by themselves.
    @ObservationIgnored var onRoom: (RoomNow?) -> Void = { _ in }
    /// The same, for everything that changes in it.
    @ObservationIgnored var onNow: (RoomNow?) -> Void = { _ in }
    @ObservationIgnored var onLeave: (RoomNow) -> Void = { _ in }
    @ObservationIgnored var onKept: () -> Void = {}
    /// A station was listened to long enough to vote on it.
    @ObservationIgnored var onListened: (String) -> Void = { _ in }
    /// This phone is starting one: its invite opens with it, since friends are the next step.
    @ObservationIgnored private var invites = false

    init(library: Library, player: Player, stations: Stations, community: CommunityModel? = nil, defaults: UserDefaults = .standard, send: @escaping Send, dial: @escaping RoomLine.Dial, clock: RoomClock = .usual) {
        (self.library, self.player, self.defaults) = (library, player, defaults)
        guestsAdd = defaults.object(forKey: "sessionGuestsAdd") as? Bool ?? true
        takesAll = defaults.bool(forKey: "sessionTakesAll")
        site = RoomSite(send: send)
        var needs = RoomSession.Needs()
        needs.name = { defaults.string(forKey: "shareName") }
        needs.guestsAdd = { defaults.object(forKey: "sessionGuestsAdd") as? Bool ?? true }
        needs.takesAll = { defaults.bool(forKey: "sessionTakesAll") }
        needs.playsRadioAfter = { stations.followsQueue && stations.isPossible }
        let heard = Heard(), shelf = RoomShelf(library: library, stations: stations)
        self.shelf = shelf
        if let community {
            needs.key = { await community.kit?.listenerKey() }
            needs.room = { try? await community.kit?.station($0).live?.room }
            needs.listened = { station, ms in if await community.kit?.listened(to: station, ms: ms) == true { heard.tell(station) } }
        }
        let seat = RoomSeat(player)
        session = RoomSession(player: seat, catalog: shelf, site: site, clock: clock, dial: dial, needs: needs)
        seat.session = session
        heard.tell = { [weak self] in self?.onListened($0) }
        session.onStage = { [weak self] in self?.takes($0) }
        session.onWords = { [weak self] words in if self?.sheet == .start || self?.sheet == .goLive { self?.trouble = words } else { self?.library.message = words } }
        session.onDeed = { [weak self] deed in
            self?.adds(self?.now?.isPrivate == false && deed.kind == .joined ? .joined : .did(deed), of: deed.member, deed.name)
            if deed.kind == .joined { self?.logs(.joined, deed.member, deed.name) }
        }
        session.onReaction = { [weak self] from, face in
            self?.rises(face, from)
            self?.adds(.reacted(face), of: from)
            self?.logs(.face(face), from)
        }
        session.onPhrase = { [weak self] from, phrase in
            self?.adds(.said(phrase), of: from)
            self?.logs(.phrase(phrase), from)
        }
        session.onOffDecks = { [weak self] in self?.adds(.offDecks, of: $0) }
    }

    /// What is told of a station comes before there is somebody to tell.
    private final class Heard { var tell: (String) -> Void = { _ in } }

    static func built(_ library: Library, _ player: Player, _ stations: Stations, _ community: CommunityModel) -> Sessions {
        // An invite is as good as a key: the journal has only the server's name.
        Sessions(library: library, player: player, stations: stations, community: community, send: Journal.shared.noting("sessions", showsPath: false, Downloads.plain)) { try await WebRoomSocket.dial($0) }
    }

    private func takes(_ new: RoomStage) {
        let isOther = new.now?.code != now?.code
        if isOther { (feed, log, rising, isUp, asks) = (RoomFeed(), RoomLog(), [], false, nil) }
        if let crowd = new.now?.crowd, crowd.isFavorite, now?.crowd?.isFavorite != true || now?.crowd?.song != crowd.song, let title = new.now?.song?.song.title { feed.add(.favorite(title), at: Self.time) }
        if !isOther, let old = now, let new = new.now {
            let known = Set((old.requests + old.suggestions).map(\.id))
            for wish in new.requests + new.suggestions where !known.contains(wish.id) { log.add(.asked("\(wish.song.title) · \(wish.song.artist)"), of: wish.from, name: new.name(of: wish.from), at: Self.time) }
        }
        if new.now?.air?.isLastSong == true, now?.air?.isLastSong == false { feed.add(.lastSong, at: Self.time) }
        stage = new
        onNow(new.now)
        guard isOther else { return }
        onRoom(new.now)
        // Nothing stays open from one session to the next.
        sheet = nil
        guard let new = new.now, invites else { return }
        invites = false
        guard new.isPrivate, new.isHost else { return }
        Task { [weak self] in
            // One sheet after the other.
            try? await Task.sleep(for: .milliseconds(650))
            if self?.now?.code == new.code, self?.sheet == nil { self?.sheet = .invite }
        }
    }
    private static var time: Double { ProcessInfo.processInfo.systemUptime }
    private func adds(_ event: RoomFeed.Event, of member: String?, _ name: String? = nil) { feed.add(event, of: member, name: name ?? now?.name(of: member), at: Self.time) }
    private func logs(_ kind: RoomLog.Kind, _ member: String, _ name: String? = nil) { log.add(kind, of: member, name: name ?? now?.name(of: member), at: Self.time) }
    var energy: Int { log.energy(at: Self.time, without: now?.me) }
    func minutes(since line: RoomLog.Line) -> Int { max(0, Int((Self.time - line.at) / 60)) }
    /// The newest thing in the room, while it is one.
    var newest: RoomFeed.Line? { feed.newest(at: Self.time) }
    func minutes(since line: RoomFeed.Line) -> Int { max(0, Int((Self.time - line.at) / 60)) }

    /// It is gone from the screen after its way up.
    private func rises(_ face: String, _ from: String) {
        guard RoomFace.text(face) != nil else { return }
        risen += 1
        let one = Rising(id: risen, face: face, from: from)
        rising = (rising + [one]).suffix(10)
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            self?.rising.removeAll { $0.id == one.id }
        }
    }

    // MARK: What the screens ask for

    func start() {
        (invites, trouble) = (true, nil)
        Task {
            await session.host()
            if now == nil, !isConnecting { invites = false }
        }
    }
    func offerStart() {
        guard !session.isActive else { return }
        (trouble, sheet) = (nil, .start)
    }
    /// Goes in, and says whether it did.
    func join(_ code: String) async -> Bool {
        if now?.code == code { return true }
        session.join(code)
        return await isIn(code)
    }
    /// The listener's own station on the air, with what plays now.
    func goLive(_ station: String, as name: String?) async -> Bool {
        trouble = nil
        await session.goLive(station, as: name)
        for _ in 0..<200 {
            if let now, now.isHost, !now.isPrivate { return true }
            if stage == .idle { return false }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return false
    }
    /// Why the listener's station isn't on the air, for the sheet that is open for it.
    func says(_ words: String?) { trouble = words }
    /// A turn on the decks, with this song.
    func pick(_ track: Track) async { if let song = await shelf.song(for: track) { session.pick(song) } }
    /// The listener kept the song that plays: the room counts it.
    func kept() {
        guard now?.air != nil else { return }
        session.keptSong()
        onKept()
    }
    /// A station's session.
    func tuneIn(_ code: String, station: String) async -> Bool {
        if now?.code == code { return true }
        await session.tuneIn(code, station: station)
        // Without a key it doesn't even try.
        return stage == .idle ? false : await isIn(code)
    }
    private func isIn(_ code: String) async -> Bool {
        var isOnItsWay = false
        for _ in 0..<200 {
            if now?.code == code { return true }
            if isConnecting { isOnItsWay = true } else if isOnItsWay, stage == .idle { return false }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return false
    }
    /// A host with friends there is asked: one of them takes it over.
    func leave() {
        if now?.isHost == true { return asks = .leave }
        if let now { onLeave(now) }
        session.leave()
    }
    func end() { if let now, now.isPrivate, now.members.count <= 1 { session.end() } else { asks = .end } }
    /// A code or an invite; false when it is neither.
    func open(_ typed: String) -> Bool {
        guard let code = StashLinks.roomCode(typed) else { return false }
        joining = Invite(code: code)
        return true
    }
}
