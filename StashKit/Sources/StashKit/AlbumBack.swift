import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// An album as its back is looked for: by its main artist and its title (Android's BackCoverAlbum).
public struct BackAlbum: Hashable, Sendable {
    let artist, title: String
    /// Every song of the album has this one.
    public var key: String { artist.lowercased() + "\u{1F}" + title.lowercased() }
    /// Nil for a song without an album.
    public init?(_ track: Track) { self.init(artist: track.lookedUp.artist.firstArtist, title: track.lookedUp.album) }
    init?(artist: String, title: String) {
        (self.artist, self.title) = (artist.trimmingCharacters(in: .whitespacesAndNewlines), title.trimmingCharacters(in: .whitespacesAndNewlines))
        if self.artist.isEmpty || self.title.isEmpty { return nil }
    }
}

/// What an album has beside its front, as addresses of pictures: its back, and the pages inside it in reading order (Android's AlbumCoverArt).
public struct AlbumBack: Equatable, Sendable {
    public let back: String?
    public let inside: [String]
    static let nothing = AlbumBack(back: nil, inside: [])
    public init(back: String?, inside: [String]) { (self.back, self.inside) = (back, inside) }
}

/// Which album MusicBrainz means, and which of its scans are the back and the inside (Android's BackCoverMatching).
enum BackMatch {
    // MARK: Titles

    private static let dash = #"\s[-\u2013\u2014]\s.*"#
    /// An edition at a title's end, after a colon or with nothing between: only words that say so, and one of them for certain.
    private static let edition = #"(?i)(?:\s*:\s*|\s+)(?:(?:deluxe|super|expanded|remaster(?:ed)?|anniversary|bonus|special|collector['’]?s|legacy|reissue|edition|tracks?|\d{1,4}(?:st|nd|rd|th)?|year|years|the)\b\s*)+$"#
    private static let sure = #"(?i)\b(deluxe|expanded|remaster(ed)?|anniversary|edition|reissue)\b"#
    /// "1991–1992" at a title's end. A single year is the title's own.
    private static let years = #"\s+\d{4}\s*[-–—]\s*\d{2,4}$"#
    private static let sameSong = #"\b(\d{4}|stereo|mono|single|radio|album|original|remaster|remastered)\s+mix\b"#
    private static let versions = #"\b(remix|mix|live|cover|karaoke|instrumental|lofi|lo-fi|lo fi|piano|acoustic|orchestral|sped up|sped|slowed|nightcore|demo|unplugged|sessions|session|reverb|re-?recorded|re-?record|taylor['\u2019]?s version|speed up|en vivo|ao vivo|a ?cap+el+a|off vocal|stripped|symphonic|reprise|rehearsal|mash[- ]?up|8d)\b"#

    private static func withoutEdition(_ title: String) -> String {
        func cut(_ range: Range<String.Index>?) -> String? { range.map { String(title[..<$0.lowerBound]) }.flatMap { $0.allSatisfy(\.isWhitespace) ? nil : $0 } }
        if let rest = cut(title.range(of: years, options: .regularExpression)) { return withoutEdition(rest) }
        guard let found = title.range(of: edition, options: .regularExpression), title[found].range(of: sure, options: .regularExpression) != nil else { return title }
        return cut(found) ?? title
    }
    private static func bare(_ title: String) -> String { withoutEdition(title.replacing(#"\([^)]*\)|\[[^\]]*\]"#, " ").replacing(dash, "").trimmingCharacters(in: .whitespaces)) }

    static func fold(_ text: String) -> String {
        text.lowercased().replacingOccurrences(of: "&", with: " and ").decomposedStringWithCanonicalMapping.replacing(#"\p{M}+"#, "").replacing(#"[^\p{L}\p{N}]+"#, " ").trimmingCharacters(in: .whitespaces)
    }
    /// The performances a title names, each in one spelling: "1989 (Taylor's Version)" never gets the original's back.
    private static func performances(_ title: String) -> [String] {
        let words = title.lowercased().replacing(sameSong, " ")
        var found: Set<String> = [], rest = words[...]
        while let range = rest.range(of: versions, options: .regularExpression) {
            let word = rest[range].filter { $0.isLetter || $0.isNumber }
            found.insert(word == "remix" ? "mix" : word.hasPrefix("spe") ? "spedup" : ["envivo", "aovivo"].contains(word) ? "live" : word.hasPrefix("rerecord") ? "rerecorded" : word == "sessions" ? "session" : word)
            rest = rest[range.upperBound...]
        }
        return found.sorted()
    }

    /// A title as two are compared: without its edition, and with the performance it names.
    static func titleKey(_ title: String) -> String {
        let base = fold(bare(title))
        return ([base.isEmpty ? fold(title) : base] + performances(title)).joined(separator: "|")
    }
    /// A title as it is searched for: a search for words side by side needs every one of them.
    static func plain(_ title: String) -> String {
        let words = bare(title).replacing(#"\s+"#, " ").trimmingCharacters(in: .whitespaces)
        return words.isEmpty ? title.trimmingCharacters(in: .whitespaces) : words
    }
    /// The credit names the artist: as a whole, or as one of those in it.
    static func isBy(_ artist: String, _ credit: String) -> Bool {
        let ours = fold(artist), theirs = fold(credit)
        return !ours.isEmpty && !theirs.isEmpty && (" \(theirs) ".contains(" \(ours) ") || " \(ours) ".contains(" \(theirs) "))
    }

    // MARK: The album

    /// Another take of an album, or no album at all. A compilation and a soundtrack can be the album that plays.
    private static let others: Set<String> = ["Live", "Demo", "Remix", "DJ-mix", "Mixtape/Street", "Interview", "Spokenword", "Audiobook", "Audio drama", "Field recording"]
    private static func isOther(_ group: JSON?) -> Bool { group?["secondary-types"].items.contains { others.contains($0.text ?? "") } ?? false }
    private static func number(_ field: JSON?) -> Int { field?.amount.map { Int($0) } ?? 0 }
    /// Below this score a find is a guess.
    private static let least = 80
    private static func fits(_ row: JSON, _ album: BackAlbum, _ key: String) -> Bool {
        guard number(row["score"]) >= least, let title = row["title"]?.text, titleKey(title) == key else { return false }
        return isBy(album.artist, row["artist-credit"].items.map { ($0["name"]?.string ?? "") + ($0["joinphrase"]?.string ?? "") }.joined())
    }

    /// Titled like the album and by its artist: no other take first, then the one with the most releases. The album itself has by far the most.
    static func group(in answer: JSON, _ album: BackAlbum) -> String? {
        let key = titleKey(album.title)
        return answer["release-groups"].items.filter { fits($0, album, key) }.compactMap { group in group["id"]?.text.map { (id: $0, rank: (isOther(group) ? 1 : 0, -number(group["count"]), -number(group["score"]))) } }.min { $0.rank < $1.rank }?.id
    }
    /// For an edition with a name of its own ("OK Computer OKNOTOK 1997 2017"): the album that most of its releases belong to.
    static func group(ofReleasesIn answer: JSON, _ album: BackAlbum) -> String? {
        let key = titleKey(album.title)
        let groups = answer["releases"].items.filter { fits($0, album, key) }.compactMap { release in release["release-group"].flatMap { group in group["id"]?.text.map { (id: $0, isOther: isOther(group)) } } }
        var counts: [String: Int] = [:]
        for group in groups { counts[group.id, default: 0] += 1 }
        return groups.unique(\.id).min { ($0.isOther ? 1 : 0, -counts[$0.id]!) < ($1.isOther ? 1 : 0, -counts[$1.id]!) }?.id
    }

    // MARK: Its releases

    /// Vinyl first, whose back is square like the cover, then CDs, the rest, and what was only sold as files.
    static func ranked(_ answer: JSON) -> [String] {
        let all = answer["releases"].items.compactMap { release -> (id: String, rank: Int)? in
            guard let id = release["id"]?.text else { return nil }
            let formats = release["media"].items.compactMap { $0["format"]?.text?.lowercased() }
            return (id, formats.contains { $0.contains("vinyl") } ? 0 : formats.contains { $0.contains("cd") } ? 1 : formats.contains("digital media") ? 3 : 2)
        }
        return all.enumerated().sorted { ($0.element.rank, $0.offset) < ($1.element.rank, $1.offset) }.map(\.element.id)
    }
    /// Those that hold a front at most, by MusicBrainz's word, and those without a back.
    static func bareReleases(_ answer: JSON) -> Set<String> {
        releases(answer) { art in art["count"]?.amount != nil && (art["artwork"] == .bool(false) || (!(art["back"]?.isTrue ?? false) && number(art["count"]) <= (art["front"]?.isTrue == true ? 1 : 0))) }
    }
    static func backless(_ answer: JSON) -> Set<String> { releases(answer) { $0["artwork"] == .bool(false) || $0["back"] == .bool(false) } }
    private static func releases(_ answer: JSON, where fits: (JSON) -> Bool) -> Set<String> {
        Set(answer["releases"].items.compactMap { release in release["cover-art-archive"].flatMap { fits($0) ? release["id"]?.text : nil } })
    }
}

/// A list of the Cover Art Archive: one release's scans, or for an album its cover alone and the release that came from.
struct Scans: Equatable, Sendable {
    struct Scan: Equatable, Sendable {
        var types: [String]
        var isFront = false, isBack = false
        var url: String
    }
    var all: [Scan]
    var release: String?
    static let nothing = Scans(all: [], release: nil)

    init(all: [Scan], release: String?) { (self.all, self.release) = (all, release) }
    init(_ answer: JSON) {
        all = answer["images"].items.compactMap { image in
            let small = image["thumbnails"]
            guard let url = (small?["1200"] ?? small?["large"] ?? image["image"])?.text else { return nil }
            return Scan(types: image["types"].items.compactMap(\.text), isFront: image["front"]?.isTrue == true, isBack: image["back"]?.isTrue == true, url: url.hasPrefix("http://") ? "https" + url.dropFirst(4) : url)
        }
        release = answer["release"]?.text?.split(separator: "/").last.map(String.init)
    }

    private static let raw = "Raw/Unedited"
    /// The one marked as the main back, else one of that kind, a scanner's raw picture last.
    var back: String? {
        (all.first { $0.isBack } ?? all.first { $0.types.contains("Back") && !$0.types.contains(Self.raw) } ?? all.first { $0.types.contains("Back") })?.url
    }
    /// A booklet's pages, a gatefold's panels, an inner sleeve and the tray, in their order. A booklet's own cover is the album's front.
    var inside: [String] {
        all.filter { scan in !scan.isFront && !scan.isBack && scan.types.contains { ["Booklet", "Panel", "Liner", "Tray"].contains($0) } && !scan.types.contains { ["Front", "Back", Self.raw].contains($0) } }.map(\.url)
    }
}

/// Finds the back and the inside of albums on the Cover Art Archive, and keeps the answers (Android's AlbumBackCoverRepository, without Discogs, which answers no app that has no key).
///
/// First the album at MusicBrainz, then its main edition; when that lacks one of the two, its other releases, vinyl first, four at a time and twelve at most.
/// The back is told as soon as it is found. A failure keeps nothing, and the album rests for two minutes.
public actor AlbumBacks {
    private let store: Database
    private let brain: MusicBrainz
    private let send: Send
    private let now: @Sendable () -> Date
    private let rest: @Sendable (Double) async throws -> Void
    private var failed: [String: Date] = [:]
    /// An answer that lacks something is asked for again after a month: scans are added all the time.
    static let month = 30 * 86_400.0
    public static let pause = 120.0
    static let atOnce = 4, mostReleases = 12, mostPages = 40

    /// [path]: the library's database.
    public init(path: String, brain: MusicBrainz, send: @escaping Send, now: @escaping @Sendable () -> Date = { Date() },
                rest: @escaping @Sendable (Double) async throws -> Void = { try await Task.sleep(nanoseconds: UInt64($0 * 1e9)) }) throws {
        store = try Database(path: path)
        try store.run("CREATE TABLE IF NOT EXISTS album_backs (album TEXT PRIMARY KEY, back TEXT, inside TEXT, at REAL NOT NULL)")
        (self.brain, self.send, self.now, self.rest) = (brain, send, now, rest)
    }

    private struct Kept {
        let found: AlbumBack
        /// Its inside was looked for too.
        let isWhole: Bool
        let at: Date
    }
    private func kept(_ album: BackAlbum) -> Kept? {
        (try? store.query("SELECT back, inside, at FROM album_backs WHERE album = ?", [.text(album.key)]) { row in
            Kept(found: AlbumBack(back: row.text(0), inside: row.text(1).map { $0.split(separator: "\n").map(String.init) } ?? []), isWhole: row.text(1) != nil, at: Date(timeIntervalSince1970: row.real(2) ?? 0))
        })?.first
    }
    private func keep(_ found: AlbumBack, _ album: BackAlbum, isWhole: Bool) {
        try? store.run("INSERT INTO album_backs (album, back, inside, at) VALUES (?, ?, ?, ?) ON CONFLICT DO UPDATE SET back = excluded.back, inside = excluded.inside, at = excluded.at",
                       [.text(album.key), found.back.map { .text($0) } ?? .null, isWhole ? .text(found.inside.joined(separator: "\n")) : .null, .real(now().timeIntervalSince1970)])
    }

    /// What is known of it already.
    public func known(_ album: BackAlbum) -> AlbumBack? { kept(album)?.found }

    /// What it has, asked for unless that is known. Nil when it couldn't be found out now. [early] gets the back alone, while the pages are still looked for.
    public func find(_ album: BackAlbum, early: @Sendable (AlbumBack) async -> Void = { _ in }) async -> AlbumBack? {
        if let kept = kept(album), kept.isWhole, (kept.found.back != nil && !kept.found.inside.isEmpty) || now().timeIntervalSince(kept.at) < Self.month { return kept.found }
        if let at = failed[album.key], now().timeIntervalSince(at) < Self.pause { return nil }
        do {
            let found = try await look(for: album) { back in
                let part = AlbumBack(back: back, inside: [])
                keep(part, album, isWhole: false)
                await early(part)
            }
            try Task.checkCancellation()
            failed[album.key] = nil
            keep(found, album, isWhole: true)
            return found
        } catch {
            // One that was only called off isn't held back.
            if !Task.isCancelled { failed[album.key] = now() }
            return nil
        }
    }

    private struct Lost: Error {}

    private func look(for album: BackAlbum, _ onBack: (String) async -> Void) async throws -> AlbumBack {
        guard let group = try await group(of: album) else { return .nothing }
        // The archive is the slow one of the two.
        async let listed = brain.ask("release", ["release-group": group, "status": "official", "inc": "media", "limit": "100"])
        let cover = try await scans("release-group/\(group)")
        let releases = try await listed
        if cover == Scans.nothing { return .nothing }
        var back: String?, inside: [String] = [], failures: [String] = [], hasAnswer = false
        func read(_ id: String, _ found: Scans?) async {
            guard let found else { return failures.append(id) }
            hasAnswer = true
            let isNew = back == nil && found.back != nil
            back = back ?? found.back
            if inside.isEmpty { inside = Array(found.inside.prefix(Self.mostPages)) }
            if isNew, inside.isEmpty, let back { await onBack(back) }
        }
        var isDone: Bool { back != nil && !inside.isEmpty }

        // The main edition first, whose back goes with the front on the screen: often it has it all.
        let bare = releases.map(BackMatch.bareReleases) ?? [], main = cover?.release.flatMap { bare.contains($0) ? nil : $0 }
        if let main { await read(main, try await scans("release/\(main)")) }
        if isDone { return AlbumBack(back: back, inside: inside) }
        guard let releases else { throw Lost() }
        let others = BackMatch.ranked(releases).filter { $0 != cover?.release && !bare.contains($0) }.prefix(Self.mostReleases)
        for start in stride(from: 0, to: others.count, by: Self.atOnce) where !isDone {
            let ids = Array(others[start..<min(start + Self.atOnce, others.count)])
            let found = try await withThrowingTaskGroup(of: (String, Scans?).self) { tasks in
                for id in ids { tasks.addTask { (id, try await self.scans("release/\(id)")) } }
                return try await tasks.reduce(into: [String: Scans]()) { $0[$1.0] = $1.1 }
            }
            for id in ids where !isDone { await read(id, found[id]) }
        }
        // Without a back, a list that didn't come may have held it. Nor does it say anything when none came.
        let backless = BackMatch.backless(releases)
        if back == nil, failures.contains(where: { !backless.contains($0) }) || (!hasAnswer && !failures.isEmpty) { throw Lost() }
        return AlbumBack(back: back, inside: inside)
    }

    private func group(of album: BackAlbum) async throws -> String? {
        func search(_ what: String, _ field: String, _ title: String) async throws -> JSON {
            guard let answer = try await brain.ask(what, ["query": "\(field):\(MusicBrainz.quoted(title)) AND artist:\(MusicBrainz.quoted(album.artist))", "limit": "50"]) else { throw Lost() }
            return answer
        }
        let plain = BackMatch.plain(album.title)
        if let group = BackMatch.group(in: try await search("release-group", "releasegroup", plain), album) { return group }
        if plain != album.title, let group = BackMatch.group(in: try await search("release-group", "releasegroup", album.title), album) { return group }
        return BackMatch.group(ofReleasesIn: try await search("release", "release", album.title), album)
    }

    /// One list of the archive: `nothing` when it has none, nil when it didn't come. It is slow on a bad day, and often answers the second time.
    private func scans(_ path: String) async throws -> Scans? {
        var request = URLRequest(url: URL(string: "https://coverartarchive.org/" + path)!, timeoutInterval: 25)
        request.setValue("Stash/1.0 ( https://github.com/rawnaldclark/Stash )", forHTTPHeaderField: "User-Agent")
        for attempt in 0..<3 {
            if attempt > 0 { try await rest(1) }
            guard let (data, answer) = try? await send(request) else { try Task.checkCancellation(); continue }
            if answer.statusCode == 404 { return Scans.nothing }
            if answer.statusCode == 200 { return JSON(data).map(Scans.init) }
            if answer.statusCode < 500 { return nil }
        }
        return nil
    }
}
