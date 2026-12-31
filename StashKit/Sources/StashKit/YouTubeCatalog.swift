import Foundation

/// An artist as YouTube Music lists them.
public struct FoundArtist: Identifiable, Hashable, Sendable {
    /// Their page's id ("UC…").
    public var id, name: String
    public var picture: String?
    /// "115M monthly audience", as YouTube words it.
    public var audience: String?

    public init(id: String, name: String, picture: String? = nil, audience: String? = nil) {
        self.id = id; self.name = name; self.picture = picture; self.audience = audience
    }
}

/// An album, single or EP as YouTube Music lists it.
public struct FoundAlbum: Identifiable, Hashable, Codable, Sendable {
    /// Its page's id ("MPREb_…").
    public var id, title, artist: String
    public var cover: String?
    public var year: String?
    /// "Album", "Single" or "EP", when YouTube says.
    public var kind: String?
    public var explicit: Bool

    public init(id: String, title: String, artist: String, cover: String? = nil, year: String? = nil, kind: String? = nil, explicit: Bool = false) {
        self.id = id; self.title = title; self.artist = artist; self.cover = cover; self.year = year; self.kind = kind; self.explicit = explicit
    }
}

/// What a search found, as the Search tab shows it.
public struct Found: Equatable, Sendable {
    /// The one result YouTube puts above the rest.
    public enum Top: Equatable, Sendable { case artist(FoundArtist), song(RemoteTrack), album(FoundAlbum) }
    public var top: Top?
    public var songs: [RemoteTrack]
    public var artists: [FoundArtist]
    public var albums: [FoundAlbum]

    public init(top: Top? = nil, songs: [RemoteTrack] = [], artists: [FoundArtist] = [], albums: [FoundAlbum] = []) {
        self.top = top; self.songs = songs; self.artists = artists; self.albums = albums
    }

    public var isEmpty: Bool { top == nil && songs.isEmpty && artists.isEmpty && albums.isEmpty }
}

/// An album's page: what it is and its songs, in order.
public struct AlbumPage: Equatable, Sendable {
    public var album: FoundAlbum
    /// The artist's page, when the album links to one.
    public var artistID: String?
    public var songs: [RemoteTrack]
    /// "16 songs • 45 minutes", as YouTube words it.
    public var length: String?
    public var about: String?

    public init(album: FoundAlbum, artistID: String? = nil, songs: [RemoteTrack], length: String? = nil, about: String? = nil) {
        self.album = album; self.artistID = artistID; self.songs = songs; self.length = length; self.about = about
    }
}

/// An artist's page.
public struct ArtistPage: Equatable, Sendable {
    public var artist: FoundArtist
    public var about: String?
    /// Their most played songs. YouTube gives no lengths here.
    public var songs: [RemoteTrack]
    public var albums: [FoundAlbum]
    public var singles: [FoundAlbum]

    public init(artist: FoundArtist, about: String? = nil, songs: [RemoteTrack] = [], albums: [FoundAlbum] = [], singles: [FoundAlbum] = []) {
        self.artist = artist; self.about = about; self.songs = songs; self.albums = albums; self.singles = singles
    }
}

/// YouTube Music's catalogue, read signed out like the rest of `YouTubeSound`: nothing looked up lands in the listener's history.
extension YouTubeSound {
    static let songsFilter = "EgWKAQIIAWoKEAoQAxAJEAQQBQ%3D%3D"
    static let albumsFilter = "EgWKAQIYAWoSEAUQCRADEAQQEBAKEBUQDhAR"
    static let artistsFilter = "EgWKAQIgAWoSEAUQCRADEAQQEBAKEBUQDhAR"

    /// Everything [query] finds. Signed out, a plain search answers as one mixed list whose rows lack albums and lengths, so each kind
    /// is asked for with YouTube's own filter, where every row is whole; the plain search gives only the result on top. A part that
    /// fails is left out; when the songs fail, the search has failed.
    public func search(_ query: String) async throws -> Found {
        async let plain = try? ask(Self.web, "search", ["query": query])
        async let albums = try? ask(Self.web, "search", ["query": query, "params": Self.albumsFilter])
        async let artists = try? ask(Self.web, "search", ["query": query, "params": Self.artistsFilter])
        let songs = try await ask(Self.web, "search", ["query": query, "params": Self.songsFilter])
        var found = Found(top: await plain.flatMap(Self.top), songs: Self.songs(songs),
                          artists: Self.rows(await artists).compactMap(Self.artist), albums: Self.rows(await albums).compactMap(Self.album))
        // The result on top isn't said twice.
        switch found.top {
        case .artist(let a): found.artists.removeAll { $0.id == a.id }
        case .album(let a): found.albums.removeAll { $0.id == a.id }
        case .song(let s): found.songs.removeAll { $0.id == s.id }
        case nil: break
        }
        return found
    }

    /// The album with this page id ("MPREb_…").
    public func album(_ id: String) async throws -> AlbumPage {
        guard let page = Self.albumPage(try await ask(Self.web, "browse", ["browseId": id]), id: id) else { throw ServiceProblem.unreadable }
        return page
    }

    /// The artist with this page id ("UC…").
    public func artist(_ id: String) async throws -> ArtistPage {
        guard let page = Self.artistPage(try await ask(Self.web, "browse", ["browseId": id]), id: id) else { throw ServiceProblem.unreadable }
        return page
    }

    /// The words YouTube Music shows beside a video, without times; nil where it has none.
    public func lyrics(of video: String) async throws -> String? {
        let next = try await ask(Self.web, "next", ["videoId": video])
        guard let page = next.all(["browseId"]).compactMap(\.text).first(where: { $0.hasPrefix("MPLY") }) else { return nil }
        let shelf = try await ask(Self.web, "browse", ["browseId": page]).all(["musicDescriptionShelfRenderer"]).first
        let text = (shelf?["description"]?["runs"]?.array ?? []).compactMap { $0["text"]?.string }.joined().trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    /// What YouTube Music's own radio plays after a video.
    public func radio(after video: String) async throws -> [RemoteTrack] {
        let answer = try await ask(Self.web, "next", ["videoId": video, "playlistId": "RDAMVM" + video])
        return Self.queue(answer).compactMap(Self.queued).filter { $0.id != video }.unique(\.id)
    }

    /// The song YouTube Music has for these words, when it is surely that one.
    func song(_ artist: String, _ title: String) async throws -> RemoteTrack? {
        let wanted = RemoteTrack(id: "", title: title, artists: [artist])
        return SongMatch.pick(wanted, from: Self.songs(try await ask(Self.web, "search", ["query": SongMatch.query(wanted), "params": Self.songsFilter])))
    }

    // MARK: Reading the answers

    /// The rows of the player's queue.
    static func queue(_ answer: JSON) -> [JSON] {
        let tab = answer["contents"]?["singleColumnMusicWatchNextResultsRenderer"]?["tabbedRenderer"]?["watchNextTabbedResultsRenderer"]?["tabs"]?.array?.first
        return tab?["tabRenderer"]?["content"]?["musicQueueRenderer"]?["content"]?["playlistPanelRenderer"]?["contents"]?.array ?? []
    }

    /// One whose video has a song beside it is wrapped once more.
    static func queueRow(_ item: JSON) -> JSON? {
        item["playlistPanelVideoRenderer"] ?? item["playlistPanelVideoWrapperRenderer"]?["primaryRenderer"]?["playlistPanelVideoRenderer"]
    }

    static func queued(_ item: JSON) -> RemoteTrack? {
        guard let row = queueRow(item),
              let id = row["videoId"]?.text, isVideo(id), let title = row["title"]?["runs"]?.array?.first?["text"]?.text else { return nil }
        let runs = row["longBylineText"]?["runs"]?.array ?? []
        // Up to the first dot: who it is by. An upload names its channel there without a link.
        let artists = runs.prefix { $0["text"]?.string != " • " }.compactMap { $0["text"]?.text }.filter { !["&", ",", "x"].contains($0) }
        guard !artists.isEmpty else { return nil }
        let length = row["lengthText"]?["runs"]?.array?.first?["text"]?.text
        return RemoteTrack(id: id, title: title, artists: artists, album: runs.first { page($0).hasPrefix("MPREb_") }?["text"]?.text ?? "",
                           artURL: YouTubeMusicClient.cover(row["thumbnail"].map { .object(["musicThumbnailRenderer": .object(["thumbnail": $0])]) }), durationMs: length.flatMap(YouTubeMusicClient.milliseconds) ?? 0)
    }

    static func rows(_ answer: JSON?) -> [JSON] {
        let tab = answer?["contents"]?["tabbedSearchResultsRenderer"]?["tabs"]?.array?.first
        let shelves = tab?["tabRenderer"]?["content"]?["sectionListRenderer"]?["contents"]?.array ?? []
        return shelves.flatMap { ($0["musicShelfRenderer"] ?? $0["itemSectionRenderer"])?["contents"]?.array ?? [] }
    }

    static func page(_ run: JSON?) -> String { run?["navigationEndpoint"]?["browseEndpoint"]?["browseId"]?.text ?? "" }
    private static func kind(_ run: JSON?) -> String { run?.all(["pageType"]).first?.text ?? "" }
    private static let dots: Set<String> = [" • ", " & ", ", ", " x "]
    private static let albumKinds: Set<String> = ["Album", "Single", "EP", "Mixtape", "Compilation"]
    private static func isYear(_ text: String) -> Bool { text.count == 4 && text.allSatisfy(\.isNumber) }
    /// A row's own badge, or a card's or a page's: not those of the rows inside it.
    private static func isExplicit(_ row: JSON) -> Bool {
        [row["badges"], row["subtitleBadges"], row["subtitleBadge"]].contains { $0?.all(["iconType"]).contains { $0.text == "MUSIC_EXPLICIT_BADGE" } ?? false }
    }

    /// A line as its words: "Album • Glass Animals • 2020" gives the three, the dots between left out.
    private static func words(_ line: JSON?) -> [String] {
        (line?["runs"]?.array ?? []).compactMap { $0["text"]?.string }.filter { !dots.contains($0) }.compactMap { JSON.string($0).text }
    }

    /// What an album's second line says, after its kind: who it is by and the year.
    private static func albumLine(_ words: [String]) -> (kind: String?, artist: String, year: String?) {
        let kind = words.first.flatMap { albumKinds.contains($0) ? $0 : nil }
        let rest = kind == nil ? words : Array(words.dropFirst())
        return (kind, rest.filter { !isYear($0) }.joined(separator: ", "), rest.first(where: isYear))
    }

    /// The card above the results: an artist, an album, or a song. A video is left out: its length is an edit's, and the song itself
    /// leads the songs below.
    static func top(_ answer: JSON) -> Found.Top? {
        let tab = answer["contents"]?["tabbedSearchResultsRenderer"]?["tabs"]?.array?.first
        let shelves = tab?["tabRenderer"]?["content"]?["sectionListRenderer"]?["contents"]?.array ?? []
        guard let card = shelves.lazy.compactMap({ $0["musicCardShelfRenderer"] }).first, let title = card["title"]?["runs"]?.array?.first,
              let name = title["text"]?.text else { return nil }
        let picture = YouTubeMusicClient.cover(card["thumbnail"])
        let line = card["subtitle"]?["runs"]?.array ?? []
        let said = words(card["subtitle"])
        switch kind(title) {
        case "MUSIC_PAGE_TYPE_ARTIST":
            return .artist(FoundArtist(id: page(title), name: name, picture: picture, audience: said.dropFirst().first))
        case "MUSIC_PAGE_TYPE_ALBUM":
            let (kind, artist, year) = albumLine(said)
            return .album(FoundAlbum(id: page(title), title: name, artist: artist, cover: picture, year: year, kind: kind, explicit: isExplicit(card)))
        default:
            guard said.first == "Song", let video = title["navigationEndpoint"]?["watchEndpoint"]?["videoId"]?.text, isVideo(video) else { return nil }
            let artists = line.filter { page($0).hasPrefix("UC") || page($0).hasPrefix("MPLAUC") }.compactMap { $0["text"]?.text }
            return .song(RemoteTrack(id: video, title: name, artists: artists, album: line.first { page($0).hasPrefix("MPREb_") }?["text"]?.text ?? "",
                                     artURL: picture, durationMs: said.lazy.compactMap(YouTubeMusicClient.milliseconds).first ?? 0,
                                     explicit: isExplicit(card) ? true : nil))
        }
    }

    static func artist(_ item: JSON) -> FoundArtist? {
        guard let row = item["musicResponsiveListItemRenderer"], page(row).hasPrefix("UC"), let name = YouTubeMusicClient.column(row, 0) else { return nil }
        let said = words(.object(["runs": YouTubeMusicClient.runs(row, 1) ?? .array([])]))
        return FoundArtist(id: page(row), name: name, picture: YouTubeMusicClient.cover(row["thumbnail"]), audience: said.first { $0 != "Artist" })
    }

    /// An album as a row of a list (a search) or as a card (an artist's page).
    static func album(_ item: JSON) -> FoundAlbum? {
        if let row = item["musicResponsiveListItemRenderer"] {
            guard page(row).hasPrefix("MPREb_"), let title = YouTubeMusicClient.column(row, 0) else { return nil }
            let (kind, artist, year) = albumLine(words(.object(["runs": YouTubeMusicClient.runs(row, 1) ?? .array([])])))
            return FoundAlbum(id: page(row), title: title, artist: artist, cover: YouTubeMusicClient.cover(row["thumbnail"]), year: year, kind: kind,
                              explicit: isExplicit(row))
        }
        guard let card = item["musicTwoRowItemRenderer"], page(card).hasPrefix("MPREb_"), let title = YouTubeMusicClient.text(card["title"]) else { return nil }
        let (kind, artist, year) = albumLine(words(card["subtitle"]))
        return FoundAlbum(id: page(card), title: title, artist: artist, cover: YouTubeMusicClient.cover(card["thumbnailRenderer"]), year: year, kind: kind,
                          explicit: isExplicit(card))
    }

    static func albumPage(_ answer: JSON, id: String) -> AlbumPage? {
        let columns = answer["contents"]?["twoColumnBrowseResultsRenderer"]
        guard let head = columns?["tabs"]?.array?.first?.all(["musicResponsiveHeaderRenderer"]).first, let title = YouTubeMusicClient.text(head["title"]) else { return nil }
        let by = head["straplineTextOne"]?["runs"]?.array ?? []
        let (kind, _, year) = albumLine(words(head["subtitle"]))
        let artist = by.compactMap { $0["text"]?.string }.joined().trimmingCharacters(in: .whitespaces)
        let album = FoundAlbum(id: id, title: title, artist: artist, cover: YouTubeMusicClient.cover(head["thumbnail"]), year: year, kind: kind,
                               explicit: isExplicit(head))
        let rows = columns?["secondaryContents"]?["sectionListRenderer"]?["contents"]?.array?.lazy.compactMap { $0["musicShelfRenderer"]?["contents"]?.array }.first ?? []
        let songs: [RemoteTrack] = rows.compactMap { item in
            guard var song = YouTubeMusicClient.track(item), isVideo(song.id), let row = item["musicResponsiveListItemRenderer"] else { return nil }
            // A row YouTube greys out can't be played.
            if row["musicItemRendererDisplayPolicy"]?.text == "MUSIC_ITEM_RENDERER_DISPLAY_POLICY_GREY_OUT" { return nil }
            song.artists = artists(of: row).isEmpty ? [artist].filter { !$0.isEmpty } : artists(of: row)
            song.album = title
            song.artURL = album.cover
            return song
        }
        guard !songs.isEmpty else { return nil }
        let about = head["description"]?["musicDescriptionShelfRenderer"]?["description"]
        return AlbumPage(album: album, artistID: by.lazy.map(page).first { $0.hasPrefix("UC") }, songs: songs,
                         length: words(head["secondSubtitle"]).joined(separator: " • ").nilIfEmpty, about: YouTubeMusicClient.text(about))
    }

    static func artistPage(_ answer: JSON, id: String) -> ArtistPage? {
        guard let head = answer["header"]?["musicImmersiveHeaderRenderer"] ?? answer["header"]?["musicVisualHeaderRenderer"],
              let name = YouTubeMusicClient.text(head["title"]) else { return nil }
        let artist = FoundArtist(id: id, name: name, picture: YouTubeMusicClient.cover(head["thumbnail"] ?? head["foregroundThumbnail"]),
                                 audience: YouTubeMusicClient.text(head["monthlyListenerCount"]))
        let sections = answer["contents"]?["singleColumnBrowseResultsRenderer"]?["tabs"]?.array?.first?["tabRenderer"]?["content"]?["sectionListRenderer"]?["contents"]?.array ?? []
        var page = ArtistPage(artist: artist, about: YouTubeMusicClient.text(head["description"]), songs: [], albums: [], singles: [])
        for section in sections {
            if let shelf = section["musicShelfRenderer"], page.songs.isEmpty {
                page.songs = (shelf["contents"]?.array ?? []).compactMap { item in
                    guard var song = YouTubeMusicClient.track(item), isVideo(song.id), let row = item["musicResponsiveListItemRenderer"] else { return nil }
                    song.artists = artists(of: row).isEmpty ? [name] : artists(of: row)
                    song.album = row.all(["runs"]).flatMap { $0.array ?? [] }.first { Self.page($0).hasPrefix("MPREb_") }?["text"]?.text ?? ""
                    return song
                }
            } else if let shelf = section["musicCarouselShelfRenderer"] {
                let title = YouTubeMusicClient.text(shelf["header"]?["musicCarouselShelfBasicHeaderRenderer"]?["title"]) ?? ""
                var found = (shelf["contents"]?.array ?? []).compactMap(album)
                for n in found.indices where found[n].artist.isEmpty { found[n].artist = name }
                if title == "Albums" { page.albums = found } else if title.hasPrefix("Singles") { page.singles = found }
            }
        }
        return page
    }

    /// The artists a row links to, in its second column.
    private static func artists(of row: JSON) -> [String] {
        (YouTubeMusicClient.runs(row, 1)?.array ?? []).filter { page($0).hasPrefix("UC") || page($0).hasPrefix("MPLAUC") }.compactMap { $0["text"]?.text }
    }
}

extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
