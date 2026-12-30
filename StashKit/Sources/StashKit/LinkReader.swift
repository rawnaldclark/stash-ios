import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// What a link has: a playlist, an album or a song, and what it becomes in the library (Android's LinkPreview).
public struct FoundLink: Equatable, Sendable {
    public var kind: MusicLink.Kind
    public var name: String
    /// Who made the playlist, or whose album or song it is.
    public var by: String?
    public var cover: String?
    /// "Spotify", "YouTube Music", "Deezer" or "ListenBrainz". Empty for a playlist file.
    public var service: String
    public var songs: [RemoteTrack]
    /// Only the first songs could be read.
    public var isPartial = false
    /// A song's: the list it was opened from.
    public var list: MusicLink?
    /// Where its songs are filed in the library, and by which name the playlist is known there.
    let files, ref: String

    public var durationMs: Int { songs.reduce(0) { $0 + $1.durationMs } }
    static let songsRef = "link:songs", songsName = "Songs from links"
}

public enum LinkTrouble: Error, Equatable, Sendable {
    case notMusic, cantOpen, isPrivate, empty
    /// A playlist file's: it couldn't be opened, it names no song, or it is a list of links.
    case cantOpenFile, fileSaysNothing, fileHasLinks

    public var text: String {
        switch self {
        case .notMusic: "That link isn't a playlist, an album or a song."
        case .cantOpen: "Couldn't open this link. Check your connection and try again."
        case .isPrivate: "Couldn't open this playlist. It may be private."
        case .empty: "There are no songs here to add."
        case .cantOpenFile: "Couldn't open this file."
        case .fileSaysNothing: "Nothing in this file we could read"
        case .fileHasLinks: "This file is a list of links. Add them one at a time with + › Add from a link."
        }
    }
    /// Another try may do better.
    public var isPassing: Bool { self == .cantOpen || self == .cantOpenFile }
}

/// Reads what a link has (Android's LinkImporter, SpotifyEmbedClient and DeezerLinkClient). Nothing needs an account: Spotify's embed pages, YouTube Music's own pages, Deezer's
/// open catalogue and ListenBrainz's playlists are there for everybody. Only a Spotify playlist of more than a hundred songs needs a Spotify account to be read whole.
public struct LinkReader: Sendable {
    /// Asks one of the services: a page, or nothing there.
    enum Answer: Error { case missing, away }

    let send: Send
    let youTube: YouTubeSound
    /// A Spotify playlist as the listener's own account reads it; nil without one.
    let spotify: @Sendable (String) async -> Remote<RemoteTrack>?
    /// The listener's ListenBrainz token: their own private playlists open with it.
    let token: @Sendable () async -> String?
    let sleep: @Sendable (Double) async throws -> Void

    public init(send: @escaping Send, youTube: YouTubeSound, spotify: @escaping @Sendable (String) async -> Remote<RemoteTrack>? = { _ in nil }, token: @escaping @Sendable () async -> String? = { nil },
                sleep: @escaping @Sendable (Double) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }) {
        (self.send, self.youTube, self.spotify, self.token, self.sleep) = (send, youTube, spotify, token, sleep)
    }

    /// Throws a `LinkTrouble`, or a `CancellationError`.
    public func read(_ link: MusicLink) async throws -> FoundLink {
        let found: FoundLink
        do { found = try await open(link) } catch {
            try Task.checkCancellation()
            throw error as? LinkTrouble ?? .cantOpen
        }
        guard !found.songs.isEmpty else { throw LinkTrouble.empty }
        return found
    }

    private func open(_ link: MusicLink) async throws -> FoundLink {
        switch link {
        case .spotify(.playlist, let id): return try await spotifyPlaylist(id)
        case .spotify(let kind, let id):
            guard let page = await embedded(kind, id) else { throw LinkTrouble.cantOpen }
            return FoundLink(kind: kind, name: page.name, by: kind == .song ? page.songs.first?.artists.joined(separator: ", ") : page.by, cover: page.cover, service: "Spotify", songs: page.songs,
                             files: "spotify", ref: kind == .song ? FoundLink.songsRef : "album:spotify:\(id)")
        case .spotifyShort(let address): return try await follow(address, to: ["open.spotify.com"]) { if case .spotify = $0 { true } else { false } }
        case .deezerShort(let address): return try await follow(address, to: ["www.deezer.com", "deezer.com"]) { if case .deezer = $0 { true } else { false } }
        case .deezer(let kind, let id): return try await deezer(kind, id)
        case .youTubePlaylist(let id): return try await youTubePlaylist(id)
        case .youTubeAlbum(let id): return try await youTubeAlbum(id)
        case .youTubeSong(let id, let list):
            guard let song = try await youTube.song(id) else { throw LinkTrouble.cantOpen }
            return FoundLink(kind: .song, name: song.title, by: song.artists.joined(separator: ", "), cover: song.artURL, service: "YouTube Music", songs: [song], list: list.map { .youTubePlaylist($0) },
                             files: "youtubeMusic", ref: FoundLink.songsRef)
        case .stashNamed(let song): return Self.found(song)
        case .stashSong(let id):
            guard case .came(let data) = await StashSite(send: send).ask("/v1/tracks/\(id)"), let song = JSON(data)?["track"].flatMap(SharedSong.init) else { throw LinkTrouble.cantOpen }
            return Self.found(song)
        // It has a page of its own, where it can be followed.
        case .stashMix: throw LinkTrouble.notMusic
        case .listenBrainz(let id):
            do {
                let list = try await ListenBrainz(send: send).playlist(id, with: await token())
                return FoundLink(kind: .playlist, name: list.name, by: list.by, service: "ListenBrainz", songs: list.songs, files: "listenbrainz", ref: "link:listenbrainz:\(id)")
            } catch Answer.missing { throw LinkTrouble.isPrivate }
        }
    }

    private static func found(_ song: SharedSong) -> FoundLink {
        let (service, track) = song.filed
        return FoundLink(kind: .song, name: song.title, by: song.artist, cover: track.artURL, service: "Stash", songs: [track], files: service, ref: FoundLink.songsRef)
    }

    /// Where a short link leads: the address it lands on, or the first link in the page there.
    private func follow(_ address: String, to hosts: [String], _ isIt: (MusicLink) -> Bool) async throws -> FoundLink {
        guard let url = URL(string: address) else { throw LinkTrouble.notMusic }
        let (data, response) = try await send(Self.request(url))
        if let landed = response.url?.absoluteString, let link = MusicLink(landed), isIt(link) { return try await open(link) }
        let page = String(decoding: data.prefix(200_000), as: UTF8.self)
        for host in hosts {
            var rest = page[...]
            while let start = rest.range(of: "https://\(host)/") {
                let named = "https://\(host)/" + rest[start.upperBound...].prefix { $0.isASCII && ($0.isLetter || $0.isNumber || "/_-".contains($0)) }
                if let link = MusicLink(named), isIt(link) { return try await open(link) }
                rest = rest[start.upperBound...]
            }
        }
        throw LinkTrouble.notMusic
    }

    static func request(_ url: URL) -> URLRequest {
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.setValue(browser, forHTTPHeaderField: "User-Agent")
        request.setValue("en", forHTTPHeaderField: "Accept-Language")
        return request
    }
    private static let browser = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.5 Mobile/15E148 Safari/604.1"

    // MARK: Spotify

    struct Embedded: Equatable {
        var name: String, by, cover: String?
        var songs: [RemoteTrack]
    }
    /// As many of a playlist's songs as its embed page has.
    static let embedded = 100

    private func spotifyPlaylist(_ id: String) async throws -> FoundLink {
        let page = await embedded(.playlist, id)
        var songs = page?.songs ?? [], isPartial = songs.count >= Self.embedded
        if page == nil || isPartial, let whole = await spotify(id), !whole.items.isEmpty, whole.items.count >= songs.count { (songs, isPartial) = (whole.items, !whole.isComplete) }
        guard page != nil || !songs.isEmpty else { throw LinkTrouble.isPrivate }
        return FoundLink(kind: .playlist, name: page?.name ?? "Spotify playlist", by: page?.by, cover: page?.cover, service: "Spotify", songs: songs, isPartial: isPartial, files: "spotify", ref: "link:spotify:\(id)")
    }

    private func embedded(_ kind: MusicLink.Kind, _ id: String) async -> Embedded? {
        guard let url = URL(string: "https://open.spotify.com/embed/\(kind == .song ? "track" : kind.rawValue)/\(id)"), let (data, response) = try? await send(Self.request(url)),
              response.statusCode == 200 else { return nil }
        return Self.embedded(String(decoding: data, as: UTF8.self))
    }

    /// What an embed page carries for its own player.
    static func embedded(_ page: String) -> Embedded? {
        guard let tag = page.range(of: "<script id=\"__NEXT_DATA__\""), let start = page.range(of: ">", range: tag.upperBound..<page.endIndex),
              let end = page.range(of: "</script>", range: start.upperBound..<page.endIndex),
              let it = JSON(Data(page[start.upperBound..<end.lowerBound].utf8))?["props"]?["pageProps"]?["state"]?["data"]?["entity"],
              let type = it["type"]?.text, let name = clean(it["name"]) ?? clean(it["title"]) else { return nil }
        let cover = (it["coverArt"]?["sources"]?.array ?? []).max { ($0["width"]?.number ?? 0) < ($1["width"]?.number ?? 0) }?["url"]?.text
            ?? (it["visualIdentity"]?["image"]?.array ?? []).max { ($0["maxWidth"]?.number ?? 0) < ($1["maxWidth"]?.number ?? 0) }?["url"]?.text
        func song(_ item: JSON, _ title: String?, _ artists: [String]) -> RemoteTrack? {
            guard let title, !artists.isEmpty else { return nil }
            // One without an id is a file of the playlist's owner: known by its words.
            let id = item["uri"]?.text.flatMap { $0.hasPrefix("spotify:track:") ? String($0.dropFirst(14)) : nil } ?? words(title, artists)
            return RemoteTrack(id: id, title: title, artists: artists, album: type == "album" ? name : "", artURL: type == "playlist" ? nil : cover, durationMs: Int(item["duration"]?.number ?? 0),
                               explicit: item["isExplicit"].flatMap { if case .bool(let yes) = $0 { yes } else { nil } })
        }
        if type == "track" { return Embedded(name: name, by: nil, cover: cover, songs: [song(it, name, (it["artists"]?.array ?? []).compactMap { clean($0["name"]) })].compactMap { $0 }) }
        return Embedded(name: name, by: clean(it["subtitle"]), cover: cover, songs: (it["trackList"]?.array ?? []).compactMap { item in
            // A playlist can hold podcasts too.
            guard item["entityType"]?.text ?? "track" == "track" else { return nil }
            return song(item, clean(item["title"]), clean(item["subtitle"])?.components(separatedBy: ", ").filter { !$0.isEmpty } ?? [])
        })
    }
    /// The page has no-break spaces between artists.
    private static func clean(_ value: JSON?) -> String? { value?.string?.replacingOccurrences(of: "\u{A0}", with: " ").trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty }

    /// The name of a song that has none of its own at a service.
    static func words(_ title: String, _ artists: [String]) -> String { "\(SongMatch.fold(artists.joined(separator: " ")))/\(SongMatch.fold(title))" }

    // MARK: YouTube Music

    private func youTubePlaylist(_ id: String) async throws -> FoundLink {
        // An album's own playlist is that album.
        if id.hasPrefix("OLAK5uy_"), let album = try? await youTube.album(ofPlaylist: id) { return try await youTubeAlbum(album) }
        guard let (page, isWhole) = try? await youTube.playlist(id, most: 100) else {
            try Task.checkCancellation()
            throw LinkTrouble.isPrivate
        }
        return FoundLink(kind: .playlist, name: page.album.title, by: page.album.artist.nilIfEmpty, cover: page.album.cover, service: "YouTube Music", songs: page.songs, isPartial: !isWhole, files: "youtubeMusic",
                         ref: "link:youtube:\(id)")
    }

    private func youTubeAlbum(_ id: String) async throws -> FoundLink {
        var page = try await youTube.album(id)
        page.album.id = id
        return page.link
    }

    // MARK: Deezer

    private func deezer(_ kind: MusicLink.Kind, _ id: String) async throws -> FoundLink {
        do {
            let head = try await deezer("\(kind == .song ? "track" : kind.rawValue)/\(id)")
            func found(_ name: String, _ by: String?, _ cover: String?, _ songs: [RemoteTrack], whole: Bool = true, ref: String) -> FoundLink {
                FoundLink(kind: kind, name: name, by: by, cover: cover, service: "Deezer", songs: songs, isPartial: !whole, files: "deezer", ref: ref)
            }
            if kind == .song {
                guard let song = Self.deezerSong(head) else { throw Answer.missing }
                return found(song.title, song.artists.joined(separator: ", "), song.artURL, [song], ref: FoundLink.songsRef)
            }
            var rows: [JSON] = [], read = 0, isWhole = true
            while true {
                let page: JSON
                do { page = try await deezer("\(kind.rawValue)/\(id)/tracks?limit=100&index=\(read)") } catch {
                    if read == 0 { throw Answer.away }
                    isWhole = false
                    break
                }
                let some = page["data"]?.array ?? []
                rows += some
                read += some.count
                if some.isEmpty { break }
                if let total = page["total"]?.number { if read >= Int(total) { break } } else if page["next"]?.text == nil { break }
                // More than Deezer lets a playlist grow to.
                if read >= 10_000 { isWhole = false; break }
            }
            if kind == .album {
                guard let name = head["title"]?.text else { throw Answer.missing }
                let cover = Self.picture(head, "cover")
                return found(name, head["artist"]?["name"]?.text, cover, rows.compactMap { Self.deezerSong($0, album: name, cover: cover) }, whole: isWhole, ref: "album:deezer:\(id)")
            }
            return found(head["title"]?.text ?? "Deezer playlist", head["creator"]?["name"]?.text, Self.picture(head, "picture"), rows.compactMap { Self.deezerSong($0) }, whole: isWhole, ref: "link:deezer:\(id)")
        } catch Answer.missing { throw kind == .playlist ? LinkTrouble.isPrivate : .cantOpen }
    }

    /// Deezer answers everything with a good status, a refusal too; it is asked again when it says that it is asked too often.
    private func deezer(_ path: String) async throws -> JSON {
        for attempt in 0..<4 {
            if attempt > 0 { try await sleep(1.5 * Double(attempt)) }
            guard let (data, response) = try? await send(URLRequest(url: URL(string: "https://api.deezer.com/" + path)!, timeoutInterval: 20)), response.statusCode == 200, let answer = JSON(data) else {
                try Task.checkCancellation()
                throw Answer.away
            }
            guard let error = answer["error"], error["code"] != nil else { return answer }
            // "Quota limit exceeded", "Service busy".
            guard [4, 700].contains(error["code"]?.number) else { throw Answer.missing }
        }
        throw Answer.away
    }

    private static func deezerSong(_ row: JSON, album: String? = nil, cover: String? = nil) -> RemoteTrack? {
        guard let id = row["id"]?.number, let title = row["title"]?.text else { return nil }
        // Alone it names everyone on it; in a list its main artist.
        let everyone = (row["contributors"]?.array ?? []).compactMap { $0["name"]?.text }.unique(\.self), artists = everyone.isEmpty ? [row["artist"]?["name"]?.text].compactMap { $0 } : everyone
        guard !artists.isEmpty else { return nil }
        return RemoteTrack(id: String(Int64(id)), title: title, artists: artists, album: album ?? row["album"]?["title"]?.text ?? "", artURL: cover ?? row["album"].flatMap { picture($0, "cover") },
                           durationMs: Int(row["duration"]?.number ?? 0) * 1000, explicit: row["explicit_lyrics"].flatMap { if case .bool(let yes) = $0 { yes } else { nil } })
    }
    private static func picture(_ of: JSON, _ name: String) -> String? { [of["\(name)_xl"]?.text, of["\(name)_big"]?.text].compactMap { $0 }.first { $0.hasPrefix("https://") } }
}

extension YouTubeSound {
    /// One song by its video; nil when YouTube Music doesn't show it.
    func song(_ video: String) async throws -> RemoteTrack? { Self.queue(try await ask(Self.web, "next", ["videoId": video])).compactMap(Self.queued).first.flatMap { $0.id == video ? $0 : nil } }

    /// The album that an album's own playlist is of: each of its songs names it.
    func album(ofPlaylist id: String) async throws -> String? { try await ask(Self.web, "browse", ["browseId": "VL" + id]).all(["browseId"]).compactMap(\.text).first { $0.hasPrefix("MPREb_") } }
}
