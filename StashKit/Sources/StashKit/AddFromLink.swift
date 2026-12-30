import Foundation

/// What adding a link did: the playlist it is in, and how many songs that gained.
public struct LinkAdded: Equatable, Sendable {
    public let playlist: Int64
    public let songs: Int
}

/// Brings what a link has into the library, once and as it is now (Android's LinkImporter): a playlist or an album becomes one of the listener's own playlists, and songs that
/// come one by one go into one called "Songs from links". Added again, it gains only what it lacks. Nothing is ever taken away.
extension LibraryStore {
    /// Where a playlist file's songs go: the first of its name, and of its name with a number, that is free or has this list already. Two files that share only a name, as all of VLC's
    /// do, never become one.
    private func place(of link: FoundLink) throws -> (ref: String, playlist: Int64?) {
        for n in 1...100 {
            let ref = n == 1 ? link.ref : "\(link.ref) \(n)"
            guard let here = try db.query("SELECT id FROM playlists WHERE service = ? AND ref = ?", [.text(Playlist.ownService), .text(ref)], { $0.int(0) }).first else { return (ref, nil) }
            // Half of the shorter one's songs have to be in the other: a newer export that grew still finds its own, and an empty one takes them.
            let songs = try songs(in: here)
            var known = SongsHere([])
            for (n, song) in songs.enumerated() { known.add(Track(id: Int64(n), title: song.song.title, artist: song.song.artists.joined(separator: ", "), album: "", durationMs: song.song.durationMs, fileName: "", addedAt: Date())) }
            if Set(link.songs.compactMap(known.find)).count * 2 >= min(songs.count, link.songs.count) { return (ref, here) }
        }
        return ("\(link.ref) \(UUID().uuidString)", nil)
    }

    /// The playlist this link became already; an album also where another service's link brought it.
    func playlist(of link: FoundLink) throws -> Int64? {
        if link.isFile { return try place(of: link).playlist }
        if let same = try db.query("SELECT id FROM playlists WHERE service = ? AND ref = ?", [.text(Playlist.ownService), .text(link.ref)], { $0.int(0) }).first { return same }
        guard link.kind == .album else { return nil }
        // An album is by whom most of its songs name first.
        func act(_ songs: [RemoteTrack]) -> String {
            let names = Dictionary(grouping: songs.map { SongMatch.fold($0.artists.joined(separator: ", ").firstArtist) }) { $0 }
            return names.max { ($0.value.count, $1.key) < ($1.value.count, $0.key) }?.key ?? ""
        }
        let mine = Set(link.songs.map { SongMatch.titleKey($0.title) }), by = act(link.songs)
        for (id, name) in try db.query("SELECT id, name FROM playlists WHERE service = ? AND ref LIKE 'album:%' ORDER BY id", [.text(Playlist.ownService)], { ($0.int(0), $0.text(1) ?? "") })
        where SongMatch.fold(name) == SongMatch.fold(link.name) {
            // Two albums can share a name: half of the shorter one's songs have to be in the other.
            let there = try songs(in: id).map(\.song), theirs = Set(there.map { SongMatch.titleKey($0.title) })
            if act(there) == by, !theirs.isEmpty, mine.intersection(theirs).count * 2 >= min(mine.count, theirs.count) { return id }
        }
        return nil
    }

    func add(_ link: FoundLink, at date: Date) throws -> LinkAdded {
        // An album that is here already is that album: never a second copy.
        let (ref, before) = link.isFile ? try place(of: link) : (link.ref, try playlist(of: link))
        if link.kind == .album, let before { return LinkAdded(playlist: before, songs: 0) }
        var known = SongsHere(try tracks())
        for song in try streams() { known.add(song) }
        let blocks = try blocks()
        return try db.transaction {
            let playlist: Int64
            if let before { playlist = before } else {
                let at = Database.Value.real(date.timeIntervalSince1970), name = link.kind == .song ? FoundLink.songsName : String(link.name.prefix(Playlist.longestName))
                try db.run("INSERT INTO playlists (service, ref, name, kind, art_url, added_at, synced_at) VALUES (?, ?, ?, 'playlist', ?, ?, ?)",
                           [.text(Playlist.ownService), .text(ref), .text(name), link.kind == .song ? .null : link.cover.map { .text($0) } ?? .null, at, at])
                playlist = db.lastInsertedID
            }
            // A song stands there once, whichever service it came from.
            var there = Set(try db.query("SELECT COALESCE(s.track_id, -s.id) FROM playlist_songs p JOIN songs s ON s.id = p.song_id WHERE p.playlist_id = ?", [.int(playlist)]) { $0.int(0) })
            var new: [Int64] = []
            for song in link.songs where !blocks.has(song) {
                let row: Int64, (service, song) = link.filed(song)
                if let same = try db.query("SELECT COALESCE(track_id, -id) FROM songs WHERE service = ? AND ref = ?", [.text(service), .text(song.id)], { $0.int(0) }).first ?? known.find(song) {
                    row = same
                } else {
                    row = -(try file(song, of: service))
                    known.add(Track(id: row, title: song.title, artist: song.artists.joined(separator: ", "), album: song.album, durationMs: song.durationMs, fileName: "", addedAt: date))
                }
                if there.insert(row).inserted { new.append(row) }
            }
            try add(new, to: playlist, at: .real(date.timeIntervalSince1970))
            return LinkAdded(playlist: playlist, songs: new.count)
        }
    }
}

extension FoundLink {
    /// Not "file", which is what an audio file on this phone is filed under.
    static let fileSongs = "list"
    var isFile: Bool { files == Self.fileSongs }

    /// A file may know a song's Spotify track. Then it is that service's song, here as everywhere.
    func filed(_ song: RemoteTrack) -> (service: String, song: RemoteTrack) {
        guard isFile, song.id.hasPrefix("spotify:") else { return (files, song) }
        var song = song
        song.id = String(song.id.dropFirst(8))
        return ("spotify", song)
    }
}

extension Syncer {
    public func playlist(of link: FoundLink) throws -> Int64? { try store.playlist(of: link) }
    public func add(_ link: FoundLink) throws -> LinkAdded { try store.add(link, at: now()) }
}
