import Foundation

/// A song as a menu's "View Artist" and "View Album" see it: what finding those pages needs (Android's MusicPageQuery).
public struct PageSong: Hashable, Sendable {
    public var title, artist, album: String
    /// Its YouTube Music video, when that is known: the song itself then says which of two acts with one name made it.
    public var video: String?

    public init(_ title: String, by artist: String, album: String = "", video: String? = nil) {
        self.title = title; self.artist = artist; self.album = album; self.video = video
    }
    public init(_ song: RemoteTrack) { self.init(song.title, by: song.artists.joined(separator: ", "), album: song.album, video: song.id) }

    /// The first act of its credit: whose page opens.
    public var act: String {
        let name = artist.firstArtist.trimmingCharacters(in: .whitespacesAndNewlines)
        return name == "Unknown artist" ? "" : name
    }
    /// A song without its album's name still has one to find, from its title and artist, but only while [looksUp].
    public func hasAlbum(looksUp: Bool) -> Bool { !album.isEmpty || looksUp && !title.isEmpty && !act.isEmpty }
}

/// Finding a song's artist or album (Android's MusicPageFinder and YTMusicApiClient). Nil when there is none that is surely it: no page
/// is better than another act's.
extension YouTubeSound {
    public func artist(of song: PageSong) async -> FoundArtist? {
        let name = song.act
        guard !name.isEmpty else { return nil }
        // The song's own artist first: two acts can share a name.
        var video = song.video
        if video == nil, !song.title.isEmpty { video = try? await self.song(name, song.title)?.id }
        if let video, let own = Self.named(name, in: await credits(of: video)?.artists ?? [], loosely: false) { return own }
        guard let answer = try? await ask(Self.web, "search", ["query": name, "params": Self.artistsFilter]) else { return nil }
        return Self.named(name, in: Self.rows(answer).compactMap(Self.artist), loosely: true)
    }

    public func album(of song: PageSong) async -> FoundAlbum? {
        let title = song.album.trimmingCharacters(in: .whitespacesAndNewlines), name = song.act
        guard !title.isEmpty else { return name.isEmpty || song.title.isEmpty ? nil : await unnamedAlbum(of: song, by: name) }
        let query = "\(title) \(song.artist)".trimmingCharacters(in: .whitespaces)
        async let plain = try? ask(Self.web, "search", ["query": query])
        async let rows = try? ask(Self.web, "search", ["query": query, "params": Self.albumsFilter])
        let top: FoundAlbum? = if case .album(let a) = await plain.flatMap(Self.top) { a } else { nil }
        return Self.pick(title, by: song.artist, top: top, from: Self.rows(await rows).compactMap(Self.album))
    }

    /// Of the album on top of a search and those below it, the one that is [title] by [artist].
    static func pick(_ title: String, by artist: String, top: FoundAlbum?, from below: [FoundAlbum]) -> FoundAlbum? {
        func isTheirs(_ a: FoundAlbum) -> Bool {
            let (theirs, ours) = (SongMatch.fold(a.artist), SongMatch.fold(artist))
            return !theirs.isEmpty && !ours.isEmpty && (theirs.contains(ours) || ours.contains(theirs))
        }
        func isNamed(_ a: FoundAlbum, _ name: String) -> Bool { SongMatch.fold(a.title) == SongMatch.fold(name) }
        if let top, isTheirs(top) {
            // An album named after its first single: the single is often on top. The album opens when there is one.
            guard top.kind == "Single" else { return top }
            return below.first { $0.kind != "Single" && isNamed($0, top.title) && isTheirs($0) } ?? top
        }
        // Asked with a filter, YouTube always has an album to offer: another act's counts only under the very same name.
        return below.first { isTheirs($0) && isNamed($0, title) } ?? below.first(where: isTheirs) ?? below.first { isNamed($0, title) }
    }

    /// The album of a song that came without its name: the one its own video names, or the one of the same song in the catalogue.
    private func unnamedAlbum(of song: PageSong, by name: String) async -> FoundAlbum? {
        if let video = song.video, let album = await credits(of: video)?.album { return album }
        guard let match = try? await self.song(name, song.title), match.id != song.video else { return nil }
        return await credits(of: match.id)?.album
    }

    /// Who a video credits, and its album, each with its page: what YouTube Music itself links to from the song. A plain upload names no page.
    private func credits(of video: String) async -> (artists: [FoundArtist], album: FoundAlbum?)? {
        guard let answer = try? await ask(Self.web, "next", ["videoId": video]) else { return nil }
        return Self.credits(answer, of: video)
    }

    static func credits(_ answer: JSON, of video: String) -> (artists: [FoundArtist], album: FoundAlbum?)? {
        guard let item = queue(answer).first, let song = queued(item), song.id == video, let row = queueRow(item) else { return nil }
        let links = (row["longBylineText"]?["runs"]?.array ?? []).compactMap { run in run["text"]?.text.map { (id: page(run), name: $0) } }
        let artists = links.filter { $0.id.hasPrefix("UC") }.map { FoundArtist(id: $0.id, name: $0.name) }
        let album = links.first { $0.id.hasPrefix("MPREb_") }.map { FoundAlbum(id: $0.id, title: $0.name, artist: song.artists.joined(separator: ", "), cover: song.artURL) }
        return (artists, album)
    }

    /// The first of [found] called [name], or one of the names in it. [loosely]: else one whose name has it inside, or the other way round.
    static func named(_ name: String, in found: [FoundArtist], loosely: Bool) -> FoundArtist? {
        let keys = found.map { SongMatch.fold($0.name) }
        let wanted = ([name] + name.replacingOccurrences(of: #"\s*(?:[,;&/]|\s(?:x|feat\.?|ft\.?|featuring|with|and)\s)\s*"#, with: "\u{1}", options: [.regularExpression, .caseInsensitive]).components(separatedBy: "\u{1}"))
            .map(SongMatch.fold).filter { !$0.isEmpty }.unique(\.self)
        for name in wanted { if let n = keys.firstIndex(of: name) { return found[n] } }
        guard loosely else { return nil }
        for name in wanted where name.count >= 3 {
            if let n = keys.firstIndex(where: { $0.count >= 3 && ($0.contains(name) || name.contains($0)) }) { return found[n] }
        }
        return nil
    }
}

extension Sequence where Element == Track {
    /// The library's own page of a song's artist: every song that act is credited on first.
    public func page(ofArtist song: PageSong) -> SongGroup? {
        let act = fold(song.act)
        guard !act.isEmpty else { return nil }
        let theirs = filter { fold($0.artist.firstArtist) == act }
        guard let first = theirs.first(where: { fold($0.artist) == act }) ?? theirs.first else { return nil }
        return SongGroup(id: act, name: first.artist.firstArtist, artist: nil, tracks: theirs)
    }

    /// The library's own page of a song's album.
    public func page(ofAlbum song: PageSong) -> SongGroup? {
        let (title, act) = (fold(song.album), fold(song.act))
        guard !title.isEmpty else { return nil }
        let songs = filter { fold($0.album) == title && fold($0.artist.firstArtist) == act }
        return songs.first.map { SongGroup(id: title + "\u{1}" + act, name: $0.album, artist: $0.artist.firstArtist, tracks: songs) }
    }
}
