import Foundation

/// A station that is on the air: its session (Android's StationLive).
public struct StationLive: Equatable, Sendable {
    /// One of the first who are there, the host first.
    public struct Face: Equatable, Sendable { public let id: String, letter: String? }
    /// The code of its room.
    public let room: String
    public let song: SharedSong?
    public let listeners: Int
    public let isPaused, isFull: Bool
    public let crowd: [Face]

    init?(_ answer: JSON) {
        guard let room = answer["room"]?.text.flatMap(StashLinks.roomCode) else { return nil }
        self.room = room
        song = answer["track"].flatMap(SharedSong.init)
        listeners = max(0, answer["listeners"]?.whole ?? 0)
        isPaused = answer["paused"]?.isTrue == true
        isFull = answer["full"]?.isTrue == true
        crowd = (answer["crowd"]?.array ?? []).prefix(4).compactMap { face in face["id"]?.text.map { Face(id: $0, letter: face["i"]?.text?.cut(1)) } }
    }

    /// "14 here", or "Just the host".
    public var hereWords: String { listeners == 0 ? "Just the host" : "\(listeners) here" }
}

/// Where a listener's own sessions are found by others (Android's Station).
public struct Station: Identifiable, Equatable, Sendable {
    public struct Window: Equatable, Sendable { public let start, end: Date }
    public let id: String
    public let name: String
    public let host: String?
    /// Its one line: "What's playing tonight?"
    public let vibe: String?
    public internal(set) var up, down, followers: Int
    public internal(set) var myVote: Int
    public let isMine: Bool
    /// Two minutes of its sessions were heard: it can be voted on.
    public internal(set) var isHeard: Bool
    public internal(set) var isFollowed: Bool
    /// The one that runs now, or the next.
    public let next: Window?
    public internal(set) var live: StationLive?
    // The listener's own.
    public let goesLive: String?
    public let schedule: StationSchedule?
    /// Enough others voted against it.
    public let isHidden: Bool
    /// By a moderator.
    public let isRemoved: Bool
    public let lastLive, leavesAt: Date?

    static let longestName = 40, longestVibe = 60

    init?(_ answer: JSON) {
        func date(_ answer: JSON?) -> Date? { answer?.number.map { Date(timeIntervalSince1970: $0 / 1000) } }
        func whole(_ name: String) -> Int { answer[name]?.whole ?? 0 }
        guard let id = answer["id"]?.text, StashLinks.isID(id), let name = answer["name"]?.text?.cut(Self.longestName) else { return nil }
        (self.id, self.name) = (id, name)
        host = answer["hostName"]?.text?.trimmingCharacters(in: .whitespacesAndNewlines).cut(Self.longestName).nilIfEmpty
        vibe = answer["vibe"]?.text?.trimmingCharacters(in: .whitespacesAndNewlines).cut(Self.longestVibe).nilIfEmpty
        (up, down, followers) = (max(0, whole("up")), max(0, whole("down")), max(0, whole("followers")))
        myVote = whole("myVote").signum()
        isMine = answer["mine"]?.isTrue == true
        isHeard = answer["heard"]?.isTrue == true
        isFollowed = answer["following"]?.isTrue == true
        next = if let start = date(answer["next"]?["start"]), let end = date(answer["next"]?["end"]) { Window(start: start, end: end) } else { nil }
        live = answer["live"].flatMap(StationLive.init)
        goesLive = answer["autoLive"]?.text
        schedule = answer["schedule"].flatMap(StationSchedule.init)
        isHidden = answer["hidden"]?.isTrue == true
        isRemoved = answer["removed"]?.isTrue == true
        lastLive = date(answer["lastLiveAt"])
        leavesAt = date(answer["deleteAt"])
    }

    /// Its page, for whoever has no Stash too.
    public var link: String { StashLinks.station(id) }
    public var score: Int { up - down }
    /// Whom a sentence names: the host, else the station.
    public var hostName: String { host ?? name }
    /// Its face, while it has no song.
    public var letter: String { name.first { $0.isLetter || $0.isNumber }?.uppercased() ?? "?" }

    /// "Jo is live, playing Let It Happen".
    public var sentence: [CommunityPost.Piece] {
        guard let live else { return [.init(text: name, isName: true)] }
        let who = CommunityPost.Piece(text: hostName, isName: true)
        guard let song = live.song else { return [who, .init(text: " is live", isName: false)] }
        return [who, .init(text: " is live, playing ", isName: false), .init(text: song.title, isName: true)]
    }
    /// When it is on again: "8:30 PM" today, else with its day. Nothing for one that is on.
    public func nextWords(now: Date = Date(), zone: TimeZone = .current, locale: Locale = .current) -> String? {
        guard let next, next.start > now else { return nil }
        let time = DateFormatter(), day = DateFormatter()
        for one in [time, day] { (one.timeZone, one.locale) = (zone, locale) }
        (time.dateStyle, time.timeStyle) = (.none, .short)
        day.setLocalizedDateFormatFromTemplate("EEE")
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let words = time.string(from: next.start).replacingOccurrences(of: "\u{202F}", with: " ")
        return calendar.isDate(next.start, inSameDayAs: now) ? words : "\(day.string(from: next.start)) \(words)"
    }

    /// The day on which the server takes it away, if its host doesn't go live before: "Wed, Jan 6".
    public func leavesWords(zone: TimeZone = .current, locale: Locale = .current) -> String? {
        guard let leavesAt else { return nil }
        let day = DateFormatter()
        (day.timeZone, day.locale) = (zone, locale)
        day.setLocalizedDateFormatFromTemplate("EEEdMMM")
        return day.string(from: leavesAt)
    }

    /// As if [vote] were the listener's now, or as the server counts them.
    public func voted(_ vote: Int) -> Station {
        var station = self
        station.up += (vote == 1 ? 1 : 0) - (myVote == 1 ? 1 : 0)
        station.down += (vote == -1 ? 1 : 0) - (myVote == -1 ? 1 : 0)
        station.myVote = vote
        return station
    }
    public func counted(up: Int, down: Int, mine: Int) -> Station {
        var station = self
        (station.up, station.down, station.myVote) = (up, down, mine)
        return station
    }
    public func next(_ tapped: Int) -> Int { myVote == tapped ? 0 : tapped }
    public func followed(_ on: Bool, _ followers: Int? = nil) -> Station {
        var station = self
        (station.isFollowed, station.followers) = (on, followers ?? max(0, station.followers + (on ? 1 : -1)))
        return station
    }
    public func heard(_ on: Bool = true) -> Station {
        var station = self
        station.isHeard = on
        return station
    }
    func with(_ live: StationLive?) -> Station {
        var station = self
        station.live = live
        return station
    }
}

/// When a station goes on the air by itself: on the host's own clock (Android's StationSchedule).
public struct StationSchedule: Equatable, Sendable {
    /// [day]: 1 is Monday. An end before its start is past midnight.
    public struct Window: Equatable, Hashable, Sendable {
        public var day: Int, start, end: String
        public init(day: Int, start: String, end: String) { (self.day, self.start, self.end) = (day, start, end) }
    }
    public var zone: String
    public var windows: [Window]
    public init(zone: String, windows: [Window]) { (self.zone, self.windows) = (zone, windows) }
    init?(_ answer: JSON) {
        guard let zone = answer["tz"]?.text else { return nil }
        self.init(zone: zone, windows: (answer["windows"]?.array ?? []).prefix(7).compactMap { one in
            guard let day = one["day"]?.whole, (1...7).contains(day), let start = one["start"]?.text, let end = one["end"]?.text else { return nil }
            return Window(day: day, start: start, end: end)
        })
    }
    var fields: [String: Any] { ["tz": zone, "windows": windows.map { ["day": $0.day, "start": $0.start, "end": $0.end] as [String: Any] }] }
}

/// What to change of one's own station: only what is given. Empty words take the name or the line away.
public struct StationEdit: Equatable, Sendable {
    public var name, host, vibe: String?
    /// `off`, `schedule` or `always`.
    public var goesLive: String?
    public var schedule: StationSchedule?
    public init(name: String? = nil, host: String? = nil, vibe: String? = nil, goesLive: String? = nil, schedule: StationSchedule? = nil) {
        (self.name, self.host, self.vibe, self.goesLive, self.schedule) = (name, host, vibe, goesLive, schedule)
    }
    var fields: [String: Any] {
        func clean(_ words: String?, _ most: Int) -> String? { words.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).cut(most) } }
        var all: [String: Any] = [:]
        all["name"] = clean(name, Station.longestName)
        all["hostName"] = clean(host, Station.longestName)
        all["vibe"] = clean(vibe, Station.longestVibe)
        all["autoLive"] = goesLive
        all["schedule"] = schedule?.fields
        return all
    }
}

/// What stands in Front row: a post, or a station that is on the air.
public enum FrontItem: Identifiable, Equatable, Sendable {
    case post(CommunityPost), live(Station)
    public var id: String {
        switch self {
        case .post(let post): "p" + post.id
        case .live(let station): "l" + station.id
        }
    }
    public var cover: String? {
        switch self {
        case .post(let post): post.covers.first
        case .live(let station): station.live?.song?.picture
        }
    }
    public var sentence: [CommunityPost.Piece] {
        switch self {
        case .post(let post): post.sentence
        case .live(let station): station.sentence
        }
    }
    /// "Playlist · 42 songs", or "Tame Impala · 14 here".
    public var line: String {
        switch self {
        case .post(let post): post.line
        case .live(let station): [station.live?.song?.artist.nilIfEmpty, station.live?.hereWords].compactMap(\.self).joined(separator: " · ")
        }
    }

    /// A station leads, one that the listener follows before the others; then three posts, a second station, and the other posts. A full one can't be joined and one's own is no news.
    public static func row(_ posts: [CommunityPost], _ live: [Station], mostPosts: Int = 5, mostLive: Int = 2) -> [FrontItem] {
        let open = live.filter { $0.live?.isFull == false && !$0.isMine }
        let stations = (open.filter(\.isFollowed) + open.filter { !$0.isFollowed }).prefix(mostLive).map(FrontItem.live), top = posts.prefix(mostPosts).map(FrontItem.post)
        return Array(stations.prefix(1)) + Array(top.prefix(3)) + Array(stations.dropFirst()) + Array(top.dropFirst(3))
    }
}

extension LibraryStore {
    static let stationsSchema = [
        // How long each station was listened to, until that is enough to vote; then whether the server still has to be told.
        "CREATE TABLE heard_stations (station_id TEXT PRIMARY KEY, ms INTEGER NOT NULL DEFAULT 0, at REAL NOT NULL, is_heard INTEGER NOT NULL DEFAULT 0, is_waiting INTEGER NOT NULL DEFAULT 0) WITHOUT ROWID",
    ]
    static let stationNeedsMs = 120_000

    func heardStations(waiting: Bool = false) throws -> [String] {
        try db.query("SELECT station_id FROM heard_stations WHERE \(waiting ? "is_waiting" : "is_heard") = 1 ORDER BY at, station_id") { $0.text(0) ?? "" }
    }
    /// True when that makes it enough.
    func listen(to station: String, ms: Int, at date: Date) throws -> Bool {
        guard ms > 0 else { return false }
        let now = date.timeIntervalSince1970
        return try db.transaction {
            try db.run("DELETE FROM heard_stations WHERE at < ?", [.real(now - Self.heardPostsStay)])
            if try heardStations().contains(station) { return false }
            try db.run("INSERT INTO heard_stations (station_id, ms, at) VALUES (?, ?, ?) ON CONFLICT DO UPDATE SET ms = ms + excluded.ms, at = excluded.at", [.text(station), .int(Int64(ms)), .real(now)])
            try db.run("UPDATE heard_stations SET is_heard = 1, is_waiting = 1 WHERE station_id = ? AND ms >= ?", [.text(station), .int(Int64(Self.stationNeedsMs))])
            return try heardStations().contains(station)
        }
    }
}

/// Sessions that anyone in Community can hear: who is on the air, stations, following and voting, and one's own (Android's StationsRepository). Nothing is asked while Community is off.
extension Community {
    /// What an answer says of the server's switch. One that didn't come, or came from something in between, says nothing.
    private func learn<T>(_ work: () async throws -> T) async throws -> T {
        try asOn()
        do {
            let found = try await work()
            hasSessions = true
            return found
        } catch CommunityTrouble.refused(let word) {
            if word == "sessions_off" || word == "not_found" { hasSessions = false } else if word != "rate_limited", word != "unknown" { hasSessions = true }
            throw CommunityTrouble.refused(word)
        }
    }
    private func marked(_ stations: [Station]) -> [Station] {
        let heard = Set((try? store.heardStations()) ?? [])
        return stations.map { heard.contains($0.id) ? $0.heard() : $0 }
    }
    private static func stations(_ answer: JSON) throws -> [Station] {
        guard let all = answer["stations"]?.array else { throw CommunityTrouble.away }
        return all.compactMap(Station.init).unique(\.id)
    }

    /// Who is on the air, best first: each station with its session.
    public func live(most: Int) async throws -> [Station] {
        tellStations()
        return try await learn {
            guard let all = try await ask("live?limit=\(min(50, max(1, most)))", key: key())["sessions"]?.array else { throw CommunityTrouble.away }
            return marked(all.compactMap { one in StationLive(one).flatMap { live in one["station"].flatMap(Station.init)?.with(live) } }.unique(\.id))
        }
    }
    /// Those the listener follows: on the air first. Without a key there can't be any.
    public func followed() async throws -> [Station] {
        try asOn()
        guard let key = key() else { return [] }
        return try await learn { marked(try Self.stations(try await ask("stations/following", key: key))) }
    }
    /// Those that go on the air by themselves within a day.
    public func upcoming() async throws -> [Station] { try await learn { try Self.stations(try await ask("upcoming?limit=10", key: key())) } }

    public func station(_ id: String) async throws -> Station {
        tellStations()
        return try await learn {
            let answer = try await ask("stations/\(id)", key: key())
            guard let station = answer["station"].flatMap(Station.init) else { throw CommunityTrouble.away }
            return marked([station.with(answer["live"].flatMap(StationLive.init))])[0]
        }
    }
    /// The listener's own; nil without one.
    public func myStation() async throws -> Station? {
        try asOn()
        guard let key = key() else { return nil }
        return try await learn { try await ask("stations/mine", key: key)["station"].flatMap(Station.init) }
    }
    public func makeStation(_ edit: StationEdit) async throws -> Station {
        try await learn {
            let answer = try await ask("stations", "POST", key: try madeKey(), edit.fields)
            // The server says only its id.
            func text(_ words: String?) -> JSON { words.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty }.map(JSON.string) ?? .null }
            let made: [String: JSON] = ["id": answer["id"] ?? .null, "name": text(edit.name), "hostName": text(edit.host), "vibe": text(edit.vibe), "mine": .bool(true), "heard": .bool(true)]
            guard let station = Station(.object(made)) else { throw CommunityTrouble.away }
            return station
        }
    }
    public func change(station id: String, _ edit: StationEdit) async throws -> Station {
        try await learn {
            guard let station = try await ask("stations/\(id)", "PATCH", key: try madeKey(), edit.fields)["station"].flatMap(Station.init) else { throw CommunityTrouble.away }
            return station
        }
    }
    /// One that is gone already is what the listener wanted.
    public func delete(station id: String) async throws {
        do { _ = try await learn { try await ask("stations/\(id)", "DELETE", key: try madeKey()) } } catch CommunityTrouble.refused("gone") {}
    }
    public func follow(_ id: String, _ on: Bool) async throws -> (isFollowed: Bool, followers: Int) {
        try await learn {
            let answer = try await ask("stations/\(id)/follow", "PUT", key: try madeKey(), ["on": on])
            guard let followers = answer["followers"]?.whole else { throw CommunityTrouble.away }
            return (answer["following"]?.isTrue == true, followers)
        }
    }

    /// The key that lets this phone into a station's session. It is made when there is none.
    public func listenerKey() -> String? { try? madeKey() }

    // MARK: Hearing and voting

    /// So much more of its sessions was heard. True when it can be voted on now.
    public func listened(to id: String, ms: Int) -> Bool {
        guard (try? store.listen(to: id, ms: ms, at: now())) == true else { return false }
        tellStations()
        return true
    }
    /// As a post's vote: the server is told of the listening first.
    public func vote(station id: String, _ vote: Int) async throws -> (up: Int, down: Int, mine: Int) {
        try await learn {
            let key = try madeKey()
            if vote != 0, isStationWaiting(id), await toldStation(id, key) == .notNow { throw CommunityTrouble.notNow }
            do {
                let answer = try await ask("stations/\(id)/vote", "PUT", key: key, ["value": vote])
                guard let up = answer["up"]?.whole, let down = answer["down"]?.whole, let mine = answer["myVote"]?.whole else { throw CommunityTrouble.away }
                return (up, down, mine)
            } catch CommunityTrouble.refused("listen_first") {
                if isStationWaiting(id) { throw CommunityTrouble.notNow }
                try? store.db.run("DELETE FROM heard_stations WHERE station_id = ?", [.text(id)])
                throw CommunityTrouble.listenFirst
            }
        }
    }
    private func isStationWaiting(_ id: String) -> Bool { ((try? store.heardStations(waiting: true)) ?? []).contains(id) }

    private func tellStations() {
        guard isOn, stationRound == nil, let key = key(), let waiting = try? store.heardStations(waiting: true), !waiting.isEmpty else { return }
        stationRound = Task {
            for id in waiting {
                let answer = await toldStation(id, key)
                if answer == .notNow || answer == .unknown { break }
            }
            stationRound = nil
        }
    }
    private func toldStation(_ id: String, _ key: String) async -> Told {
        guard isStationWaiting(id) else { return .yes }
        let told = await tellHeard("stations/\(id)", key)
        if told == .yes || told == .no { try? store.db.run("UPDATE heard_stations SET is_waiting = 0 WHERE station_id = ?", [.text(id)]) }
        return told
    }
}

/// A station's troubles that Community's own words don't fit.
extension CommunityTrouble {
    public var stationText: String {
        switch self {
        case .listenFirst: "Listen 2 minutes to vote"
        case .refused("bad_request"), .refused("too_large"): "That can't be used. Try something else."
        case .refused("gone"): "This station is no longer available."
        case .refused("not_yours"): "That isn't your station."
        case .refused("blocked"): "You can't do that in Community."
        default: text
        }
    }
    /// The station isn't there for this listener, or sessions aren't on at all.
    public var isNoStation: Bool { [.off, .refused("gone"), .refused("not_found"), .refused("sessions_off")].contains(self) }
}
