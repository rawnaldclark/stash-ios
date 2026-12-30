import Foundation

/// An album that is saved whole (Android's SavedAlbum): on its service, on its page in Search, or from a link. Songs that only name the same album are none.
public struct SavedAlbum: Identifiable, Equatable, Sendable {
    public let playlist: Playlist
    /// Whom most of its songs name first.
    public let artist: String
    /// Its songs in the album's order, as `Track` ids.
    public let songs: [Int64]
    let titles: Set<String>
    let isExplicit: Bool
    /// Every copy of it that is saved, this one among them.
    public var copies: [Playlist]
    public var id: Int64 { playlist.id }
    /// Every song is on this phone.
    public var isOnPhone: Bool { playlist.count > 0 && playlist.onPhone >= playlist.count }

    /// Whether every word typed is in its name or its artist's.
    public func matches(_ query: String) -> Bool {
        let text = SongMatch.fold(playlist.name + " " + artist)
        return SongMatch.fold(query).split(separator: " ").allSatisfy { text.contains($0) }
    }

    private var name: String { SongMatch.fold(artist.firstArtist) + "|" + SongMatch.fold(playlist.name) }

    /// The same album: by its service's own id, or by its name and artist, with half of the shorter one's songs in the other. Albums can share a name.
    func isCopy(of other: SavedAlbum) -> Bool {
        if let key = playlist.albumKey, key == other.playlist.albumKey { return true }
        return name == other.name && Self.haveHalf(titles, other.titles)
    }

    private static func haveHalf(_ a: Set<String>, _ b: Set<String>) -> Bool { !a.isEmpty && !b.isEmpty && a.intersection(b).count * 2 >= min(a.count, b.count) }

    /// Library › Albums: one card for all copies of an album. While Stash is Offline only those that are here whole.
    public static func cards(_ albums: [SavedAlbum], isOnline: Bool) -> [SavedAlbum] {
        var groups: [[SavedAlbum]] = []
        for album in albums {
            // One may tie two together that didn't know of each other.
            let mine = groups.indices.filter { groups[$0].contains { $0.isCopy(of: album) } }
            guard let first = mine.first else { groups.append([album]); continue }
            for n in mine.dropFirst().reversed() { groups[first] += groups.remove(at: n) }
            groups[first].append(album)
        }
        return groups.compactMap { copies in
            // Never the censored one, then the one that is here, the longest, and the newest.
            func worth(_ a: SavedAlbum) -> [Int64] { [a.isExplicit ? 1 : 0, a.isOnPhone ? 1 : 0, Int64(a.playlist.count), Int64(a.playlist.onPhone), a.id] }
            let shown = copies.filter { !$0.songs.isEmpty && (isOnline || $0.isOnPhone) }
            guard var card = shown.max(by: { worth($0).lexicographicallyPrecedes(worth($1)) }) else { return nil }
            card.copies = copies.map(\.playlist)
            return card
        }
    }

    /// The saved copy of the album that a page of YouTube Music shows.
    public static func saved(_ page: AlbumPage, in albums: [SavedAlbum]) -> SavedAlbum? {
        let key = "youtube:" + page.album.id
        if let same = albums.first(where: { $0.playlist.albumKey == key }) { return same }
        let titles = Set(page.songs.map { SongMatch.titleKey($0.title) }), name = SongMatch.fold(page.album.artist.firstArtist) + "|" + SongMatch.fold(page.album.title)
        return albums.first { $0.name == name && haveHalf($0.titles, titles) }
    }
}

extension Playlist {
    /// A saved album as its service knows it, however it was saved: "spotify:4aaw…".
    var albumKey: String? {
        guard isAlbum else { return nil }
        return ref.hasPrefix("album:") ? String(ref.dropFirst(6)) : service == "youtubeMusic" ? "youtube:" + ref : nil
    }
}

extension AlbumPage {
    /// The album as a link would bring it: that is how Save files it.
    public var link: FoundLink {
        FoundLink(kind: .album, name: album.title, by: album.artist.nilIfEmpty, cover: album.cover, service: "YouTube Music", songs: songs, files: "youtubeMusic", ref: "album:youtube:\(album.id)")
    }
}

extension LibraryStore {
    /// Every album that is saved, each copy by itself.
    public func savedAlbums() throws -> [SavedAlbum] {
        let albums = try playlists().filter(\.isAlbum), blocks = try blocks()
        guard !albums.isEmpty else { return [] }
        var songs: [Int64: [SyncedSong]] = [:]
        for (list, song) in try db.query("""
            SELECT \(Self.songColumns), l.playlist_id FROM playlist_songs l JOIN songs s ON s.id = l.song_id
            WHERE l.playlist_id IN (\(albums.map { String($0.id) }.joined(separator: ","))) ORDER BY l.playlist_id, l.position
            """, [], { ($0.int(11), Self.syncedSong($0)) }) where !blocks.has(song.song) { songs[list, default: []].append(song) }
        return albums.map { album in
            let songs = songs[album.id] ?? [], names = Dictionary(grouping: songs.map { $0.song.artists.joined(separator: ", ").firstArtist }.filter { !$0.isEmpty }) { $0 }
            let artist = names.min { ($1.value.count, $0.key) < ($0.value.count, $1.key) }?.key ?? ""
            return SavedAlbum(playlist: album, artist: artist, songs: songs.map { $0.trackID ?? -$0.id }, titles: Set(songs.map { SongMatch.titleKey($0.song.title) }),
                              isExplicit: songs.contains { $0.song.explicit == true }, copies: [album])
        }
    }

    /// Takes an album out of the library. One from an account is only put aside, and its next sync leaves it so while it is still saved there.
    public func forget(_ albums: [Playlist]) throws {
        try db.transaction {
            for album in albums {
                if album.isOwn { try db.run("DELETE FROM playlists WHERE id = ?", [.int(album.id)]) } else {
                    try db.run("UPDATE playlists SET is_gone = \(Self.putAside), is_on = 0 WHERE id = ?", [.int(album.id)])
                }
            }
        }
    }

    /// The listener took it out of Stash: listed again, it stays away.
    static let putAside = 3
}

extension Syncer {
    public func savedAlbums() throws -> [SavedAlbum] { try store.savedAlbums() }
    public func forget(_ albums: [Playlist]) throws { try store.forget(albums) }
}

// MARK: Spotify's

extension SpotifyClient {
    static let albumRef = "album:spotify:"

    /// The albums, singles and EPs in the library, the newest first: an order that holds while the listener plays. Spotify may refuse it; then in its own.
    public func albums() async throws -> Remote<RemotePlaylist> {
        do { return try await albums(by: "Recently Added") } catch ServiceProblem.unreadable { return try await albums(by: nil) }
    }

    private func albums(by order: String?) async throws -> Remote<RemotePlaylist> {
        try await walk(size: 50) { offset, size in
            let v: [String: Any] = ["filters": ["Albums"], "order": order ?? NSNull(), "textFilter": "", "features": ["LIKED_SONGS", "YOUR_EPISODES"], "limit": size, "offset": offset]
            return Self.albumsPage(try await self.query(.libraryV3, variables: Self.variables(v)))
        }
    }

    func tracks(ofAlbum id: String) async throws -> Remote<RemoteTrack> {
        let read = try await walk(size: 50) { offset, size in
            Self.albumTracks(try await self.query(.getAlbum, variables: Self.variables(["uri": "spotify:album:\(id)", "locale": "", "offset": offset, "limit": size])))
        }
        if read.items.isEmpty { throw ServiceProblem.unreadable }
        return read
    }

    static func albumsPage(_ json: JSON) -> Page<RemotePlaylist>? {
        let list = json["data"]?["me"]?["libraryV3"]
        guard let items = list?["items"]?.array else { return nil }
        var page = Page<RemotePlaylist>(items: [], raw: items.count, total: list?["totalCount"]?.number.map { Int($0) } ?? 0, isDamaged: hasErrors(json))
        for item in items {
            let data = item["item"]?["data"], uri = data?["uri"]?.text ?? item["item"]?["_uri"]?.text
            guard let data, let uri, uri.hasPrefix("spotify:album:") else { page.isDamaged = true; continue }
            // One that Spotify no longer has.
            guard data["__typename"]?.text == "Album", let name = data["name"]?.text else { page.isUnsure = true; continue }
            // It isn't out yet: Spotify's own player has no songs of it either.
            if let out = data["preReleaseEndDateTime"]?["isoString"]?.text, out > Date().ISO8601Format() { continue }
            // Saved anew, it has another date.
            page.items.append(RemotePlaylist(id: albumRef + uri.dropFirst(14), name: name, artURL: largest(data["coverArt"]?["sources"]), revision: item["addedAt"]?["isoString"]?.text ?? "album"))
        }
        return page
    }

    static func albumTracks(_ json: JSON) -> Page<RemoteTrack>? {
        let album = json["data"]?["albumUnion"], list = album?["tracksV2"]
        guard let album, album["__typename"]?.text == "Album", let items = list?["items"]?.array else { return nil }
        let name = album["name"]?.text ?? "", cover = largest(album["coverArt"]?["sources"])
        var page = Page<RemoteTrack>(items: [], raw: items.count, total: list?["totalCount"]?.number.map { Int($0) }, isDamaged: hasErrors(json))
        for item in items {
            guard let row = item["track"], var song = track(row, uri: row["uri"]?.text) else { page.isDamaged = true; continue }
            (song.album, song.artURL) = (name, cover)
            page.items.append(song)
        }
        return page
    }
}
