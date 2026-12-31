import Foundation

/// What a session needs of the app's player.
@MainActor public protocol RoomPlayer: AnyObject {
    /// The listener's own queue, which the session sets aside.
    var mine: (current: Track?, next: [Track]) { get }
    /// Where the song is, and how long, in milliseconds.
    var position: Int { get }
    var duration: Int? { get }
    var hasEnded: Bool { get }
    /// How long it takes until what plays is heard.
    var delay: Int { get }
    /// Asked again when the host changes.
    func enter(isHost: Bool)
    /// Empties the player. [restores]: the listener's own queue comes back, paused.
    func leave(restores: Bool)
    /// One song, held at [position] until `play`.
    func load(_ track: Track, at position: Int)
    func seek(to position: Int)
    func play()
    func pause()
    func setSpeed(_ speed: Double)
    /// What the play buttons show: the player itself waits until the song is there and its time has come.
    func mean(toPlay: Bool)
}

/// From a song of the room to one that plays here, and back.
@MainActor public protocol RoomCatalog: AnyObject {
    func track(for song: SharedSong) async -> Track?
    /// Nil for one that only this phone has.
    func song(for track: Track) async -> SharedSong?
    /// What a radio of it would play, without the song itself.
    func radio(after song: SharedSong) async -> [SharedSong]
}

/// A room's songs in the listener's library.
public struct RoomSongs {
    private let store: LibraryStore
    public init(path: String) throws { store = try LibraryStore(path: path) }
    /// Files it when it isn't there yet.
    public func id(of song: SharedSong) throws -> Int64? { try store.db.transaction { try store.file([song], at: Date()) }.first }
    public func song(for track: Track) throws -> SharedSong {
        let known = try store.ids(of: track)
        return SharedSong(track, ids: known.ids, cover: track.stream?.artURL ?? known.cover)
    }
}

public enum RoomRole: Equatable, Sendable { case host, cohost, listener }

/// Something that a person did in the room: "Maya joined", "Sam added Xtal".
public struct RoomDeed: Equatable, Sendable {
    public enum Kind: Equatable, Sendable { case joined, left, skipped, wentBack, paused, resumed, hosts, added, cantPlay }
    public let kind: Kind
    public let member: String
    public let name: String?
    /// The first that was added, or the one that the host can't play.
    public var song: String?
    public var count = 1
}

/// What the screens show of a session.
public struct RoomNow: Equatable, Sendable {
    public let code: String
    /// The invite: a public session's is its station's page.
    public let link: String
    public let me: String
    public let isHost: Bool
    public let host: String?
    public let members: [RoomMember]
    public let suggestions: [RoomWish]
    /// The connection is away: it plays on meanwhile.
    public let isReconnecting: Bool
    /// This phone has no such song.
    public let isUnavailable: Bool
    /// This phone has the song, and the room holds it until the host's has it too.
    public let waitsForHost: Bool
    /// Its length here is more than two seconds off the host's.
    public let isOtherVersion: Bool
    /// Paused on this phone alone.
    public let isPausedHere: Bool
    public let song: RoomSong?
    public let number: Int
    public let queue: [RoomSong]
    public let queueNumber: Int?
    /// Everyone who was here, by their id: "Maya's pick" stays hers after she left.
    public let names: [String: String]
    /// The host's switch can be shown.
    public let knowsAdds: Bool
    /// What a guest adds goes straight in.
    public let guestsAdd: Bool
    /// Faces and phrases, not only the six old reactions.
    public let isLively: Bool
    public let myGuestsAdd: Bool
    /// The host's app is too old to let guests add.
    public let isHostOutdated: Bool
    // Public sessions.
    public let air: RoomAir?
    public let role: RoomRole?
    public let requests: [RoomWish]
    /// It plays here now.
    public let isOnAir: Bool
    public let crowd: RoomCrowd?
    public let decks: RoomDecks?
    /// The host's: how often each listener was here before.
    public let visits: [String: Int]

    public func name(of member: String?) -> String? { member.flatMap { names[$0] } }
    public var hostName: String? { name(of: host) }
}

public enum RoomStage: Equatable, Sendable {
    case idle
    /// [station]: a public session's.
    case connecting(isHost: Bool, station: String?)
    case room(RoomNow)
    public var now: RoomNow? { if case .room(let now) = self { now } else { nil } }
}

/// Where rooms are opened, and looked at before one goes in.
public struct RoomSite: Sendable {
    public struct Made: Equatable, Sendable { public let code: String, key: String }
    /// What the Join page shows.
    public struct Preview: Equatable, Sendable {
        public let host: String?
        public let members: Int
        public let isFull: Bool
        public let song: SharedSong?
        /// A public session's.
        public let station: String?
        public let listeners: Int?
    }
    public enum Look: Equatable, Sendable { case found(Preview), over, busy, away }
    private let site: StashSite
    public init(send: @escaping Send) { site = StashSite(send: send) }

    func open(_ host: String?) async -> Made? {
        guard case .came(let data) = await site.ask("/v1/rooms", "POST", host.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).cut(40).nilIfEmpty }.map { ["hostName": $0] } ?? [:]) else { return nil }
        return Self.made(data)
    }
    private static func made(_ data: Data) -> Made? {
        let answer = JSON(data)
        guard let code = answer?["code"]?.text, let key = answer?["hostKey"]?.text else { return nil }
        return Made(code: code, key: key)
    }

    /// A station's session, under its owner's Community key.
    func open(station: String, as host: String?, key: String) async throws -> Made {
        var fields: [String: Any] = ["public": true, "stationId": station]
        fields["hostName"] = host?.trimmingCharacters(in: .whitespacesAndNewlines).cut(40).nilIfEmpty
        guard let (code, data) = await site.reach("/v1/rooms", "POST", key: ("X-Stash-Community-Key", key), fields) else { throw CommunityTrouble.away }
        if (400..<500).contains(code) { throw CommunityTrouble.refused(JSON(data)?["error"]?.text ?? (code == 429 ? "rate_limited" : "unknown")) }
        guard (200..<300).contains(code), let made = Self.made(data) else { throw CommunityTrouble.away }
        return made
    }

    public func look(at code: String) async -> Look {
        switch await site.ask("/v1/rooms/\(code)") {
        case .came(let data):
            guard let answer = JSON(data) else { return .away }
            return .found(Preview(host: answer["hostName"]?.text?.cut(40), members: max(0, answer["memberCount"]?.whole ?? 0), isFull: answer["full"]?.isTrue == true, song: answer["track"].flatMap(SharedSong.init),
                                  station: answer["station"]?.text, listeners: answer["listeners"]?.whole))
        case .missing, .over: return .over
        case .busy: return .busy
        default: return .away
        }
    }
}

/// Listening together (Android's ListenTogetherSession): follows a room, and as its host leads it. Nobody's player goes on by itself: every song comes from the room, for all at once.
@MainActor
public final class RoomSession {
    /// What it asks the app for.
    public struct Needs {
        /// The name that the listener shows.
        public var name: () -> String? = { nil }
        /// The phone's Community key, made when there is none yet.
        public var key: () async -> String? = { nil }
        public var guestsAdd: () -> Bool = { true }
        public var takesAll: () -> Bool = { false }
        public var playsRadioAfter: () -> Bool = { true }
        /// The code of the session that a station has now.
        public var room: (_ station: String) async -> String? = { _ in nil }
        /// So many more milliseconds were listened to a station: a vote for it needs two minutes.
        public var listened: (_ station: String, Int) async -> Void = { _, _ in }
        public init() {}
    }

    public private(set) var stage = RoomStage.idle { didSet { if stage != oldValue { onStage(stage) } } }
    public var onStage: (RoomStage) -> Void = { _ in }
    /// A line for the listener.
    public var onWords: (String) -> Void = { _ in }
    public var onDeed: (RoomDeed) -> Void = { _ in }
    /// A face, or a phrase by its id, from a member.
    public var onReaction: (_ from: String, String) -> Void = { _, _ in }
    public var onPhrase: (_ from: String, String) -> Void = { _, _ in }
    public var onOffDecks: (String) -> Void = { _ in }
    /// The host has Stash open.
    public var isThere = true { didSet { if isThere != oldValue { sayPresence() } } }

    private let player: any RoomPlayer
    private let catalog: any RoomCatalog
    private let site: RoomSite
    private let dial: RoomLine.Dial
    private let clock: RoomClock
    private let needs: Needs

    private var line: RoomLine?
    /// Everything that a room started ends with it.
    private var jobs: [Int: Task<Void, Never>] = [:]
    private var jobNumber = 0
    /// Goes up with every room: what an old one started has no say in the next.
    private var visit = 0
    private var pinging: Int?, starting: Int?, drifting: Int?, limiting: Int?

    private var code: String?, link = "", me: String?, token: String?
    private var room: RoomState?
    private var isHost = false
    private var station: String?, listenerKey: String?, saidName: String?
    /// Between a station's sessions: no room, but the listener's own queue is still aside.
    private var isMoving = false
    private var moving: Task<Void, Never>?
    private var countsSince: Int?, uncounted = 0

    /// A song that the room hasn't got yet: the first, or one that was sent while the connection was down.
    private var waitingLoad: (() -> RoomWord)?
    /// Songs that the room hasn't answered yet. Until it has, the room isn't stopped, whatever it looks like.
    private var loads = 0
    private var isWelcome = false
    private var began = 0

    private var offset = RoomOffset(), drift = RoomDrift()
    private var time: RoomTime?, applied: RoomTime?
    private var loaded: Int?, inPlayer: Int?, ready: Int?, unavailable: Int?, preparing: Int?
    private var preparedAt = 0, holdsUntil = 0
    private var lastStatus: String?
    private var isReconnecting = false, isOtherVersion = false
    private var history: [RoomSong] = []
    private var radioTried: Int?, skipTold: Int?, keptNumber: Int?
    /// How many songs in a row the host couldn't play.
    private var unplayable = 0
    private var myGuestsAdd = true
    private var isPausedHere = false
    private var wasThere: Bool?
    private var requests: [RoomWish] = [], crowd: RoomCrowd?, decks: RoomDecks?, visits: [String: Int] = [:]

    private typealias Run = (songs: [SharedSong], isNext: Bool)
    /// Adds that are gathered for a moment: a whole selection goes as one message.
    private var gathering: [(tracks: [Track], isNext: Bool)] = [], isGathering = false
    private var held: [Run] = []
    private struct Adds { var wanted: Int; let isNext: Bool; var unanswered = 0, taken = 0; var suggested: Int? }
    private struct Requests { var wanted: Int; let before: Int; var unanswered = 0, queued = 0, waiting = 0 }
    private var sentAdds: [Adds] = [], sentRequests: [Requests] = []

    private var seen: Set<String> = [], names: [String: String] = [:], leaving: [String: Int] = [:]

    static let mostSuggestions = 3, mostRequests = 3, mostOfAGuest = 20, atOnce = 50, mostUnplayable = 3, mostBack = 50
    static let hostWaits = 20_000, endSlop = 1_000, grace = 15_000, lead = 1_000, versions = 2_000, restarts = 3_000, gathers = 400, gathersAtMost = 2_000

    public init(player: any RoomPlayer, catalog: any RoomCatalog, site: RoomSite, clock: RoomClock = .usual, dial: @escaping RoomLine.Dial, needs: Needs) {
        (self.player, self.catalog, self.site, self.clock, self.dial, self.needs) = (player, catalog, site, clock, dial, needs)
    }

    public var isActive: Bool { code != nil || isMoving }

    /// Work of this room; it ends with the room.
    @discardableResult
    private func job(_ work: @escaping @MainActor () async -> Void) -> Int {
        jobNumber += 1
        let number = jobNumber
        jobs[number] = Task { [weak self] in
            await work()
            self?.jobs[number] = nil
        }
        return number
    }
    private func stop(_ number: inout Int?) {
        if let n = number { jobs.removeValue(forKey: n)?.cancel() }
        number = nil
    }
    /// False when the room is gone meanwhile.
    private func wait(_ ms: Int) async -> Bool {
        do { try await clock.wait(ms) } catch { return false }
        return !Task.isCancelled
    }

    // MARK: Starting

    /// A private session with what plays now.
    public func host() async {
        guard code == nil else { return }
        if isMoving { tearDown(nil) }
        stage = .connecting(isHost: true, station: nil)
        let name = needs.name()
        guard let made = await site.open(name) else {
            stage = .idle
            return onWords("Couldn't start a session. Check your connection and try again.")
        }
        await lead(made, name, StashLinks.room(made.code))
    }

    private func lead(_ made: RoomSite.Made, _ name: String?, _ link: String) async {
        // Read before the session touches the player.
        let mine = player.mine
        var first: SharedSong?, next: [RoomSong] = []
        if let current = mine.current { first = await catalog.song(for: current) }
        for track in mine.next.prefix(Room.mostWaiting) { if let song = await catalog.song(for: track) { next.append(RoomSong(song)) } }
        // It played on meanwhile: where it is by then is asked when it goes.
        if let first { waitingLoad = { [player] in .load(RoomSong(first), at: player.position, then: next, why: nil, number: nil) } }
        enter(made.code, link, name, hostKey: made.key, isHost: true)
    }

    public func join(_ code: String) {
        if code == self.code { return }
        leaveForAnother()
        stage = .connecting(isHost: false, station: nil)
        enter(code, StashLinks.room(code), needs.name(), hostKey: nil, isHost: false)
    }

    /// A station's session, which lets in only a phone with a Community key.
    public func tuneIn(_ code: String, station: String) async {
        if code == self.code { return }
        leaveForAnother()
        stage = .connecting(isHost: false, station: station)
        guard let key = await needs.key() else {
            stage = .idle
            return onWords("Couldn't join this session")
        }
        (self.station, listenerKey) = (station, key)
        enter(code, StashLinks.station(station), needs.name(), hostKey: nil, isHost: false)
    }
    private func leaveForAnother() {
        if isMoving { tearDown(nil) }
        if code != nil { leave() }
    }

    /// The listener's own station on the air, with what plays now.
    public func goLive(_ station: String, as name: String?) async {
        if code != nil {
            if self.station == nil { onWords("End your private session first") } else if !isHost { onWords("Leave this session first") }
            return
        }
        if isMoving { tearDown(nil) }
        stage = .connecting(isHost: true, station: station)
        let name = name?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty ?? needs.name()
        do {
            guard let key = await needs.key() else { throw CommunityTrouble.away }
            let made = try await site.open(station: station, as: name, key: key)
            self.station = station
            await lead(made, name, StashLinks.station(station))
        } catch {
            stage = .idle
            onWords(Self.refusal(error))
        }
    }
    static func refusal(_ error: any Error) -> String {
        guard case CommunityTrouble.refused(let word) = error else { return "Couldn't go live. Check your connection and try again." }
        return switch word {
        case "sessions_off": "Going live isn't available right now"
        case "gone": "Your station is off the air"
        case "not_yours": "That station isn't yours"
        case "blocked": "You can't go live in Community"
        case "rate_limited": "Slow down a moment, then try again"
        default: "Couldn't go live. Try again."
        }
    }

    /// [isMoved]: from a station's session that ended to its newer one, with the listener's own queue aside already.
    private func enter(_ code: String, _ link: String, _ name: String?, hostKey: String?, isHost: Bool, isMoved: Bool = false) {
        (self.code, self.link, saidName, self.isHost, began) = (code, link, name, isHost, clock.now())
        visit += 1
        myGuestsAdd = needs.guestsAdd()
        player.enter(isHost: isHost)
        player.pause()
        if station != nil, !isHost {
            job { [weak self] in while await self?.wait(15_000) == true { self?.reportListening() } }
        }
        let line = RoomLine(code, clock: clock, dial: dial) { [weak self] in
            guard let self else { return .ping(0) }
            // A public session asks who it is each time; a private one takes its token after the first.
            if station != nil { return .hello(name: name, hostKey: hostKey, token: token, guestsAdd: nil, key: hostKey == nil ? listenerKey : nil) }
            return .hello(name: name, hostKey: token == nil ? hostKey : nil, token: token, guestsAdd: myGuestsAdd, key: nil)
        }
        self.line = line
        let visit = visit
        // On its own, not among the jobs: the last event ends the room, and with it all of those.
        Task { [weak self] in
            for await event in line.events {
                guard let self, self.visit == visit, self.code != nil else { return }
                await hear(event)
            }
        }
    }

    // MARK: The room

    private func hear(_ event: RoomLine.Event) async {
        switch event {
        case .connected:
            isReconnecting = false
            publish()
            ping()
        case .dropped:
            (isReconnecting, isWelcome) = (true, false)
            // Their answers went with the connection: the welcome shows what got in.
            sentAdds = []
            sentRequests = []
            publish()
        case .over(let reason):
            let words = switch reason {
            case .ended: me == nil ? "This session has ended" : endedWords
            case .full: "This session is full"
            case .gaveUp: "Lost connection to the session"
            case .replaced: "You rejoined this session somewhere else"
            case .update: "Update Stash to join this session"
            case .key: "Couldn't join this session"
            case .booted: "You were removed from this session"
            }
            tearDown(words)
        case .news(let news, let at): await hear(news, at: at)
        }
    }

    private func hear(_ news: RoomNews, at: Int) async {
        switch news {
        case .welcome(let member, let token, let state):
            (me, self.token, isWelcome) = (member, token, true)
            let before = loaded, visit = visit
            await apply(state)
            guard self.visit == visit, code != nil else { return }
            wasThere = state.air?.isHostThere
            sayPresence()
            // The station's setting is kept here: a session starts with it.
            if role == .host, state.air?.takesAll != needs.takesAll() { say(.takeAll(needs.takesAll())) }
            // The room forgot with the old connection how it is here.
            if loaded == before, let loaded {
                if loaded == unavailable { report("unavailable", isSaidAgain: true) } else if loaded == ready { report("ready", isSaidAgain: true) }
            }
            let load = waitingLoad?()
            waitingLoad = nil
            if isHost, case .load(let song, let at, let then, let why, let number)? = load { self.load(song, at: at, then: then, why: why, number: number ?? room?.queueNumber) }
            if !held.isEmpty {
                let runs = Self.merged(held)
                held = []
                deliver(runs)
            }
            moveOnIfStopped()
        case .state(let state): await apply(state)
        case .pong(let sent, let room):
            let isFirst = offset.offset == nil
            offset.add(sent: sent + began, room: room, now: at)
            if isFirst { follow() }
        case .time(let time):
            if time.song == preparing { preparing = nil }
            hear(time)
        case .prepare(let number, let song, let at, let by, let why):
            loads = max(0, loads - 1)
            preparing = number
            if let by {
                if why == "unavailable" { tellSkipped(by) } else if by != me {
                    if why == "skip" || why == "pick" { deed(.skipped, by) } else if why == "back" { deed(.wentBack, by) }
                }
            }
            room?.song = song
            room?.number = number
            await prepare(number, song, at: at)
        case .members(let members):
            notice(members)
            room?.members = members
            publish()
        case .suggestions(let all):
            room?.suggestions = all
            publish()
        case .queue(let songs, let number):
            room?.queue = songs
            if let number { room?.queueNumber = number }
            publish()
            moveOnIfStopped()
        case .added(let by, _, let count, let title, let suggested):
            if by == me { answered(count, suggested) } else if count > 0 { onDeed(RoomDeed(kind: .added, member: by, name: names[by], song: title, count: count)) }
        case .guestsAdd(let on):
            room?.guestsAdd = on
            publish()
        case .reaction(let from, let face): onReaction(from, face)
        case .said(let from, let phrase): onPhrase(from, phrase)
        case .ended(let reason): ended(reason)
        case .air(let air):
            room?.air = air
            publish()
        case .requests(let all):
            requests = all
            publish()
        case .requestAnswer(let word): answered(word)
        case .passed(let title, let by): onWords(names[by].map { "\($0) passed on \(title)" } ?? "The host passed on \(title)")
        case .refused(let what, let why):
            switch (what, why) {
            case ("cohost", "max_cohosts"): onWords("A session can have 3 co-hosts")
            case ("request", "queue_full"): onWords("The queue is full. That request is still waiting.")
            case ("skip", "host_reconnecting"): onWords("\(hostName ?? "The host") is reconnecting. Try again in a moment.")
            default: break
            }
        case .visits(let new):
            // Whoever left keeps theirs while their name is still on the screen.
            visits.merge(new.filter { $0.value > 0 }) { $1 }
            publish()
        case .decks(let decks):
            self.decks = decks
            publish()
        case .offDecks(let member):
            onOffDecks(member)
            if member == me { onWords("You missed two turns, so you're off the decks") }
        case .crowd(let crowd):
            self.crowd = crowd
            publish()
        case .skip(_, let number):
            // One that changed since it was pressed stays.
            if isHost, number == loaded {
                chose()
                advance("skip")
            }
        }
    }

    private func sayPresence() {
        guard role == .host, isThere != wasThere else { return }
        if line?.send(.isThere(isThere)) == true { wasThere = isThere }
    }

    private var isLively: Bool { room.map { $0.air != nil || $0.version >= Room.facesVersion } ?? false }
    private var role: RoomRole? {
        guard let air = room?.air, let me else { return nil }
        return isHost ? .host : air.cohosts.contains(me) ? .cohost : .listener
    }
    private var hostName: String? { room?.host.flatMap { id in room?.members.first { $0.id == id }?.name ?? names[id] } }

    /// The room's song plays here: it is what the time toward a station's vote counts.
    private var isOnAir: Bool {
        guard station != nil, let time else { return false }
        return time.isPlaying && !isPausedHere && !isReconnecting && time.song == ready && ready != unavailable
    }
    /// The host's own station needs no vote of theirs.
    private func countListening() {
        let now = clock.now()
        if let countsSince { uncounted += now - countsSince }
        countsSince = !isHost && isOnAir ? now : nil
    }
    private func reportListening() {
        countListening()
        guard let station, uncounted > 0 else { return }
        let time = uncounted
        uncounted = 0
        Task { [needs] in await needs.listened(station, time) }
    }

    private func apply(_ state: RoomState) async {
        if let crowd = state.crowd { self.crowd = crowd }
        decks = state.decks
        let wasHost = isHost, oldHost = room?.host
        room = state
        // This is how it is. A song that was lost with the connection goes again by itself.
        loads = 0
        preparing = state.isPreparing ? state.number : nil
        for member in state.members {
            seen.insert(member.id)
            names[member.id] = member.name
        }
        if let oldHost, let new = state.host, new != oldHost { deed(.hosts, new) }
        isHost = state.host != nil && state.host == me
        if isHost != wasHost { player.enter(isHost: isHost) }
        // It was handed over while nobody could move it on: that is now this phone's to do.
        if isHost, !wasHost {
            if state.number == loaded, cantPlay { advance("unavailable") } else if isOver { advance() } else if state.number == loaded, let loaded { giveUp(on: loaded) }
        }
        publish()
        guard let song = state.song else { return }
        let visit = visit
        if state.number != loaded { await prepare(state.number, song, at: state.time.position) }
        if self.visit == visit, code != nil { hear(state.time) }
    }

    // MARK: One song

    private func prepare(_ number: Int, _ song: RoomSong, at position: Int) async {
        if number == loaded { return }
        (time, loaded, ready, unavailable, lastStatus, isOtherVersion, applied) = (nil, number, nil, nil, nil, false, nil)
        stop(&starting)
        stopDrift()
        player.pause()
        preparedAt = clock.now()
        stop(&limiting)
        limiting = job { [weak self] in if await self?.wait(Self.hostWaits) == true { self?.giveUp(on: number) } }
        publish()
        // What the room says next waits for this: it is only a look into the library.
        let visit = visit, track = await catalog.track(for: song.song)
        guard self.visit == visit, number == loaded else { return }
        guard let track else { return markUnavailable(number) }
        inPlayer = number
        player.load(track, at: position)
    }

    /// The player has the song.
    public func isReady() {
        guard let loaded, inPlayer == loaded, loaded != unavailable else { return }
        if ready == loaded {
            if lastStatus == "buffering" { report("ready") }
            return
        }
        ready = loaded
        unplayable = 0
        if let want = room?.song?.song.durationMs, let have = player.duration { isOtherVersion = abs(have - want) > Self.versions }
        report("ready", isSaidAgain: true)
        publish()
        follow()
    }
    public func isWaiting() { if let loaded, inPlayer == loaded, ready == loaded, time?.isPlaying == true { report("buffering") } }
    public func hasEnded() { if inPlayer == loaded, isHost { advance() } }
    public func hasFailed() { if let loaded, inPlayer == loaded { markUnavailable(loaded) } }
    /// Something outside of Stash paused it: a call, or headphones that were pulled out.
    public func wasPaused() {
        guard code != nil else { return }
        isPausedHere = true
        stop(&starting)
        if isHost { say(.pause) }
        publish()
    }
    /// And let it go on.
    public func wasResumed() {
        guard code != nil else { return }
        if !isHost { return rejoin() }
        player.pause()
        isPausedHere = false
        publish()
        say(.play)
    }

    /// Back to where the room is.
    public func rejoin() {
        guard code != nil else { return }
        (isPausedHere, applied) = (false, nil)
        player.pause()
        publish()
        follow()
    }

    private func markUnavailable(_ number: Int) {
        if unavailable == number { return }
        unavailable = number
        stop(&starting)
        stopDrift()
        player.pause()
        report("unavailable", isSaidAgain: true)
        publish()
        // The host's room goes on without it. One that was paused stays so on the next song.
        if isHost {
            unplayable += 1
            advance("unavailable", staysPaused: time.map { $0.song == number && !$0.isPlaying && preparing != number } ?? false)
        }
    }

    private var meansToPlay: Bool {
        guard let loaded, !isPausedHere, loaded != unavailable else { return false }
        return preparing == loaded || (time?.song == loaded && time?.isPlaying == true)
    }

    /// The room waits for its host's phone before it starts a song: a host that has none in twenty seconds skips it for everyone.
    private func giveUp(on number: Int) {
        guard isHost, number == loaded, ready != number, unavailable != number, clock.now() - preparedAt >= Self.hostWaits else { return }
        markUnavailable(number)
    }
    private var waitsForHost: Bool {
        guard !isHost, let loaded, preparing == loaded, ready == loaded, let host = room?.members.first(where: { $0.id == room?.host }) else { return false }
        return host.status != "ok" && host.status != "unavailable"
    }
    private var cantPlay: Bool { loaded != nil && unavailable == loaded }
    private var whyOn: String { cantPlay ? "unavailable" : "end" }
    /// Also once the player no longer says so: the room pauses at a last song's end, and that is where the player was moved to.
    private var isOver: Bool {
        if player.hasEnded { return true }
        guard let time, let duration = player.duration else { return false }
        return !time.isPlaying && time.song == loaded && time.position >= duration - Self.endSlop
    }

    private func tellSkipped(_ host: String) {
        guard let room, skipTold != room.number else { return }
        skipTold = room.number
        onDeed(RoomDeed(kind: .cantPlay, member: host, name: names[host], song: room.song?.song.title))
        // Whoever added it may be anywhere in the app.
        if let song = room.song, song.by == me, host != me { onWords("Skipped \(song.song.title): \(names[host] ?? "the host") can't play it") }
    }

    private func hear(_ new: RoomTime) {
        if let by = new.by, by != me, let time, time.isPlaying != new.isPlaying {
            let cant = room?.members.first { $0.id == room?.host }?.status == "unavailable"
            if !new.isPlaying, by == room?.host, cant { tellSkipped(by) } else { deed(new.isPlaying ? .resumed : .paused, by) }
        }
        time = new
        room?.time = new
        follow()
        publish()
    }

    /// The player to where the room is.
    private func follow() {
        guard let time else { return }
        if isPausedHere, isHost {
            // The room took no pause while it prepared the song.
            if time.isPlaying { return say(.pause) }
            isPausedHere = false
            publish()
        }
        guard time.song == ready, time.song != unavailable else { return }
        if let applied, applied.song == time.song, applied.position == time.position, applied.at == time.at, applied.isPlaying == time.isPlaying { return }
        if isPausedHere {
            applied = nil
            stop(&starting)
            stopDrift()
            player.pause()
            if !time.isPlaying { player.seek(to: time.position) }
            return
        }
        let now = offset.room(at: clock.now())
        if time.isPlaying, now == nil { return }
        applied = time
        stop(&starting)
        stopDrift()
        player.pause()
        guard time.isPlaying, let now else { return player.seek(to: time.position) }
        // Whoever comes in the middle starts on a whole second of the room's, where the song will be then.
        let at = time.at > now ? time.at : (now + Self.lead + 999) / 1000 * 1000
        player.seek(to: time.position + at - time.at)
        starting = job { [weak self] in
            guard let self else { return }
            let left = at - (offset.room(at: clock.now()) ?? at)
            if left > player.delay, await !wait(left - player.delay) { return }
            guard !Task.isCancelled else { return }
            player.play()
            startDrift()
        }
    }

    private func startDrift() {
        stop(&drifting)
        drifting = job { [weak self] in
            while await self?.wait(1_000) == true { if self?.checkDrift() != true { return } }
        }
    }
    /// False when there is nothing to follow any more.
    private func checkDrift() -> Bool {
        if isPausedHere { return true }
        guard let time, time.isPlaying, time.song == ready else { return false }
        let now = clock.now()
        // One that was just moved is given a moment.
        guard now >= holdsUntil, let roomNow = offset.room(at: now) else { return true }
        let expected = time.position(at: roomNow)
        if let duration = player.duration, expected >= duration { return true }
        let (act, isFar) = drift.look(player.position - expected, now: now)
        switch act {
        case .nothing: break
        case .speed(let speed): player.setSpeed(speed)
        case .jump:
            player.setSpeed(1)
            player.seek(to: expected)
            holdsUntil = now + 2_000
        }
        if isFar { report("drifting") } else if lastStatus == "drifting" { report("ready") }
        return true
    }
    private func stopDrift() {
        stop(&drifting)
        drift = RoomDrift()
        holdsUntil = 0
        player.setSpeed(1)
    }

    private func ping() {
        stop(&pinging)
        pinging = job { [weak self] in
            for n in 0... {
                guard let self else { return }
                say(.ping(clock.now() - began))
                if await !wait(n < 5 ? 200 : 30_000) { return }
            }
        }
    }
    private func report(_ status: String, isSaidAgain: Bool = false) {
        guard isSaidAgain || status != lastStatus, let loaded else { return }
        lastStatus = status
        say(.status(status, song: loaded))
    }

    // MARK: The buttons

    /// The player's play button, wherever it is.
    public func play() {
        if !isHost { return rejoin() }
        (isPausedHere, unplayable) = (false, 0)
        // Nothing would start: the room goes on to the next instead.
        let isEmpty = room?.song == nil && loads == 0 && waitingLoad == nil
        if player.hasEnded || cantPlay || isEmpty { advance(whyOn) } else { say(.play) }
        publish()
    }
    /// The host pauses the room, everyone else their own phone.
    public func pause() {
        if isHost {
            isPausedHere = true
            say(.pause)
            return publish()
        }
        player.pause()
        wasPaused()
    }
    public func seek(to position: Int) { if isHost { say(.seek(position)) } }
    public func next() {
        if role == .cohost { return say(.skip) }
        guard isHost else { return }
        chose()
        advance("skip")
    }
    public func previous() {
        guard isHost, let room else { return }
        chose()
        guard player.position <= Self.restarts, let last = history.popLast() else { return say(.seek(0)) }
        load(last, at: 0, then: Array(((room.song.map { [$0] } ?? []) + room.queue).prefix(Room.mostWaiting)), why: "back", number: room.queueNumber)
    }
    /// Play next and Add to queue, from any song's menu.
    public func add(_ tracks: [Track], isNext: Bool) {
        guard code != nil else { return }
        gathering.append((tracks, isNext))
        guard !isGathering else { return }
        isGathering = true
        job { [weak self] in await self?.gather() }
    }
    /// A song or a list that was tapped to play now.
    public func set(_ tracks: [Track], at index: Int) {
        guard isHost else {
            return onWords(role == .listener ? "Only the host can change the song. Request it instead." : addsDirectly ? "Only the host can change the song. Use Play next to add it." : "Leave the session to play something else")
        }
        chose()
        job { [weak self] in await self?.replace(tracks, at: index) }
    }

    /// What the host chose isn't paused by what they did before.
    private func chose() {
        (isPausedHere, unplayable) = (false, 0)
        player.mean(toPlay: meansToPlay)
    }

    /// Something to play came into a room that stopped: nobody would know to tap Play.
    private func moveOnIfStopped() {
        guard isHost, let room, !room.queue.isEmpty, loads == 0, waitingLoad == nil, unplayable < Self.mostUnplayable, isOver || cantPlay || room.song == nil else { return }
        isPausedHere = false
        advance(whyOn)
        publish()
    }

    /// The next of the queue, or a radio of the last song, once.
    private func advance(_ why: String = "end", staysPaused: Bool = false) {
        guard let room else { return }
        if isHost, room.air?.isLastSong == true { return end() }
        if why == "unavailable", unplayable >= Self.mostUnplayable { return stopOnUnplayable() }
        if let next = room.queue.first {
            if let song = room.song { remember(song) }
            if staysPaused { isPausedHere = true }
            return load(next, at: 0, then: Array(room.queue.dropFirst()), why: why, number: room.queueNumber)
        }
        guard let song = room.song, radioTried != room.number, needs.playsRadioAfter() else { return stopHere(why) }
        radioTried = room.number
        job { [weak self] in
            guard let self else { return }
            let found = await catalog.radio(after: song.song).prefix(Room.mostWaiting).map { RoomSong($0) }
            // Meanwhile the host may have gone on, or a guest have added something.
            guard !Task.isCancelled, let now = self.room, isHost, loads == 0, now.number == room.number else { return }
            if !now.queue.isEmpty { return advance(why, staysPaused: staysPaused) }
            guard let first = found.first else { return stopHere(why) }
            remember(song)
            if staysPaused { isPausedHere = true }
            load(first, at: 0, then: Array(found.dropFirst()), why: why == "unavailable" ? why : "radio", number: now.queueNumber)
        }
    }
    private func stopHere(_ why: String) { if why == "unavailable" { stopOnUnplayable() } else if time?.isPlaying == true { say(.pause) } }
    private func stopOnUnplayable() {
        if let me { tellSkipped(me) }
        if let song = room?.song?.song.title { onWords("Session paused: you can't play \(song)" + (room?.queue.isEmpty == false ? ". Tap Play to try the next song." : "")) }
        if time?.isPlaying != false {
            isPausedHere = true
            say(.pause)
        }
        publish()
    }

    private func replace(_ tracks: [Track], at index: Int) async {
        guard !tracks.isEmpty else { return }
        let index = min(max(0, index), tracks.count - 1)
        guard let first = await catalog.song(for: tracks[index]) else { return }
        var rest: [RoomSong] = []
        for track in tracks.dropFirst(index + 1).prefix(Room.mostWaiting) { if let song = await catalog.song(for: track) { rest.append(RoomSong(song)) } }
        guard !Task.isCancelled, isHost else { return }
        if let song = room?.song { remember(song) }
        // What others added stays in front of it, in the room and so here.
        let kept = (room?.queue ?? []).filter { $0.by != nil && $0.by != me }
        load(RoomSong(first), at: 0, then: rest, why: "pick", number: room?.queueNumber)
        room?.queue = Array((kept + rest).prefix(Room.mostWaiting))
    }

    private func load(_ song: RoomSong, at position: Int, then queue: [RoomSong], why: String?, number: Int?) {
        room?.queue = queue
        loads += 1
        let word = RoomWord.load(song, at: position, then: queue, why: why, number: number)
        if line?.send(word) != true { waitingLoad = { word } }
    }
    private func remember(_ song: RoomSong) {
        guard history.last != song else { return }
        history = (history + [song]).suffix(Self.mostBack)
    }

    // MARK: Adding

    private func gather() async {
        while !gathering.isEmpty {
            let since = clock.now()
            var count = -1
            while count != gathering.count, clock.now() - since < Self.gathersAtMost {
                count = gathering.count
                if await !wait(Self.gathers) { return }
            }
            let batch = gathering
            gathering = []
            // No more than a room could ever hold: a whole library would be more messages than it takes.
            var left = Room.mostWaiting, runs: [Run] = []
            for (tracks, isNext) in batch {
                var songs: [SharedSong] = []
                for track in tracks.prefix(left) { if let song = await catalog.song(for: track) { songs.append(song) } }
                left = max(0, left - tracks.count)
                if !songs.isEmpty { runs.append((songs, isNext)) }
            }
            if Task.isCancelled { return }
            if !runs.isEmpty { deliver(Self.merged(runs), beyond: max(0, batch.reduce(0) { $0 + $1.tracks.count } - Room.mostWaiting)) }
        }
        isGathering = false
    }
    private static func merged(_ runs: [Run]) -> [Run] {
        runs.reduce(into: []) { all, run in
            if let last = all.last, last.isNext == run.isNext { all[all.count - 1].songs += run.songs } else { all.append(run) }
        }
    }

    private var addsDirectly: Bool { room.map { $0.version >= Room.addsVersion && (isHost || $0.guestsAdd || role == .cohost) } ?? false }

    /// What went in is said when the room has answered.
    private func deliver(_ runs: [Run], beyond: Int = 0) {
        guard let room, isWelcome else { return hold(runs) }
        if role == .listener { return request(runs.flatMap(\.songs), beyond) }
        if room.version < Room.addsVersion { return deliverToOlder(room, runs) }
        var left = !addsDirectly ? Self.mostSuggestions : isHost ? Room.mostWaiting : max(0, Self.mostOfAGuest - mineWaiting)
        var sent = Adds(wanted: runs.reduce(0) { $0 + $1.songs.count } + beyond, isNext: runs.allSatisfy(\.isNext)), unsent: [Run] = []
        for (songs, isNext) in runs {
            let take = Array(songs.prefix(left))
            left -= take.count
            for from in stride(from: 0, to: take.count, by: Self.atOnce) {
                let part = Array(take[from..<min(from + Self.atOnce, take.count)])
                if unsent.isEmpty, line?.send(.add(part, isNext: isNext)) == true { sent.unanswered += 1 } else { unsent.append((part, isNext)) }
            }
        }
        sent.wanted -= unsent.reduce(0) { $0 + $1.songs.count }
        if sent.unanswered > 0 { sentAdds.append(sent) } else if unsent.isEmpty { confirm(sent) }
        if !unsent.isEmpty { hold(unsent) }
    }
    private var mineWaiting: Int { room?.queue.filter { $0.by != nil && $0.by == me }.count ?? 0 }

    /// A server from before guests could add knows only the host's whole queue, and suggestions.
    private func deliverToOlder(_ room: RoomState, _ runs: [Run]) {
        let songs = runs.flatMap(\.songs)
        if isHost {
            setQueue(Array((room.queue + songs.map { RoomSong($0) }).prefix(Room.mostWaiting)), number: room.queueNumber)
            return onWords("Added to the session queue")
        }
        let some = Array(songs.prefix(Self.mostSuggestions)), sent = some.prefix { line?.send(.suggest($0)) == true }.count
        if sent > 0 { onWords(suggestedWords) }
        if sent < some.count { hold([(Array(some.dropFirst(sent)), false)]) }
    }
    private func hold(_ runs: [Run]) {
        held += runs
        onWords("Not connected right now. It'll go in when you're back.")
    }
    private var suggestedWords: String { "Suggested to \(hostName ?? "the host")" }

    private func answered(_ count: Int, _ suggested: Int?) {
        guard !sentAdds.isEmpty else { return }
        sentAdds[0].taken += count
        if let suggested { sentAdds[0].suggested = (sentAdds[0].suggested ?? 0) + suggested }
        sentAdds[0].unanswered -= 1
        if sentAdds[0].unanswered <= 0 { confirm(sentAdds.removeFirst()) }
    }
    private func confirm(_ batch: Adds) {
        if let suggested = batch.suggested { onWords(suggested > 0 ? suggestedWords : "The host still has your suggestions. Try again once they've answered.") }
        else if batch.taken >= batch.wanted { onWords(batch.isNext ? "Playing next in the session" : "Added to the session queue") }
        else if !isHost, mineWaiting >= Self.mostOfAGuest { onWords("You can have \(Self.mostOfAGuest) songs waiting. Add more as they play.") }
        else { onWords("The session queue is full") }
    }

    /// A public session's listener asks for a song.
    private func request(_ songs: [SharedSong], _ beyond: Int) {
        let mine = requests.filter { $0.from == me }.count
        var batch = Requests(wanted: songs.count + beyond, before: mine), unsent: [SharedSong] = []
        for song in songs.prefix(max(0, Self.mostRequests - mine)) { if unsent.isEmpty, line?.send(.request(song)) == true { batch.unanswered += 1 } else { unsent.append(song) } }
        batch.wanted -= unsent.count
        if batch.unanswered > 0 { sentRequests.append(batch) } else if unsent.isEmpty { confirm(batch) }
        if !unsent.isEmpty { hold([(unsent, false)]) }
    }
    private func answered(_ word: String) {
        guard !sentRequests.isEmpty else { return }
        if word == "queued" { sentRequests[0].queued += 1 } else if word == "waiting" { sentRequests[0].waiting += 1 }
        sentRequests[0].unanswered -= 1
        if sentRequests[0].unanswered <= 0 { confirm(sentRequests.removeFirst()) }
    }
    private func confirm(_ batch: Requests) {
        let taken = batch.queued + batch.waiting
        if taken >= batch.wanted, batch.waiting == 0 { onWords("Added to the session queue") }
        else if taken >= batch.wanted { onWords("\(taken) request\(taken == 1 ? "" : "s") sent" + (hostName.map { " to \($0)" } ?? "")) }
        else if batch.before + batch.waiting >= Self.mostRequests { onWords("You have \(Self.mostRequests) requests waiting") }
        else { onWords("The session can't take more requests right now") }
    }

    // MARK: What the screens can do

    /// The host's own order of what comes next. [number]: that of the queue which they changed.
    public func setQueue(_ queue: [RoomSong], number: Int?) {
        guard isHost, room != nil else { return }
        let queue = Array(queue.prefix(Room.mostWaiting))
        room?.queue = queue
        say(.queue(queue, number: number ?? room?.queueNumber))
        publish()
    }
    /// A guest their own song, a co-host any.
    public func remove(_ song: RoomSong, at index: Int) {
        guard let room, room.version >= Room.addsVersion, isHost || role == .cohost || (song.by != nil && song.by == me) else { return }
        if let at = room.queue.indices.contains(index) && room.queue[index] == song ? index : room.queue.firstIndex(of: song) { self.room?.queue.remove(at: at) }
        say(.remove(song, at: index))
        publish()
    }
    public func letGuestsAdd(_ on: Bool) {
        myGuestsAdd = on
        if isHost, station == nil, (room?.version ?? 1) >= Room.addsVersion { say(.letGuestsAdd(on)) }
        publish()
    }
    public func react(_ face: String) { say(.react(face)) }
    public func say(phrase: String) { if isLively, Room.phrases.contains(phrase) { say(.say(phrase)) } }
    public func answer(suggestion id: String, isTaken: Bool) { say(.answerSuggestion(id, isTaken: isTaken)) }
    public func makeHost(_ member: String) { if station == nil { say(.makeHost(member)) } }

    public enum Answer: String, Sendable { case next, queue, pass }
    public func answer(request id: String, _ answer: Answer) { if role == .host || role == .cohost { say(.answer(request: id, answer.rawValue)) } }
    public func takeBack(request id: String) {
        guard requests.contains(where: { $0.id == id && $0.from == me }), line?.send(.takeBack(request: id)) == true else { return }
        requests.removeAll { $0.id == id }
        publish()
    }
    public func takeAll(_ on: Bool) { if role == .host { say(.takeAll(on)) } }
    public func setCohost(_ member: String, _ on: Bool) { if role == .host { say(.cohost(member, on)) } }
    public func boot(_ member: String) {
        guard role == .host, member != me else { return }
        if room?.air?.cohosts.contains(member) == true { say(.cohost(member, false)) }
        say(.boot(member))
    }
    public func setLastSong(_ on: Bool) { if role == .host, room?.song != nil { say(.lastSong(on)) } }
    public func openDecks(_ open: Bool) { if role == .host { say(.decks(open: open)) } }
    /// Sits down with a song, or changes the one that is ready.
    public func pick(_ song: SharedSong) {
        guard station != nil, !isHost, let decks, let me else { return }
        say(decks.djs.contains { $0.id == me } || decks.line.contains(me) ? .pick(song) : .sitDown(song))
    }
    public func leaveDecks() { if station != nil, !isHost { say(.leaveDecks) } }
    public func takeOffDecks(_ member: String) { if role == .host { say(.takeOffDecks(member)) } }
    /// The listener kept the song that plays: once for each.
    public func keptSong() {
        guard station != nil, let room, room.song != nil, room.number != keptNumber, line?.send(.kept(song: room.number)) == true else { return }
        keptNumber = room.number
    }

    // MARK: Leaving

    /// A host hands a private room to whoever has been here longest; a public session ends with its host.
    public func leave() {
        if isMoving { return tearDown(nil) }
        if station != nil, isHost { return end() }
        if isHost, let next = room?.members.filter({ $0.id != me }).min(by: { $0.joinedAt < $1.joinedAt }) { say(.makeHost(next.id)) }
        tearDown(nil)
    }
    /// For everyone.
    public func end() {
        if isHost { say(.end) }
        tearDown("Session ended")
    }

    private var endedWords: String { station == nil || isHost ? "Session ended" : hostName.map { "\($0)'s session ended" } ?? "The session ended" }

    private func ended(_ reason: RoomEnding?) {
        guard let station, let old = code else { return tearDown("Session ended") }
        if isHost {
            switch reason {
            case .tooLong: goLiveAgain(station)
            case .stationRemoved: tearDown("Your station is off the air")
            default: tearDown("Session ended")
            }
            return
        }
        let words = endedWords
        switch reason {
        case .booted: tearDown("You were removed from this session")
        case .stationRemoved: tearDown("This station is off the air")
        case .tooLong, .replaced: move(to: station, from: old, words, tries: 11)
        // The host's app may have come back and gone live again.
        case .hostLeft: move(to: station, from: old, words, tries: 1)
        default: tearDown(words)
        }
    }

    /// The station's newer session, once it is there.
    private func move(to station: String, from old: String, _ words: String, tries: Int) {
        startMove(isHost: false, station)
        moving = Task { [weak self] in
            for n in 0..<tries {
                guard let self else { return }
                if n > 0, await !wait(3_000) { return }
                let new = await needs.room(station)
                if Task.isCancelled { return }
                if let new, new != old {
                    isMoving = false
                    return enter(new, StashLinks.station(station), saidName, hostKey: nil, isHost: false, isMoved: true)
                }
            }
            self?.tearDown(words)
        }
    }
    /// After twelve hours a new one takes over, with the song where it is and the queue.
    private func goLiveAgain(_ station: String) {
        guard let song = room?.song, time?.isPlaying == true, !isPausedHere else { return tearDown("Session ended") }
        let queue = (room?.queue ?? []).map(\.unsigned), name = saidName
        startMove(isHost: true, station)
        moving = Task { [weak self] in
            guard let self else { return }
            guard let key = await needs.key(), let made = try? await site.open(station: station, as: name, key: key) else { return tearDown("Session ended") }
            if Task.isCancelled { return }
            isMoving = false
            waitingLoad = { [player] in .load(song.unsigned, at: player.position, then: queue, why: nil, number: nil) }
            enter(made.code, StashLinks.station(station), name, hostKey: made.key, isHost: true, isMoved: true)
        }
    }
    private func startMove(isHost: Bool, _ station: String) {
        dropRoom()
        isMoving = true
        player.pause()
        player.mean(toPlay: false)
        stage = .connecting(isHost: isHost, station: station)
    }

    /// The app is going: nothing comes back into a player that is about to end.
    public func shutDown() { tearDown(nil, restores: false) }

    private func tearDown(_ words: String?, restores: Bool = true) {
        guard code != nil || isMoving else { return }
        moving?.cancel()
        moving = nil
        isMoving = false
        if code != nil { dropRoom() }
        player.leave(restores: restores)
        (station, listenerKey, saidName, isPausedHere) = (nil, nil, nil, false)
        stage = .idle
        if let words { onWords(words) }
    }

    private func dropRoom() {
        reportListening()
        countsSince = nil
        visit += 1
        line?.close()
        line = nil
        for job in jobs.values { job.cancel() }
        jobs = [:]
        (pinging, starting, drifting, limiting) = (nil, nil, nil, nil)
        stopDrift()
        (code, link, me, token, room, isHost, waitingLoad, loads, isWelcome) = (nil, "", nil, nil, nil, false, nil, 0, false)
        (time, applied, loaded, inPlayer, ready, unavailable, preparing, lastStatus) = (nil, nil, nil, nil, nil, nil, nil, nil)
        (unplayable, skipTold, keptNumber, radioTried, isReconnecting, isOtherVersion, wasThere) = (0, nil, nil, nil, false, false, nil)
        (gathering, isGathering, held, sentAdds, sentRequests, requests) = ([], false, [], [], [], [])
        (crowd, decks, visits, history, seen, names, leaving) = (nil, nil, [:], [], [], [:], [:])
        offset = RoomOffset()
    }

    private func say(_ word: RoomWord) { line?.send(word) }

    // MARK: Who is here

    private func deed(_ kind: RoomDeed.Kind, _ member: String) { onDeed(RoomDeed(kind: kind, member: member, name: names[member])) }

    /// Whoever is back within fifteen seconds never left.
    private func notice(_ now: [RoomMember]) {
        let before = Set((room?.members ?? []).map(\.id)), ids = Set(now.map(\.id))
        for member in now {
            names[member.id] = member.name
            if let n = leaving.removeValue(forKey: member.id) { jobs.removeValue(forKey: n)?.cancel() }
            if seen.insert(member.id).inserted, member.id != me { deed(.joined, member.id) }
        }
        for gone in before.subtracting(ids) where gone != me && leaving[gone] == nil {
            leaving[gone] = job { [weak self] in
                guard await self?.wait(Self.grace) == true else { return }
                self?.leaving[gone] = nil
                self?.deed(.left, gone)
            }
        }
    }

    private func publish() {
        guard let code else { return }
        player.mean(toPlay: meansToPlay)
        countListening()
        guard let room, let me else { return stage = .connecting(isHost: isHost, station: station) }
        let adds = room.version >= Room.addsVersion, host = room.members.first { $0.id == room.host }
        stage = .room(RoomNow(
            code: code, link: link, me: me, isHost: isHost, host: room.host, members: room.members, suggestions: room.suggestions, isReconnecting: isReconnecting, isUnavailable: cantPlay, waitsForHost: waitsForHost,
            isOtherVersion: isOtherVersion, isPausedHere: isPausedHere, song: room.song, number: room.number, queue: room.queue, queueNumber: room.queueNumber, names: names, knowsAdds: adds && room.air == nil,
            guestsAdd: adds && room.guestsAdd, isLively: isLively, myGuestsAdd: myGuestsAdd, isHostOutdated: adds && host.map { ($0.version ?? 1) < Room.addsVersion } == true, air: room.air, role: role, requests: requests,
            isOnAir: isOnAir, crowd: station != nil && crowd?.song == room.number ? crowd : nil, decks: station == nil ? nil : decks, visits: station != nil && isHost ? visits : [:]))
    }
}
