import Foundation

/// What a public session was, once it is over (Android's SessionRecap): kept on this phone for a week.
public struct SessionRecap: Codable, Equatable, Identifiable, Sendable {
    public struct Song: Codable, Equatable, Hashable, Sendable {
        public let title, artist: String
        public var reactions = 0, keeps = 0
    }
    /// The room's code and when this phone went in: one for each stay.
    public let id: String
    public let station: String
    public var stationName: String?
    public let host: String?
    public let wasHost: Bool
    public let startedAt, endedAt: Date
    /// How long the room's music played here; for a host, how long they were on the air.
    public let seconds: Double
    public let songs, people: Int
    /// A host's: the most listeners at once, those who come often and those who began to, and the listeners' songs that played.
    public let peak, regulars, newRegulars, requests: Int
    /// The listener's own songs that played.
    public let picks: [Song]
    public let favorites, kept: [Song]
    public let mostKept: Song?
    /// These come a moment later.
    public var newFollowers: Int?
    public var nextOn: Date?

    public static let mostStored = 20, stays = 7.0 * 86_400
    /// [all] with this one, as they are kept.
    public func added(to all: [SessionRecap], now: Date = Date()) -> [SessionRecap] { Self.current([self] + all.filter { $0.id != id }, now: now) }
    public static func current(_ all: [SessionRecap], now: Date = Date()) -> [SessionRecap] {
        Array(all.filter { now.timeIntervalSince($0.endedAt) < stays }.sorted { $0.endedAt > $1.endedAt }.prefix(mostStored))
    }

    /// "1 h 5 min".
    public var length: String {
        let minutes = max(0, Int(seconds / 60))
        return minutes < 60 ? "\(minutes) min" : "\(minutes / 60) h \(minutes % 60) min"
    }
    /// "That was Night Bus".
    public var title: String { wasHost ? "Your session" : "That was \(stationName ?? "the session")" }
    public var under: String { wasHost ? stationName ?? "Your station" : host.map { "with \($0)" } ?? "The session ended" }
    /// Its name in a list of them.
    public var name: String { wasHost ? "Your session" : stationName ?? host ?? "A session" }
    /// "+3 new followers · +1 new regular", or nothing.
    public var news: String? {
        func said(_ n: Int, _ what: String) -> String? { n > 0 ? "+\(n) new \(what)\(n == 1 ? "" : "s")" : nil }
        let all = [said(newFollowers ?? 0, "follower"), said(newRegulars, "regular")].compactMap(\.self)
        return all.isEmpty ? nil : all.joined(separator: " · ")
    }
}

/// Counts a session while this phone is in it (Android's RecapBuilder).
public struct SessionTally: Sendable {
    private let code, station, me: String, wasHost: Bool, startedAt: Date
    private var host: String?
    private var people: Set<String> = [], regulars: Set<String> = [], visits: [String: Int] = [:], stayed: [String: Double] = [:]
    private var present: Set<String> = [], presentSince = Date.distantPast, peak = 0
    private var song: RoomSong?, number: Int?, songSince = Date.distantPast, reactions = 0, keeps = 0, isFavorite = false, turn: String?, cohosts: [String] = []
    private var songs = 0, requests = 0, picks: [SessionRecap.Song] = [], favorites: [SessionRecap.Song] = [], kept: [SessionRecap.Song] = [], mostKept: SessionRecap.Song?
    private var seconds = 0.0, onAirSince: Date?

    /// A look in isn't worth a recap: somebody who left before the end was there for this long. A song counts once it was the room's for a moment. Who came this often is a regular.
    static let stay = 600.0, song = 15.0, regular = 3

    /// Nil for a private session, which has none.
    public init?(_ room: RoomNow, at now: Date) {
        guard let air = room.air else { return nil }
        (code, station, me, wasHost, startedAt) = (room.code, air.station, room.me, room.isHost, now)
        take(room, at: now)
    }
    public func isOf(_ room: RoomNow) -> Bool { room.code == code }

    public mutating func take(_ room: RoomNow, at now: Date) {
        if let name = room.hostName, !name.isEmpty { host = name }
        // The time since the last look belongs to whoever was there through it.
        count(until: now)
        let others = room.members.filter { $0.id != me }
        present = Set(others.map(\.id))
        visits.merge(room.visits) { $1 }
        people.formUnion(present)
        regulars.formUnion(others.filter(\.isRegular).map(\.id))
        peak = max(peak, room.air?.listeners ?? 0)
        if room.number != number || room.song?.song != song?.song {
            close(at: now)
            (song, number, songSince) = (room.song, room.number, now)
        }
        (turn, cohosts) = (room.decks?.now, room.air?.cohosts ?? [])
        if let crowd = room.crowd, crowd.song == room.number { (reactions, keeps, isFavorite) = (crowd.reactions, crowd.keeps, crowd.isFavorite) }
        if room.isOnAir { onAirSince = onAirSince ?? now } else if let since = onAirSince {
            seconds += now.timeIntervalSince(since)
            onAirSince = nil
        }
    }
    private mutating func count(until now: Date) {
        for id in present { stayed[id, default: 0] += now.timeIntervalSince(presentSince) }
        presentSince = now
    }

    /// The listener kept the song that plays.
    public mutating func keep() {
        guard let song = song?.song else { return }
        let one = SessionRecap.Song(title: song.title, artist: song.artist)
        if !kept.contains(one) { kept.append(one) }
    }

    private mutating func close(at now: Date) {
        defer { (reactions, keeps, isFavorite) = (0, 0, false) }
        guard let song, now.timeIntervalSince(songSince) >= Self.song else { return }
        songs += 1
        let line = SessionRecap.Song(title: song.song.title, artist: song.song.artist, reactions: reactions, keeps: keeps)
        if song.by == me, !wasHost { picks.append(line) }
        // Nobody asked for a turn on the decks, or for what a co-host added.
        if wasHost, let by = song.by, by != me, by != turn, !cohosts.contains(by) { requests += 1 }
        if isFavorite { favorites.append(line) }
        if keeps > mostKept?.keeps ?? 0 { mostKept = line }
    }

    /// [hasEnded]: it ended around this phone, which didn't leave.
    public mutating func finish(at now: Date, hasEnded: Bool, name: String?) -> SessionRecap? {
        close(at: now)
        song = nil
        if let since = onAirSince { seconds += now.timeIntervalSince(since) }
        onAirSince = nil
        count(until: now)
        present = []
        let length = now.timeIntervalSince(startedAt)
        guard songs > 0, wasHost || hasEnded || length >= Self.stay else { return nil }
        // One session short of it when they came, and this one counts.
        let new = wasHost ? visits.filter { $0.value == Self.regular - 1 && stayed[$0.key, default: 0] >= Self.stay }.count : 0
        return SessionRecap(id: "\(code)-\(Int(startedAt.timeIntervalSince1970 * 1000))", station: station, stationName: name, host: host, wasHost: wasHost, startedAt: startedAt, endedAt: now,
                            seconds: wasHost ? length : seconds, songs: songs, people: people.count, peak: peak, regulars: regulars.count, newRegulars: new, requests: requests,
                            picks: picks, favorites: favorites, kept: kept, mostKept: mostKept)
    }
}
