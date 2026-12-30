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
    /// Faces that rise over the cover now.
    private(set) var rising: [Rising] = []
    struct Rising: Identifiable, Equatable { let id: Int, face: String }
    /// A session that was opened by its code or its invite, before the listener joins it.
    var joining: Invite?
    struct Invite: Identifiable, Equatable { let code: String; var id: String { code } }

    /// "Let guests add songs", as this phone remembers it.
    var guestsAdd: Bool {
        didSet {
            guard guestsAdd != oldValue else { return }
            defaults.set(guestsAdd, forKey: "sessionGuestsAdd")
            session.letGuestsAdd(guestsAdd)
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
    @ObservationIgnored private let library: Library
    @ObservationIgnored private let player: Player
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var risen = 0

    init(library: Library, player: Player, stations: Stations, defaults: UserDefaults = .standard, send: @escaping Send, dial: @escaping RoomLine.Dial, clock: RoomClock = .usual) {
        (self.library, self.player, self.defaults) = (library, player, defaults)
        guestsAdd = defaults.object(forKey: "sessionGuestsAdd") as? Bool ?? true
        site = RoomSite(send: send)
        var needs = RoomSession.Needs()
        needs.name = { defaults.string(forKey: "shareName") }
        needs.guestsAdd = { defaults.object(forKey: "sessionGuestsAdd") as? Bool ?? true }
        needs.playsRadioAfter = { stations.followsQueue && stations.isPossible }
        let seat = RoomSeat(player)
        session = RoomSession(player: seat, catalog: RoomShelf(library: library, stations: stations), site: site, clock: clock, dial: dial, needs: needs)
        seat.session = session
        session.onStage = { [weak self] in self?.takes($0) }
        session.onWords = { [weak self] in self?.library.message = $0 }
        session.onDeed = { [weak self] deed in self?.adds(self?.now?.isPrivate == false && deed.kind == .joined ? .joined : .did(deed), of: deed.member, deed.name) }
        session.onReaction = { [weak self] from, face in
            self?.rises(face)
            self?.adds(.reacted(face), of: from)
        }
        session.onPhrase = { [weak self] from, phrase in self?.adds(.said(phrase), of: from) }
        session.onOffDecks = { [weak self] in self?.adds(.offDecks, of: $0) }
    }

    static func built(_ library: Library, _ player: Player, _ stations: Stations) -> Sessions {
        // An invite is as good as a key: the journal has only the server's name.
        Sessions(library: library, player: player, stations: stations, send: Journal.shared.noting("sessions", showsPath: false, Downloads.plain)) { try await WebRoomSocket.dial($0) }
    }

    private func takes(_ new: RoomStage) {
        if new.now?.code != now?.code { (feed, rising) = (RoomFeed(), []) }
        if let crowd = new.now?.crowd, crowd.isFavorite, now?.crowd?.isFavorite != true || now?.crowd?.song != crowd.song, let title = new.now?.song?.song.title { feed.add(.favorite(title), at: Self.time) }
        if new.now?.air?.isLastSong == true, now?.air?.isLastSong == false { feed.add(.lastSong, at: Self.time) }
        stage = new
    }
    private static var time: Double { ProcessInfo.processInfo.systemUptime }
    private func adds(_ event: RoomFeed.Event, of member: String?, _ name: String? = nil) { feed.add(event, of: member, name: name ?? now?.name(of: member), at: Self.time) }
    /// The newest thing in the room, while it is one.
    var newest: RoomFeed.Line? { feed.newest(at: Self.time) }

    /// It is gone from the screen after its way up.
    private func rises(_ face: String) {
        guard RoomFace.text(face) != nil else { return }
        risen += 1
        let one = Rising(id: risen, face: face)
        rising = (rising + [one]).suffix(12)
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            self?.rising.removeAll { $0.id == one.id }
        }
    }

    // MARK: What the screens ask for

    func start() { Task { await session.host() } }
    func join(_ code: String) { session.join(code) }
    /// A code or an invite; false when it is neither.
    func open(_ typed: String) -> Bool {
        guard let code = StashLinks.roomCode(typed) else { return false }
        joining = Invite(code: code)
        return true
    }
}
