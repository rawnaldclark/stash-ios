import Foundation

/// A tile of YouTube Music's "Moods & moments" or "Genres": Chill, Focus, Rock.
public struct MoodTile: Codable, Hashable, Identifiable, Sendable {
    public var title: String
    /// What opens its page.
    public var params: String
    /// YouTube's own colour for it, ARGB.
    public var color: UInt32?
    public var id: String { params }

    public init(title: String, params: String, color: UInt32? = nil) { self.title = title; self.params = params; self.color = color }

    /// The colour lifted toward a mid grey, so that a deep red or a near black still makes a wash the title reads on. None, or black, is a neutral grey.
    public var tint: ARGB {
        let c = color ?? 0
        guard c & 0xFF_FFFF != 0 else { return ARGB(0xFF3A_3A44) }
        func lift(_ part: UInt32) -> UInt32 {
            let value = Double(part & 0xFF)
            return UInt32(min(220, max(40, value + (170 - value) * 0.45)))
        }
        return ARGB(0xFF00_0000 | lift(c >> 16) << 16 | lift(c >> 8) << 8 | lift(c))
    }
}

/// The two grids of YouTube Music's page of moods and genres, each in YouTube's order.
public struct MoodGrids: Codable, Equatable, Sendable {
    public var moods, genres: [MoodTile]
    public init(moods: [MoodTile] = [], genres: [MoodTile] = []) { self.moods = moods; self.genres = genres }
    public var isEmpty: Bool { moods.isEmpty && genres.isEmpty }
}

/// A row of a mood's or a genre's page. It holds one kind: a genre's "Songs", playlists or albums. A playlist is a `FoundAlbum` whose id begins with "VL".
public struct MoodShelf: Equatable, Sendable {
    public var title: String
    public var songs: [RemoteTrack]
    public var cards: [FoundAlbum]
    public init(title: String, songs: [RemoteTrack] = [], cards: [FoundAlbum] = []) { self.title = title; self.songs = songs; self.cards = cards }
}

/// A mood's or a genre's page: its rows, in YouTube's order.
public struct MoodPage: Equatable, Sendable {
    public var title: String
    public var shelves: [MoodShelf]
    public init(title: String, shelves: [MoodShelf] = []) { self.title = title; self.shelves = shelves }

    /// The first different pictures on the page, row after row: a genre's are its first songs' covers, a mood's its first playlists'.
    public func covers(_ count: Int) -> [String] {
        Array(shelves.flatMap { $0.songs.compactMap(\.artURL) + $0.cards.compactMap(\.cover) }.filter { !$0.isEmpty }.unique(\.self).prefix(count))
    }
}

extension FoundAlbum {
    /// One of YouTube Music's playlists, which opens on an album's page.
    public var isPlaylist: Bool { id.hasPrefix("VL") }
}

extension YouTubeSound {
    static let moodPage = "FEmusic_moods_and_genres_category"

    /// "Moods & moments" and "Genres", with one question. A grid is empty when the page came without it.
    public func moods() async throws -> MoodGrids { Self.moodGrids(try await ask(Self.web, "browse", ["browseId": "FEmusic_moods_and_genres"])) }

    /// The page of a mood or a genre.
    public func mood(_ tile: MoodTile) async throws -> MoodPage {
        Self.moodPage(try await ask(Self.web, "browse", ["browseId": Self.moodPage, "params": tile.params]), of: tile)
    }

    /// One of YouTube Music's playlists ("VL…"), as an album's page shows one: its name, who made it, and up to three pages of songs, about 300. One that
    /// is like a radio has no end: its first page alone.
    public func playlist(_ id: String) async throws -> AlbumPage { try await playlist(id, most: 3).page }

    /// Up to [most] pages of it, and whether that was all.
    func playlist(_ id: String, most: Int) async throws -> (page: AlbumPage, isWhole: Bool) {
        let id = id.hasPrefix("VL") ? id : "VL" + id
        let first = try await ask(Self.web, "browse", ["browseId": id])
        guard var page = Self.playlistPage(first, id: id) else { throw ServiceProblem.unreadable }
        var last = YouTubeMusicClient.Page(first), read = 1, rows = last.items.count
        let isEndless = id.hasPrefix("VLRD"), total = last.songCount
        while !isEndless, read < most, let next = last.next, let answer = try? await ask(Self.web, "browse", ["continuation": next]) {
            last = YouTubeMusicClient.Page(answer)
            page.songs = (page.songs + last.items.compactMap(Self.listed)).unique(\.id)
            rows += last.items.count
            read += 1
        }
        guard !page.songs.isEmpty else { throw ServiceProblem.unreadable }
        // The page says how many there are; a few that can't be shown are nothing to speak of.
        return (page, isEndless || last.next == nil && Double(rows) >= Double(total ?? 0) * 0.95)
    }

    // MARK: Reading the answers

    private static func words(of line: JSON?) -> String { (line?["runs"]?.array ?? []).compactMap { $0["text"]?.string }.joined().trimmingCharacters(in: .whitespacesAndNewlines) }

    private static func sections(_ answer: JSON) -> [JSON] {
        answer["contents"]?["singleColumnBrowseResultsRenderer"]?["tabs"]?.array?.first?["tabRenderer"]?["content"]?["sectionListRenderer"]?["contents"]?.array ?? []
    }

    /// The grids look alike, and only their headings tell them apart, never their order: signed in there is one "For you" above them. A page whose headings
    /// have changed hides a section rather than showing the wrong one; moods are also the one grid that is neither of the others.
    static func moodGrids(_ answer: JSON) -> MoodGrids {
        let grids = sections(answer).compactMap { section -> (title: String, tiles: [MoodTile])? in
            guard let grid = section["gridRenderer"] else { return nil }
            let tiles = (grid["items"]?.array ?? []).compactMap { $0["musicNavigationButtonRenderer"] }.compactMap(moodTile).unique(\.params)
            return tiles.isEmpty ? nil : (words(of: grid["header"]?["gridHeaderRenderer"]?["title"]).lowercased(), tiles)
        }
        let rest = grids.filter { !$0.title.contains("genre") && !$0.title.contains("for you") }
        let moods = grids.first { $0.title.contains("mood") } ?? (rest.count == 1 ? rest.first : nil)
        return MoodGrids(moods: moods?.tiles ?? [], genres: grids.first { $0.title.contains("genre") }?.tiles ?? [])
    }

    private static func moodTile(_ button: JSON) -> MoodTile? {
        let to = button["clickCommand"]?["browseEndpoint"], title = words(of: button["buttonText"])
        guard to?["browseId"]?.text == moodPage, let params = to?["params"]?.text, !params.isEmpty, !title.isEmpty else { return nil }
        return MoodTile(title: title, params: params, color: button["solid"]?["leftStripeColor"]?.number.flatMap { UInt32(exactly: $0) })
    }

    /// Its rows of songs, playlists and albums. A row of anything else, as a genre's music videos, is left out.
    static func moodPage(_ answer: JSON, of tile: MoodTile) -> MoodPage {
        let title = words(of: answer["header"]?["musicHeaderRenderer"]?["title"])
        return MoodPage(title: title.isEmpty ? tile.title : title, shelves: sections(answer).compactMap { section in
            if let row = section["musicCarouselShelfRenderer"] {
                return moodShelf(words(of: row["header"]?["musicCarouselShelfBasicHeaderRenderer"]?["title"]), row["contents"]?.array ?? [])
            }
            return section["gridRenderer"].flatMap { moodShelf(words(of: $0["header"]?["gridHeaderRenderer"]?["title"]), $0["items"]?.array ?? []) }
        })
    }

    /// A row as the kind it holds most of.
    private static func moodShelf(_ title: String, _ items: [JSON]) -> MoodShelf? {
        let songs = items.compactMap(listed).unique(\.id), playlists = items.compactMap(moodPlaylist).unique(\.id), albums = items.compactMap(album).unique(\.id)
        if !songs.isEmpty, songs.count >= playlists.count + albums.count { return MoodShelf(title: title, songs: songs) }
        let cards = playlists.count >= albums.count ? playlists : albums
        return cards.isEmpty ? nil : MoodShelf(title: title, cards: cards)
    }

    private static func moodPlaylist(_ item: JSON) -> FoundAlbum? {
        guard let card = item["musicTwoRowItemRenderer"] else { return nil }
        let id = [page(card), page(card["title"]?["runs"]?.array?.first)].first { !$0.isEmpty } ?? "", title = words(of: card["title"])
        guard id.hasPrefix("VL"), !title.isEmpty else { return nil }
        // Read as one line and then split: a playlist that names its artists has a run for each comma between them.
        let line = words(of: card["subtitle"]).components(separatedBy: "•").map { $0.trimmingCharacters(in: .whitespaces) }
        return FoundAlbum(id: id, title: title, artist: line.filter { !$0.isEmpty && $0.lowercased() != "playlist" }.joined(separator: " • "),
                          cover: YouTubeMusicClient.cover(card["thumbnailRenderer"]), kind: "Playlist")
    }

    /// A song of a list that names each song's own artists and album.
    static func listed(_ item: JSON) -> RemoteTrack? {
        guard var song = YouTubeMusicClient.track(item), isVideo(song.id), let row = item["musicResponsiveListItemRenderer"] else { return nil }
        if row["musicItemRendererDisplayPolicy"]?.text == "MUSIC_ITEM_RENDERER_DISPLAY_POLICY_GREY_OUT" { return nil }
        let runs = YouTubeMusicClient.runs(row, 1)?.array ?? [], linked = runs.filter { page($0).hasPrefix("UC") || page($0).hasPrefix("MPLAUC") }.compactMap { $0["text"]?.text }
        // Up to the first dot: a genre's songs have the album, or how often they were played, after it.
        let named = runs.prefix { $0["text"]?.string != " • " }.compactMap { $0["text"]?.text }.filter { !["&", ",", "x"].contains($0) }
        song.artists = linked.isEmpty ? named : linked
        if let album = row.all(["runs"]).flatMap({ $0.array ?? [] }).first(where: { page($0).hasPrefix("MPREb_") })?["text"]?.text { song.album = album }
        // Or how often it was played, where a song has no album.
        if song.album.hasSuffix(" plays") || song.album.hasSuffix(" views") { song.album = "" }
        return song.artists.isEmpty ? nil : song
    }

    static func playlistPage(_ answer: JSON, id: String) -> AlbumPage? {
        let tabs = answer["contents"]?["twoColumnBrowseResultsRenderer"]?["tabs"]?.array
        guard let head = tabs?.first?.all(["musicResponsiveHeaderRenderer"]).first else { return nil }
        let title = words(of: head["title"])
        guard !title.isEmpty else { return nil }
        let maker = head["facepile"]?["avatarStackViewModel"]?["text"]?["content"]?.text ?? words(of: head["straplineTextOne"])
        let length = words(of: head["secondSubtitle"]), about = words(of: head["description"]?["musicDescriptionShelfRenderer"]?["description"])
        return AlbumPage(album: FoundAlbum(id: id, title: title, artist: maker, cover: YouTubeMusicClient.cover(head["thumbnail"]), kind: "Playlist"),
                         songs: YouTubeMusicClient.Page(answer).items.compactMap(listed).unique(\.id), length: length.nilIfEmpty, about: about.nilIfEmpty)
    }
}

/// What Search shows of moods and genres before anything is typed (Android's MoodsRepository). The tiles are read once a day and kept, and so are two covers for each
/// of them. A page is two or three megabytes, so the covers are read only for the tiles that are looked at, two pages at a time, and hold for a week.
public actor MoodBook {
    struct Kept: Codable {
        var day: Int?
        var grids = MoodGrids()
        /// When YouTube last gave no answer.
        var failed: Date?
    }
    struct Covers: Codable { var urls: [String]; var day: Int }

    /// How often YouTube is asked again, in seconds: a page once it is half an hour old, and the grids an hour after they gave no answer.
    static let pageAge = 1800.0, retry = 3600.0
    static let coverDays = 7, pagesKept = 6

    private let folder: URL
    private let now: @Sendable () -> Date
    private let readGrids: @Sendable () async throws -> MoodGrids
    private let readPage: @Sendable (MoodTile) async throws -> MoodPage
    private var kept: Kept?
    private var pictures: [String: Covers]?
    private var asking: Task<MoodGrids, Never>?
    /// The pages opened last, the latest at the end, and those being read: whoever asks for one meanwhile gets the same answer.
    private var pages: [(params: String, at: Date, page: MoodPage)] = []
    private var reading: [String: Task<MoodPage, any Error>] = [:]
    private var busy = 0
    private var line: [(place: Int, go: CheckedContinuation<Void, Never>)] = []

    public init(folder: URL, now: @escaping @Sendable () -> Date = { Date() }, grids: @escaping @Sendable () async throws -> MoodGrids,
                page: @escaping @Sendable (MoodTile) async throws -> MoodPage) {
        self.folder = folder; self.now = now; readGrids = grids; readPage = page
    }

    private var today: Int { Calendar.current.ordinality(of: .day, in: .era, for: now()) ?? 0 }
    private func file(_ name: String) -> URL { folder.appendingPathComponent(name) }
    private func load<T: Decodable>(_ name: String, _: T.Type) -> T? { (try? Data(contentsOf: file(name))).flatMap { try? JSONDecoder().decode(T.self, from: $0) } }
    private func save(_ value: some Encodable, _ name: String) { if let data = try? JSONEncoder().encode(value) { try? data.write(to: file(name), options: .atomic) } }

    private func grids() -> Kept {
        let found = kept ?? load("moods.json", Kept.self) ?? Kept()
        kept = found
        return found
    }
    private func covers() -> [String: Covers] {
        let found = pictures ?? load("mood_covers.json", [String: Covers].self) ?? [:]
        pictures = found
        return found
    }

    /// The tiles as they were read last, yesterday's too, and every cover there is.
    public func saved() -> (grids: MoodGrids, covers: [String: [String]]) { (grids().grids, covers().mapValues(\.urls)) }

    /// Today's tiles. Without an answer the old ones stay, and an answer that lacks a grid never empties one.
    public func current() async -> MoodGrids {
        let old = grids()
        if old.day == today { return old.grids }
        if let failed = old.failed, (0..<Self.retry).contains(now().timeIntervalSince(failed)) { return old.grids }
        if let asking { return await asking.value }
        let work = Task { () -> MoodGrids in
            var new = old
            if let fresh = try? await readGrids() {
                new = Kept(day: today, grids: MoodGrids(moods: fresh.moods.isEmpty ? old.grids.moods : fresh.moods, genres: fresh.genres.isEmpty ? old.grids.genres : fresh.genres))
            } else { new.failed = now() }
            kept = new
            save(new, "moods.json")
            return new.grids
        }
        asking = work
        defer { asking = nil }
        return await work.value
    }

    /// The page of a tile. Its covers are kept from it as well.
    public func page(of tile: MoodTile) async throws -> MoodPage {
        if let known = pages.last(where: { $0.params == tile.params }), (0..<Self.pageAge).contains(now().timeIntervalSince(known.at)) { return known.page }
        if let work = reading[tile.params] { return try await work.value }
        let work = Task { try await readPage(tile) }
        reading[tile.params] = work
        defer { reading[tile.params] = nil }
        let page = try await work.value
        guard !page.shelves.isEmpty else { return page }
        pages.removeAll { $0.params == tile.params }
        pages.append((tile.params, now(), page))
        if pages.count > Self.pagesKept { pages.removeFirst() }
        keep(page.covers(2).map(Self.small), of: tile)
        return page
    }

    /// A tile that is no longer in the grids loses its covers.
    private func keep(_ urls: [String], of tile: MoodTile) {
        let grids = grids().grids, there = Set((grids.moods + grids.genres).map(\.params))
        var all = covers().filter { there.isEmpty || there.contains($0.key) }
        all[tile.params] = Covers(urls: urls, day: today)
        pictures = all
        save(all, "mood_covers.json")
    }

    private func fresh(_ tile: MoodTile) -> [String]? { covers()[tile.params].flatMap { (0..<Self.coverDays).contains(today - $0.day) ? $0.urls : nil } }

    /// Where a tile is on the page, from the top.
    private func place(of tile: MoodTile) -> Int { let grids = grids().grids; return (grids.moods + grids.genres).firstIndex { $0.params == tile.params } ?? .max }

    /// A tile's two covers: the kept ones while they are under a week old, and otherwise from its page. Nil when none were read. A
    /// tile that has left the screen before its turn has come, and whose task is cancelled, costs nothing. Of those that wait, the one nearest the top is next.
    public func covers(of tile: MoodTile) async -> [String]? {
        if let known = fresh(tile) { return known }
        if busy < 2 { busy += 1 } else { let place = place(of: tile); await withCheckedContinuation { line.append((place, $0)) } }
        defer { if let next = line.indices.min(by: { line[$0].place < line[$1].place }) { line.remove(at: next).go.resume() } else { busy -= 1 } }
        if let known = fresh(tile) { return known }
        guard !Task.isCancelled, (try? await page(of: tile)) != nil else { return nil }
        return covers()[tile.params]?.urls
    }

    /// A cover at the size a tile needs: YouTube's servers give any.
    static func small(_ url: String) -> String {
        url.contains("googleusercontent.com") ? url.replacingOccurrences(of: "=w[0-9]+-h[0-9]+", with: "=w128-h128", options: .regularExpression)
            : url.contains("yt3.ggpht.com") ? url.replacingOccurrences(of: "=s[0-9]+", with: "=s128", options: .regularExpression) : url
    }
}
