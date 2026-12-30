import AVFoundation
import Observation
import StashKit

/// What gives songs their words.
protocol LyricsGiver: Sendable {
    func kept(for track: Track) async -> Lyrics?
    func find(_ track: Track, isWatched: Bool) async throws -> Lyrics
    func withWordTimes(_ track: Track, byHand: Bool) async throws -> Lyrics?
    func setOffset(_ ms: Int, of track: Track) async
}

extension LyricsFinder: LyricsGiver {}

/// The playing song's words, as the player shows them. They are looked for when the player is open or the song has played a little, and kept with the song.
@MainActor @Observable
final class LyricsModel {
    enum State: Equatable { case looking, found(Lyrics.Body), failed }

    /// Where the sound comes out: this phone, or something connected to it.
    struct Output: Equatable, Sendable { let key, name: String }

    private(set) var state = State.looking
    /// All of the words, to copy them.
    private(set) var text: String?
    /// How much later the listener wants to see this song's words, and everything's on what is playing now. In milliseconds; below zero, earlier.
    private(set) var offset = 0
    private(set) var outputOffset = 0
    private(set) var output: Output?
    /// "Get word-synced lyrics" is under way.
    private(set) var isLookingForWords = false
    /// The line being sung stands large over the cover.
    var isOnCover: Bool { didSet { if isOnCover != oldValue { defaults.set(isOnCover, forKey: "lyricsOnCover") } } }

    var body: Lyrics.Body? { if case .found(let body) = state { body } else { nil } }
    var isTimed: Bool { body?.rows.isEmpty == false }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let make: () throws -> any LyricsGiver
    @ObservationIgnored private var giver: (any LyricsGiver)?
    @ObservationIgnored private var track: Track?
    @ObservationIgnored private var work: Task<Void, Never>?
    /// The song hasn't played long enough yet to look for its words.
    @ObservationIgnored private var isWaiting = false
    /// How long sound takes from this phone to the ear, in seconds: noticeable over Bluetooth.
    @ObservationIgnored private var delay = 0.0
    @ObservationIgnored private let currentOutput: @MainActor () -> (Output, delay: Double)?
    @ObservationIgnored private var routes: (any NSObjectProtocol)?
    /// Songs that were just downloaded: their words are fetched one by one, to be there offline too.
    @ObservationIgnored private var downloaded: [Track] = []
    @ObservationIgnored private var fetching: Task<Void, Never>?
    /// How long a song plays before its words are looked for while the player is closed.
    private let patience: Duration

    init(defaults: UserDefaults = .standard, patience: Duration = .milliseconds(1800), output: @escaping @MainActor () -> (Output, delay: Double)? = LyricsModel.route, make: @escaping () throws -> any LyricsGiver) {
        self.defaults = defaults; self.patience = patience; currentOutput = output; self.make = make
        isOnCover = defaults.bool(forKey: "lyricsOnCover")
        open()
        routeChanged()
        routes = NotificationCenter.default.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.routeChanged() }
        }
    }

    /// The ones that this build asks.
    static func built(_ library: Library) -> LyricsModel {
        let file = library.folder.appending(path: "library.db").path(percentEncoded: false), youTube = YouTubeSound(send: Downloads.youTube)
        return LyricsModel {
            try LyricsFinder(path: file, version: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0", send: Journal.shared.noting("lyrics", showsPath: false, Downloads.plain),
                             youTube: { try await youTube.lyrics(of: $0) })
        }
    }

    /// Reads the choices again: see `StashApp.readSettings`.
    func read() {
        isOnCover = defaults.bool(forKey: "lyricsOnCover")
        routeChanged()
    }

    /// Opens the library when that didn't work before: see `StashApp.openAgain`.
    func open() { if giver == nil { giver = try? make() } }

    // MARK: The playing song

    /// Told whenever another song plays, and whenever the player opens or Stash comes on the screen.
    func follow(_ now: Track?, isWatched: Bool, isOnScreen: Bool) {
        if now?.id != track?.id {
            work?.cancel()
            (work, track, isWaiting, isLookingForWords) = (nil, now, false, false)
            (state, text, offset) = (.looking, nil, 0)
        }
        guard let track, isOnScreen else {
            // A song that nobody has seen Stash play yet is left for when they come back.
            if isWaiting { work?.cancel(); (work, isWaiting) = (nil, false) }
            return
        }
        // What failed is tried again whenever the player is opened.
        if state == .failed, isWatched { state = .looking } else if work != nil, !(isWaiting && isWatched) { return }
        look(track, isWatched: isWatched)
    }

    /// "Try again".
    func tryAgain() { if let track { state = .looking; look(track, isWatched: true, isNew: true) } }

    private func look(_ track: Track, isWatched: Bool, isNew: Bool = false) {
        guard let giver else { return }
        work?.cancel()
        isWaiting = !isWatched
        work = Task { [patience] in
            if !isNew, let kept = await giver.kept(for: track) { await show(kept, of: track) } else {
                if !isWatched { try? await Task.sleep(for: patience) }
                if Task.isCancelled { return }
                isWaiting = false
                do { await show(try await giver.find(track, isWatched: isWatched), of: track) } catch {
                    if !Task.isCancelled { state = .failed }
                    return
                }
            }
            if Task.isCancelled { return }
            isWaiting = false
            // The listener has words already, so the ones with a time for each can take their time.
            switch body {
            case .lines, .plain: if let better = try? await giver.withWordTimes(track, byHand: false) { await show(better, of: track) }
            default: break
            }
        }
    }

    private func show(_ lyrics: Lyrics, of song: Track) async {
        let read = await Task.detached { (body: lyrics.body, text: lyrics.toCopy) }.value
        guard song.id == track?.id, !Task.isCancelled else { return }
        (state, text, offset) = (.found(read.body), read.text, lyrics.offsetMs)
    }

    /// "Get word-synced lyrics". Returns what became of it, for the listener; nil when another song plays by then.
    func getWordTimes() async -> String? {
        guard let track, let giver, !isLookingForWords else { return nil }
        isLookingForWords = true
        let found: Result<Lyrics?, any Error>
        do { found = .success(try await giver.withWordTimes(track, byHand: true)) } catch { found = .failure(error) }
        guard self.track?.id == track.id else { return nil }
        isLookingForWords = false
        switch found {
        case .success(let better?):
            await show(better, of: track)
            return "Word-synced lyrics added."
        case .success(nil): return "No word-synced lyrics available for this song."
        case .failure: return "Couldn't reach the word-synced lyrics services."
        }
    }

    // MARK: The clock

    /// Which moment of its words the song is at, [heard] seconds into it.
    func clock(_ heard: Double) -> Int { Lyrics.clock(max(0, heard - delay * speed), offsets: offset, outputOffset) }
    /// How fast the song plays: in the time the sound takes to the ear, more of it goes by.
    @ObservationIgnored var speed = 1.0
    /// Where the song has to go for the line that begins at [ms].
    func seek(to ms: Int) -> Double { Lyrics.seek(to: ms, offsets: offset, outputOffset) }

    func setOffset(_ ms: Int) {
        guard let track, let giver else { return }
        offset = min(max(ms, -Lyrics.mostOffset), Lyrics.mostOffset)
        Task { [offset] in await giver.setOffset(offset, of: track) }
    }

    func setOutputOffset(_ ms: Int) {
        guard let output else { return }
        outputOffset = min(max(ms, -Lyrics.mostOutputOffset), Lyrics.mostOutputOffset)
        var all = defaults.dictionary(forKey: "lyricsOutputOffsets") as? [String: Int] ?? [:]
        all[output.key] = outputOffset == 0 ? nil : outputOffset
        defaults.set(all, forKey: "lyricsOutputOffsets")
    }

    func routeChanged() {
        let now = currentOutput()
        (output, delay) = (now?.0, now?.delay ?? 0)
        outputOffset = output.flatMap { (defaults.dictionary(forKey: "lyricsOutputOffsets") as? [String: Int])?[$0.key] } ?? 0
    }

    static func route() -> (Output, delay: Double)? {
        let session = AVAudioSession.sharedInstance()
        guard let port = session.currentRoute.outputs.first else { return nil }
        return (Output(key: "\(port.portType.rawValue) \(port.portName)", name: port.portName), session.outputLatency)
    }

    // MARK: Downloads

    /// A song came in: its words are fetched too, so that they are there without the network.
    func fetch(_ track: Track) {
        downloaded.append(track)
        guard fetching == nil, let giver else { return }
        fetching = Task {
            while !downloaded.isEmpty {
                let next = downloaded.removeFirst()
                if await giver.kept(for: next) == nil { _ = try? await giver.find(next, isWatched: false) }
            }
            fetching = nil
        }
    }
}
