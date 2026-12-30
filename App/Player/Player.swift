import AVFoundation
import MediaPlayer
import Observation
import StashKit

/// Plays the queue through AVAudioEngine, so the equalizer and tuning can sit in the chain later, as on Android. A song's sound comes from its
/// file on this phone, or streams (`StreamReader`).
/// The next song is handed over a few seconds early, so songs of one format run together without a gap.
@MainActor @Observable
final class Player {
    private(set) var queue = PlayQueue()
    /// The listener wants it to play. While the sound of a song that streams isn't here yet, `isBuffering` is true too.
    private(set) var isPlaying = false
    private(set) var isBuffering = false
    private(set) var position = 0.0
    private(set) var duration = 0.0
    /// What the playing song's sound is, when it streams.
    private(set) var about: SoundAbout?
    /// How fast it plays, at the same pitch: 1 is as it was made. It holds until Stash is closed, as on Android.
    private(set) var speed = 1.0

    var current: Track? { queue.current?.track }
    /// Raised with each queue that takes the place of the one before: a station belongs to one.
    @ObservationIgnored private(set) var queueNumber = 0
    /// Told when another song plays, when playing starts or stops, and when the queue has changed.
    @ObservationIgnored var onChange: () -> Void = {}

    @ObservationIgnored private let library: Library
    @ObservationIgnored private let streams: Streams?
    @ObservationIgnored private let engine = AVAudioEngine()
    @ObservationIgnored private let node = AVAudioPlayerNode()
    /// Between the two while the speed isn't 1, and while the equalizer is on. Otherwise the sound goes past them, untouched.
    @ObservationIgnored private let stretch = AVAudioUnitTimePitch()
    @ObservationIgnored private let shaper = SoundShaper()
    private struct Way: Equatable { var isStretched = false, isShaped = false }
    @ObservationIgnored private var way = Way()
    @ObservationIgnored private var equalizer = Equalizer()
    @ObservationIgnored private var isComparing = false
    @ObservationIgnored private var sounding: Voice?
    @ObservationIgnored private var handedOver: Voice?
    /// The song that streams next, being found while this one still plays.
    @ObservationIgnored private var ahead: Ahead?
    /// Finds the sound of the song that is to stream now.
    @ObservationIgnored private var opening: Task<Void, Never>?
    /// How many seconds of a stream have to be here before it plays: more after it ran dry.
    @ObservationIgnored private var enough = Player.toStart
    /// How many songs in a row couldn't be played.
    @ObservationIgnored private var misses = 0
    /// The place in the queue whose stream was opened once more, because it stopped working.
    @ObservationIgnored private var openedAgain: UUID?
    /// Raised whenever what was scheduled is thrown away: the ends it reports no longer count.
    @ObservationIgnored private var generation = 0
    /// The song that is being heard, and what it counts as so far.
    @ObservationIgnored private var hearing: Hearing?
    /// Since when it has sounded without a break: this phone's own clock, in seconds.
    @ObservationIgnored private var soundsSince: TimeInterval?
    @ObservationIgnored private let rule: Listen.Rule
    @ObservationIgnored private var resumeAfterInterruption = false
    @ObservationIgnored private var ticker: Timer?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    /// What was last written, so a queue is only written when it changed.
    @ObservationIgnored private var keptQueue: SavedQueue?
    @ObservationIgnored private var keptPosition = 0.0

    private static let toStart = 0.8, toGoOn = 4.0

    private struct Hearing {
        /// Its place in the queue.
        let id: UUID
        var listen: Listen
        /// The play it is kept as, once it counts, and how much of it was written down last.
        var play: Int64?
        var written = 0.0
    }

    /// A song in the engine, everything counted in its own samples.
    @MainActor private final class Voice {
        /// Its place in the queue.
        let id: UUID
        let format: AVAudioFormat
        /// Where in the song it began, and how long the song is.
        let start, length: AVAudioFramePosition
        /// Which of the node's own samples it began at.
        var nodeStart: AVAudioFramePosition
        /// How much of it the engine has been given, and whether that is all there is.
        var given: AVAudioFramePosition = 0
        var isWhole = false
        /// What gives it its sound, when it streams, and who fetches it.
        let reader: StreamReader?
        var feeding: Task<Void, Never>?

        init(_ id: UUID, _ format: AVAudioFormat, start: AVAudioFramePosition, length: AVAudioFramePosition, nodeStart: AVAudioFramePosition, reader: StreamReader? = nil) {
            self.id = id; self.format = format; self.start = start; self.length = length; self.nodeStart = nodeStart; self.reader = reader
        }

        var seconds: Double { Double(length) / format.sampleRate }

        func end() {
            feeding?.cancel()
            if let reader { Task { await reader.close() } }
        }
    }

    @MainActor private final class Ahead {
        let id: UUID, track: Int64
        let work: Task<StreamReader, any Error>
        var reader: StreamReader?

        init(_ id: UUID, _ track: Track, _ streams: Streams) {
            self.id = id
            self.track = track.id
            work = Task {
                let reader = try await streams.open(track)
                try await reader.prepare()
                return reader
            }
            Task { [weak self, work] in
                let found = try? await work.value
                self?.reader = found
            }
        }

        func end() {
            work.cancel()
            Task { [work] in
                let found = try? await work.value
                await found?.close()
            }
        }
    }

    init(library: Library, streams: Streams? = nil, rule: Listen.Rule = Listen.Rule()) {
        self.library = library
        self.streams = streams
        self.rule = rule
        engine.attach(node)
        for unit in [stretch, shaper.filters, shaper.limiter] { engine.attach(unit) }
        engine.connect(node, to: engine.mainMixerNode, format: nil)
        listen()
        takeRemoteCommands()
        library.onArrival = { [weak self] in self?.arrived($0, $1) }
        restore()
    }

    /// A song of the queue that streams has a file now. What plays goes on as it is.
    private func arrived(_ song: Int64, _ track: Track) {
        guard queue.entries.contains(where: { $0.track.id == -song }) else { return }
        queue.replace(-song, with: track)
        keepQueue()
    }

    // MARK: Between launches

    private struct KeptPosition: Codable { let seconds: Double }
    private var queueFile: URL { library.folder.appending(path: "queue.json") }
    private var positionFile: URL { library.folder.appending(path: "position.json") }

    /// The last queue, on its song and place, paused.
    func restore() {
        guard current == nil, let data = try? Data(contentsOf: queueFile), let saved = try? JSONDecoder().decode(SavedQueue.self, from: data) else { return }
        let known = library.songs(for: saved)
        guard let (found, keptSong) = PlayQueue.restored(saved, from: known.songs, files: known.files) else { return }
        queue = found
        keptQueue = saved
        let kept = (try? Data(contentsOf: positionFile)).flatMap { try? JSONDecoder().decode(KeptPosition.self, from: $0) }
        load(at: keptSong ? kept?.seconds ?? 0 : 0, playing: false)
    }

    private func keepQueue() {
        let saved = queue.saved
        guard saved != keptQueue else { return }
        keptQueue = saved
        if let data = try? JSONEncoder().encode(saved) { try? data.write(to: queueFile, options: .atomic) }
    }

    private func keepPosition() {
        keptPosition = position
        if let data = try? JSONEncoder().encode(KeptPosition(seconds: position)) { try? data.write(to: positionFile, options: .atomic) }
    }

    // MARK: What the screens ask for

    /// [list]: what they are played from, for Your listening.
    func play(_ tracks: [Track], from start: Int = 0, as list: PlayedFrom = .alone) {
        guard !tracks.isEmpty else { return }
        var rng = SystemRandomNumberGenerator()
        queue.play(tracks.map(library.arrival), from: start, as: list, using: &rng)
        queueNumber += 1
        misses = 0
        load(playing: true, isAsked: true)
    }

    func shuffle(_ tracks: [Track], as list: PlayedFrom = .alone) {
        setShuffled(true)
        play(tracks, from: tracks.isEmpty ? 0 : Int.random(in: 0..<tracks.count), as: list)
    }

    func toggle() { isPlaying ? pause() : resume() }

    func resume() {
        guard current != nil, !isPlaying else { return }
        if sounding == nil, opening == nil { load(at: position, playing: true, isAsked: true) } else { start() }
    }

    func pause() {
        guard isPlaying else { return }
        position = now()
        hear()
        node.pause()
        engine.pause()
        isPlaying = false
        isBuffering = false
        soundsSince = nil
        writeHeard()
        stopTicking()
        publish()
    }

    /// 1 is what the listener set the phone to: the sleep timer goes down from there. A song that is loaded meanwhile keeps to it.
    func setVolume(_ volume: Float) { engine.mainMixerNode.outputVolume = volume }
    var volume: Float { engine.mainMixerNode.outputVolume }

    func setSpeed(_ wanted: Double) {
        let wanted = min(max(wanted, PlaybackSpeed.range.lowerBound), PlaybackSpeed.range.upperBound)
        guard wanted != speed else { return }
        // What was heard until now was heard at the speed it had.
        hear()
        let place = now()
        speed = wanted
        stretch.rate = Float(wanted)
        // The way through the engine changes only between 1 and any other.
        if !takeWay(from: place) { publish() }
    }

    /// Takes the equalizer as it is now. [comparing]: the song as it was made, at the same loudness.
    func setEqualizer(_ wanted: Equalizer, comparing: Bool = false) {
        (equalizer, isComparing) = (wanted, comparing)
        shape()
        takeWay(from: now())
    }
    private func shape() { if equalizer.on { shaper.set(equalizer, comparing: isComparing, rate: node.outputFormat(forBus: 0).sampleRate) } }

    private var wantedWay: Way { Way(isStretched: speed != 1, isShaped: equalizer.on) }
    /// Where the sound's way through the engine isn't the wanted one, the song goes on by the new one from [place].
    @discardableResult
    private func takeWay(from place: Double) -> Bool {
        guard sounding != nil, way != wantedWay else { return false }
        seek(to: place)
        return true
    }

    /// Song that has to be ready, for as many seconds as [seconds] at this speed. Slower than 1, a second of song lasts longer anyway.
    private func ready(_ seconds: Double) -> Double { seconds * max(1, speed) }

    func next() { if queue.advance(skipping: true) { load(playing: isPlaying) } }

    /// Back to the start of the song, or to the one before within its first three seconds.
    func previous() {
        if now() > 3 || !queue.goBack() { seek(to: 0) } else { load(playing: isPlaying) }
    }

    func jump(to id: UUID) { if queue.jump(to: id) { misses = 0; load(playing: true, isAsked: true) } }

    func seek(to seconds: Double) {
        guard current != nil else { return }
        let place = duration > 0 ? min(max(0, seconds), max(0, duration - 0.05)) : max(0, seconds)
        if let voice = sounding, voice.reader != nil { again(voice, at: place) } else { load(at: place, playing: isPlaying) }
    }

    func setShuffled(_ on: Bool) {
        var rng = SystemRandomNumberGenerator()
        edit { $0.setShuffled(on, using: &rng) }
    }

    func setRepeat(_ mode: RepeatMode) { edit { $0.repeatMode = mode } }
    func cycleRepeat() { setRepeat(queue.repeatMode == .off ? .all : queue.repeatMode == .all ? .one : .off) }

    func playNext(_ track: Track) { current == nil ? play([track]) : edit { $0.playNext(track) } }
    func addToQueue(_ track: Track) { current == nil ? play([track]) : edit { $0.append(track) } }
    /// The song goes on, and [tracks] follow it in place of the rest of the queue.
    func lead(_ tracks: [Track], as list: PlayedFrom) {
        queueNumber += 1
        edit { $0.lead(tracks.map(library.arrival), as: list) }
    }
    /// Adds a station's songs at the end. Returns how many weren't in the queue yet.
    @discardableResult
    func join(_ tracks: [Track], as list: PlayedFrom) -> Int {
        var count = 0
        edit { count = $0.join(tracks.map(library.arrival), as: list) }
        return count
    }
    func removeFromQueue(_ id: UUID) { edit { $0.remove(id) } }
    func moveUpNext(from: Int, to: Int) { edit { $0.moveUpNext(from: from, to: to) } }

    /// Takes a deleted song out of the queue; when it's the one playing, the next one plays.
    func forget(_ track: Track) {
        if current?.id == track.id {
            let playing = isPlaying, gone = queue.current?.id
            while current?.id == track.id, queue.advance(skipping: true), queue.current?.id != gone {}
            if current?.id == track.id { stop() } else { load(playing: playing) }
        }
        for e in queue.entries where e.track.id == track.id { removeFromQueue(e.id) }
    }

    // MARK: The engine

    private func stop() {
        endHearing()
        discard()
        dropAhead()
        queue = PlayQueue()
        queueNumber += 1
        isPlaying = false
        position = 0
        duration = 0
        stopTicking()
        publish()
    }

    /// Changes the queue. When that changes what follows and the old one was already handed over, the song is loaded again where it is.
    private func edit(_ change: (inout PlayQueue) -> Void) {
        change(&queue)
        keepQueue()
        if let handedOver, handedOver.id != queue.following()?.id { seek(to: now()) }
        onChange()
    }

    private func discard() {
        hear()
        soundsSince = nil
        generation += 1
        opening?.cancel()
        opening = nil
        sounding?.end()
        handedOver?.end()
        (sounding, handedOver, about) = (nil, nil, nil)
        isBuffering = false
        node.stop()
    }

    /// Puts the queue's current song in the engine. One that can't be opened is passed over. [isAsked]: the listener chose this very song: when
    /// it can't stream now they are told so, and nothing else plays in its place.
    private func load(at seconds: Double = 0, playing: Bool, isAsked: Bool = false) {
        if hearing?.id != queue.current?.id { endHearing() }
        discard()
        var seconds = seconds
        for _ in queue.entries {
            guard let entry = queue.current else { break }
            if ahead?.id != entry.id { dropAhead() }
            let track = library.current(entry.track)
            guard track.isHere else { return stream(entry, at: seconds, playing: playing, isAsked: isAsked) }
            if let file = try? AVAudioFile(forReading: library.fileURL(track)), file.length > 0 {
                let rate = file.processingFormat.sampleRate, start = min(AVAudioFramePosition(seconds * rate), file.length - 1)
                let voice = Voice(entry.id, file.processingFormat, start: start, length: file.length, nodeStart: 0)
                connect(voice.format)
                sounding = voice
                duration = voice.seconds
                position = Double(start) / rate
                schedule(file, voice)
                misses = 0
                isPlaying = false
                if playing { self.start() } else { stopTicking(); publish() }
                return
            }
            library.message = "Couldn't play \(track.title)"
            let isThere = FileManager.default.fileExists(atPath: library.fileURL(track).path(percentEncoded: false))
            Self.note("song \(track.id) (\(track.format)) passed over: its file \(isThere ? "can't be read" : "is missing")")
            seconds = 0
            guard queue.advance(skipping: true) else { break }
        }
        halt()
    }

    private func halt() {
        discard()
        isPlaying = false
        stopTicking()
        publish()
    }

    private func connect(_ format: AVAudioFormat) {
        guard node.outputFormat(forBus: 0) != format || way != wantedWay else { return }
        way = wantedWay
        let stops: [AVAudioNode] = [node] + (way.isStretched ? [stretch] : []) + (way.isShaped ? [shaper.filters, shaper.limiter] : [])
        for unit in [node, stretch, shaper.filters, shaper.limiter] { engine.disconnectNodeOutput(unit) }
        for (from, to) in zip(stops, stops.dropFirst() + [engine.mainMixerNode]) { engine.connect(from, to: to, format: format) }
        shape()
    }

    /// The audio session and the engine, ready to play. In the background they also keep Stash going while a stream is fetched.
    private func wake() -> Bool {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default)
            try session.setActive(true)
            if !engine.isRunning { try engine.start() }
            return true
        } catch {
            isPlaying = false
            isBuffering = false
            stopTicking()
            library.message = "Playback couldn't start. \(error.localizedDescription)"
            Self.note("couldn't start: \(Journal.words(error))")
            return false
        }
    }

    private func start() {
        if wake() {
            isPlaying = true
            isBuffering = !hasEnough
            if !isBuffering { node.play() }
            hear(begins: true)
            startTicking()
        }
        publish()
    }

    private func schedule(_ file: AVAudioFile, _ voice: Voice) {
        let generation = generation
        voice.given = file.length - voice.start
        voice.isWhole = true
        node.scheduleSegment(file, startingFrame: voice.start, frameCount: AVAudioFrameCount(voice.given), at: nil, completionCallbackType: .dataPlayedBack) { @Sendable [weak self] _ in
            Task { @MainActor in self?.ended(generation) }
        }
    }

    private func ended(_ generation: Int) {
        guard generation == self.generation, let done = sounding else { return }
        position = duration
        endHearing()
        if let next = handedOver, next.id == queue.following()?.id, queue.advance() {
            done.end()
            handedOver = nil
            sounding = next
            about = next.reader?.about
            duration = next.seconds
            enough = Self.toStart
            position = now()
            hear(begins: true)
            publish()
        } else if queue.advance() {
            load(playing: isPlaying)
        } else {
            load(playing: false) // the end: back to the start of the last song, paused
        }
    }

    /// Hands the next song to the engine once this one is nearly over. Another format needs the engine set up again, at the change. One that
    /// streams is looked for a little before that, and no earlier: a song skipped until then would have cost data, and some of the day's Tidal.
    private func handOver() {
        guard handedOver == nil, let sounding, let next = queue.following() else { return }
        let left = duration - position, track = library.current(next.track), nodeStart = sounding.nodeStart + sounding.given
        if track.isHere {
            guard left < ready(5), sounding.isWhole, let file = try? AVAudioFile(forReading: library.fileURL(track)), file.length > 0, file.processingFormat == sounding.format else { return }
            let voice = Voice(next.id, sounding.format, start: 0, length: file.length, nodeStart: nodeStart)
            handedOver = voice
            schedule(file, voice)
        } else if left < ready(25), let streams {
            if ahead?.id != next.id || ahead?.track != track.id {
                dropAhead()
                ahead = Ahead(next.id, track, streams)
            }
            guard left < ready(12), sounding.isWhole, let reader = ahead?.reader, reader.format == sounding.format else { return }
            ahead = nil
            let voice = Voice(next.id, sounding.format, start: 0, length: AVAudioFramePosition(reader.length), nodeStart: nodeStart, reader: reader)
            handedOver = voice
            feed(voice)
        }
    }

    private func dropAhead() {
        ahead?.end()
        ahead = nil
    }

    // MARK: Songs that stream

    /// Finds the sound of the song, and plays it once enough is here. One that isn't to play yet, as after a start of Stash, isn't looked for.
    private func stream(_ entry: PlayQueue.Entry, at seconds: Double, playing: Bool, isAsked: Bool) {
        let track = entry.track
        duration = Double(track.durationMs) / 1000
        // A service's word for how long a song is isn't exact.
        position = seconds
        isPlaying = playing
        guard playing else { stopTicking(); return publish() }
        let found = ahead?.track == track.id ? ahead?.work : nil
        if found == nil { dropAhead() }
        ahead = nil
        guard wake() else { return publish() }
        isBuffering = true
        startTicking()
        let generation = generation
        opening = Task { [weak self, streams] in
            do {
                guard let streams else { throw Streams.Refusal.offline }
                let reader: StreamReader
                if let ready = try? await found?.value { reader = ready } else { reader = try await streams.open(track) }
                guard let self, generation == self.generation else { return await reader.close() }
                opening = nil
                begin(entry.id, reader, at: seconds)
            } catch {
                guard let self, generation == self.generation else { return }
                opening = nil
                failed(error, isAsked: isAsked)
            }
        }
        publish()
    }

    private func begin(_ id: UUID, _ reader: StreamReader, at seconds: Double, after before: Task<Void, Never>? = nil) {
        let rate = reader.format.sampleRate, length = AVAudioFramePosition(reader.length), start = max(0, min(AVAudioFramePosition(seconds * rate), length - 1))
        let voice = Voice(id, reader.format, start: start, length: length, nodeStart: 0, reader: reader)
        connect(voice.format)
        sounding = voice
        about = reader.about
        duration = voice.seconds
        position = Double(start) / rate
        enough = Self.toStart
        feed(voice, after: before)
        publish()
    }

    /// The same stream from another place. Whatever was fetching for it stops first: only one may read at a time.
    private func again(_ voice: Voice, at seconds: Double) {
        guard let reader = voice.reader else { return }
        voice.feeding?.cancel()
        sounding = nil
        discard()
        begin(voice.id, reader, at: seconds, after: voice.feeding)
        guard isPlaying else { return }
        if wake() { isBuffering = true; startTicking() }
        publish()
    }

    /// Gives the engine the song's sound, up to twenty seconds ahead, until the song is over.
    private func feed(_ voice: Voice, after before: Task<Void, Never>? = nil) {
        guard let reader = voice.reader else { return }
        let generation = generation, start = Int(voice.start)
        voice.feeding = Task { [weak self] in
            await before?.value
            // The one before the last that came: only when nothing follows is it known to be the end.
            var held: AVAudioPCMBuffer?, tries = 0, hasStarted = false
            while !Task.isCancelled {
                do {
                    if !hasStarted { try await reader.start(at: start) }
                    hasStarted = true
                    let next = try await reader.next()
                    guard let self, !Task.isCancelled, generation == self.generation else { return }
                    tries = 0
                    if let held { give(held, of: voice, isLast: next == nil) }
                    guard let next else {
                        if held == nil { return broke(UnknownSound("nothing to play"), voice) }
                        voice.isWhole = true
                        return goOn()
                    }
                    held = next.buffer
                    goOn()
                    while left(in: voice) > ready(20) {
                        try await Task.sleep(for: .milliseconds(500))
                        guard generation == self.generation else { return }
                    }
                } catch {
                    guard let self, !Task.isCancelled, generation == self.generation else { return }
                    // A tunnel: what is here plays on, and for a minute or so after that the rest is asked for again.
                    guard error is URLError, tries < 20 else { return broke(error, voice) }
                    if tries == 0 { Self.note("the stream stopped: \(Journal.words(error))") }
                    tries += 1
                    try? await Task.sleep(for: .seconds(3))
                }
            }
        }
    }

    private func give(_ buffer: AVAudioPCMBuffer, of voice: Voice, isLast: Bool) {
        voice.given += AVAudioFramePosition(buffer.frameLength)
        guard isLast else { return node.scheduleBuffer(buffer, completionHandler: nil) }
        let generation = generation
        node.scheduleBuffer(buffer, at: nil, options: [], completionCallbackType: .dataPlayedBack) { @Sendable [weak self] _ in
            Task { @MainActor in self?.ended(generation) }
        }
    }

    /// How many seconds the engine can play before it needs more of [voice].
    private func left(in voice: Voice) -> Double {
        guard let sounding else { return 0 }
        let rate = sounding.format.sampleRate, at = sounding.nodeStart + AVAudioFramePosition(now() * rate) - sounding.start
        return Double(voice.nodeStart + voice.given - at) / rate
    }

    private var hasEnough: Bool { sounding.map { $0.isWhole || left(in: $0) >= ready(enough) } ?? false }

    /// More has come in: a song that waited for it plays.
    private func goOn() {
        guard isPlaying, isBuffering, hasEnough else { return }
        guard wake() else { return publish() }
        node.play()
        isBuffering = false
        hear(begins: true)
        misses = 0
        publish()
    }

    /// The engine is about to run out of a song that streams: it waits until there is enough again.
    private func watch() {
        guard let sounding, !isBuffering, !sounding.isWhole, left(in: sounding) < ready(0.25) else { return }
        // The node counts on while it has nothing to play: what comes next begins where it is then.
        if let time = node.lastRenderTime, time.isSampleTimeValid, let played = node.playerTime(forNodeTime: time) {
            sounding.nodeStart += max(0, played.sampleTime - sounding.nodeStart - sounding.given)
        }
        position = now()
        hear()
        node.pause()
        isBuffering = true
        soundsSince = nil
        enough = Self.toGoOn
        Self.note("waits for the stream")
        publish()
    }

    /// A stream that stopped working is opened once more, where it is: its source may give another address, or another may have the song.
    private func broke(_ error: any Error, _ voice: Voice) {
        guard voice === sounding else { handedOver = nil; return voice.end() }
        position = now()
        guard openedAgain != voice.id, !(error is URLError) else { return failed(error, isAsked: false) }
        openedAgain = voice.id
        Self.note("the stream is opened again: \(Journal.words(error))")
        load(at: position, playing: isPlaying)
    }

    /// The song can't stream now. When nothing can, what is on this phone still plays; when it is only this song, the next one does.
    private func failed(_ error: any Error, isAsked: Bool) {
        guard let track = current else { return }
        let isGone = [.notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .timedOut, .cannotFindHost, .cannotConnectToHost].contains((error as? URLError)?.code)
        if let refusal = error as? Streams.Refusal ?? (isGone ? .connection : nil) {
            if !isAsked, let next = queue.upNext.first(where: { library.current($0.track).isHere }), queue.jump(to: next.id) { return load(playing: isPlaying) }
            library.message = isAsked ? refusal.words : refusal.rest
            return halt()
        }
        library.message = "Couldn't play \(track.title)"
        Self.note("song \(track.stream?.id ?? track.id) didn't stream: \(Journal.words(error))")
        misses += 1
        // Three in a row: it isn't the songs.
        guard misses < 3, queue.advance(skipping: true) else { return halt() }
        load(playing: isPlaying)
    }

    // MARK: What is heard

    /// Counts the time the song has sounded since the last look: each quarter of a second, and before anything that ends or breaks off the
    /// sound. [begins]: a song that is new begins to count.
    private func hear(begins: Bool = false) {
        let time = ProcessInfo.processInfo.systemUptime, isSounding = isPlaying && !isBuffering && sounding != nil
        defer { soundsSince = isSounding ? time : nil }
        if begins, hearing == nil, isSounding, let entry = queue.current {
            hearing = Hearing(id: entry.id, listen: Listen(library.current(entry.track), length: duration, at: Date(), rule: rule, from: entry.from))
            library.onStart(entry.track, duration)
        }
        guard let since = soundsSince, hearing != nil else { return }
        // In seconds of the song, as on Android: at twice the speed twice as many.
        if hearing?.listen.sounded((time - since) * speed) == true, let listen = hearing?.listen {
            hearing?.play = library.add(listen)
            hearing?.written = listen.heard
        }
    }

    /// Writes down how long the song has been heard: iOS may end Stash while it is paused.
    private func writeHeard() {
        guard let now = hearing, let play = now.play, now.listen.heard - now.written >= 1 else { return }
        library.setHeard(now.listen, of: play)
        hearing?.written = now.listen.heard
    }

    /// The song is over, or the listener has moved on from it.
    private func endHearing() {
        guard hearing != nil else { return soundsSince = nil }
        hear()
        writeHeard()
        if let listen = hearing?.listen, listen.isSkip(at: position) { library.skipped(listen, at: position) }
        (hearing, soundsSince) = (nil, nil)
    }

    // MARK: The clock

    /// Where in the song the sound is at this very moment. `position` follows it four times a second.
    var heard: Double { now() }

    private func now() -> Double {
        guard isPlaying, !isBuffering, let sounding, let time = node.lastRenderTime, time.isSampleTimeValid,
              let played = node.playerTime(forNodeTime: time) else { return position }
        let frame = sounding.start + played.sampleTime - sounding.nodeStart
        return min(max(0, Double(frame) / sounding.format.sampleRate), duration)
    }

    private func startTicking() {
        ticker?.invalidate()
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isPlaying else { return }
                self.position = self.now()
                self.hear(begins: true)
                self.watch()
                self.handOver()
                if abs(self.position - self.keptPosition) >= 5 { self.keepPosition() }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        ticker = timer
    }

    private func stopTicking() {
        ticker?.invalidate()
        ticker = nil
    }

    private static func note(_ what: String) { Journal.shared.note("player", what) }

    // MARK: Calls, headphones, the lock screen

    private func listen() {
        func on(_ name: Notification.Name, _ object: Any?, _ work: @escaping @MainActor (Player, Notification) -> Void) {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: object, queue: .main) { [weak self] note in
                MainActor.assumeIsolated { if let self { work(self, note) } }
            })
        }
        on(AVAudioSession.interruptionNotification, nil) { player, note in
            let type = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init)
            if type == .began {
                Self.note("interrupted\(player.isPlaying ? " while playing" : "")")
                player.resumeAfterInterruption = player.isPlaying
                player.pause()
            } else if type == .ended {
                let options = AVAudioSession.InterruptionOptions(rawValue: note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0)
                if player.resumeAfterInterruption, options.contains(.shouldResume) { player.resume() }
                player.resumeAfterInterruption = false
            }
        }
        on(AVAudioSession.routeChangeNotification, nil) { player, note in
            // Headphones pulled out: pause, never play on out loud.
            let reason = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt).flatMap(AVAudioSession.RouteChangeReason.init)
            if reason == .oldDeviceUnavailable { player.pause() }
            let outputs = AVAudioSession.sharedInstance().currentRoute.outputs.map(\.portType.rawValue).joined(separator: ", ")
            Self.note("sound goes to \(outputs.isEmpty ? "nothing" : outputs) (reason \(reason?.rawValue ?? 0))")
        }
        on(.AVAudioEngineConfigurationChange, engine) { player, _ in
            // The output changed and the engine stopped itself: carry on from the same place.
            if !player.engine.isRunning, player.isPlaying { player.reload() }
        }
        on(AVAudioSession.mediaServicesWereResetNotification, nil) { player, _ in
            Self.note("iOS started its audio again")
            if player.current != nil { player.reload() }
        }
    }

    /// The engine was stopped or thrown away under the song: from the same place again.
    private func reload() {
        if opening != nil { if wake() { return } } else { seek(to: position) }
    }

    private func takeRemoteCommands() {
        let remote = MPRemoteCommandCenter.shared()
        func on(_ command: MPRemoteCommand, _ work: @escaping @MainActor (Player, MPRemoteCommandEvent) -> Void) {
            command.addTarget { @Sendable [weak self] event in
                MainActor.assumeIsolated {
                    guard let self, self.current != nil else { return .noActionableNowPlayingItem }
                    work(self, event)
                    return .success
                }
            }
        }
        on(remote.playCommand) { p, _ in p.resume() }
        on(remote.pauseCommand) { p, _ in p.pause() }
        on(remote.togglePlayPauseCommand) { p, _ in p.toggle() }
        on(remote.nextTrackCommand) { p, _ in p.next() }
        on(remote.previousTrackCommand) { p, _ in p.previous() }
        on(remote.changePlaybackPositionCommand) { p, event in
            if let to = (event as? MPChangePlaybackPositionCommandEvent)?.positionTime { p.seek(to: to) }
        }
    }

    /// Tells the lock screen and Control Center what's playing. They run the clock themselves between calls.
    private func publish() {
        keepQueue()
        keepPosition()
        onChange()
        let center = MPNowPlayingInfoCenter.default()
        guard let track = current else { center.nowPlayingInfo = nil; return }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyArtist: track.artist,
            MPMediaItemPropertyAlbumTitle: track.album,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: position,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying && !isBuffering ? speed : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
        ]
        if let name = track.artName { if let image = Covers.shared.load(name, side: 600) { info[MPMediaItemPropertyArtwork] = Self.artwork(image) } } else if let url = track.stream?.artURL {
            if let image = RemoteCovers.shared.remembered(url, side: 600) { info[MPMediaItemPropertyArtwork] = Self.artwork(image) } else {
                Task { if await RemoteCovers.shared.load(url, side: 600) != nil, current?.id == track.id { publish() } }
            }
        }
        center.nowPlayingInfo = info
    }

    /// The system asks for the picture off the main thread, so this closure can't belong to the player.
    private nonisolated static func artwork(_ image: UIImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }
}
