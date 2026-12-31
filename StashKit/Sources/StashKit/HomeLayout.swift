import Foundation

/// The parts of Home, in the order it opens with (Android's HomeSection). Each can be moved and hidden.
public enum HomeSection: String, CaseIterable, Sendable {
    case discover, yourListening, yourPlaylists, becauseYouLike, newFromArtists, madeForYou, radios, moodDecades, community

    public var name: String {
        switch self {
        case .discover: "Daily Discover & your mixes"
        case .yourListening: "Your listening"
        case .yourPlaylists: "Your playlists"
        case .becauseYouLike: "Because you like…"
        case .newFromArtists: "New from your artists"
        case .madeForYou: "Made for you"
        case .radios: "Radios"
        case .moodDecades: "Mood & decades"
        case .community: "Community"
        }
    }

    /// The line under its name in Home layout, where it needs one.
    public var note: String {
        switch self {
        case .discover: "Press and hold one of its cards on Home to put them in your order."
        case .yourListening: "Recently played and your History. Appears after your first listen."
        case .becauseYouLike: "Songs like the ones you play most lately. Appears once you've listened a while."
        case .newFromArtists: "The newest albums and singles from the artists you play most."
        case .community: "Playlists and songs other Stash listeners are into. Your posts show your name."
        default: ""
        }
    }

    /// [order] with Community where it comes the first time it is turned on: under Daily Discover where that is first, else first itself.
    public static func withCommunityFirst(_ order: [HomeSection]) -> [HomeSection] {
        let rest = order.filter { $0 != .community }
        return rest.first == .discover ? [.discover, .community] + rest.dropFirst() : [.community] + rest
    }

    /// The order that was kept, with the parts that have come to Stash since: each behind the one it stands behind by default, so that no update hides one.
    public static func order(kept: [String]) -> [HomeSection] {
        var seen = Set<HomeSection>()
        var order = kept.compactMap(HomeSection.init).filter { seen.insert($0).inserted }
        for (n, section) in allCases.enumerated() where !seen.contains(section) {
            let before = allCases[..<n].last { order.contains($0) }.flatMap { order.firstIndex(of: $0) }
            order.insert(section, at: before.map { $0 + 1 } ?? 0)
        }
        return order
    }
}

/// How often the rails of the services' mixes bring others to the front (Android's MixRotation).
public enum MixRotation: Int, CaseIterable, Sendable {
    /// The days a turn lasts. Off: the newest first.
    case off = 0, daily = 1, everyThreeDays = 3, weekly = 7

    public var name: String {
        switch self {
        case .off: "Off"
        case .daily: "Daily"
        case .everyThreeDays: "Every 3 days"
        case .weekly: "Weekly"
        }
    }
}

/// What the order of a mix on its rail goes by.
public struct MixFacts: Equatable, Sendable {
    /// When it last got a song.
    public var newest: Date?
    /// Less than a quarter of its songs were ever played.
    public var isBarelyPlayed: Bool
    public init(newest: Date?, isBarelyPlayed: Bool) { self.newest = newest; self.isBarelyPlayed = isBarelyPlayed }
}

extension Sequence where Element == Playlist {
    /// The mixes of a rail. The radios always go by the newest, as on Android; the others stay in one order for a whole turn, then in another. [day]: any count of days that goes up by
    /// one at midnight.
    public func inTurn(_ rail: MixRail, _ facts: [Int64: MixFacts], _ rotation: MixRotation, unplayedFirst: Bool, day: Int) -> [Playlist] {
        let isTurning = rail != .radios && rotation != .off
        func ordered(_ mixes: [Playlist]) -> [Playlist] {
            if isTurning {
                // From one order to begin with, so that it doesn't matter how they came.
                var chance = SameChance(UInt64(bitPattern: Int64(day / rotation.rawValue * 1_000_003 + (rail == .madeForYou ? 1 : 2))))
                return mixes.sorted { $0.id < $1.id }.shuffled(using: &chance)
            }
            return mixes.map { (fold($0.name), $0) }.sorted { a, b in
                let (x, y) = (facts[a.1.id]?.newest ?? .distantPast, facts[b.1.id]?.newest ?? .distantPast)
                return x == y ? (a.0, a.1.id) < (b.0, b.1.id) : x > y
            }.map(\.1)
        }
        // A favorite keeps its place whoever's turn it is.
        return onHome { all in
            guard unplayedFirst, rail != .radios else { return ordered(all) }
            return ordered(all.filter { facts[$0.id]?.isBarelyPlayed == true }) + ordered(all.filter { facts[$0.id]?.isBarelyPlayed != true })
        }
    }
}

/// The big cards at the top of Home: Daily Discover, then the mixes, until the listener puts them in another order.
public enum HomeCards {
    /// [kept]: the numbers of the mixes. One that isn't in it comes after the rest.
    public static func order(_ mixes: [Mix], kept: [Int64]) -> [Mix] {
        let places = Dictionary(kept.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        return mixes.enumerated().sorted { (places[$0.element.id] ?? .max, $0.offset) < (places[$1.element.id] ?? .max, $1.offset) }.map(\.element)
    }

    /// What to keep once the cards on Home were put in this order. A card that isn't on Home right now keeps its place among them.
    public static func keep(_ shown: [Int64], over kept: [Int64]) -> [Int64] {
        var next = shown.makeIterator()
        let all = Set(shown), placed = kept.map { all.contains($0) ? next.next() ?? $0 : $0 }
        return placed + Array(IteratorSequence(next))
    }
}

extension Syncer {
    public func mixFacts() throws -> [Int64: MixFacts] { try store.mixFacts() }
}

extension LibraryStore {
    func mixFacts() throws -> [Int64: MixFacts] {
        let rows = try db.query("""
            SELECT l.playlist_id, MAX(l.added_at), COUNT(*), SUM(s.play_count > 0 OR COALESCE(t.play_count, 0) > 0)
            FROM playlist_songs l JOIN playlists p ON p.id = l.playlist_id JOIN songs s ON s.id = l.song_id LEFT JOIN tracks t ON t.id = s.track_id
            WHERE p.kind = 'mix' GROUP BY l.playlist_id
            """) { r in (r.int(0), MixFacts(newest: r.real(1).map(Date.init(timeIntervalSince1970:)), isBarelyPlayed: r.int(3) * 4 < r.int(2))) }
        return Dictionary(rows) { a, _ in a }
    }
}
