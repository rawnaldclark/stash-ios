import Foundation

/// One version of a song that YouTube has (Android's ManualMatch).
public struct SongVersion: Identifiable, Equatable, Sendable {
    public let song: RemoteTrack
    /// From a release. Otherwise a video: a music video, a live cut, somebody's upload.
    public let isSong: Bool
    public var id: String { song.id }

    public init(song: RemoteTrack, isSong: Bool) { self.song = song; self.isSong = isSong }

    /// "Song · Radiohead".
    public var line: String { [isSong ? "Song" : "Video", song.artists.joined(separator: ", ")].filter { !$0.isEmpty }.joined(separator: " · ") }
}

/// The versions as the sheet lists them (Android's versionRows): the one that plays now by itself, and the others in the order they were found.
public struct VersionRows: Equatable, Sendable {
    public struct Row: Identifiable, Equatable, Sendable {
        public let version: SongVersion
        /// How many seconds longer than the song it is; nil when one of the two lengths isn't known.
        public let off: Int?
        /// The other version that is nearest to the song's own length.
        public var isClosest = false
        public var id: String { version.id }
    }

    public let playing: Row?
    /// How far what plays now is from the song's length: the row's, else what the player says.
    public let playingOff: Int?
    public let others: [Row]

    /// [length]: the song's own, in milliseconds. [now] and [nowLength]: the video that plays, and how long the player says that it is.
    public init(_ found: [SongVersion], length: Int, now: String?, nowLength: Int = 0) {
        func off(_ ms: Int) -> Int? { ms > 0 && length > 0 ? Int((Double(ms - length) / 1000).rounded()) : nil }
        let rows = found.map { Row(version: $0, off: off($0.song.durationMs)) }
        playing = now.flatMap { now in rows.first { $0.id == now } }
        playingOff = playing == nil ? off(nowLength) : playing?.off
        var others = rows.filter { $0.id != now }
        // One that is as long as the song is closer than any other, the one that plays included. The closest of far-off ones isn't close.
        if !Self.isSame(playingOff), !others.contains(where: { Self.isSame($0.off) }) {
            let near = others.indices.filter { others[$0].off.map { abs($0) <= 10 } ?? false }
            if let closest = near.min(by: { (abs(others[$0].off ?? 0), $0) < (abs(others[$1].off ?? 0), $1) }) { others[closest].isClosest = true }
        }
        self.others = others
    }

    private static func isSame(_ off: Int?) -> Bool { off.map { abs($0) <= 2 } ?? false }

    /// "Same length", "+3 s".
    public static func words(_ off: Int?) -> String? {
        guard let off else { return nil }
        return isSame(off) ? "Same length" : off > 0 ? "+\(off) s" : "\u{2212}\(-off) s"
    }
}

extension YouTubeSound {
    static let videosFilter = "EgWKAQIQAWoKEAoQAxAJEAQQBQ%3D%3D"

    /// What the search for a song's versions begins with: as one would type it.
    public static func words(for title: String, by artist: String) -> String { [artist, title].map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " ") }

    /// What releases have for these words.
    public func songVersions(_ words: String) async throws -> [SongVersion] {
        Self.songs(try await ask(Self.web, "search", ["query": words, "params": Self.songsFilter])).map { SongVersion(song: $0, isSong: true) }
    }

    /// The songs of the album that [song] is on: none when its name isn't known, or no page is surely that album.
    public func versions(onAlbumOf song: PageSong) async -> [SongVersion] {
        let name = SongMatch.fold(song.album)
        // "Dreamland" also finds "Dreamland (+ Bonus Levels)".
        guard !name.isEmpty, let album = await album(of: song), SongMatch.fold(album.title).hasPrefix(name) || name.hasPrefix(SongMatch.fold(album.title)),
              let page = try? await self.album(album.id) else { return [] }
        return page.songs.map { SongVersion(song: $0, isSong: true) }
    }

    /// The videos, listeners' uploads among them.
    public func videoVersions(_ words: String) async throws -> [SongVersion] {
        Self.songs(try await ask(Self.web, "search", ["query": words, "params": Self.videosFilter]), uploads: true).map { SongVersion(song: $0, isSong: false) }
    }
}

extension SongVersion {
    /// Those of [found] that are a version of the song, each once: their titles have the song's own title in them, word for word. So a live, an acoustic
    /// or a covered one stays, and the artist's other songs go. A title without words to look for keeps them all.
    public static func only(_ found: [SongVersion], of title: String, by artist: String) -> [SongVersion] {
        let wanted = SongMatch.plainTitles(title, artist).map { $0.split(separator: " ") }.filter { !$0.isEmpty }
        let kept = wanted.isEmpty ? found : found.filter { version in
            let words = SongMatch.fold(version.song.title).split(separator: " ")
            return wanted.contains { title in words.indices.contains { words[$0...].starts(with: title) } }
        }
        return once(kept)
    }

    public static func once(_ found: [SongVersion]) -> [SongVersion] {
        var known = Set<String>()
        return found.filter { known.insert($0.id).inserted }
    }
}
