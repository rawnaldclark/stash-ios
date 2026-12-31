import Foundation

/// How the phones in a session talk to its room (Android's RoomProtocol): each message is a JSON object whose `t` names its kind. A session is private, for whoever has its invite, or public: a station's.
public enum Room {
    /// What this app speaks, said in every hello: faces and phrases in private sessions too.
    static let version = 4
    /// The first version whose guests add songs themselves, and the first with faces and phrases in a private session. A room may be older than the app.
    static let addsVersion = 2, facesVersion = 4

    /// The six reactions of a private room from before the faces.
    public static let oldReactions = ["❤️", "🔥", "😂", "😮", "👏", "🎶"]
    /// A session's reactions, as their ids, in the tray's order. The last five are big ones that play over everyone's screen. One this app doesn't know is shown as nothing.
    public static let faces = ["k:shrug", "k:lenny", "k:yay", "k:love", "k:cool", "k:look", "k:wow", "k:cry", "k:wave", "k:notes", "k:heart", "k:bear", "k:tableflip", "k:unflip", "k:dance", "k:rockon", "k:sparkle"]
    /// Its quick phrases, as their ids.
    public static let phrases = ["hi", "who", "tune", "again", "louder", "more", "chills", "thanks", "morning", "night"]
    static let mostWaiting = 200
}

/// A song in a room, with who added it.
public struct RoomSong: Hashable, Sendable {
    public let song: SharedSong
    public let by: String?
    /// What the room knows a song by, letter for letter as it came: a queue that went back with less would read as songs that were taken out.
    private var said: [String: String] = [:]
    public init(_ song: SharedSong, by: String? = nil) { (self.song, self.by) = (song, by) }
    init?(_ answer: JSON) {
        guard let song = SharedSong(answer) else { return nil }
        self.init(song, by: answer["by"]?.text)
        for name in ["t", "a", "yt", "isrc"] { said[name] = answer[name]?.string }
    }
    /// For another room, where nobody knows who added it.
    var unsigned: RoomSong {
        var song = RoomSong(song)
        song.said = said
        return song
    }
    var fields: [String: Any] {
        var fields = song.fieldsWithCover.merging(said) { $1 }
        fields["by"] = by
        return fields
    }
    static func list(_ answer: JSON?) -> [RoomSong] { (answer?.array ?? []).compactMap(RoomSong.init) }
}

/// What a phone says to the room. What only the host may say, the room ignores from anyone else.
public enum RoomWord: Equatable, Sendable {
    /// First on every connection. [token] is this member's from before; [guestsAdd] this phone's switch, which rules the room whenever it hosts; [key] a public session's listener's Community key.
    case hello(name: String?, hostKey: String?, token: String?, guestsAdd: Bool?, key: String?)
    case ping(Int)
    /// Everyone on to this song. [why]: skip, back, end, pick, radio or unavailable. [number]: that of the queue which [then] was built from, so that what others changed since isn't lost.
    case load(RoomSong, at: Int, then: [RoomSong], why: String?, number: Int?)
    case play, pause, seek(Int)
    /// The host's whole Up next after a change.
    case queue([RoomSong], number: Int?)
    /// ready, buffering, unavailable or drifting.
    case status(String, song: Int)
    /// Play next or Add to queue, a whole selection at once.
    case add([SharedSong], isNext: Bool)
    case suggest(SharedSong)
    case answerSuggestion(String, isTaken: Bool)
    /// Out of the queue, where this phone saw it.
    case remove(RoomSong, at: Int)
    case react(String), say(String)
    case letGuestsAdd(Bool)
    case makeHost(String)
    case end

    // Public sessions.
    case request(SharedSong), takeBack(request: String)
    /// next, queue or pass.
    case answer(request: String, String)
    case takeAll(Bool)
    case cohost(String, Bool), boot(String)
    /// The host is at the phone, or away.
    case isThere(Bool)
    /// A co-host's Skip.
    case skip
    case lastSong(Bool)
    /// This listener kept the song that plays.
    case kept(song: Int)
    case decks(open: Bool), sitDown(SharedSong), pick(SharedSong), leaveDecks, takeOffDecks(String)

    var fields: [String: Any] {
        func song(_ s: SharedSong) -> [String: Any] { s.fieldsWithCover }
        switch self {
        case .hello(let name, let hostKey, let token, let guestsAdd, let key):
            let all: [(String, Any?)] = [("t", "hello"), ("v", Room.version), ("name", name), ("hostKey", hostKey), ("resumeToken", token), ("guestsAdd", guestsAdd), ("communityKey", key)]
            return Dictionary(all.compactMap { name, value in value.map { (name, $0) } }) { $1 }
        case .ping(let at): return ["t": "ping", "c": at]
        case .load(let track, let at, let then, let why, let number):
            var all: [String: Any] = ["t": "load", "track": track.fields, "positionMs": at, "queue": then.map(\.fields)]
            if let why { all["why"] = why }
            if let number { all["qv"] = number }
            return all
        case .play: return ["t": "play"]
        case .pause: return ["t": "pause"]
        case .seek(let at): return ["t": "seek", "positionMs": at]
        case .queue(let songs, let number): return ["t": "queue", "queue": songs.map(\.fields)].merging(number.map { ["qv": $0] } ?? [:]) { $1 }
        case .status(let word, let track): return ["t": "status", "status": word, "trackKey": track]
        case .add(let songs, let isNext): return ["t": "add", "tracks": songs.map(song), "next": isNext]
        case .suggest(let track): return ["t": "suggest", "track": song(track)]
        case .answerSuggestion(let id, let isTaken): return ["t": "suggestion", "id": id, "action": isTaken ? "add" : "dismiss"]
        case .remove(let track, let at): return ["t": "unqueue", "track": track.fields, "at": at]
        case .react(let face): return ["t": "react", "emoji": face]
        case .say(let phrase): return ["t": "say", "phrase": phrase]
        case .letGuestsAdd(let on): return ["t": "settings", "guestsAdd": on]
        case .makeHost(let id): return ["t": "makeHost", "memberId": id]
        case .end: return ["t": "end"]
        case .request(let track): return ["t": "request", "track": song(track)]
        case .takeBack(let id): return ["t": "requestCancel", "id": id]
        case .answer(let id, let word): return ["t": "requestAction", "id": id, "action": word]
        case .takeAll(let on): return ["t": "autoAccept", "on": on]
        case .cohost(let id, let on): return ["t": "cohost", "memberId": id, "on": on]
        case .boot(let id): return ["t": "boot", "memberId": id]
        case .isThere(let here): return ["t": "presence", "state": here ? "booth" : "away"]
        case .skip: return ["t": "command", "action": "skip"]
        case .lastSong(let on): return ["t": "lastSong", "on": on]
        case .kept(let track): return ["t": "saved", "trackKey": track]
        case .decks(let open): return ["t": "decks", "open": open]
        case .sitDown(let track): return ["t": "deckJoin", "track": song(track)]
        case .pick(let track): return ["t": "deckPick", "track": song(track)]
        case .leaveDecks: return ["t": "deckLeave"]
        case .takeOffDecks(let id): return ["t": "deckRemove", "memberId": id]
        }
    }
    /// As it goes to the room.
    public var text: String { (try? JSONSerialization.data(withJSONObject: fields, options: .sortedKeys)).map { String(decoding: $0, as: UTF8.self) } ?? "{}" }
}

// MARK: What the room knows

/// Where the song is: at the room's time [at] it is at [position], and moves on while [isPlaying].
public struct RoomTime: Equatable, Sendable {
    public let song, position, at: Int
    public let isPlaying: Bool
    /// The member whose play, pause or seek it was.
    public let by: String?
    init(song: Int, position: Int, at: Int, isPlaying: Bool, by: String? = nil) { (self.song, self.position, self.at, self.isPlaying, self.by) = (song, position, at, isPlaying, by) }
    init?(_ answer: JSON) {
        guard let song = answer["trackKey"]?.whole, let position = answer["positionMs"]?.whole, let at = answer["atRoomMs"]?.whole else { return nil }
        self.init(song: song, position: position, at: at, isPlaying: answer["playing"]?.isTrue == true, by: answer["by"]?.text)
    }
    /// Where it should be when the room's clock says [now].
    public func position(at now: Int) -> Int { isPlaying ? max(0, position + now - at) : position }
}

public struct RoomMember: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String?
    public let joinedAt: Double
    /// ok, buffering, unavailable or drifting.
    public let status: String
    public let version: Int?
    /// Often at this station.
    public let isRegular: Bool
    init?(_ answer: JSON) {
        guard let id = answer["id"]?.text else { return nil }
        self.id = id
        name = answer["name"]?.text?.cut(40)
        joinedAt = answer["joinedAt"]?.number ?? 0
        status = answer["status"]?.text ?? "buffering"
        version = answer["v"]?.whole
        isRegular = answer["regular"]?.isTrue == true
    }
    static func list(_ answer: JSON?) -> [RoomMember] { (answer?.array ?? []).compactMap(RoomMember.init) }
}

/// A song that somebody suggests in a private session, or asks for in a public one.
public struct RoomWish: Identifiable, Equatable, Sendable {
    public let id, from: String
    public let song: SharedSong
    init?(_ answer: JSON) {
        guard let id = answer["id"]?.text, let from = answer["from"]?.text, let song = answer["track"].flatMap(SharedSong.init) else { return nil }
        (self.id, self.from, self.song) = (id, from, song)
    }
    static func list(_ answer: JSON?) -> [RoomWish] { (answer?.array ?? []).compactMap(RoomWish.init) }
}

/// What a public session has besides: its station, how many listen, who helps the host, and where the host is.
public struct RoomAir: Equatable, Sendable {
    public let station: String
    public let listeners: Int
    public let cohosts: [String]
    /// Requests go straight in.
    public let takesAll: Bool
    public let isHostThere: Bool
    /// It ends when the song does.
    public let isLastSong: Bool
    init?(_ answer: JSON) {
        guard let station = answer["station"]?.text else { return nil }
        self.station = station
        listeners = max(0, answer["listeners"]?.whole ?? 0)
        cohosts = (answer["cohosts"]?.array ?? []).compactMap(\.text)
        takesAll = answer["autoAccept"]?.isTrue == true
        isHostThere = answer["presence"]?.text != "away"
        isLastSong = answer["lastSong"]?.isTrue == true
    }
}

/// The open decks: whose turns follow each other, who waits for a seat, whose song plays, and who is next. The host has a turn in every round and isn't listed.
public struct RoomDecks: Equatable, Sendable {
    public struct Seat: Identifiable, Equatable, Sendable { public let id: String, isReady: Bool }
    public static let seats = 4
    public let djs: [Seat]
    public let line: [String]
    public let now, next: String?
    /// Nil while they are closed.
    init?(_ answer: JSON) {
        if case .bool(false)? = answer["open"] { return nil }
        guard case .object = answer else { return nil }
        djs = (answer["djs"]?.array ?? []).compactMap { seat in seat["id"]?.text.map { Seat(id: $0, isReady: seat["ready"]?.isTrue == true) } }
        line = (answer["line"]?.array ?? []).compactMap(\.text)
        (now, next) = (answer["now"]?.text, answer["next"]?.text)
    }
}

/// How the song that plays goes down: how many reacted and how many kept it, never who.
public struct RoomCrowd: Equatable, Sendable {
    public let song, reactions, keeps: Int
    public let isFavorite: Bool
    init?(_ answer: JSON) {
        guard let song = answer["trackKey"]?.whole else { return nil }
        (self.song, reactions, keeps, isFavorite) = (song, max(0, answer["reactions"]?.whole ?? 0), max(0, answer["saves"]?.whole ?? 0), answer["favourite"]?.isTrue == true)
    }
}

public struct RoomState: Equatable, Sendable {
    public var host: String?
    public var song: RoomSong?
    /// Counts the songs: what is said of one can't mean the next.
    public var number = 0
    public var time: RoomTime
    public var queue: [RoomSong]
    public var members: [RoomMember]
    public var suggestions: [RoomWish]
    /// Everyone is getting the song.
    public var isPreparing: Bool
    /// Nil or 1 is a server from before guests could add.
    public var version: Int
    public var guestsAdd: Bool
    /// The queue's own number.
    public var queueNumber: Int?
    public var air: RoomAir?
    public var crowd: RoomCrowd?
    public var decks: RoomDecks?

    init?(_ answer: JSON) {
        guard case .object = answer else { return nil }
        host = answer["host"]?.text
        song = answer["track"].flatMap(RoomSong.init)
        number = answer["trackKey"]?.whole ?? 0
        let t = answer["timeline"]
        time = RoomTime(song: number, position: t?["positionMs"]?.whole ?? 0, at: t?["atRoomMs"]?.whole ?? 0, isPlaying: t?["playing"]?.isTrue == true)
        queue = RoomSong.list(answer["queue"])
        members = RoomMember.list(answer["members"])
        suggestions = RoomWish.list(answer["suggestions"])
        isPreparing = answer["phase"]?["kind"]?.text == "preparing"
        version = answer["v"]?.whole ?? 1
        guestsAdd = answer["guestsAdd"]?.isTrue == true
        queueNumber = answer["qv"]?.whole
        air = answer["session"].flatMap(RoomAir.init)
        crowd = answer["songStats"].flatMap(RoomCrowd.init)
        decks = answer["decks"].flatMap(RoomDecks.init)
    }
}

/// Why a room is over, in the server's words.
public enum RoomEnding: String, Sendable {
    case hostEnded = "host_ended", hostLeft = "host_left", paused, tooLong = "max_age", stationRemoved = "station_removed", replaced, closed, booted, lastSong = "last_song"
}

/// What the room says to a phone.
public enum RoomNews: Equatable, Sendable {
    case welcome(member: String, token: String, RoomState), state(RoomState)
    /// This phone's ping came back; [room] is the room's clock.
    case pong(sent: Int, room: Int)
    case time(RoomTime)
    /// Get this song ready, to start at [at].
    case prepare(number: Int, RoomSong, at: Int, by: String?, why: String?)
    case members([RoomMember]), suggestions([RoomWish])
    case queue([RoomSong], number: Int?)
    /// The sender hears it too: nothing went in when [count] is 0, and [suggested] says that they became suggestions.
    case added(by: String, isNext: Bool, count: Int, title: String?, suggested: Int?)
    case guestsAdd(Bool)
    case reaction(from: String, String), said(from: String, String)
    case ended(RoomEnding?)

    // Public sessions.
    case air(RoomAir), requests([RoomWish])
    /// queued, waiting or full.
    case requestAnswer(String), passed(title: String, by: String)
    /// How many of this station's sessions each listener stayed for before; only the host is told.
    case visits([String: Int])
    /// Nil: they are closed.
    case decks(RoomDecks?), offDecks(String)
    case crowd(RoomCrowd)
    case refused(String, String)
    /// A co-host pressed Skip on song [number].
    case skip(from: String, number: Int)

    /// Nil for anything that isn't known, or isn't whole: it is ignored.
    public init?(_ text: String) {
        guard let m = JSON(Data(text.utf8)), let kind = m["t"]?.text else { return nil }
        let news: RoomNews? = switch kind {
        case "welcome":
            if let member = m["memberId"]?.text, let token = m["token"]?.text, let state = m["state"].flatMap(RoomState.init) { .welcome(member: member, token: token, state) } else { nil }
        case "state": m["state"].flatMap(RoomState.init).map { .state($0) }
        case "pong": if let sent = m["c"]?.whole, let room = m["r"]?.whole { .pong(sent: sent, room: room) } else { nil }
        case "timeline": RoomTime(m).map { .time($0) }
        case "prepare":
            if let number = m["trackKey"]?.whole, let song = m["track"].flatMap(RoomSong.init) { .prepare(number: number, song, at: max(0, m["positionMs"]?.whole ?? 0), by: m["by"]?.text, why: m["why"]?.text) } else { nil }
        case "members": m["members"]?.array == nil ? nil : .members(RoomMember.list(m["members"]))
        case "suggestions": m["suggestions"]?.array == nil ? nil : .suggestions(RoomWish.list(m["suggestions"]))
        case "queue": m["queue"]?.array == nil ? nil : .queue(RoomSong.list(m["queue"]), number: m["qv"]?.whole)
        case "added": m["by"]?.text.map { .added(by: $0, isNext: m["next"]?.isTrue == true, count: m["count"]?.whole ?? 1, title: m["track"]?["t"]?.text, suggested: m["suggested"]?.whole) }
        case "settings": .guestsAdd(m["guestsAdd"]?.isTrue == true)
        case "reaction": if let from = m["from"]?.text, let face = m["emoji"]?.text { .reaction(from: from, face) } else { nil }
        case "said": if let from = m["from"]?.text, let phrase = m["phrase"]?.text { .said(from: from, phrase) } else { nil }
        case "ended": .ended(m["reason"]?.text.flatMap(RoomEnding.init))
        case "session": RoomAir(m).map { .air($0) }
        case "requests": m["requests"]?.array == nil ? nil : .requests(RoomWish.list(m["requests"]))
        case "requestAnswer": m["state"]?.text.map { .requestAnswer($0) }
        case "requestPassed": if let title = m["track"]?["t"]?.text, let by = m["by"]?.text { .passed(title: title, by: by) } else { nil }
        case "visits": if case .object(let all)? = m["visits"] { .visits(all.compactMapValues(\.whole)) } else { nil }
        case "decksState": .decks(RoomDecks(m))
        case "deckOut": m["memberId"]?.text.map { .offDecks($0) }
        case "songStats": RoomCrowd(m).map { .crowd($0) }
        case "refused": if let what = m["what"]?.text, let why = m["reason"]?.text { .refused(what, why) } else { nil }
        case "command": if m["action"]?.text == "skip", let from = m["from"]?.text, let number = m["trackKey"]?.whole { .skip(from: from, number: number) } else { nil }
        default: nil
        }
        guard let news else { return nil }
        self = news
    }
}

extension JSON {
    /// A number without a part, as far as it can be one.
    var whole: Int? { number.flatMap { $0.isFinite && abs($0) < 9e15 ? Int($0) : nil } }
}
