import Foundation

/// What an artist's page lists, each shelf with the newest first.
public struct ArtistReleases: Codable, Equatable, Sendable {
    public var artist: String
    public var albums, singles: [FoundAlbum]
    public init(artist: String, albums: [FoundAlbum] = [], singles: [FoundAlbum] = []) { self.artist = artist; self.albums = albums; self.singles = singles }
}

/// How Home's "New from your artists" is made (Android's NewFromArtists): this year's and last year's albums and singles of the artists the listener hears most,
/// the newest first. The idea is Mochy Music's (github.com/realidkroo/Mochy-Music, GPL-3.0, as Stash is).
public enum NewFromArtists {
    static let artists = 10, perArtist = 4, most = 20, fewest = 3

    /// The longest heard first, then the most played, then the one heard last.
    static func top(_ heard: [Heard], _ count: Int = artists) -> [Heard] {
        Array(heard.sorted { ($0.ms, $0.plays, $0.latest, $1.id) > ($1.ms, $1.plays, $1.latest, $0.id) }.prefix(count))
    }

    /// YouTube dates a release by its year alone. Within a year each page's own order stands, albums before singles, and the artists take turns: everyone's newest, then
    /// everyone's second. One that is on two pages is shown once, and of an album and a single of one name and year only the album. None when there are fewer than three.
    static func pick(_ pages: [ArtistReleases], year: Int) -> [FoundAlbum] {
        var candidates: [(album: FoundAlbum, year: Int, place: Int, rank: Int)] = []
        for (rank, page) in pages.enumerated() {
            var ids = Set<String>(), names = Set<String>()
            let new = (page.albums + page.singles).compactMap { album in self.year(of: album).map { (album: album, year: $0) } }
                .filter { (year - 1...year).contains($0.year) && ids.insert($0.album.id).inserted && names.insert(fold($0.album.title.trimmingCharacters(in: .whitespaces)) + "|\($0.year)").inserted }
            let newest = new.enumerated().sorted { ($1.element.year, $0.offset) < ($0.element.year, $1.offset) }.map(\.element)
            for (place, one) in newest.prefix(perArtist).enumerated() {
                var album = one.album
                if album.artist.trimmingCharacters(in: .whitespaces).isEmpty { album.artist = page.artist }
                candidates.append((album, one.year, place, rank))
            }
        }
        let row = candidates.sorted { ($1.year, $0.place, $0.rank) < ($0.year, $1.place, $1.rank) }.map(\.album).unique(\.id).prefix(most)
        return row.count < fewest ? [] : Array(row)
    }

    /// Those that are still new: a row that was made last December, in January.
    static func stillNew(_ releases: [FoundAlbum], year: Int) -> [FoundAlbum] {
        let kept = recent(releases, year)
        return kept.count < fewest ? [] : kept
    }
    static func recent(_ releases: [FoundAlbum], _ year: Int) -> [FoundAlbum] { releases.filter { (self.year(of: $0) ?? 0) >= year - 1 } }
    static func recent(_ page: ArtistReleases, _ year: Int) -> ArtistReleases { ArtistReleases(artist: page.artist, albums: recent(page.albums, year), singles: recent(page.singles, year)) }

    private static func year(of album: FoundAlbum) -> Int? { album.year.flatMap { $0.count == 4 ? Int($0) : nil } }
}

extension YouTubeSound {
    /// The artist called [name], and whether that is their very name or only like it ("Bon" for "Bon Iver"). Nil: YouTube Music has none.
    public func lookUp(artist name: String) async throws -> (artist: FoundArtist, isExact: Bool)? {
        let found = Self.rows(try await ask(Self.web, "search", ["query": name, "params": Self.artistsFilter])).compactMap(Self.artist)
        if let same = found.first(where: { SongMatch.fold($0.name) == SongMatch.fold(name) }) { return (same, true) }
        return Self.named(name, in: found, loosely: true).map { ($0, false) }
    }
}

/// Makes Home's "New from your artists" once a day and keeps it (Android's NewFromArtistsRepository). The artists are those heard most in the last three months, and in all time
/// when that is fewer than ten; each one's page is read once a day. Where the page is, is looked up again after thirty days. An artist whose page doesn't answer keeps what was
/// known of them, and when less than half answer the next try waits an hour.
public actor ReleaseMaker {
    struct Known: Codable, Equatable {
        /// Their page; nil when YouTube Music has none, or it has to be looked up again.
        var id: String?
        /// The day that was found out.
        var day = 0
        var isMissing = false
        var page: ArtistReleases?
    }
    struct Kept: Codable {
        var day: Int?
        var releases: [FoundAlbum] = []
        var artists: [String: Known] = [:]
        var failed: Date?
    }
    private enum End { case loaded(ArtistReleases, Known), missing(Known), failed(Known?, isPage: Bool) }
    public typealias Find = @Sendable (String) async throws -> (artist: FoundArtist, isExact: Bool)?
    static let trusted = 30, retry = 3600.0, atOnce = 3

    private let store: LibraryStore
    private let file: URL
    private let now: @Sendable () -> Date
    private let find: Find
    private let page: @Sendable (String) async throws -> ArtistPage
    private var kept: Kept?
    private var making: Task<[FoundAlbum], Never>?
    /// Raised when the listener clears their history: what is being made from it then is thrown away.
    private var forgotten = 0

    /// [path]: the library's file. [file]: where the row is kept.
    public init(path: String, file: URL, now: @escaping @Sendable () -> Date = { Date() }, find: @escaping Find, page: @escaping @Sendable (String) async throws -> ArtistPage) throws {
        store = try LibraryStore(path: path)
        self.file = file; self.now = now; self.find = find; self.page = page
    }

    public init(path: String, file: URL, youTube: YouTubeSound) throws {
        try self.init(path: path, file: file, find: { try await youTube.lookUp(artist: $0) }, page: { try await youTube.artist($0) })
    }

    private var today: Day { Calendar.current.day(of: now()) }
    private var year: Int { Calendar.current.component(.year, from: now()) }

    private func old() -> Kept {
        let found = kept ?? (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Kept.self, from: $0) } ?? Kept()
        kept = found
        return found
    }
    private func keep(_ new: Kept) {
        kept = new
        if let data = try? JSONEncoder().encode(new) { try? data.write(to: file, options: .atomic) }
    }

    /// The whole history was cleared: this names whom the listener hears.
    public func forget() {
        forgotten += 1
        kept = Kept()
        making = nil
        try? FileManager.default.removeItem(at: file)
    }

    /// The row as it was made last.
    public func saved() -> [FoundAlbum] { NewFromArtists.stillNew(old().releases, year: year) }

    /// The row now.
    public func releases() async -> [FoundAlbum] {
        let old = old()
        if old.day == today || old.failed.map({ (0..<Self.retry).contains(now().timeIntervalSince($0)) }) == true { return NewFromArtists.stillNew(old.releases, year: year) }
        if let making { return await making.value }
        let work = Task { await make(old) }, turn = forgotten
        making = work
        let made = await work.value
        guard turn == forgotten else { return [] }
        making = nil
        return made
    }

    /// Whose releases they are.
    private func artists() throws -> [Heard] {
        let recent = NewFromArtists.top(try store.listened(Span.quarter.days(to: today, first: nil)).artists)
        guard recent.count < NewFromArtists.artists else { return recent }
        return Array((recent + NewFromArtists.top(try store.listened().artists, NewFromArtists.artists * 2)).unique(\.id).prefix(NewFromArtists.artists))
    }

    private func make(_ old: Kept) async -> [FoundAlbum] {
        let turn = forgotten, day = today, year = year
        guard let artists = try? artists() else { return NewFromArtists.stillNew(old.releases, year: year) }
        // Nothing was heard: nothing to show, and nothing is kept or asked.
        guard !artists.isEmpty else { forget(); return [] }
        var ends: [(key: String, end: End)] = []
        for start in stride(from: 0, to: artists.count, by: Self.atOnce) {
            let few = artists[start..<min(start + Self.atOnce, artists.count)]
            let found = await withTaskGroup(of: (Int, End).self) { group in
                for (n, artist) in few.enumerated() { group.addTask { (n, await self.look(for: artist, old.artists[artist.id], day)) } }
                return await group.reduce(into: [Int: End]()) { $0[$1.0] = $1.1 }
            }
            for (n, artist) in few.enumerated() { if let end = found[n] { ends.append((artist.id, end)) } }
        }
        guard turn == forgotten else { return [] }
        let hasLoaded = ends.contains { if case .loaded = $0.end { true } else { false } }
        var known: [String: Known] = [:], pages: [ArtistReleases] = [], answers = 0
        for (key, end) in ends {
            switch end {
            case .loaded(let page, let entry): (known[key], answers) = (entry, answers + 1); pages.append(page)
            case .missing(let entry): (known[key], answers) = (entry, answers + 1)
            case .failed(var entry, let isPage):
                // The others' pages answer: this one may be the wrong one, or gone.
                if isPage, hasLoaded { entry?.id = nil }
                known[key] = entry
                if let page = entry?.page { pages.append(page) }
            }
        }
        let made = NewFromArtists.pick(pages, year: year), before = NewFromArtists.stillNew(old.releases, year: year), isEnough = answers * 2 >= artists.count
        let shown = made.isEmpty && answers < artists.count && !before.isEmpty ? before : made
        keep(Kept(day: isEnough ? day : old.day, releases: shown, artists: known, failed: isEnough ? nil : now()))
        return shown
    }

    private func look(for artist: Heard, _ known: Known?, _ day: Day) async -> End {
        if let known, (0..<Self.trusted).contains(day - known.day) {
            if known.isMissing { return .missing(known) }
            if let id = known.id { return await read(id, of: artist, known, isSure: true) }
        }
        do {
            guard let found = try await find(artist.title) else { return .missing(Known(day: day, isMissing: true)) }
            return await read(found.artist.id, of: artist, Known(id: found.artist.id, day: day, page: known?.page), isSure: found.isExact)
        } catch { return .failed(known, isPage: false) }
    }

    /// Unless it [isSure], a page is theirs only when one of its top songs was heard by them: otherwise it is someone else of nearly that name.
    private func read(_ id: String, of artist: Heard, _ entry: Known, isSure: Bool) async -> End {
        guard let page = try? await page(id), !page.artist.name.isEmpty || !page.albums.isEmpty || !page.singles.isEmpty else { return .failed(entry, isPage: true) }
        if !isSure {
            let heard = Set(((try? store.listened().songs) ?? []).filter { fold($0.artist.firstArtist) == artist.id }.map { SongWords.title($0.title) })
            guard page.songs.contains(where: { heard.contains(SongWords.title($0.title)) }) else { return .missing(Known(day: entry.day, isMissing: true)) }
        }
        let releases = ArtistReleases(artist: page.artist.name.isEmpty ? artist.title : page.artist.name, albums: page.albums, singles: page.singles)
        var entry = entry
        entry.page = NewFromArtists.recent(releases, year)
        return .loaded(releases, entry)
    }
}
