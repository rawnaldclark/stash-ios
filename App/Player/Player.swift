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
    var isPlaying: Bool { room == nil ? isOn : isMeant }
    var isBuffering: Bool { isDry || (room != nil && isMeant && !isOn) }
    private var isOn = false { didSet { if isOn { waitsUntil = nil } } }
    private var isDry = false
    /// The session that leads this player: what is asked of the player is asked of the room, and only the room moves it.
    private(set) var room: RoomSession?
    /// In a session: the room plays the song, or is about to, and this phone hasn't paused.
    private var isMeant = false
    /// The room's song is over.
    @ObservationIgnored private(set) var hasEnded = false
    /// The room was told that the song is here.
    @ObservationIgnored private var isTold = false
    private(set) var position = 0.0
    private(set) var duration = 0.0
    /// What the playing song's sound is, when it streams.
    private(set) var about: SoundAbout?
    /// How fast it plays, at the same pitch: 1 is as it was made. It holds until Stash is closed, as on Android.
    private(set) var speed = 1.0
    /// What this play of the song goes by as the song's own tuning; nil while nothing is retuned. It is settled as the song begins, and holds to its end.
    private(set) var playedAs: SongTuning?

    var current: Track? { queue.current?.track }
    /// Raised with each queue that takes the place of the one before: a station belongs to one.
    @ObservationIgnored private(set) var queueNumber = 0
    /// Told when another song plays, when playing starts or stops, and when the queue has changed.
    @ObservationIgnored var onChange: () -> Void = {}

    @ObservationIgnored private let library: Library
    @ObservationIgnored private let streams: Streams?
    @ObservationIgnored private let engine = AVAudioEngine()
    /// Two, so that one song can fade into the next: [node] plays the song that is on, and the other one is idle or has the next one. Without
    /// crossfade only one is ever used.
    @ObservationIgnored private let nodes: [AVAudioPlayerNode]
    @ObservationIgnored private var node: AVAudioPlayerNode
    private var spare: AVAudioPlayerNode { node === nodes[0] ? nodes[1] : nodes[0] }
    /// Between the two while the speed isn't 1, and while the equalizer is on. Otherwise the sound goes past them, untouched.
    @ObservationIgnored private let stretch = AVAudioUnitTimePitch()
    @ObservationIgnored private let shaper = SoundShaper()
    /// Where the two meet while crossfade is on: everything behind it hears one song.
    @ObservationIgnored private let meeting = AVAudioMixerNode()
    /// While Tuning isn't at standard each of the two goes through a stage of its own on the way there, since each song is moved from its own pitch. In front
    /// of the stage a mixer, for the node's own volume.
    @ObservationIgnored private let lanes = [AVAudioMixerNode(), AVAudioMixerNode()]
    @ObservationIgnored private let tuners = [AVAudioUnitTimePitch(), AVAudioUnitTimePitch()]
    private var units: [AVAudioNode] { nodes as [AVAudioNode] + lanes + tuners + [meeting, stretch, shaper.filters, shaper.limiter] }
    private struct Way: Equatable { var isStretched = false, isShaped = false, isBlended = false, isTuned = false }
    @ObservationIgnored private var way = Way()
    @ObservationIgnored private var equalizer = Equalizer()
    @ObservationIgnored private var isComparing = false
    /// The volume boost in decibels, and whether a finger is on its slider.
    @ObservationIgnored private var boost = 0
    @ObservationIgnored private var isBoostHeld = false
    @ObservationIgnored private var sounding: Voice? {
        didSet {
            if fade == nil { node.volume = sounding?.gain ?? 1 }
            takePitch()
        }
    }
    @ObservationIgnored private var handedOver: Voice?
    /// With crossfade: the next song, ready on the other node.
    @ObservationIgnored private var incoming: Voice? { didSet { takePitch() } }
    @ObservationIgnored private var fade: Fade?
    /// How many seconds one song fades into the next; 0 is not at all.
    @ObservationIgnored private var crossfade = 0.0
    /// What a song's sound is multiplied by, so that all are equally loud; for one that streams, by how loud its service says it is.
    typealias Level = (_ track: Track, _ stated: Loudness?) -> Float
    /// Nil without loudness normalization.
    @ObservationIgnored private var level: Level?
    /// The concert pitch that every song is brought to, and what is known of each song's own.
    @ObservationIgnored private var tuning = Tuning.standard
    @ObservationIgnored private var tuningOf: ((Track) -> SongTuning)?
    /// Reads a piece of a song that nobody has measured, as it is about to begin.
    @ObservationIgnored private var pieceOf: (@MainActor (Track) async -> SongTuning?)?
    /// The place in the queue whose tuning is settled.
    @ObservationIgnored private var held: (id: UUID, own: SongTuning)?
    /// Versions that the listener picked, by their song's place in the queue: they last as long as that queue.
    private(set) var versions: [UUID: RemoteTrack] = [:]
    /// Told when a song's tuning is settled, and when the pitch it is brought to has changed.
    @ObservationIgnored var onTuned: () -> Void = {}
    /// Given the sound of a song that streams and that nobody has measured, as it comes in.
    @ObservationIgnored var onSound: ((Int64, AVAudioPCMBuffer) -> Void)?
    /// Hears what leaves the stage of the song that is on, and which stage that is.
    @ObservationIgnored private var ear: (@Sendable (AVAudioPCMBuffer) -> Void)?
    @ObservationIgnored private var tapped: Int?
    /// The sleep timer waits for the end of the song: the next one mustn't begin under it.
    @ObservationIgnored var endsWithSong = false { didSet { if endsWithSong { dropIncoming() } } }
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
    /// The listener wants the music to go on when headphones that were pulled out are back.
    @ObservationIgnored var resumesOnReconnect = false {
        didSet {
            guard resumesOnReconnect != oldValue else { return }
            leavesUnpluggingToUs()
            if !resumesOnReconnect { stopWaiting() }
        }
    }
    /// How long it waits for them, in seconds: as Android does.
    @ObservationIgnored var patience = 300.0
    /// They were pulled out while the music played, and nothing else has happened since. Until then they start it again.
    @ObservationIgnored private var waitsUntil: ContinuousClock.Instant? {
        didSet {
            waiting?.cancel()
            waiting = waitsUntil.map { end in
                Task { [weak self] in
                    try? await Task.sleep(until: end, clock: .continuous)
                    if !Task.isCancelled { self?.stopWaiting() }
                }
            }
        }
    }
    @ObservationIgnored private var waiting: Task<Void, Never>?
    var isWaitingForHeadphones: Bool { waitsUntil != nil }
    /// Where the sound goes now.
    private(set) var outputs: [AVAudioSession.Port] = []
    var isOnAirPlay: Bool { outputs.contains(.airPlay) }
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

    /// The song that is on going down while the next one comes up. That one takes over at the end, or as soon as the other is over.
    @MainActor private final class Fade {
        let seconds: Double
        let began = ProcessInfo.processInfo.systemUptime
        var hasTakenOver = false
        var work: Task<Void, Never>?
        init(_ seconds: Double) { self.seconds = seconds }
        var past: Double { ProcessInfo.processInfo.systemUptime - began }
    }
    /// The volume of the song that is on, and whether its sound goes by a mixer of its own: for the tests.
    var songVolume: Float { node.volume }
    var isMixed: Bool { way.isBlended }
    var isShaped: Bool { way.isShaped }
    /// How far the song that is on and the other node's are moved, in cents: for the tests.
    var pitches: (Float, Float) { let lane = lane(of: node); return (tuners[lane].pitch, tuners[1 - lane].pitch) }
    /// How loud the song that is on and the next one are, during a fade: for the tests.
    var levels: (Float, Float)? { fade.map { $0.hasTakenOver ? (0, node.volume) : (node.volume, spare.volume) } }

    /// A song in the engine, everything counted in its own samples.
    @MainActor private final class Voice {
        /// Its place in the queue.
        let id: UUID
        /// What plays it.
        let node: AVAudioPlayerNode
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
        /// The volume that is the song's own, and the tuning it was recorded in.
        var gain: Float
        let track: Int64
        var own: SongTuning
        /// Its tuning is being read right now: it doesn't begin before that is known, or has taken too long.
        var isWaiting = false
        /// Its pitch is on its way: see `turn(to:)`.
        var isTurning = false

        init(_ id: UUID, on node: AVAudioPlayerNode, _ format: AVAudioFormat, _ track: Int64, gain: Float, own: SongTuning, start: AVAudioFramePosition, length: AVAudioFramePosition, nodeStart: AVAudioFramePosition, reader: StreamReader? = nil) {
            self.id = id; self.node = node; self.format = format; self.track = track; self.gain = gain; self.own = own; self.start = start; self.length = length; self.nodeStart = nodeStart; self.reader = reader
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

        init(_ id: UUID, _ track: Track, _ version: RemoteTrack?, _ streams: Streams) {
            self.id = id
            self.track = track.id
            work = Task {
                let reader = if let version { try await streams.open(version: version) } else { try await streams.open(track) }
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
        let nodes = [AVAudioPlayerNode(), AVAudioPlayerNode()]
        (self.nodes, node) = (nodes, nodes[0])
        for unit in units { engine.attach(unit) }
        for stage in tuners + [stretch] { stage.pitch = 0 }
        engine.connect(node, to: engine.mainMixerNode, format: nil)
        outputs = Self.route
        listen()
        takeRemoteCommands()
        library.onArrival = { [weak self] in self?.arrived($0, $1) }
        library.onEdit = { [weak self] in self?.edited($0) }
        restore()
    }

    /// A song of the queue goes by other names now, or has another cover.
    private func edited(_ track: Track) {
        guard queue.entries.contains(where: { $0.track.id == track.id }) else { return }
        queue.replace(track.id, with: track)
        // The lock screen has them too.
        if current?.id == track.id { return publish() }
        keepQueue()
        onChange()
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
        // The listener's own stays as it was.
        guard room == nil else { return }
        let saved = queue.saved
        guard saved != keptQueue else { return }
        keptQueue = saved
        if let data = try? JSONEncoder().encode(saved) { try? data.write(to: queueFile, options: .atomic) }
    }

    private func keepPosition() {
        guard room == nil else { return }
        keptPosition = position
        if let data = try? JSONEncoder().encode(KeptPosition(seconds: position)) { try? data.write(to: positionFile, options: .atomic) }
    }

    // MARK: What the screens ask for

    /// [list]: what they are played from, for Your listening.
    func play(_ tracks: [Track], from start: Int = 0, as list: PlayedFrom = .alone) {
        guard !tracks.isEmpty else { return }
        if let room { return room.set(tracks, at: start) }
        var rng = SystemRandomNumberGenerator()
        queue.play(tracks.map(library.arrival), from: start, as: list, using: &rng)
        queueNumber += 1
        misses = 0
        load(playing: true, isAsked: true)
    }

    func shuffle(_ tracks: [Track], as list: PlayedFrom = .alone) {
        if let room { return tracks.isEmpty ? () : room.set(tracks.shuffled(), at: 0) }
        setShuffled(true)
        play(tracks, from: tracks.isEmpty ? 0 : Int.random(in: 0..<tracks.count), as: list)
    }

    func toggle() { isPlaying ? pause() : resume() }

    func resume() {
        if let room { return room.play() }
        guard current != nil, !isOn else { return }
        if sounding == nil, opening == nil { load(at: position, playing: true, isAsked: true) } else { start() }
    }

    func pause() {
        if let room { return room.pause() }
        stopWaiting()
        halt(keepsAwake: false)
    }
    /// [keepsAwake]: iOS would end Stash in the background, and the room plays on.
    private func halt(keepsAwake: Bool) {
        guard isOn else { return }
        if fade != nil { dropIncoming() }
        position = now()
        hear()
        node.pause()
        if !keepsAwake { engine.pause() }
        isOn = false
        isDry = false
        soundsSince = nil
        writeHeard()
        stopTicking()
        publish()
    }

    /// 1 is what the listener set the phone to: the sleep timer goes down from there. A song that is loaded meanwhile keeps to it.
    func setVolume(_ volume: Float) { engine.mainMixerNode.outputVolume = volume }
    var volume: Float { engine.mainMixerNode.outputVolume }

    func setSpeed(_ wanted: Double) {
        // The room's time goes at one speed.
        if room == nil { takeSpeed(wanted) }
    }
    private func takeSpeed(_ wanted: Double) {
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
    private func shape() { if equalizer.on || way.isShaped || boost > 0 { shaper.set(equalizer, comparing: isComparing, boost: boost, rate: front.outputFormat(forBus: 0).sampleRate) } }

    /// The volume boost, in whole decibels. [isHeld]: its slider is being moved, so a stop at 0 on the way doesn't take the song out of it and back.
    func setBoost(_ db: Int, isHeld: Bool = false) {
        guard db != boost || isHeld != isBoostHeld else { return }
        (boost, isBoostHeld) = (db, isHeld)
        shape()
        takeWay(from: now())
    }
    /// Where the way through the units that shape the sound begins.
    private var front: AVAudioNode { if way.isBlended { meeting } else { node } }

    /// 0: the next song begins where this one ends.
    func setCrossfade(_ seconds: Double) {
        guard seconds != crossfade else { return }
        crossfade = seconds
        if seconds == 0 { dropIncoming() }
        takeWay(from: now())
    }

    /// Every song at a volume of its own from here on, or none.
    func setLevels(_ new: Level?) {
        level = new
        for voice in [sounding, handedOver, incoming] {
            if let voice, let entry = queue.entries.first(where: { $0.id == voice.id }) { voice.gain = gain(of: library.current(entry.track), voice.reader) }
        }
        if fade == nil { node.volume = sounding?.gain ?? 1 }
        takeWay(from: now())
    }
    private func gain(of track: Track, _ reader: StreamReader? = nil) -> Float { level?(track, reader?.about?.loudness) ?? 1 }

    // MARK: Tuning

    /// Where the readings come from.
    func setReadings(_ known: @escaping (Track) -> SongTuning, piece: @escaping @MainActor (Track) async -> SongTuning?) { (tuningOf, pieceOf) = (known, piece) }

    /// Every song at this concert pitch from here on, at the same speed. Between two that aren't standard the pitch changes as the song plays.
    func setTuning(_ hz: Double) {
        let hz = Tuning.sane(hz)
        guard hz != tuning else { return }
        let place = now()
        // Nothing was moved until now: what the song goes by is still to be settled.
        if !isTuned { held = nil }
        tuning = hz
        if !isTuned { playedAs = nil }
        takePitch()
        if !takeWay(from: place), let sounding, isTuned { hold(sounding) }
        onTuned()
    }
    private var isTuned: Bool { Tuning.isRetuned(tuning) }
    private func lane(of node: AVAudioPlayerNode) -> Int { node === nodes[0] ? 0 : 1 }

    /// What a song at this place in the queue goes by: what its play began with, if it is the one that is on.
    private func own(of track: Track, at id: UUID) -> SongTuning { held?.id == id ? held?.own ?? .unmeasured : tuningOf?(track) ?? .unmeasured }

    /// Each stage moves the song of its node.
    private func takePitch() {
        for voice in [sounding, incoming] {
            guard let voice else { continue }
            let stage = tuners[lane(of: voice.node)], cents = Float(Tuning.shift(to: tuning, from: voice.own))
            if stage.pitch != cents { stage.pitch = cents }
        }
    }

    /// The song begins to sound: from here to its end it goes by what is known of it now. A reading that comes later is for its next play.
    private func hold(_ voice: Voice) {
        guard isTuned, held?.id != voice.id || playedAs == nil else { return }
        held = (voice.id, voice.own)
        playedAs = voice.own
        takePitch()
        onTuned()
    }

    /// A song that is about to begin, and that nobody has measured: a piece of it is read, and it waits for that a little (Android's START_WAIT_MS).
    private func settle() {
        guard isTuned, let voice = sounding, held?.id != voice.id, !voice.isWaiting, versions[voice.id] == nil, let track = current.map(library.current) else { return }
        voice.own = tuningOf?(track) ?? .unmeasured
        takePitch()
        guard voice.own == .unmeasured, track.isHere, let pieceOf else { return }
        voice.isWaiting = true
        Task { [weak self] in
            let found = await pieceOf(track)
            self?.begin(voice, as: found)
        }
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            self?.begin(voice, as: nil)
        }
    }
    private func begin(_ voice: Voice, as found: SongTuning?) {
        guard voice.isWaiting else { return }
        voice.isWaiting = false
        if let found { voice.own = found }
        guard voice === sounding else { return }
        takePitch()
        goOn()
    }

    /// The next song begins on the same node, right where this one ends. Its pitch comes with its first sound, not when that end is reported.
    private func turn(to next: Voice) {
        let left = (duration - position) / speed
        guard isTuned, !next.isTurning, left < 0.4, next.own.cents != sounding?.own.cents else { return }
        next.isTurning = true
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0, left)))
            guard let self, handedOver === next, isOn else { return }
            tuners[lane(of: next.node)].pitch = Float(Tuning.shift(to: tuning, from: next.own))
        }
    }

    /// [ear] is given what leaves the stage of the song that is on, until it is nil.
    func listen(with ear: (@Sendable (AVAudioPCMBuffer) -> Void)?) {
        if let tapped { tuners[tapped].removeTap(onBus: 0) }
        (self.ear, tapped) = (ear, nil)
        guard let ear, way.isTuned, tuners[lane(of: node)].outputFormat(forBus: 0).sampleRate > 0 else { return }
        tapped = lane(of: node)
        tuners[lane(of: node)].installTap(onBus: 0, bufferSize: 8_192, format: nil, block: Self.block(ear))
    }
    /// Made outside of the main actor: it is called on a thread of the engine's.
    nonisolated private static func block(_ ear: @escaping @Sendable (AVAudioPCMBuffer) -> Void) -> AVAudioNodeTapBlock { { buffer, _ in ear(buffer) } }

    /// A node's own volume reaches only a mixer that comes right after it: with the equalizer or another speed in between, the song goes through one first.
    private var wantedWay: Way {
        let isStretched = speed != 1 || room != nil, isShaped = equalizer.on || boost > 0 || isBoostHeld && way.isShaped
        return Way(isStretched: isStretched, isShaped: isShaped, isBlended: crossfade > 0 || isTuned || level != nil && (isStretched || isShaped), isTuned: isTuned)
    }
    /// Where the sound's way through the engine isn't the wanted one, the song goes on by the new one from [place].
    @discardableResult
    private func takeWay(from place: Double) -> Bool {
        guard sounding != nil, way != wantedWay else { return false }
        go(to: place)
        return true
    }

    /// Song that has to be ready, for as many seconds as [seconds] at this speed. Slower than 1, a second of song lasts longer anyway.
    private func ready(_ seconds: Double) -> Double { seconds * max(1, speed) }

    func next() {
        if let room { return room.next() }
        if queue.advance(skipping: true) { load(playing: isOn) }
    }

    /// Back to the start of the song, or to the one before within its first three seconds.
    func previous() {
        if let room { return room.previous() }
        if now() > 3 || !queue.goBack() { go(to: 0) } else { load(playing: isOn) }
    }

    /// A swipe back is always to the song before: starting this one again would send its cover away and bring the same back.
    func songBefore() {
        if let room { return room.previous() }
        if queue.goBack() { load(playing: isOn) }
    }

    func jump(to id: UUID) { if room == nil, queue.jump(to: id) { misses = 0; load(playing: true, isAsked: true) } }

    func seek(to seconds: Double) {
        if let room { return room.seek(to: Int(max(0, seconds) * 1000)) }
        go(to: seconds)
    }
    private func go(to seconds: Double) {
        guard current != nil else { return }
        let place = duration > 0 ? min(max(0, seconds), max(0, duration - 0.05)) : max(0, seconds)
        if let voice = sounding, voice.reader != nil { again(voice, at: place) } else { load(at: place, playing: isOn) }
    }

    func setShuffled(_ on: Bool) {
        var rng = SystemRandomNumberGenerator()
        edit { $0.setShuffled(on, using: &rng) }
    }

    func setRepeat(_ mode: RepeatMode) { edit { $0.repeatMode = mode } }
    func cycleRepeat() { setRepeat(queue.repeatMode == .off ? .all : queue.repeatMode == .all ? .one : .off) }

    func playNext(_ track: Track) { playNext([track]) }
    func addToQueue(_ track: Track) { addToQueue([track]) }
    /// Several at once, in their order.
    func playNext(_ tracks: [Track]) { room?.add(tracks, isNext: true) ?? (current == nil ? play(tracks) : edit { for track in tracks { $0.playNext(track) } }) }
    func addToQueue(_ tracks: [Track], as list: PlayedFrom = .alone) { room?.add(tracks, isNext: false) ?? (current == nil ? play(tracks, as: list) : edit { for track in tracks { $0.append(track, from: list) } }) }
    /// The song goes on, and [tracks] follow it in place of the rest of the queue.
    func lead(_ tracks: [Track], as list: PlayedFrom) {
        if let room { return room.add(tracks, isNext: false) }
        queueNumber += 1
        edit { $0.lead(tracks.map(library.arrival), as: list) }
    }
    /// Adds a station's songs at the end. Returns how many weren't in the queue yet.
    @discardableResult
    func join(_ tracks: [Track], as list: PlayedFrom) -> Int {
        guard room == nil else { return 0 }
        var count = 0
        edit { count = $0.join(tracks.map(library.arrival), as: list) }
        return count
    }
    func removeFromQueue(_ id: UUID) { edit { $0.remove(id) } }
    /// Undo, right after it was taken out.
    func putBack(_ entry: PlayQueue.Entry, at place: Int) { edit { $0.putBack(entry, at: place) } }
    func moveUpNext(from: Int, to: Int) { edit { $0.moveUpNext(from: from, to: to) } }

    /// Takes a deleted song out of the queue; when it's the one playing, the next one plays.
    func forget(_ track: Track) {
        guard room == nil else { return }
        if current?.id == track.id {
            let playing = isOn, gone = queue.current?.id
            while current?.id == track.id, queue.advance(skipping: true), queue.current?.id != gone {}
            if current?.id == track.id { stop() } else { load(playing: playing) }
        }
        for e in queue.entries where e.track.id == track.id { removeFromQueue(e.id) }
    }

    /// Nothing plays and nothing follows: the library the songs were from has gone.
    func empty() {
        room?.leave()
        stop()
        keepQueue()
    }

    // MARK: Led by a room

    /// [room] leads from here on, and the listener's own queue is kept as it is; nil gives it back, paused.
    func follow(_ room: RoomSession?, restores: Bool = true) {
        if room == nil, self.room == nil { return }
        if self.room == nil {
            halt(keepsAwake: true)
            keepQueue()
            keepPosition()
            takeSpeed(1)
        }
        self.room = room
        guard room == nil else { return stopWaiting() }
        (isMeant, hasEnded, isTold) = (false, false, false)
        takeSpeed(1)
        discard()
        endHearing()
        engine.pause()
        (queue, isOn, position, duration) = (PlayQueue(), false, 0, 0)
        queueNumber += 1
        stopTicking()
        // Without it Stash is about to go, and what is kept stays for its next start.
        guard restores else { return onChange() }
        restore()
        publish()
    }

    /// The room's next song, held at its place until it is told to play. `isReady` says when it is here.
    func take(_ track: Track, at seconds: Double) {
        endHearing()
        discard()
        dropAhead()
        var rng = SystemRandomNumberGenerator()
        queue = PlayQueue()
        queue.play([library.arrival(track)], from: 0, as: .alone, using: &rng)
        queueNumber += 1
        (misses, isOn, hasEnded, isTold) = (0, false, false, false)
        load(at: seconds, playing: false)
    }
    private func tellReady() {
        guard let room, !isTold, sounding != nil, hasEnough else { return }
        isTold = true
        isDry = false
        // Not from within what the room asked for, and not for another song.
        let number = queueNumber
        Task { if queueNumber == number, self.room === room { room.isReady() } }
    }
    /// Where the song is as it is heard, and how long it takes until something is.
    var roomHears: Double { isOn && !isDry ? max(0, now() - delay) : position }
    var delay: Double { min(0.5, max(0, node.outputPresentationLatency)) }
    func roomPlays() { if room != nil, !isOn, current != nil, !hasEnded { sounding == nil && opening == nil ? load(at: position, playing: true) : start() } }
    func roomPauses() { if room != nil { halt(keepsAwake: true) } }
    func roomSeeks(to seconds: Double) {
        guard room != nil, abs(now() - seconds) > 0.004 || hasEnded else { return }
        hasEnded = false
        go(to: seconds)
    }
    /// So little that nobody hears it, until this phone is where the room is.
    func roomSpeeds(to speed: Double) { if room != nil, stretch.rate != Float(speed) { takeSpeed(speed) } }
    func roomMeans(toPlay: Bool) {
        guard room != nil, toPlay != isMeant else { return }
        isMeant = toPlay
        publish()
    }

    // MARK: The engine

    private func stop() {
        stopWaiting()
        endHearing()
        discard()
        dropAhead()
        queue = PlayQueue()
        queueNumber += 1
        isOn = false
        position = 0
        duration = 0
        stopTicking()
        publish()
    }

    /// Changes the queue. When that changes what follows and the old one was already handed over, the song is loaded again where it is.
    private func edit(_ change: (inout PlayQueue) -> Void) {
        guard room == nil else { return }
        change(&queue)
        keepQueue()
        if let handedOver, handedOver.id != queue.following()?.id { go(to: now()) }
        if let incoming, incoming.id != queue.following()?.id { dropIncoming() }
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
        isDry = false
        node.stop()
        dropIncoming()
    }

    /// The next song isn't to fade in, or not any more: the one that is on goes on at its volume.
    private func dropIncoming() {
        guard incoming != nil || fade != nil else { return }
        fade?.work?.cancel()
        fade = nil
        if let incoming {
            self.incoming = nil
            incoming.end()
            incoming.node.stop()
        }
        node.volume = sounding?.gain ?? 1
        spare.volume = 1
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
                let voice = Voice(entry.id, on: node, file.processingFormat, track.id, gain: gain(of: track), own: own(of: track, at: entry.id), start: start, length: file.length, nodeStart: 0)
                connect(voice.format)
                sounding = voice
                duration = voice.seconds
                position = Double(start) / rate
                schedule(file, voice)
                misses = 0
                isOn = false
                if playing { self.start() } else { stopTicking(); publish() }
                tellReady()
                return
            }
            if room == nil { library.message = "Couldn't play \(track.title)" }
            let isThere = FileManager.default.fileExists(atPath: library.fileURL(track).path(percentEncoded: false))
            Self.note("song \(track.id) (\(track.format)) passed over: its file \(isThere ? "can't be read" : "is missing")")
            seconds = 0
            if room != nil { break }
            guard queue.advance(skipping: true) else { break }
        }
        halt()
        room?.hasFailed()
    }

    private func halt() {
        discard()
        isOn = false
        stopTicking()
        publish()
    }

    private func connect(_ format: AVAudioFormat) {
        guard node.outputFormat(forBus: 0) != format || way != wantedWay else { return }
        // The way behind the blend stays as it is: only this song comes in by another format.
        if way == wantedWay, way.isBlended { return join(node, format) }
        if !way.isShaped, wantedWay.isShaped { shaper.comesIn() }
        way = wantedWay
        let ear = ear
        listen(with: nil)
        for unit in units { engine.disconnectNodeOutput(unit) }
        let shaping: [AVAudioNode] = (way.isStretched ? [stretch] : []) + (way.isShaped ? [shaper.filters, shaper.limiter] : [])
        // What two songs of any two formats meet in is what the phone plays.
        let output = engine.outputNode.outputFormat(forBus: 0).sampleRate
        let common = way.isBlended ? AVAudioFormat(standardFormatWithSampleRate: output > 0 ? output : 48_000, channels: 2) ?? format : format
        let stops = [front] + shaping
        if way.isTuned {
            for (n, lane) in lanes.enumerated() {
                engine.connect(lane, to: tuners[n], format: common)
                engine.connect(tuners[n], to: meeting, fromBus: 0, toBus: n, format: common)
            }
        }
        if way.isBlended { join(node, format) }
        for (from, to) in zip(stops, stops.dropFirst() + [engine.mainMixerNode]) { engine.connect(from, to: to, format: common) }
        shape()
        if ear != nil { listen(with: ear) }
    }

    private func join(_ node: AVAudioPlayerNode, _ format: AVAudioFormat) {
        if !engine.outputConnectionPoints(for: node, outputBus: 0).isEmpty {
            guard node.outputFormat(forBus: 0) != format else { return }
            engine.disconnectNodeOutput(node)
        }
        let lane = lane(of: node)
        engine.connect(node, to: way.isTuned ? lanes[lane] : meeting, fromBus: 0, toBus: way.isTuned ? 0 : lane, format: format)
    }

    /// The audio session and the engine, ready to play. In the background they also keep Stash going while a stream is fetched.
    private func wake() -> Bool {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default)
            leavesUnpluggingToUs()
            try session.setActive(true)
            if !engine.isRunning { try engine.start() }
            return true
        } catch {
            isOn = false
            isDry = false
            stopTicking()
            library.message = "Playback couldn't start. \(error.localizedDescription)"
            Self.note("couldn't start: \(Journal.words(error))")
            return false
        }
    }

    private func start() {
        if wake() {
            isOn = true
            settle()
            isDry = !hasEnough
            if !isDry { sound() }
            hear(begins: true)
            startTicking()
        }
        publish()
    }

    /// The song that is on begins, or goes on.
    private func sound() {
        if let sounding { hold(sounding) }
        node.play()
    }

    private func schedule(_ file: AVAudioFile, _ voice: Voice) {
        let generation = generation
        voice.given = file.length - voice.start
        voice.isWhole = true
        voice.node.scheduleSegment(file, startingFrame: voice.start, frameCount: AVAudioFrameCount(voice.given), at: nil, completionCallbackType: .dataPlayedBack) { @Sendable [weak self] _ in
            Task { @MainActor in self?.ended(voice, generation) }
        }
    }

    private func ended(_ done: Voice, _ generation: Int) {
        // A song that was dropped, or has faded out, ends too.
        guard generation == self.generation, done === sounding else { return }
        if let room {
            endHearing()
            (position, isOn, hasEnded) = (duration, false, true)
            stopTicking()
            publish()
            return room.hasEnded()
        }
        if incoming != nil, takeOver() { return }
        position = duration
        endHearing()
        if let next = handedOver, next.id == queue.following()?.id, queue.advance() {
            done.end()
            handedOver = nil
            sounding = next
            hold(next)
            about = next.reader?.about
            duration = next.seconds
            enough = Self.toStart
            position = now()
            hear(begins: true)
            publish()
        } else if queue.advance() {
            load(playing: isOn)
        } else {
            load(playing: false) // the end: back to the start of the last song, paused
        }
    }

    /// Hands the next song to the engine once this one is nearly over. Another format needs the engine set up again, at the change. One that
    /// streams is looked for a little before that, and no earlier: a song skipped until then would have cost data, and some of the day's Tidal.
    private func handOver() {
        if let handedOver { return turn(to: handedOver) }
        guard let sounding, let next = queue.following() else { return }
        if way.isBlended, !endsWithSong, queue.repeatMode != .one, Crossfade.applies(crossfade, to: duration / speed) { return blend(into: next) }
        dropIncoming()
        let left = duration - position, track = library.current(next.track), nodeStart = sounding.nodeStart + sounding.given
        if track.isHere {
            guard left < ready(5), sounding.isWhole, let file = try? AVAudioFile(forReading: library.fileURL(track)), file.length > 0, file.processingFormat == sounding.format else { return }
            let voice = Voice(next.id, on: node, sounding.format, track.id, gain: gain(of: track), own: own(of: track, at: next.id), start: 0, length: file.length, nodeStart: nodeStart)
            handedOver = voice
            schedule(file, voice)
        } else if left < ready(25), let streams {
            if ahead?.id != next.id || ahead?.track != track.id {
                dropAhead()
                ahead = Ahead(next.id, track, versions[next.id], streams)
            }
            guard left < ready(12), sounding.isWhole, let reader = ahead?.reader, reader.format == sounding.format else { return }
            ahead = nil
            let voice = Voice(next.id, on: node, sounding.format, track.id, gain: gain(of: track, reader), own: own(of: track, at: next.id), start: 0, length: AVAudioFramePosition(reader.length), nodeStart: nodeStart, reader: reader)
            handedOver = voice
            feed(voice)
        }
    }

    // MARK: One song into the next

    /// Has the next song ready on the other node, in time for the fade, and begins that (Android's evaluateCrossfade).
    private func blend(into next: PlayQueue.Entry) {
        guard fade == nil else { return }
        let left = (duration - position) / speed, track = library.current(next.track)
        if incoming == nil {
            if track.isHere {
                guard left < crossfade + 5, let file = try? AVAudioFile(forReading: library.fileURL(track)), file.length > 0 else { return }
                let voice = Voice(next.id, on: spare, file.processingFormat, track.id, gain: gain(of: track), own: own(of: track, at: next.id), start: 0, length: file.length, nodeStart: 0)
                incoming = voice
                join(spare, voice.format)
                schedule(file, voice)
            } else if left < crossfade + 25, let streams {
                if ahead?.id != next.id || ahead?.track != track.id {
                    dropAhead()
                    ahead = Ahead(next.id, track, versions[next.id], streams)
                }
                guard left < crossfade + 12, let reader = ahead?.reader else { return }
                ahead = nil
                let voice = Voice(next.id, on: spare, reader.format, track.id, gain: gain(of: track, reader), own: own(of: track, at: next.id), start: 0, length: AVAudioFramePosition(reader.length), nodeStart: 0, reader: reader)
                incoming = voice
                join(spare, voice.format)
                feed(voice)
            }
        }
        // It mustn't run dry on the way in.
        guard isOn, !isDry, engine.isRunning, let incoming, let seconds = Crossfade.length(crossfade, left: left), incoming.isWhole || self.left(in: incoming) >= seconds * speed else { return }
        let fade = Fade(seconds)
        self.fade = fade
        spare.volume = 0
        spare.play()
        fade.work = Task { [weak self] in
            while !Task.isCancelled, let self, self.fade === fade {
                let t = fade.past / fade.seconds, (out, into) = Crossfade.levels(t)
                let first = sounding?.gain ?? 1
                if fade.hasTakenOver { node.volume = into * first } else { (node.volume, spare.volume) = (out * first, into * (self.incoming?.gain ?? 1)) }
                if t >= 1 {
                    if !fade.hasTakenOver { takeOver() }
                    if self.fade === fade { self.fade = nil }
                    return
                }
                try? await Task.sleep(for: .milliseconds(20))
            }
        }
    }

    /// The next song is the one that is on now: at the end of the fade, or because the song before it is over sooner. False when it isn't next any more.
    @discardableResult
    private func takeOver() -> Bool {
        guard let done = sounding, let next = incoming, next.id == queue.following()?.id else { dropIncoming(); return false }
        position = min(now(), duration)
        endHearing()
        guard queue.advance() else { dropIncoming(); return false }
        incoming = nil
        sounding = next
        node = next.node
        hold(next)
        // What it had to say about its end no longer counts: it isn't the one that is on.
        done.node.stop()
        done.node.volume = 1
        done.end()
        about = next.reader?.about
        duration = next.seconds
        enough = Self.toStart
        misses = 0
        if let fade {
            fade.hasTakenOver = true
            isDry = false
            position = now()
            hear(begins: true, after: min(fade.past, fade.seconds))
        } else {
            // It wasn't ready for a fade: it begins where the other one ended.
            node.volume = next.gain
            position = 0
            isDry = isOn && !hasEnough
            if isOn, !isDry, wake() { node.play() }
            hear(begins: true)
        }
        publish()
        return true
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
        isOn = playing
        // A room waits until every phone has the song.
        guard playing || room != nil else { stopTicking(); return publish() }
        let found = ahead?.track == track.id ? ahead?.work : nil
        if found == nil { dropAhead() }
        ahead = nil
        guard wake() else {
            room?.hasFailed()
            return publish()
        }
        isDry = true
        if playing { startTicking() }
        let generation = generation
        opening = Task { [weak self, streams] in
            do {
                guard let streams else { throw Streams.Refusal.offline }
                let reader: StreamReader
                if let ready = try? await found?.value { reader = ready } else if let version = self?.versions[entry.id] { reader = try await streams.open(version: version) } else { reader = try await streams.open(track) }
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
        let track = queue.entries.first { $0.id == id }.map { library.current($0.track) }
        let voice = Voice(id, on: node, reader.format, track?.id ?? 0, gain: track.map { gain(of: $0, reader) } ?? 1, own: versions[id] == nil ? track.map { own(of: $0, at: id) } ?? .unmeasured : .unmeasured, start: start, length: length, nodeStart: 0, reader: reader)
        connect(voice.format)
        sounding = voice
        about = reader.about
        duration = voice.seconds
        position = Double(start) / rate
        enough = Self.toStart
        feed(voice, after: before)
        publish()
    }

    /// The version that plays in place of the song that is on.
    var version: RemoteTrack? { queue.current.flatMap { versions[$0.id] } }

    /// Another version of the song that is on, in its place and from where it is; nil is the song's own again (Android's playOtherVersion). Where it can't
    /// be had this throws, and the song goes on as it was. Returns the place in seconds, or nil when another song had come on by then.
    func play(version: RemoteTrack?, of track: Int64) async throws -> Double? {
        guard room == nil, let entry = queue.current, entry.track.id == track, let streams else { return nil }
        let reader = if let version { try await streams.open(version: version) } else { try await streams.open(entry.track) }
        guard queue.current?.id == entry.id else {
            await reader.close()
            return nil
        }
        let place = min(now(), max(0, Double(reader.length) / reader.format.sampleRate - 1))
        versions[entry.id] = version
        // It may have been recorded in another tuning.
        if held?.id == entry.id { held = nil }
        dropAhead()
        discard()
        begin(entry.id, reader, at: place)
        if isOn, wake() { isDry = true; startTicking() }
        publish()
        return place
    }

    /// The same stream from another place. Whatever was fetching for it stops first: only one may read at a time.
    private func again(_ voice: Voice, at seconds: Double) {
        guard let reader = voice.reader else { return }
        voice.feeding?.cancel()
        sounding = nil
        discard()
        begin(voice.id, reader, at: seconds, after: voice.feeding)
        guard isOn else { return }
        if wake() { isDry = true; startTicking() }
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
        if isTuned, voice.own == .unmeasured, versions[voice.id] == nil { onSound?(voice.track, buffer) }
        guard isLast else { return voice.node.scheduleBuffer(buffer, completionHandler: nil) }
        let generation = generation
        voice.node.scheduleBuffer(buffer, at: nil, options: [], completionCallbackType: .dataPlayedBack) { @Sendable [weak self] _ in
            Task { @MainActor in self?.ended(voice, generation) }
        }
    }

    /// How many seconds the engine can play before it needs more of [voice].
    private func left(in voice: Voice) -> Double {
        if voice === incoming {
            let played = voice.node.lastRenderTime.flatMap { $0.isSampleTimeValid && voice.node.isPlaying ? voice.node.playerTime(forNodeTime: $0) : nil }?.sampleTime ?? 0
            return Double(voice.given - max(0, played)) / voice.format.sampleRate
        }
        guard let sounding else { return 0 }
        let rate = sounding.format.sampleRate, at = sounding.nodeStart + AVAudioFramePosition(now() * rate) - sounding.start
        return Double(voice.nodeStart + voice.given - at) / rate
    }

    private var hasEnough: Bool { sounding.map { !$0.isWaiting && ($0.isWhole || left(in: $0) >= ready(enough)) } ?? false }

    /// More has come in: a song that waited for it plays.
    private func goOn() {
        tellReady()
        guard isOn, isDry, hasEnough else { return }
        guard wake() else { return publish() }
        sound()
        isDry = false
        hear(begins: true)
        misses = 0
        publish()
        room?.isReady()
    }

    /// The engine is about to run out of a song that streams: it waits until there is enough again.
    private func watch() {
        guard let sounding, !isDry, !sounding.isWhole, left(in: sounding) < ready(0.25) else { return }
        // The node counts on while it has nothing to play: what comes next begins where it is then.
        if let time = node.lastRenderTime, time.isSampleTimeValid, let played = node.playerTime(forNodeTime: time) {
            sounding.nodeStart += max(0, played.sampleTime - sounding.nodeStart - sounding.given)
        }
        position = now()
        hear()
        node.pause()
        isDry = true
        soundsSince = nil
        enough = Self.toGoOn
        Self.note("waits for the stream")
        publish()
        room?.isWaiting()
    }

    /// A stream that stopped working is opened once more, where it is: its source may give another address, or another may have the song.
    private func broke(_ error: any Error, _ voice: Voice) {
        if voice === incoming { return dropIncoming() }
        guard voice === sounding else { handedOver = nil; return voice.end() }
        position = now()
        guard openedAgain != voice.id, !(error is URLError) else { return failed(error, isAsked: false) }
        openedAgain = voice.id
        Self.note("the stream is opened again: \(Journal.words(error))")
        load(at: position, playing: isOn)
    }

    /// The song can't stream now. When nothing can, what is on this phone still plays; when it is only this song, the next one does.
    private func failed(_ error: any Error, isAsked: Bool) {
        guard let track = current else { return }
        if let room {
            Self.note("the room's song didn't stream: \(Journal.words(error))")
            halt()
            return room.hasFailed()
        }
        let isGone = [.notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .timedOut, .cannotFindHost, .cannotConnectToHost].contains((error as? URLError)?.code)
        if let refusal = error as? Streams.Refusal ?? (isGone ? .connection : nil) {
            if !isAsked, let next = queue.upNext.first(where: { library.current($0.track).isHere }), queue.jump(to: next.id) { return load(playing: isOn) }
            library.message = isAsked ? refusal.words : refusal.rest
            return halt()
        }
        library.message = "Couldn't play \(track.title)"
        Self.note("song \(track.stream?.id ?? track.id) didn't stream: \(Journal.words(error))")
        misses += 1
        // Three in a row: it isn't the songs.
        guard misses < 3, queue.advance(skipping: true) else { return halt() }
        load(playing: isOn)
    }

    // MARK: What is heard

    /// Counts the time the song has sounded since the last look: each quarter of a second, and before anything that ends or breaks off the
    /// sound. [begins]: a song that is new begins to count, [after] so many seconds in which it came up under the one before.
    private func hear(begins: Bool = false, after: Double = 0) {
        let time = ProcessInfo.processInfo.systemUptime, isSounding = isOn && !isDry && sounding != nil
        defer { soundsSince = isSounding ? time : nil }
        if begins, hearing == nil, isSounding, let entry = queue.current {
            hearing = Hearing(id: entry.id, listen: Listen(library.current(entry.track), length: duration, at: Date().addingTimeInterval(-after), rule: rule, from: entry.from))
            library.onStart(entry.track, duration)
            soundsSince = time - after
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
        guard isOn, !isDry, let sounding, let time = node.lastRenderTime, time.isSampleTimeValid,
              let played = node.playerTime(forNodeTime: time) else { return position }
        let frame = sounding.start + played.sampleTime - sounding.nodeStart
        return min(max(0, Double(frame) / sounding.format.sampleRate), duration)
    }

    private func startTicking() {
        ticker?.invalidate()
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isOn else { return }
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
            let reason = (note.userInfo?[AVAudioSessionInterruptionReasonKey] as? UInt).flatMap(AVAudioSession.InterruptionReason.init)
            if type == .began, reason == .routeDisconnected {
                Self.note("interrupted: the headphones went")
                player.resumeAfterInterruption = false
                player.unplugged(from: player.outputs)
            } else if type == .began {
                Self.note("interrupted\(player.isOn ? " while playing" : "")")
                player.resumeAfterInterruption = player.isPlaying
                player.wasPaused()
            } else if type == .ended {
                let options = AVAudioSession.InterruptionOptions(rawValue: note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0)
                if player.resumeAfterInterruption, options.contains(.shouldResume) { player.wasResumed() }
                player.resumeAfterInterruption = false
            }
        }
        on(AVAudioSession.routeChangeNotification, nil) { player, note in
            let reason = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt).flatMap(AVAudioSession.RouteChangeReason.init)
            let before = (note.userInfo?[AVAudioSessionRouteChangePreviousRouteKey] as? AVAudioSessionRouteDescription)?.outputs.map(\.portType) ?? player.outputs
            player.routeChanged(reason, from: before, to: Self.route)
            let outputs = player.outputs.map(\.rawValue).joined(separator: ", ")
            Self.note("sound goes to \(outputs.isEmpty ? "nothing" : outputs) (reason \(reason?.rawValue ?? 0))")
        }
        on(.AVAudioEngineConfigurationChange, engine) { player, _ in
            // The output changed and the engine stopped itself: carry on from the same place.
            guard !player.engine.isRunning else { return }
            if player.isOn { return player.reload() }
            guard player.isWaitingForHeadphones else { return }
            player.reload()
            player.stayAwake()
        }
        on(AVAudioSession.mediaServicesWereResetNotification, nil) { player, _ in
            Self.note("iOS started its audio again")
            if player.current != nil { player.reload() }
        }
    }

    private static var route: [AVAudioSession.Port] { AVAudioSession.sharedInstance().currentRoute.outputs.map(\.portType) }

    func routeChanged(_ reason: AVAudioSession.RouteChangeReason?, from before: [AVAudioSession.Port], to now: [AVAudioSession.Port]) {
        if outputs != now { outputs = now }
        switch reason {
        case .oldDeviceUnavailable: unplugged(from: before)
        case .newDeviceAvailable where isWaitingForHeadphones && now.contains(where: \.isHeadphones):
            // A pair that connects may change the route several times (Android's DEBOUNCE_MS).
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(400))
                self?.goOnInHeadphones()
            }
        default: break
        }
    }
    /// Headphones pulled out: pause, never play on out loud.
    private func unplugged(from before: [AVAudioSession.Port]) {
        // iOS may tell it twice, and what is waiting goes on waiting. Music that was paused already stays paused, whoever did it.
        if isWaitingForHeadphones { return stayAwake() }
        guard resumesOnReconnect, room == nil, isOn, before.contains(where: \.isHeadphones) else { return wasPaused() }
        halt(keepsAwake: true)
        waitsUntil = ContinuousClock.now + .seconds(patience)
        stayAwake()
    }
    private func goOnInHeadphones() {
        guard let waitsUntil, ContinuousClock.now < waitsUntil, outputs.contains(where: \.isHeadphones) else { return }
        Self.note("the headphones are back: the music goes on")
        resume()
    }
    /// iOS puts a player to sleep that plays nothing, and one that sleeps isn't told of headphones: the engine runs on, silent.
    private func stayAwake() {
        guard !engine.isRunning else { return }
        do {
            try AVAudioSession.sharedInstance().setActive(true)
            try engine.start()
        } catch { Self.note("couldn't wait for the headphones: \(Journal.words(error))") }
    }
    /// From iOS 17 on it interrupts the music itself when headphones go, which would end the waiting before it began: `unplugged` pauses it here.
    private func leavesUnpluggingToUs() { try? AVAudioSession.sharedInstance().setPrefersInterruptionOnRouteDisconnect(!resumesOnReconnect) }
    private func stopWaiting() {
        guard isWaitingForHeadphones else { return }
        waitsUntil = nil
        if !isOn, room == nil { engine.pause() }
    }

    /// From outside of Stash. In a session that is this phone's alone, but for its host's.
    private func wasPaused() {
        guard let room else { return pause() }
        halt(keepsAwake: false)
        room.wasPaused()
    }
    private func wasResumed() { if let room { room.wasResumed() } else { resume() } }

    /// The engine was stopped or thrown away under the song: from the same place again.
    private func reload() {
        if opening != nil { if wake() { return } } else { go(to: position) }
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
            MPNowPlayingInfoPropertyPlaybackRate: isOn && !isDry ? speed : 0.0,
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

extension AVAudioSession.Port {
    /// What Android counts too: in the ear, on a cable or without one, or behind a DAC.
    var isHeadphones: Bool { [.headphones, .bluetoothA2DP, .bluetoothLE, .usbAudio].contains(self) }
}
