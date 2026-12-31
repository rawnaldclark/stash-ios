import Foundation

/// What came of making or changing a playlist on YouTube Music.
public enum PlaylistEdit: Equatable, Sendable {
    case done(String)
    /// YouTube doesn't take what was sent, and wouldn't the next time: one deleted or private video among many is enough.
    case refused
    /// Anything else, from no connection to trouble at YouTube. It says nothing about what was sent.
    case failed
}

/// Makes playlists in somebody's YouTube Music library.
public protocol PlaylistMaker: Sendable {
    /// A private playlist with these videos, in this order.
    func make(_ name: String, with videos: [String]) async -> PlaylistEdit
    /// Puts them at its end. One that is in it already is passed over.
    func add(_ videos: [String], to playlist: String) async -> PlaylistEdit
}

extension YouTubeMusicClient: PlaylistMaker {
    public func make(_ name: String, with videos: [String]) async -> PlaylistEdit {
        var fields: [String: Any] = ["title": name, "description": "Exported from Stash", "privacyStatus": "PRIVATE"]
        // An empty one is asked for without a list.
        if !videos.isEmpty { fields["videoIds"] = videos }
        return await edit("playlist/create", fields) { $0["playlistId"]?.text }
    }

    public func add(_ videos: [String], to playlist: String) async -> PlaylistEdit {
        guard !videos.isEmpty else { return .done(playlist) }
        let actions = videos.map { ["action": "ACTION_ADD_VIDEO", "addedVideoId": $0, "dedupeOption": "DEDUPE_OPTION_SKIP"] }
        return await edit("browse/edit_playlist", ["playlistId": Self.plain(playlist), "actions": actions]) { $0["status"]?.text == "STATUS_SUCCEEDED" ? playlist : nil }
    }

    /// Never tried again by itself: what seemed to fail may have been done.
    private func edit(_ action: String, _ fields: [String: Any], _ playlist: (JSON) -> String?) async -> PlaylistEdit {
        do { return try await post(action, fields).map(playlist).map { .done($0) } ?? .failed } catch { return error as? ServiceProblem == .refused(400) ? .refused : .failed }
    }

    /// A playlist's id without the two letters that its page has in front.
    static func plain(_ playlist: String) -> String { playlist.hasPrefix("VL") ? String(playlist.dropFirst(2)) : playlist }
}

private extension JSON {
    func map<T>(_ work: (JSON) -> T?) -> T? { work(self) }
}

/// Puts a playlist of Stash into the listener's own YouTube Music, as a private playlist of the same name (Android's YouTubeMusicPlaylistExport). A song that is known by its video keeps that
/// one; any other is looked for signed out, by the rule the downloads go by, and is listed when it isn't there: never guessed.
public struct AddToYouTube: Sendable {
    public struct Song: Equatable, Sendable {
        public let title, artist: String
        let song: RemoteTrack
        let video: String?
        /// [video]: what YouTube calls it, where that is known.
        public init(_ track: Track, video: String?) {
            (title, artist) = (track.title, track.artist)
            let asked = track.lookedUp
            song = RemoteTrack(id: "", title: asked.title, artists: asked.artist.components(separatedBy: ", ").filter { !$0.isEmpty }, album: asked.album, durationMs: asked.durationMs)
            self.video = video.flatMap { YouTubeSound.isVideo($0) ? $0 : nil }
        }
        public var words: String { artist.isEmpty ? title : "\(artist) - \(title)" }
    }

    public enum Why: Equatable, Sendable {
        case notFound
        /// YouTube wouldn't take its video, or one beside it that wasn't told apart.
        case refused
        /// Another try may bring it.
        case failed
        /// A playlist there is full.
        case tooMany
    }
    public struct Miss: Equatable, Sendable { public let song: Song, why: Why }

    public enum Outcome: Equatable, Sendable {
        case made(playlist: String, added: Int, missing: [Miss])
        case nothingFound([Miss])
        case failed

        public var address: String? { if case .made(let playlist, _, _) = self { "https://music.youtube.com/playlist?list=\(YouTubeMusicClient.plain(playlist))" } else { nil } }
    }

    private let maker: any PlaylistMaker
    private let find: @Sendable (SyncedSong) async throws -> String

    /// [find] gives a song's video, or throws `SoundProblem.noMatch`.
    public init(_ maker: any PlaylistMaker, find: @escaping @Sendable (SyncedSong) async throws -> String) { (self.maker, self.find) = (maker, find) }

    static let batch = 50, most = 5_000
    /// So many more requests at most to find the videos that YouTube refuses.
    static let mostSplits = 100

    /// [made] is told the new playlist's id before most of the songs are in it, [progress] how many were looked at.
    public func add(_ songs: [Song], as name: String, made: @Sendable (String) async -> Void = { _ in }, progress: @escaping @Sendable (Int) async -> Void = { _ in }) async -> Outcome {
        let found = await videos(of: songs, progress)
        let videos = found.compactMap { if case .success(let video) = $0 { video } else { nil } }.unique(\.self)
        guard !Task.isCancelled else { return .failed }
        guard !videos.isEmpty else { return .nothingFound(Self.missing(songs, found, [:])) }
        // YouTube refuses a name with these two in it: their look-alikes keep it readable.
        let words = name.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "<", with: "‹").replacingOccurrences(of: ">", with: "›")
        let title = (words.isEmpty ? "Stash playlist" : words).cut(150)
        var rest = Array(videos.prefix(Self.most)), left: [String: Why] = [:], splits = 0
        for video in videos.dropFirst(Self.most) { left[video] = .tooMany }
        var answer = await maker.make(title, with: Array(rest.prefix(Self.batch)))
        if answer == .refused {
            // Most likely one of its first songs: made empty, and they are added after, where that one is found.
            answer = await maker.make(title, with: [])
        } else { rest.removeFirst(min(Self.batch, rest.count)) }
        guard case .done(let playlist) = answer else { return .failed }
        await made(YouTubeMusicClient.plain(playlist))
        var waiting = stride(from: 0, to: rest.count, by: Self.batch).map { Array(rest[$0..<min($0 + Self.batch, rest.count)]) }
        while !waiting.isEmpty {
            let part = waiting.removeFirst()
            switch await maker.add(part, to: playlist) {
            case .done: break
            case .failed: for video in part { left[video] = .failed }
            case .refused:
                guard part.count > 1, splits + 2 <= Self.mostSplits else { for video in part { left[video] = .refused }; continue }
                // In halves, until the one it is about stands alone.
                splits += 2
                let half = (part.count + 1) / 2
                waiting.insert(contentsOf: [Array(part[..<half]), Array(part[half...])], at: 0)
            }
        }
        return .made(playlist: playlist, added: videos.count - left.count, missing: Self.missing(songs, found, left))
    }

    private struct NoVideo: Error { let why: Why }

    /// Four at a time.
    private func videos(of songs: [Song], _ progress: @escaping @Sendable (Int) async -> Void) async -> [Result<String, NoVideo>] {
        var all = [Result<String, NoVideo>](repeating: .failure(NoVideo(why: .failed)), count: songs.count)
        await withTaskGroup(of: (Int, Result<String, NoVideo>).self) { group in
            var next = 0, done = 0
            func more() {
                guard next < songs.count, !Task.isCancelled else { return }
                let n = next, song = songs[n], find = find
                next += 1
                group.addTask {
                    if let video = song.video { return (n, .success(video)) }
                    if song.title.isEmpty || song.artist.isEmpty { return (n, .failure(NoVideo(why: .notFound))) }
                    do { return (n, .success(try await find(SyncedSong(id: 0, service: "", song: song.song, trackID: nil)))) } catch {
                        return (n, .failure(NoVideo(why: error as? SoundProblem == .noMatch ? .notFound : .failed)))
                    }
                }
            }
            for _ in 0..<4 { more() }
            while let (n, answer) = await group.next() {
                all[n] = answer
                done += 1
                await progress(done)
                more()
            }
        }
        return all
    }

    /// The songs that aren't in the new playlist, in their order.
    private static func missing(_ songs: [Song], _ found: [Result<String, NoVideo>], _ left: [String: Why]) -> [Miss] {
        zip(songs, found).compactMap { song, answer in
            switch answer {
            case .success(let video): left[video].map { Miss(song: song, why: $0) }
            case .failure(let problem): Miss(song: song, why: problem.why)
            }
        }
    }
}

extension AddToYouTube.Outcome {
    public var isError: Bool { if case .made = self { false } else { true } }
    public var missing: [AddToYouTube.Miss] { switch self { case .made(_, _, let missing), .nothingFound(let missing): missing; case .failed: [] } }

    /// Android's words for it.
    public var text: String {
        func counted(_ n: Int, _ one: String) -> String { n == 1 ? "1 \(one)" : "\(n) \(one)s" }
        let count = Dictionary(grouping: missing, by: \.why).mapValues(\.count)
        var reasons = ""
        if let n = count[.refused] { reasons += " YouTube Music didn't take \(counted(n, "other song"))." }
        if let n = count[.failed] { reasons += " \(counted(n, "song")) couldn't be looked up or added just now." }
        if let n = count[.tooMany] { reasons += " \(counted(n, "song")) didn't fit: a playlist there holds 5,000." }
        switch self {
        case .made(_, let added, _): return "Added \(counted(added, "song")) to a private playlist on YouTube Music.\(reasons)"
        case .nothingFound(let missing):
            if missing.allSatisfy({ $0.why == .failed }) { return "Couldn't reach YouTube Music. Check your connection and try again." }
            return "None of these songs were found on YouTube Music, so no playlist was made.\(reasons)"
        case .failed: return "YouTube Music didn't make the playlist. Try again later."
        }
    }
    public var missingTitle: String { missing.allSatisfy { $0.why == .notFound } ? "Not found on YouTube Music" : "Not added" }
}

/// Stash's own playlists on YouTube Music. A sync would bring each of them back beside the one it was made from, so it leaves them out for as long as that one is here.
extension LibraryStore {
    static let copiesSchema = [
        """
        CREATE TABLE youtube_copies (ref TEXT PRIMARY KEY, playlist_id INTEGER REFERENCES playlists (id) ON DELETE CASCADE, mix_id INTEGER REFERENCES mixes (id) ON DELETE CASCADE,
            CHECK ((playlist_id IS NULL) <> (mix_id IS NULL))) WITHOUT ROWID
        """,
    ]

    func keep(copy playlist: String, of what: Shareable) throws {
        let ids: [Database.Value] = switch what { case .playlist(let id): [.int(id), .null]; case .mix(let id): [.null, .int(id)] }
        try db.run("INSERT OR REPLACE INTO youtube_copies (playlist_id, mix_id, ref) VALUES (?, ?, ?)", ids + [.text(YouTubeMusicClient.plain(playlist))])
    }

    /// What of those is listed without being wanted.
    func copies() throws -> Set<String> {
        Set(try db.query("SELECT c.ref FROM youtube_copies c LEFT JOIN playlists p ON p.id = c.playlist_id WHERE c.mix_id IS NOT NULL OR p.is_gone = 0") { $0.text(0) ?? "" })
    }

    func copies(of what: Shareable) throws -> [String] {
        let (column, id) = switch what { case .playlist(let id): ("playlist_id", id); case .mix(let id): ("mix_id", id) }
        return try db.query("SELECT ref FROM youtube_copies WHERE \(column) = ? ORDER BY ref", [.int(id)]) { $0.text(0) ?? "" }
    }
}

extension Syncer {
    /// [playlist] on YouTube Music was made from this.
    public func keep(copy playlist: String, of what: Shareable) throws { try store.keep(copy: playlist, of: what) }
}
