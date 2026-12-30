import AVFoundation
import StashKit

/// The music under a recap (Android's RecapAudio): a song for each card, from a third of the way in, on a player of its own, so it never counts as listening. What
/// Stash was playing pauses for it and goes on after it. A song that can't be had is silence: a story is no place to say why.
@MainActor
final class RecapMusic {
    /// The song that sounds or is being found, for the tests.
    private(set) var song: Track?
    var isSounding: Bool { node.isPlaying }
    /// Headphones pulled out, a call, or something else that plays: this story stays silent from there on.
    private(set) var isSilenced = false
    private(set) var isOn = false

    private let library: Library, player: Player
    private let engine = AVAudioEngine(), node = AVAudioPlayerNode()
    /// Stash was playing when the story began.
    private var goesOn = false
    private var isHeld = false
    private var reader: StreamReader?
    private var change: Task<Void, Never>?
    private var fade: Task<Void, Never>?
    /// The song of the card is in the engine.
    private var isReady = false
    /// Seconds of a stream that the engine has and hasn't played yet.
    private var waiting = 0.0
    private var round = 0
    /// The music is on its way out, and what played before comes back after it.
    private var comesBack = false
    private var observers: [NSObjectProtocol] = []
    /// Where in a song of so many seconds it begins.
    private let start: (Double) -> Double
    /// Opens a song that isn't on this phone.
    private let open: (Track) async throws -> StreamReader
    /// Told when a song begins to sound, or that it can't be had.
    var onBegin: (_ worked: Bool) -> Void = { _ in }

    private static let fadeSeconds = 0.4

    init(library: Library, streams: Streams, player: Player, from start: @escaping (Double) -> Double = { Recaps.start(in: $0) }, open: ((Track) async throws -> StreamReader)? = nil) {
        (self.library, self.player, self.start) = (library, player, start)
        self.open = open ?? { try await streams.taste($0) }
        engine.attach(node)
    }

    func begin() {
        guard !isOn, !isSilenced else { return }
        change?.cancel()
        isOn = true
        goesOn = player.isPlaying || comesBack
        comesBack = false
        if player.isPlaying { player.pause() }
        listen()
    }

    /// The story is over, or its music is turned off.
    func end(goingOn: Bool = true) {
        guard isOn else { return }
        (isOn, song) = (false, nil)
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers = []
        comesBack = goingOn && goesOn && !isSilenced
        goesOn = false
        change?.cancel()
        change = Task {
            fade?.cancel()
            await fade(to: 0)
            guard !Task.isCancelled else { return }
            stop(keepsChange: true)
            engine.stop()
            if comesBack { player.resume() }
            comesBack = false
        }
    }

    /// What sounds under the card that is on; nil when its song is gone. The same one just goes on.
    func play(_ track: Track?) {
        guard isOn, !isSilenced, track?.id != song?.id else { return }
        song = track
        change?.cancel()
        isReady = false
        change = Task { [weak self] in await self?.turn(to: track) }
    }

    /// Held: a finger is on the story, it is off the screen, or its card is silent.
    func hold(_ held: Bool) {
        guard held != isHeld else { return }
        isHeld = held
        guard isOn, !isSilenced else { return }
        if held {
            fade?.cancel()
            node.pause()
        } else if isReady { sound() }
    }

    // MARK: The engine

    private func turn(to track: Track?) async {
        fade?.cancel()
        await fade(to: 0)
        guard !Task.isCancelled else { return }
        stop(keepsChange: true)
        guard let track else { return }
        let round = round
        if track.isHere {
            guard let file = try? AVAudioFile(forReading: library.fileURL(library.current(track))), file.length > 0 else { return }
            let rate = file.processingFormat.sampleRate, start = AVAudioFramePosition(self.start(Double(file.length) / rate) * rate)
            connect(file.processingFormat)
            node.scheduleSegment(file, startingFrame: start, frameCount: AVAudioFrameCount(file.length - start), at: nil, completionHandler: nil)
            return begins()
        }
        guard let reader = try? await open(track) else {
            if !Task.isCancelled { onBegin(false) }
            return
        }
        guard !Task.isCancelled, round == self.round else { return await reader.close() }
        self.reader = reader
        let rate = reader.format.sampleRate
        do {
            try await reader.start(at: Int(start(Double(reader.length) / rate) * rate))
            connect(reader.format)
            while !Task.isCancelled, let next = try await reader.next(), round == self.round, !Task.isCancelled {
                let seconds = Double(next.buffer.frameLength) / rate
                waiting += seconds
                node.scheduleBuffer(next.buffer, completionHandler: { @Sendable [weak self] in Task { @MainActor in if let self, round == self.round { self.waiting -= seconds } } })
                if !isReady, waiting >= 0.8 { begins() }
                while waiting > 8, round == self.round { try await Task.sleep(for: .milliseconds(400)) }
            }
            if !isReady, waiting > 0, round == self.round, !Task.isCancelled { begins() }
        } catch { if !isReady, round == self.round, !Task.isCancelled { onBegin(false) } }
    }

    private func connect(_ format: AVAudioFormat) {
        guard node.outputFormat(forBus: 0) != format || engine.outputConnectionPoints(for: node, outputBus: 0).isEmpty else { return }
        engine.disconnectNodeOutput(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
    }

    private func begins() {
        node.volume = 0
        isReady = true
        onBegin(true)
        if !isHeld { sound() }
    }

    private func sound() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .default)
            try session.setActive(true)
            if !engine.isRunning { try engine.start() }
        } catch { return }
        node.play()
        fade?.cancel()
        fade = Task { [weak self] in await self?.fade(to: 1) }
    }

    /// From where it is, half the way in half the time.
    private func fade(to volume: Float) async {
        while node.isPlaying, node.volume != volume, !Task.isCancelled {
            let step = Float(0.02 / Self.fadeSeconds)
            node.volume = volume > node.volume ? min(volume, node.volume + step) : max(volume, node.volume - step)
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    private func stop(keepsChange: Bool = false) {
        round += 1
        if !keepsChange { change?.cancel() }
        fade?.cancel()
        isReady = false
        waiting = 0
        node.stop()
        if let reader { Task { await reader.close() } }
        reader = nil
    }

    /// Something else has the sound: this story is over with its own, and doesn't bring back what was playing before.
    func silence() {
        guard isOn, !isSilenced else { return }
        isSilenced = true
        song = nil
        stop()
        engine.stop()
    }

    private func listen() {
        func on(_ name: Notification.Name, _ object: Any?, _ work: @escaping @MainActor (RecapMusic, Notification) -> Void) {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: object, queue: .main) { [weak self] note in
                MainActor.assumeIsolated { if let self { work(self, note) } }
            })
        }
        on(AVAudioSession.interruptionNotification, nil) { music, note in
            if (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt) == AVAudioSession.InterruptionType.began.rawValue { music.silence() }
        }
        on(AVAudioSession.routeChangeNotification, nil) { music, note in
            if (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt) == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue { music.silence() }
        }
        on(.AVAudioEngineConfigurationChange, engine) { music, _ in
            // The output changed and the engine stopped itself: the card's song once more.
            guard !music.engine.isRunning, !music.isSilenced, let song = music.song else { return }
            music.song = nil
            music.play(song)
        }
    }
}
