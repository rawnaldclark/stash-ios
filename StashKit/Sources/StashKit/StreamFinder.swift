import Foundation

/// Stash's Tidal, as the downloads and the player ask it. Tests and screenshots put their own in its place.
public struct Lossless: Sendable {
    public var find: @Sendable (RemoteTrack) async throws -> TidalTrack?
    /// Where a song's sound is. This is what the day's allowance counts.
    public var sound: @Sendable (String, DownloadChoice) async throws -> TidalSound
    /// The list of a sound's pieces, as it is written.
    public var pieces: @Sendable (URL) async throws -> String
    /// How much of today's allowance is used: as last heard, or [asking] the source now.
    public var allowance: @Sendable (_ asking: Bool) async -> Allowance?
    /// The page of the quick check, while this phone has no pass and the source gives one.
    public var checkPage: @Sendable () async -> URL?
    /// Hands in the solved check, for this phone's own pass.
    public var register: @Sendable (String) async throws -> Void

    public init(find: @escaping @Sendable (RemoteTrack) async throws -> TidalTrack?, sound: @escaping @Sendable (String, DownloadChoice) async throws -> TidalSound,
                pieces: @escaping @Sendable (URL) async throws -> String, allowance: @escaping @Sendable (_ asking: Bool) async -> Allowance?,
                checkPage: @escaping @Sendable () async -> URL? = { nil }, register: @escaping @Sendable (String) async throws -> Void = { _ in throw StashPass.Problem.notAvailable }) {
        self.find = find; self.sound = sound; self.pieces = pieces; self.allowance = allowance; self.checkPage = checkPage; self.register = register
    }
}

/// Finds what a song that isn't on the phone sounds like, for the player: in the cache, else on Stash's Tidal in the quality the listener
/// picked, else on YouTube (Android's StreamSourceRegistry, with the sources an iPhone has).
public actor StreamFinder {
    private let tidal: Lossless?
    /// YouTube's file for a song; [again]: another than before, which stopped working.
    private let youtube: @Sendable (SyncedSong, _ again: Bool) async throws -> SoundFile
    private let send: Send
    public nonisolated let cache: SongCache
    private let now: @Sendable () -> Date
    /// How long finding a song and reading its front may take, in seconds.
    private let patience: Double
    /// Tidal was busy or in trouble: it isn't asked again before that.
    private var tidalOutUntil = Date.distantPast
    /// What was found lately. Asked again, Tidal would count the song again.
    private var given: [String: (found: FoundSound, choice: DownloadChoice, at: Date)] = [:]
    /// Songs whose sound from Tidal can't be read, or is only a sample.
    private var unreadable = Set<String>()

    public init(tidal: Lossless?, youtube: @escaping @Sendable (SyncedSong, _ again: Bool) async throws -> SoundFile, send: @escaping Send, cache: SongCache,
                patience: Double = 45, now: @escaping @Sendable () -> Date = { Date() }) {
        self.tidal = tidal; self.youtube = youtube; self.send = send; self.cache = cache; self.patience = patience; self.now = now
    }

    /// What a song's sounds are called in the cache begins with this.
    static func name(_ song: SyncedSong) -> String { "\(song.service)-\(song.song.id)".replacingOccurrences(of: "/", with: "_") }

    /// The song as it is kept here, with nobody asked and no data used; nil when it isn't all here.
    public func kept(_ song: SyncedSong) async throws -> SoundStream? {
        guard let key = await cache.whole(Self.name(song), least: nil) else { return nil }
        return try await opened(SoundStream(find: { _ in throw URLError(.notConnectedToInternet) }, send: send, cache: cache, kept: key))
    }

    /// A few seconds of a song, under a recap's card: as it is kept here, else YouTube's, which costs none of the day's Tidal. What is known of the song
    /// for when it is played stays as it is.
    public func taste(of song: SyncedSong) async throws -> SoundStream {
        if let kept = try? await kept(song) { return kept }
        try Task.checkCancellation()
        let name = Self.name(song), youtube = youtube
        return try await opened(SoundStream(find: { again in Self.found(try await youtube(song, again), name, settles: 0) }, send: send, cache: cache, kept: nil), of: song)
    }

    /// The song's sound, opened. Where Tidal's can't be read, or is only a sample of the song, YouTube's.
    public func stream(_ song: SyncedSong, _ choice: DownloadChoice) async throws -> SoundStream {
        let name = Self.name(song), choice = tidal == nil || unreadable.contains(name) ? DownloadChoice(quality: .youtube) : choice
        let kept = await cache.whole(name, least: SongCache.rank(choice))
        do { return try await opened(stream(song, choice, kept: kept), of: song) } catch let error where choice.quality != .youtube && (error is UnknownSound || error is DashProblem) {
            unreadable.insert(name)
            return try await opened(stream(song, DownloadChoice(quality: .youtube), kept: nil), of: song)
        }
    }

    private func stream(_ song: SyncedSong, _ choice: DownloadChoice, kept: String?) -> SoundStream {
        SoundStream(find: { [weak self] again in
            guard let self else { throw CancellationError() }
            return try await self.find(song, choice, again: again)
        }, send: send, cache: cache, kept: kept)
    }

    /// Opens a stream, within the time there is for it.
    private func opened(_ stream: SoundStream, of song: SyncedSong? = nil) async throws -> SoundStream {
        let end = Date().addingTimeInterval(patience), patience = patience
        let clock = Task {
            try await Task.sleep(nanoseconds: UInt64(patience * 1e9))
            await stream.close()
        }
        defer { clock.cancel() }
        do {
            let plan = try await stream.open()
            // As the downloads tell a sample from a song.
            if let listed = song?.song.durationMs, listed >= 60_000, plan.seconds < 35 { throw UnknownSound("a sample of the song") }
            return stream
        } catch {
            await stream.close()
            try Task.checkCancellation()
            throw error is CancellationError && Date() >= end ? URLError(.timedOut) : error
        }
    }

    // MARK: Asking the sources

    func find(_ song: SyncedSong, _ choice: DownloadChoice, again: Bool) async throws -> FoundSound {
        let name = Self.name(song)
        if !again, let kept = given[name], kept.choice == choice, now().timeIntervalSince(kept.at) < 600 { return kept.found }
        given = given.filter { now().timeIntervalSince($0.value.at) < 600 }
        // Whether Tidal has had its say: then YouTube's is the best there is, and Tidal isn't asked each time the song plays.
        var isSettled = choice.quality == .youtube, trouble: (any Error)?
        if let tidal, choice.quality != .youtube, now() >= tidalOutUntil, await tidal.allowance(false)?.isSpent(at: now()) != true {
            do {
                let found = try await fromTidal(tidal, song.song, choice, name)
                given[name] = (found, choice, now())
                return found
            } catch {
                try Task.checkCancellation()
                if (error as? URLError)?.code == .notConnectedToInternet { throw error }
                switch error {
                case TidalProblem.miss, TidalProblem.refused, is DashProblem: isSettled = true
                case TidalProblem.spent(_): break
                case TidalProblem.busy(let seconds): tidalOutUntil = now().addingTimeInterval(Double(max(seconds, 5)))
                case TidalProblem.off, is StashConfig.Problem: tidalOutUntil = now().addingTimeInterval(300)
                default: tidalOutUntil = now().addingTimeInterval(60)
                }
                trouble = error
            }
        }
        do {
            let found = Self.found(try await youtube(song, again), name, settles: isSettled ? SongCache.rank(choice) : 0)
            given[name] = (found, choice, now())
            return found
        } catch SoundProblem.noMatch where trouble != nil && !isSettled { throw trouble ?? SoundProblem.noMatch }
    }

    /// YouTube's file, under a name of its own for each length: another app's may be another file, and parts of two don't fit together.
    private static func found(_ file: SoundFile, _ name: String, settles: Int) -> FoundSound {
        let length = file.length.map { "-\($0)" } ?? ""
        return FoundSound(place: .file(file.url, length: file.length), about: SoundAbout(source: "youtube", codec: "AAC", video: file.video, loudness: file.loudness), key: name + ".youtube" + length, settles: settles)
    }

    private func fromTidal(_ tidal: Lossless, _ song: RemoteTrack, _ choice: DownloadChoice, _ name: String) async throws -> FoundSound {
        guard let match = try await tidal.find(song) else { throw TidalProblem.miss }
        let sound = try await tidal.sound(match.id, choice), rate = sound.sampleRate ?? 44_100, bits = sound.bitDepth ?? 16
        let place: FoundSound.Place = sound.inPieces ? .pieces(try Dash.plan(try await tidal.pieces(sound.url), from: sound.url)) : .file(sound.url, length: nil)
        // A quality of its own under a name of its own: parts of two don't fit together.
        return FoundSound(place: place, about: SoundAbout(source: "tidal", codec: sound.isLossless ? "FLAC" : "AAC", bitDepth: sound.bitDepth, sampleRate: sound.sampleRate, loudness: sound.loudness),
                          key: name + ".tidal" + (sound.isLossless ? "-\(bits)-\(rate)" : "") + (sound.inPieces ? "-pieces" : ""), settles: SongCache.rank(choice))
    }
}
