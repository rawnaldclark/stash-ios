import Foundation

/// The lists of Community's page (Android's Segment). All but the listener's own are one list of the server's, ordered here; Live has stations in it.
public enum CommunityList: String, CaseIterable, Sendable {
    case everything, new, live, playlists, songs, yours
    public var name: String {
        switch self {
        case .everything: "Everything"
        case .new: "New"
        case .live: "Live"
        case .playlists: "Playlists"
        case .songs: "Songs"
        case .yours: "Yours"
        }
    }
    func takes(_ post: CommunityPost) -> Bool { self == .playlists ? post.kind != .song : self == .songs ? post.kind == .song : true }
}

/// What a list shows: the most liked of the week, best first, or everything there is as long as the week has few.
public struct CommunityChart: Equatable, Sendable {
    public struct Row: Identifiable, Equatable, Sendable {
        /// Its place, where that means something.
        public let rank: Int?
        public let post: CommunityPost
        public var id: String { post.id }
    }
    public let rows: [Row]
    /// Only posts of the last seven days are in it.
    public var isWeek = false
    /// Those from before, after the week's.
    public var earlier: [CommunityPost] = []

    public var posts: [CommunityPost] { rows.map(\.post) }
    public var isEmpty: Bool { rows.isEmpty }

    static let week = 7.0 * 86_400, fewInAWeek = 5
    /// How many Home has.
    public static let onHome = 5
    /// What Play all takes: the first posts, and as many songs of each.
    public static let postsToPlay = 10, songsOfEach = 10

    private static func best(_ posts: [CommunityPost]) -> [CommunityPost] { posts.sorted { ($0.score, $0.postedAt, $0.id) > ($1.score, $1.postedAt, $1.id) } }

    /// [list]: nil is Home's.
    public init(_ all: [CommunityPost], _ list: CommunityList?, now: Date = Date()) {
        let posts = all.filter { list?.takes($0) ?? true }
        switch list {
        case .new: rows = posts.sorted { ($0.postedAt, $0.id) > ($1.postedAt, $1.id) }.map { Row(rank: nil, post: $0) }
        case .yours: rows = posts.map { Row(rank: nil, post: $0) }
        default:
            // One from the future was made by a clock that is ahead of this one.
            let latest = posts.filter { now.timeIntervalSince($0.postedAt) < Self.week }
            isWeek = latest.count >= Self.fewInAWeek
            let chart = Self.best(isWeek ? latest : posts)
            rows = (list == nil ? Array(chart.prefix(Self.onHome)) : chart).enumerated().map { Row(rank: $0 + 1, post: $1) }
            if isWeek, list != nil {
                let charted = Set(latest.map(\.id))
                earlier = Self.best(posts.filter { !charted.contains($0.id) })
            }
        }
    }
}

/// How long ago something was: short in a list, in words on a page.
public enum CommunityAge {
    public static func words(_ date: Date, now: Date = Date(), short: Bool = false) -> String {
        let minutes = Int(max(0, now.timeIntervalSince(date)) / 60)
        func said(_ n: Int, _ unit: String) -> String { short ? "\(n)\(unit.prefix(1))" : "\(n) \(unit)\(n == 1 ? "" : "s") ago" }
        switch minutes {
        case ..<1: return "just now"
        case ..<60: return said(minutes, "minute")
        case ..<1440: return said(minutes / 60, "hour")
        default: return said(minutes / 1440, "day")
        }
    }
    /// "Leaves in 26 days".
    public static func leaves(_ date: Date, now: Date = Date()) -> String {
        let days = Int(max(0, date.timeIntervalSince(now)) / 86_400)
        return days == 0 ? "Leaves today" : "Leaves in \(days) day\(days == 1 ? "" : "s")"
    }
}

extension CommunityPost {
    /// A piece of a sentence: a name, which is bright, or what stands between names.
    public struct Piece: Equatable, Sendable {
        public let text: String, isName: Bool
        public init(text: String, isName: Bool) { (self.text, self.isName) = (text, isName) }
    }

    /// "Maya made Late night drive".
    public var sentence: [Piece] {
        let did = kind == .song ? "posted" : "made"
        return isMine ? [Piece(text: "You \(did) ", isName: false), Piece(text: title, isName: true)]
            : [Piece(text: by, isName: true), Piece(text: " \(did) ", isName: false), Piece(text: title, isName: true)]
    }
    /// "Maya made this 3 days ago", over its title on its own page.
    public func made(now: Date = Date()) -> String { "\(isMine ? "You" : by) \(kind == .song ? "posted" : "made") this \(CommunityAge.words(postedAt, now: now))" }
    /// Under its sentence in a list, where a song needs only its artist.
    public var line: String { kind == .song ? artist ?? kind.name : facts }
    /// What it is: "Song · Slowdive", "Playlist · 24 songs".
    public var facts: String {
        guard let more = kind == .song ? artist : "\(count) song\(count == 1 ? "" : "s")" else { return kind.name }
        return "\(kind.name) · \(more)"
    }
}

/// The words of a sentence that light up one after the other, as lyrics do.
public enum LitWords {
    /// In seconds: the first word waits until the sentence before is gone.
    static let first = 0.25, each = 0.095, light = 0.7
    /// How lit the word is, from 0 to 1: quick at first, then settling.
    public static func light(_ word: Int, at seconds: Double) -> Double {
        let rest = 1 - min(1, max(0, (seconds - first - Double(word) * each) / light))
        return 1 - rest * rest * rest
    }
    public static func length(_ words: Int) -> Double { words <= 0 ? 0 : first + Double(words - 1) * each + light }
    /// The words, each with the space after it, and whether it is part of a name.
    public static func words(_ sentence: [CommunityPost.Piece]) -> [CommunityPost.Piece] {
        sentence.flatMap { piece -> [CommunityPost.Piece] in
            var words: [String] = [], word = "", isAfter = false
            for letter in piece.text {
                if isAfter, letter != " " { words.append(word); word = "" }
                word.append(letter)
                isAfter = letter == " "
            }
            return (word.isEmpty ? words : words + [word]).map { .init(text: $0, isName: piece.isName) }
        }
    }
}

/// How a cover fades into the page under the words that stand on it (Android's artFade).
public enum CoverFade {
    /// What is at the top of the cover: a heading over it, a page's own title, or only the way back.
    public enum Top: Sendable {
        case header, title, back
        var values: (from: Double, hold: Double, rise: Double) { self == .header ? (0, 0, 92) : self == .title ? (0.2, 56, 96) : (0.42, 0, 110) }
    }
    /// How much of it shows behind the first line: from there it only fades, so the words can be read on any cover.
    static let atText = 0.36, before = 76.0, stops = 24

    private static func smooth(_ t: Double) -> Double { let t = min(1, max(0, t)); return t * t * (3 - 2 * t) }

    /// How much shows at each part of its [height], with the words from [text] down.
    public static func stops(height: Double, text: Double, top: Top) -> [(place: Double, shown: Double)] {
        guard height > 0 else { return [(0, 0), (1, 0)] }
        let text = min(height, max(0, text)), (from, hold, rise) = top.values
        return (0...stops).map { n in
            let y = height * Double(n) / Double(stops), up = from + (1 - from) * smooth((y - hold) / rise)
            let down: Double
            if y <= text { down = 1 - (1 - atText) * smooth((y - text + before) / before) } else {
                let rest = 1 - (y - text) / (height - text)
                down = atText * rest * rest * (3 - rest) / 2
            }
            return (Double(n) / Double(stops), up * down)
        }
    }
}

/// How long the songs of a post have played that was started from Community (Android's CommunityListenTracker): half a minute of them, and the listener may vote on it. Only what sounds
/// counts: a pause stops it, a jump adds nothing, and the same song from elsewhere isn't the post's.
public struct PostListening: Equatable, Sendable {
    public static let enough = 30.0
    /// Seconds that count so far; since when more do, by the clock that [turn] was told the time of.
    public struct Progress: Equatable, Sendable {
        public let banked: Double
        public let since: Double?
        /// From 0 to 1.
        public func part(at now: Double) -> Double { min(1, (banked + (since.map { max(0, now - $0) } ?? 0)) / PostListening.enough) }
    }

    /// The posts that count now, with their songs.
    private var posts: [String: Set<Int64>] = [:]
    private var played: [String: Double] = [:]
    private var since: Double?
    private var counting: Set<String> = []

    public init() {}

    /// Something of Community's is about to play in place of what did.
    public mutating func begin(at now: Double) { bank(now); posts = [:] }
    /// One of its posts, with its songs' `Track` ids. Not for one's own, or for one that was heard.
    public mutating func add(_ post: String, _ songs: some Sequence<Int64>) { posts[post, default: []].formUnion(songs) }

    /// What the player does now: which posts are heard with that. A song counts for the post it was started from, whatever becomes of its row in the library, and for every other one that
    /// holds it.
    public mutating func turn(to song: Int64?, from list: PlayedFrom?, isSounding: Bool, at now: Double) -> [String] {
        bank(now)
        let done = played.filter { $0.value >= Self.enough }.map(\.key).sorted()
        for post in done { played[post] = nil; posts[post] = nil }
        if isSounding, let song, let list, list.kind == .post {
            counting = Set(posts.filter { $0.key == list.id || $0.value.contains(song) }.map(\.key))
            since = counting.isEmpty ? nil : now
        }
        return done
    }
    private mutating func bank(_ now: Double) {
        if let since { for post in counting { played[post, default: 0] += max(0, now - since) } }
        (since, counting) = (nil, [])
    }

    /// When the next post has been heard, if all goes on as it does.
    public var due: Double? { since.flatMap { since in counting.map { since + Self.enough - played[$0, default: 0] }.min() } }
    public var progress: [String: Progress] {
        Dictionary(uniqueKeysWithValues: Set(played.keys).union(counting).map { ($0, Progress(banked: played[$0, default: 0], since: counting.contains($0) ? since : nil)) })
    }
}
