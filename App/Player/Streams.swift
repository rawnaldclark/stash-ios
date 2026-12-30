import Foundation
import Network
import Observation
import StashKit

/// Playing songs that aren't on this phone: what the listener wants, the network the phone is on, and where the sound comes from (Android's
/// StreamingPreference, StreamingQualityPreferences and StreamQualityPolicy).
@MainActor @Observable
final class Streams {
    /// Why a song can't stream now, in Android's words: [words] for a song that was tapped, [rest] when the queue comes to one.
    enum Refusal: Error, Equatable {
        case offline, cellular, connection

        var words: String {
            switch self {
            case .offline: "Offline plays only your downloads. Switch to Online to play this."
            case .cellular: "Streaming on cellular is off in Settings."
            case .connection: "No internet connection, and this song isn't downloaded."
            }
        }

        var rest: String {
            switch self {
            case .offline: "The rest of this queue isn't downloaded. Switch to Online to play it."
            case .cellular: "Streaming on cellular is off in Settings, and the rest of this queue isn't downloaded."
            case .connection: "No internet connection, and the rest of this queue isn't downloaded."
            }
        }
    }

    /// Online: songs that aren't downloaded stream. Offline: only downloads play.
    var isOnline: Bool { didSet { if isOnline != oldValue { defaults.set(isOnline, forKey: "online"); onModeChange() } } }
    var onCellular: Bool { didSet { defaults.set(onCellular, forKey: "streamOnCellular") } }
    /// Off: songs stream from YouTube alone.
    var isLossless: Bool { didSet { defaults.set(isLossless, forKey: "streamLossless") } }
    /// Hi-Res when Tidal has it, for each kind of network; otherwise CD quality at most.
    var wifiHiRes: Bool { didSet { defaults.set(wifiHiRes, forKey: "streamWifiHiRes") } }
    var cellularHiRes: Bool { didSet { defaults.set(cellularHiRes, forKey: "streamCellularHiRes") } }
    var savesData: Bool { didSet { defaults.set(savesData, forKey: "streamSaveData") } }
    var prefersAAC: Bool { didSet { defaults.set(prefersAAC, forKey: "streamPrefersAac") } }
    /// The most the song cache holds, in megabytes.
    var cacheLimit: Int {
        didSet {
            guard cacheLimit != oldValue else { return }
            defaults.set(cacheLimit, forKey: "songCacheLimit")
            Task { [finder, cacheLimit] in await finder.cache.setLimit(cacheLimit << 20) }
        }
    }
    static let cacheLimits = [250, 500, 1024, 2048, 5120, 10_240]

    /// Whether this build has Stash's Tidal: without it every stream is YouTube's.
    let hasTidal: Bool
    @ObservationIgnored var onModeChange: () -> Void = {}
    /// Tidal's AAC for a song it has no FLAC of: the switch that downloads have too.
    @ObservationIgnored var aacWhenNoFlac: () -> Bool = { true }
    @ObservationIgnored private var reach = Downloads.Reach.free
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let finder: StreamFinder

    init(source: Lossless?, defaults: UserDefaults = .standard, finder: StreamFinder? = nil, watchesNetwork: Bool = true) {
        self.defaults = defaults
        hasTidal = source != nil
        isOnline = defaults.bool(forKey: "online")
        onCellular = defaults.bool(forKey: "streamOnCellular")
        isLossless = defaults.object(forKey: "streamLossless") as? Bool ?? true
        wifiHiRes = defaults.object(forKey: "streamWifiHiRes") as? Bool ?? true
        cellularHiRes = defaults.bool(forKey: "streamCellularHiRes")
        savesData = defaults.bool(forKey: "streamSaveData")
        prefersAAC = defaults.bool(forKey: "streamPrefersAac")
        let limit = defaults.object(forKey: "songCacheLimit") as? Int ?? 500
        cacheLimit = limit
        self.finder = finder ?? {
            let youtube = YouTubeSound(send: Downloads.youTube)
            return StreamFinder(tidal: source, youtube: { song, again in
                let video = try await youtube.video(of: song)
                var file = try await youtube.file(of: video, again: again)
                file.video = video
                return file
            }, send: Downloads.plain,
                                cache: SongCache(folder: .cachesDirectory.appending(path: "Songs"), limit: limit << 20))
        }()
        guard watchesNetwork else { return }
        Task { [weak self] in
            for await path in NWPathMonitor() { self?.changed(to: path.status != .satisfied ? .none : path.isExpensive ? .metered : .free) }
        }
    }

    /// Reads the choices again: see `StashApp.openAgain`.
    func read() {
        isOnline = defaults.bool(forKey: "online")
        onCellular = defaults.bool(forKey: "streamOnCellular")
        isLossless = defaults.object(forKey: "streamLossless") as? Bool ?? true
        wifiHiRes = defaults.object(forKey: "streamWifiHiRes") as? Bool ?? true
        cellularHiRes = defaults.bool(forKey: "streamCellularHiRes")
        savesData = defaults.bool(forKey: "streamSaveData")
        prefersAAC = defaults.bool(forKey: "streamPrefersAac")
        cacheLimit = defaults.object(forKey: "songCacheLimit") as? Int ?? 500
    }

    func changed(to now: Downloads.Reach) { reach = now }

    /// What a stream asks for on the network the phone is on. With Data saver, mobile data gets no FLAC, and no Tidal at all unless the
    /// listener asked for its AAC: each answer of Tidal's counts toward the day's allowance.
    var choice: DownloadChoice {
        let isMetered = reach == .metered
        guard hasTidal, isLossless else { return DownloadChoice(quality: .youtube) }
        if prefersAAC { return DownloadChoice(quality: .aac) }
        if savesData, isMetered { return DownloadChoice(quality: .youtube) }
        return DownloadChoice(quality: .lossless, hiRes: isMetered ? cellularHiRes : wifiHiRes, aacWhenNoFlac: aacWhenNoFlac())
    }

    /// Why nothing streams on the network the phone is on.
    private var refusal: Refusal? {
        switch reach {
        case .none: .connection
        case .metered: onCellular ? nil : .cellular
        case .free: nil
        }
    }
    var canStream: Bool { isOnline && refusal == nil }
    var hasNetwork: Bool { reach != .none }
    /// Data saver has its say: the phone is on mobile data.
    var isSaving: Bool { savesData && reach == .metered }

    /// A song's sound, opened. One that is all in the cache needs no network.
    func open(_ track: Track) async throws -> StreamReader {
        guard let song = track.asked.map(asPicked) else { throw SoundProblem.noMatch }
        guard isOnline else { throw Refusal.offline }
        guard let refusal else { return try await StreamReader(finder.stream(song, choice)) }
        guard let kept = try await finder.kept(song) else { throw refusal }
        return try await StreamReader(kept)
    }

    /// The version that the listener picked for a song: that very video, and nothing else that might be the song.
    func open(version: RemoteTrack) async throws -> StreamReader {
        guard isOnline else { throw Refusal.offline }
        if let refusal { throw refusal }
        return try await StreamReader(finder.stream(SyncedSong(id: 0, service: Service.youtubeMusic.rawValue, song: version, trackID: nil), DownloadChoice(quality: .youtube)))
    }

    /// A song's sound for a few seconds of it: a recap plays one under each card.
    func taste(_ track: Track) async throws -> StreamReader {
        guard let song = track.asked.map(asPicked) else { throw SoundProblem.noMatch }
        guard isOnline else { throw Refusal.offline }
        if let refusal { throw refusal }
        return try await StreamReader(finder.taste(of: song))
    }

    /// A version before it is picked: the listener asks to hear it, so Offline is no reason not to.
    func preview(_ track: Track) async throws -> StreamReader {
        guard let song = track.asked else { throw SoundProblem.noMatch }
        if let refusal { throw refusal }
        return try await StreamReader(finder.taste(of: song))
    }

    /// The video that the listener chose for a song that wasn't found.
    @ObservationIgnored var picked: @MainActor (Int64) -> String? = { _ in nil }

    private func asPicked(_ song: SyncedSong) -> SyncedSong { picked(song.id).map(song.played(as:)) ?? song }

    // MARK: The song cache

    func cacheSize() async -> Int { await finder.cache.size() }
    func clearCache() async { await finder.cache.clear() }
}
