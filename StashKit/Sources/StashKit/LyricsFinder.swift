import Foundation

/// Finds songs' words and keeps them with the song (Android's LyricsRepository). The sites are asked in turn, and the first that has them wins: Apple's, LRCLIB, KuGou, YouTube Music,
/// then lrc.red and Binimum. A song whose words came without a time for each of them is looked for once more in the last two, while the listener has the first already.
public actor LyricsFinder {
    private let store: LibraryStore
    private let sites: LyricsSites
    private let youTube: @Sendable (String) async throws -> String?
    private let now: @Sendable () -> Date
    private var asking: [String: Task<Lyrics?, any Error>] = [:]
    /// Songs that were looked for once more since Stash started.
    private var lookedAgain: Set<Int64> = []
    /// Which of Apple's songs a song is; nil where it has none.
    private var appleIDs: [String: String?] = [:]
    /// Until when a site is left alone, and how often in a row it hasn't answered.
    private var rests: [String: (until: Date, misses: Int)] = [:]
    /// How long "no words" stands before a song is asked about again.
    static let missStands = 30 * 86_400.0

    /// [youTube] gives a video's words.
    public init(path: String, version: String, send: @escaping Send, youTube: @escaping @Sendable (String) async throws -> String?, now: @escaping @Sendable () -> Date = { Date() }) throws {
        store = try LibraryStore(path: path)
        sites = LyricsSites(send: send, version: version)
        self.youTube = youTube; self.now = now
    }

    /// What is known already: nil when the song was never asked about, or too long ago to believe that it has none.
    public func kept(for track: Track) -> Lyrics? {
        guard let kept = try? store.lyrics(of: track) else { return nil }
        return kept.lyrics.source.isEmpty && now().timeIntervalSince(kept.foundAt) > Self.missStands ? nil : kept.lyrics
    }

    /// The song's words, from the sites. Without a source when they were all asked and have none. When one couldn't be asked and nobody else has them, that is thrown: they may
    /// be there. [isWatched]: the listener is looking at the empty page, so a slow site is passed over sooner.
    public func find(_ track: Track, isWatched: Bool = false) async throws -> Lyrics {
        let wanted = WordsWanted(track), id = wanted.key + (isWatched ? "\n!" : "")
        let task = asking[id] ?? Task { try await self.ask(wanted, isWatched) }
        asking[id] = task
        defer { asking[id] = nil }
        var found = try await task.value ?? Lyrics()
        found.offsetMs = (try? store.lyrics(of: track))?.lyrics.offsetMs ?? 0
        try? store.keep(found, for: track, at: now())
        return found
    }

    private func ask(_ song: WordsWanted, _ isWatched: Bool) async throws -> Lyrics? {
        var trouble: (any Error)?
        for site in [{ try await self.apple(song, isWatched) }, { try await self.sites.lrclib(song) }, { try await self.sites.kugou(song) }, { try await self.videos(song) }] as [() async throws -> Lyrics?] {
            do { if let found = try await site(), found.body != .none { return found } } catch {
                try Task.checkCancellation()
                trouble = trouble ?? error
            }
        }
        // An extra: that these don't answer says nothing.
        if let found = try? await words(song, isWatched) { return found }
        if let trouble { throw trouble }
        return nil
    }

    private func videos(_ song: WordsWanted) async throws -> Lyrics? {
        guard let video = song.video else { return nil }
        return try await youTube(video).map { Lyrics(plain: $0, source: "innertube") }
    }

    /// A time for each word of a song whose words are here without. Nil when nobody has them; when a site couldn't be asked and the others have none, that is thrown.
    /// By itself Stash asks this once a song; [byHand], each time, and Apple's too.
    public func withWordTimes(_ track: Track, byHand: Bool = false) async throws -> Lyrics? {
        guard byHand || lookedAgain.insert(track.id).inserted else { return nil }
        let song = WordsWanted(track)
        var found: Lyrics?, trouble: (any Error)?
        do { found = try await words(song, false) } catch { trouble = error }
        if byHand, found == nil {
            do { if let apple = try await apple(song, false), apple.ttml != nil { found = apple } } catch { trouble = trouble ?? error }
        }
        guard var found else {
            if let trouble { throw trouble }
            return nil
        }
        found.offsetMs = (try? store.lyrics(of: track))?.lyrics.offsetMs ?? 0
        try? store.keep(found, for: track, at: now())
        return found
    }

    public func setOffset(_ ms: Int, of track: Track) { try? store.setLyricsOffset(min(max(ms, -Lyrics.mostOffset), Lyrics.mostOffset), of: track) }

    // MARK: Two sites that need care

    private func apple(_ song: WordsWanted, _ isWatched: Bool) async throws -> Lyrics? {
        let wait = isWatched ? 4.0 : 10
        let id: String?
        if let known = appleIDs[song.key] { id = known } else {
            id = try await guarded("apple", misses: 3) { try await self.sites.appleID(song, wait: wait) }
            appleIDs[song.key] = .some(id)
        }
        guard let id else { return nil }
        if let ready = await sites.appleReady(id) { return ready }
        return try await guarded("apple", misses: 3) { try await self.sites.apple(id, wait: wait) }
    }

    private func words(_ song: WordsWanted, _ isWatched: Bool) async throws -> Lyrics? {
        let wait = isWatched ? 3.0 : 10
        guard let recording = try await guarded("lrc.red", misses: 1, { try await self.sites.recording(song, wait: wait) }) else { return nil }
        for shelf in LyricsSites.Shelf.allCases { if let found = try await guarded("lrc.red", misses: 1, { try await self.sites.words(recording, from: shelf, wait: wait) }) { return found } }
        return nil
    }

    /// Leaves a site alone for ten minutes once it has asked for that, or hasn't answered [misses] times in a row.
    private func guarded<T>(_ site: String, misses: Int, _ ask: () async throws -> T) async throws -> T {
        if let rest = rests[site], now() < rest.until { throw LyricsProblem.resting }
        do {
            let answer = try await ask()
            rests[site] = nil
            return answer
        } catch {
            try Task.checkCancellation()
            var count = (rests[site]?.misses ?? 0) + 1
            if case LyricsProblem.refused(let status)? = error as? LyricsProblem, status != 429 { count = 0 }
            let isOver = count >= misses || error as? LyricsProblem == .refused(429)
            rests[site] = (isOver ? now().addingTimeInterval(600) : .distantPast, isOver ? 0 : count)
            throw error
        }
    }
}

extension LibraryStore {
    static let lyricsSchema = [
        // One row a song, for its file or for the service's song. No [source]: everybody was asked and nobody has them.
        """
        CREATE TABLE lyrics (
            id INTEGER PRIMARY KEY AUTOINCREMENT, track_id INTEGER UNIQUE REFERENCES tracks(id) ON DELETE CASCADE, song_id INTEGER UNIQUE REFERENCES songs(id) ON DELETE CASCADE,
            plain TEXT, lrc TEXT, ttml TEXT, is_instrumental INTEGER NOT NULL, source TEXT NOT NULL, found_at REAL NOT NULL, offset_ms INTEGER NOT NULL DEFAULT 0)
        """,
    ]

    /// A song's own row. A file that was downloaded has those that were found while the song streamed, until it has its own.
    func lyrics(of track: Track) throws -> (lyrics: Lyrics, foundAt: Date)? {
        try db.query("""
            SELECT plain, lrc, ttml, is_instrumental, source, found_at, offset_ms FROM lyrics
            WHERE track_id = ?1 OR song_id = -?1 OR song_id IN (SELECT id FROM songs WHERE track_id = ?1) ORDER BY track_id IS NULL LIMIT 1
            """, [.int(track.id)]) { r in
            (Lyrics(plain: r.text(0), lrc: r.text(1), ttml: r.text(2), isInstrumental: r.int(3) == 1, source: r.text(4) ?? "", offsetMs: Int(r.int(6))), Date(timeIntervalSince1970: r.real(5) ?? 0))
        }.first
    }

    func keep(_ lyrics: Lyrics, for track: Track, at date: Date) throws {
        let own = track.id > 0 ? "track_id" : "song_id"
        func text(_ value: String?) -> Database.Value { value.map { .text($0) } ?? .null }
        try db.run("""
            INSERT INTO lyrics (\(own), plain, lrc, ttml, is_instrumental, source, found_at, offset_ms) VALUES (?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT (\(own)) DO UPDATE SET plain = excluded.plain, lrc = excluded.lrc, ttml = excluded.ttml, is_instrumental = excluded.is_instrumental, source = excluded.source,
                found_at = excluded.found_at, offset_ms = excluded.offset_ms
            """, [.int(abs(track.id)), text(lyrics.plain), text(lyrics.lrc), text(lyrics.ttml), .int(lyrics.isInstrumental ? 1 : 0), .text(lyrics.source), .real(date.timeIntervalSince1970),
                  .int(Int64(lyrics.offsetMs))])
    }

    func setLyricsOffset(_ ms: Int, of track: Track) throws {
        guard let row = try lyrics(of: track) else { return }
        var lyrics = row.lyrics
        lyrics.offsetMs = ms
        try keep(lyrics, for: track, at: row.foundAt)
    }
}
