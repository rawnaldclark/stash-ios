import Foundation

/// A song that a row is made from: one that was played a lot lately, or liked lately.
public struct BecauseSeed: Codable, Equatable, Sendable {
    public var title, artist: String
    /// Which song of the library it is, for its cover; below zero, one without a file.
    public var track: Int64?
    /// Its cover's address, for a song that came from a service.
    public var art: String?
    /// Its video on YouTube.
    public var video: String
    public init(title: String, artist: String, track: Int64? = nil, art: String? = nil, video: String = "") { self.title = title; self.artist = artist; self.track = track; self.art = art; self.video = video }
}

/// "Because you like" a song: what YouTube Music relates to it.
public struct BecauseRow: Codable, Equatable, Identifiable, Sendable {
    public var seed: BecauseSeed
    public var songs: [RemoteTrack]
    public var id: String { seed.video }
    public init(seed: BecauseSeed, songs: [RemoteTrack]) { self.seed = seed; self.songs = songs }
}

/// How Home's "Because you like" is made (Android's BecauseYouLike). The scores, the draw and the way a row is picked follow Mochy Music's HomeRecommender
/// (github.com/realidkroo/Mochy-Music, GPL-3.0, as Stash is).
public enum BecauseYouLike {
    static let day = 86_400.0
    /// A play counts for `e^(-age / fade)`, and not at all once it is [horizon] days old. A like, among the [likes] newest, counts for more than a play today.
    static let horizon = 90.0, fade = 14.0, like = 1.5, likes = 50
    /// A song skipped so often in so many days is no start: the listener is tired of it.
    static let skips = 2, skipDays = 14.0
    /// Rows are drawn from so many of the best songs, one for each artist.
    static let pool = 14, rows = 3
    static let cards = 12, perArtist = 2, fewest = 4

    struct Candidate: Equatable { var seed: BecauseSeed, score: Double }

    /// A song wherever Home shows it: its main act and its title, without what is in brackets.
    public static func key(_ title: String, _ artist: String) -> String { act(artist) + "|" + SongWords.title(title) }
    static func act(_ credit: String) -> String { SongWords.artist(Genres.act(credit)) }

    /// Each song's score by its key. [plays] and [liked] with the latest first; [tired] counts for nothing.
    static func scores(_ plays: [(seed: BecauseSeed, at: Date)], liked: [BecauseSeed], tired: Set<String>, now: Date) -> [Candidate] {
        var found: [String: Candidate] = [:]
        func add(_ seed: BecauseSeed, _ score: Double) {
            let key = key(seed.title, seed.artist)
            if !tired.contains(key), !SongWords.isBlank(key) { found[key, default: Candidate(seed: seed, score: 0)].score += score }
        }
        for play in plays {
            let age = max(0, now.timeIntervalSince(play.at)) / day
            if age <= horizon { add(play.seed, exp(-age / fade)) }
        }
        for seed in liked.prefix(likes) { add(seed, like) }
        return found.sorted { $0.value.score == $1.value.score ? $0.key < $1.key : $0.value.score > $1.value.score }.map(\.value)
    }

    /// [count] of the best, one for each artist, drawn by their weight: the rows aren't the same every day, and the songs played most still come up most. The best first.
    static func draw(_ candidates: [Candidate], _ count: Int = rows, using chance: inout some RandomNumberGenerator) -> [BecauseSeed] {
        let best = candidates.filter { $0.score > 0 }.sorted { $0.score > $1.score }.unique { act($0.seed.artist) }.prefix(pool)
        let drawn = best.map { (one: $0, luck: log(max(.leastNormalMagnitude, Double.random(in: 0..<1, using: &chance))) / $0.score) }.sorted { $0.luck > $1.luck }
        return drawn.prefix(count).map(\.one).sorted { $0.score > $1.score }.map(\.seed)
    }

    /// The rows: of each one's [related] songs those that aren't one of the starts again, each in the first row that has it, and at most two of an artist. Three quarters or more
    /// are songs the listener hasn't heard. YouTube's order stands, and a row of fewer than four isn't shown.
    static func rows(_ seeds: [BecauseSeed], _ related: [String: [RemoteTrack]], isKnown: (RemoteTrack) -> Bool) -> [BecauseRow] {
        var used = Set(seeds.map { key($0.title, $0.artist) })
        let starts = seeds.map { (base: base($0.title), act: act($0.artist)) }.filter { !$0.base.isEmpty }
        return seeds.compactMap { seed in
            var here = Set<String>(), count: [String: Int] = [:]
            let songs = (related[seed.video] ?? []).filter { song in
                let artist = act(of: song), key = artist + "|" + SongWords.title(song.title), base = base(song.title)
                let isAgain = !base.isEmpty && starts.contains { base == $0.base || artist == $0.act && base.hasPrefix($0.base + " ") }
                guard song.id != seed.video, !isAgain, !used.contains(key), here.insert(key).inserted, count[artist, default: 0] < perArtist else { return false }
                count[artist, default: 0] += 1
                return true
            }
            let new = songs.filter { !isKnown($0) }, known = songs.filter(isKnown)
            let first = new.prefix(cards - min(cards / 4, known.count)), rest = known.prefix(min(cards / 4, first.count / 3))
            let picked = Set((first + rest).map(\.id)), row = songs.filter { picked.contains($0.id) }
            guard row.count >= fewest else { return nil }
            used.formUnion(row.map { act(of: $0) + "|" + SongWords.title($0.title) })
            return BecauseRow(seed: seed, songs: row)
        }
    }

    /// Without what Home shows elsewhere, by its keys, and without what was blocked since they were made.
    public static func without(_ rows: [BecauseRow], _ shown: Set<String>, blocked: [BlockedSong] = []) -> [BecauseRow] {
        let blocks = Blocks(blocked)
        return shown.isEmpty && blocks.isEmpty ? rows : rows.compactMap { row in
            let songs = row.songs.filter { !shown.contains(act(of: $0) + "|" + SongWords.title($0.title)) && !blocks.has($0) }
            return songs.count < fewest ? nil : BecauseRow(seed: row.seed, songs: songs)
        }
    }

    private static func act(of song: RemoteTrack) -> String { act(song.artists.first ?? "") }

    /// A title's own words: without brackets, a guest, and what follows a dash ("- Live", "- Remastered 2011").
    static func base(_ title: String) -> String {
        let words = SongWords.title(title).replacing(#"\s[-\x{2013}\x{2014}]\s.*$"#, "")
        return words.map { $0.isLetter || $0.isNumber ? String($0) : $0.isWhitespace ? " " : "" }.joined().split(separator: " ").joined(separator: " ")
    }
}

extension YouTubeSound {
    /// The songs YouTube Music relates to a video, "You might also like" first; music videos are left out. The page is found by what its id begins with, never by where its tab stands.
    public func related(to video: String) async throws -> [RemoteTrack] {
        let next = try await ask(Self.web, "next", ["videoId": video])
        let tabs = next["contents"]?["singleColumnMusicWatchNextResultsRenderer"]?["tabbedRenderer"]?["watchNextTabbedResultsRenderer"]?["tabs"]?.array ?? []
        let pages = tabs.compactMap { $0["tabRenderer"]?["endpoint"]?["browseEndpoint"]?["browseId"]?.text }
        // Without that tab it is no answer: otherwise every song would seem to have none.
        guard let page = pages.first(where: { $0.hasPrefix("MPTRt_") }) else { throw ServiceProblem.unreadable }
        return Self.relatedSongs(try await ask(Self.web, "browse", ["browseId": page]))
    }

    static func relatedSongs(_ answer: JSON) -> [RemoteTrack] {
        (answer["contents"]?["sectionListRenderer"]?["contents"]?.array ?? []).flatMap { $0["musicCarouselShelfRenderer"]?["contents"]?.array ?? [] }
            .filter { $0.all(["musicVideoType"]).contains { $0.text?.hasSuffix("_ATV") == true } }.compactMap(listed).unique(\.id)
    }

    /// The video of a song that is only known by its words.
    func video(of title: String, by artist: String) async throws -> String? { try await song(artist, title)?.id }
}

extension LibraryStore {
    /// What the rows are made from.
    struct BecauseHistory {
        var plays: [(seed: BecauseSeed, at: Date)], liked: [BecauseSeed], tired: Set<String>
    }

    private static func seed(_ r: Database.Row) -> BecauseSeed {
        BecauseSeed(title: r.text(0) ?? "", artist: r.text(1) ?? "", track: r.real(2).map { Int64($0) }, art: r.text(4), video: r.text(3) ?? "")
    }

    func becauseHistory(at now: Date) throws -> BecauseHistory {
        func ago(_ days: Double) -> Database.Value { .real(now.timeIntervalSince1970 - days * BecauseYouLike.day) }
        // The video: the song's own on YouTube Music, or that of the same song of the library there.
        let video = "CASE WHEN s.service = 'youtubeMusic' THEN s.ref ELSE (SELECT y.ref FROM songs y WHERE y.service = 'youtubeMusic' AND y.track_id = COALESCE(s.track_id, t.id) LIMIT 1) END"
        let plays = try db.query("""
            SELECT p.title, p.artist, COALESCE(s.track_id, p.track_id, -p.song_id), \(video), s.art_url, p.started_at FROM plays p
            LEFT JOIN songs s ON s.id = p.song_id LEFT JOIN tracks t ON t.id = p.track_id WHERE p.started_at >= ? ORDER BY p.started_at DESC
            """, [ago(BecauseYouLike.horizon)]) { (seed: Self.seed($0), at: Date(timeIntervalSince1970: $0.real(5) ?? 0)) }
        let liked = try db.query("""
            SELECT title, artist, id, video, art FROM (
                SELECT t.title AS title, t.artist AS artist, t.id AS id, (SELECT y.ref FROM songs y WHERE y.service = 'youtubeMusic' AND y.track_id = t.id LIMIT 1) AS video, NULL AS art, t.liked_at AS at
                FROM tracks t WHERE t.liked_at IS NOT NULL
                UNION ALL SELECT s.title, s.artists, -s.id, CASE WHEN s.service = 'youtubeMusic' THEN s.ref END, s.art_url, s.liked_at FROM songs s WHERE s.track_id IS NULL AND s.liked_at IS NOT NULL)
            ORDER BY at DESC LIMIT ?
            """, [.int(Int64(BecauseYouLike.likes))]) { r in
            var seed = Self.seed(r)
            seed.artist = seed.artist.components(separatedBy: Self.artistMark).joined(separator: ", ")
            return seed
        }
        var skips: [String: Int] = [:]
        for key in try db.query("""
            SELECT COALESCE(t.title, s.title), COALESCE(t.artist, s.artists) FROM skips k LEFT JOIN tracks t ON t.id = k.track_id LEFT JOIN songs s ON s.id = k.song_id WHERE k.at >= ?
            """, [ago(BecauseYouLike.skipDays)], { BecauseYouLike.key($0.text(0) ?? "", ($0.text(1) ?? "").components(separatedBy: Self.artistMark).joined(separator: ", ")) }) { skips[key, default: 0] += 1 }
        return BecauseHistory(plays: plays, liked: liked, tired: Set(skips.filter { $0.value >= BecauseYouLike.skips }.keys))
    }

    /// Everything that was ever heard, by its key.
    func everHeard() throws -> Set<String> {
        Set(try db.query("SELECT DISTINCT title, artist FROM plays") { BecauseYouLike.key($0.text(0) ?? "", $0.text(1) ?? "") })
    }

    /// The newest play and the newest skip there are, and how many came after two others.
    func lastHeard() throws -> (play: Int64, skip: Int64) {
        (try db.query("SELECT COALESCE(MAX(id), 0) FROM plays") { $0.int(0) }.first ?? 0, try db.query("SELECT COALESCE(MAX(id), 0) FROM skips") { $0.int(0) }.first ?? 0)
    }
    func heardSince(_ play: Int64, _ skip: Int64) throws -> (plays: Int, skips: Int) {
        (Int(try db.query("SELECT COUNT(*) FROM plays WHERE id > ?", [.int(play)]) { $0.int(0) }.first ?? 0), Int(try db.query("SELECT COUNT(*) FROM skips WHERE id > ?", [.int(skip)]) { $0.int(0) }.first ?? 0))
    }
}

/// Makes Home's "Because you like" and keeps it (Android's BecauseYouLikeRepository): anew on a new day, or once four songs were heard or two skipped since. When less than half
/// of YouTube's pages answer, the rows there are stay, and the next try waits an hour.
public actor BecauseMaker {
    struct Kept: Codable {
        var day: Int?
        var play: Int64 = 0, skip: Int64 = 0
        var rows: [BecauseRow] = []
        var failed: Date?
    }
    static let plays = 4, skips = 2, retry = 3600.0

    private let store: LibraryStore
    private let file: URL
    private let now: @Sendable () -> Date
    private let find: @Sendable (BecauseSeed) async throws -> String?
    private let related: @Sendable (String) async throws -> [RemoteTrack]
    private var chance: SameChance
    private var kept: Kept?
    private var making: Task<[BecauseRow], Never>?
    /// Raised when the listener takes plays out: what is being made from them then is thrown away.
    private var forgotten = 0

    /// [path]: the library's file. [file]: where the rows are kept. [find] gives the video of a song that has none.
    public init(path: String, file: URL, now: @escaping @Sendable () -> Date = { Date() }, chance: UInt64 = .random(in: 0 ... .max),
                find: @escaping @Sendable (BecauseSeed) async throws -> String?, related: @escaping @Sendable (String) async throws -> [RemoteTrack]) throws {
        store = try LibraryStore(path: path)
        self.file = file; self.now = now; self.chance = SameChance(chance); self.find = find; self.related = related
    }

    public init(path: String, file: URL, youTube: YouTubeSound) throws {
        try self.init(path: path, file: file, find: { try await youTube.video(of: $0.title, by: $0.artist) }, related: { try await youTube.related(to: $0) })
    }

    private var today: Int { Calendar.current.ordinality(of: .day, in: .era, for: now()) ?? 0 }

    private func old() -> Kept {
        let found = kept ?? (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Kept.self, from: $0) } ?? Kept()
        kept = found
        return found
    }
    private func keep(_ new: Kept) {
        kept = new
        if let data = try? JSONEncoder().encode(new) { try? data.write(to: file, options: .atomic) }
    }

    /// The listener took plays out of their history: rows made from them go too.
    public func forget() {
        forgotten += 1
        kept = Kept()
        making = nil
        try? FileManager.default.removeItem(at: file)
    }

    /// The rows as they were made last.
    public func saved() -> [BecauseRow] { old().rows }

    /// The rows now.
    public func rows() async -> [BecauseRow] {
        let old = old()
        if let failed = old.failed, (0..<Self.retry).contains(now().timeIntervalSince(failed)) { return old.rows }
        if old.day == today, let since = try? store.heardSince(old.play, old.skip), since.plays < Self.plays, since.skips < Self.skips { return old.rows }
        if let making { return await making.value }
        let work = Task { await make(old) }, turn = forgotten
        making = work
        let made = await work.value
        guard turn == forgotten else { return [] }
        making = nil
        return made
    }

    private func make(_ old: Kept) async -> [BecauseRow] {
        let turn = forgotten
        guard let last = try? store.lastHeard(), let history = try? store.becauseHistory(at: now()) else { return old.rows }
        let candidates = BecauseYouLike.scores(history.plays, liked: history.liked, tired: history.tired, now: now())
        let drawn = BecauseYouLike.draw(candidates, using: &chance)
        guard !drawn.isEmpty else {
            // Nothing to begin with: that holds for the day too.
            keep(Kept(day: today, play: last.play, skip: last.skip))
            return []
        }
        var pages: [Int: (seed: BecauseSeed, songs: [RemoteTrack])] = [:]
        await withTaskGroup(of: (Int, BecauseSeed, [RemoteTrack])?.self) { [find, related] group in
            for (n, seed) in drawn.enumerated() {
                group.addTask {
                    var seed = seed
                    do {
                        // A song YouTube Music doesn't have is an answer as well.
                        if seed.video.isEmpty { guard let video = try await find(seed) else { return (n, seed, []) }; seed.video = video }
                        return (n, seed, try await related(seed.video))
                    } catch { return nil }
                }
            }
            for await found in group { if let found { pages[found.0] = (found.1, found.2) } }
        }
        let seeds = pages.sorted { $0.key < $1.key }.map(\.value.seed).filter { !$0.video.isEmpty }.unique(\.video)
        let heard = (try? store.everHeard()) ?? [], blocks = try? store.blocks()
        // Every start is left out of the rows, also one that has none.
        let made = BecauseYouLike.rows(seeds, Dictionary(pages.values.map { ($0.seed.video, $0.songs) }, uniquingKeysWith: { a, _ in a })) {
            heard.contains(BecauseYouLike.key($0.title, $0.artists.first ?? "")) || blocks?.has($0) == true
        }
        guard turn == forgotten else { return [] }
        let isEnough = pages.count * 2 >= drawn.count
        let staysOld = !old.rows.isEmpty && (!isEnough || (made.isEmpty && pages.count < drawn.count))
        let rows = staysOld ? old.rows : made
        keep(isEnough ? Kept(day: today, play: last.play, skip: last.skip, rows: rows) : Kept(day: old.day, play: old.play, skip: old.skip, rows: rows, failed: now()))
        return rows
    }
}
