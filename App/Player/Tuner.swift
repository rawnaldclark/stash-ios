import AVFoundation
import Observation
import StashKit
import UIKit

/// Tuning (Android's TuningController with its TuningBackfillWorker): the concert pitch that everything is brought to, and the tuning that each song was
/// recorded in. Songs are measured one at a time while the phone charges, the one that plays right away, and the one after it too while music is retuned.
@MainActor @Observable
final class Tuner {
    /// The A above middle C, in hertz. 440 is standard, and leaves the sound untouched.
    var hz: Double {
        didSet {
            let sane = Tuning.sane(hz)
            if sane != hz { hz = sane }
            guard sane != oldValue else { return }
            defaults.set(sane, forKey: "tuning")
            player.setTuning(sane)
        }
    }
    private(set) var known: [Int64: SongTuning] = [:]
    /// "Measure again" is under way.
    private(set) var isMeasuring = false
    /// What leaves Stash measures as; nil until there is a reading, and while nobody looks.
    private(set) var output: OutputTuning?

    @ObservationIgnored private var book: TuningBook?
    @ObservationIgnored private(set) var work: Task<Void, Never>?
    @ObservationIgnored private var listening: Task<Void, Never>?
    @ObservationIgnored private var isLooking = false
    /// The song that is measured as it streams.
    @ObservationIgnored private var streaming: (id: Int64, sound: AsyncStream<Sound>.Continuation)?
    /// The files that are being measured.
    @ObservationIgnored private var busy = Set<Int64>()
    @ObservationIgnored private let player: Player
    @ObservationIgnored private let library: Library
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let isCharging: @MainActor () -> Bool

    init(player: Player, library: Library, defaults: UserDefaults = .standard, isCharging: @escaping @MainActor () -> Bool = { [.charging, .full].contains(UIDevice.current.batteryState) }) {
        self.player = player
        self.library = library
        self.defaults = defaults
        self.isCharging = isCharging
        hz = Self.kept(in: defaults)
        player.setReadings({ [weak self] in self?.known[$0.id] ?? .unmeasured }, piece: { [weak self] in await self?.piece(of: $0) })
        player.setTuning(hz)
        player.onTuned = { [weak self] in self?.listenAgain() }
        player.onSound = { [weak self] in self?.hear($1, of: $0) }
        open()
        NotificationCenter.default.addObserver(forName: UIDevice.batteryStateDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.catchUp() }
        }
    }

    /// Opens the library when that didn't work before: see `StashApp.openAgain`.
    func open() {
        guard book == nil else { return }
        book = try? TuningBook(path: library.folder.appending(path: "library.db").path(percentEncoded: false))
        guard let book else { return }
        Task {
            let read = (try? await book.all()) ?? [:]
            known.merge(read) { mine, _ in mine }
        }
    }

    /// Reads the choice again: see `StashApp.openAgain`.
    func read() { hz = Self.kept(in: defaults) }
    private static func kept(in defaults: UserDefaults) -> Double { defaults.object(forKey: "tuning") == nil ? Tuning.standard : Tuning.sane(defaults.double(forKey: "tuning")) }

    /// What the line about the song that is on says: what this play of it goes by, while music is retuned.
    var line: String? {
        guard let track = player.current else { return nil }
        return (player.playedAs ?? known[library.current(track).id] ?? .unmeasured).line(at: hz)
    }
    /// Whether the song that is on has a file to measure.
    var canMeasure: Bool { player.current.map { library.current($0).isHere } ?? false }

    // MARK: Measuring files

    /// Measures what is left, for as long as the phone charges.
    func catchUp() {
        guard work == nil, let book else { return }
        work = Task {
            var last: Int64 = 0
            while !Task.isCancelled, isCharging(), let next = try? await book.next(after: last) {
                last = next
                await measure(next)
            }
            if !Task.isCancelled { work = nil }
        }
    }

    /// The same, for the time iOS gives Stash while nobody looks. When that is taken back, it ends.
    func finish() async {
        catchUp()
        guard let work else { return }
        await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
        if work.isCancelled, self.work == work { self.work = nil }
    }

    /// The song that has just begun, for its next play. While music is retuned the one after it too: it is to be known when its turn comes.
    func measureSoon(_ track: Track) {
        let next = Tuning.isRetuned(hz) ? player.queue.following().map { library.current($0.track) } : nil
        Task { for song in [track, next] { if let song, song.isHere, known[song.id] == nil { await measure(song.id) } } }
    }

    /// Measures the song that is on once more, whatever is known of it. This play of it goes on as it is.
    func measureAgain() {
        guard !isMeasuring, let track = player.current.map(library.current), track.isHere else { return }
        isMeasuring = true
        Task {
            await measure(track.id)
            isMeasuring = false
        }
    }

    private func measure(_ id: Int64) async {
        guard let book, let track = library.tracks.first(where: { $0.id == id }), busy.insert(id).inserted else { return }
        defer { busy.remove(id) }
        let url = library.fileURL(track)
        guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else { return }
        let job = Task.detached(priority: .utility) { Self.read(url) }
        let found = await withTaskCancellationHandler { await job.value } onCancel: { job.cancel() }
        guard case .done(let reading) = found, let kept = try? await book.keep(reading, for: id) else { return }
        known[id] = kept
    }

    /// Twenty seconds from inside a song that is about to begin. The whole file is what is kept: this is only for this play.
    private func piece(of track: Track) async -> SongTuning? {
        let url = library.fileURL(track), seconds = Double(track.durationMs) / 1000
        let found = await Task.detached(priority: .userInitiated) { Self.read(url, from: TuningMeter.pieceStart(of: seconds), for: TuningMeter.piece) }.value
        guard case .done(let reading?) = found, reading.confidence >= TuningMeter.sureOfPiece else { return nil }
        return .off(reading.cents)
    }

    private enum Found: Sendable { case done(TuningMeter.Reading?), cutOff }

    /// Reads a song's file: all of it, or [seconds] from [start] on.
    nonisolated private static func read(_ url: URL, from start: Double = 0, for seconds: Double = .infinity) -> Found {
        guard let file = try? AVAudioFile(forReading: url), let piece = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 65_536) else { return .done(nil) }
        let rate = file.processingFormat.sampleRate, meter = TuningMeter(rate: rate)
        // One that is shorter than its library says is read from its start.
        let first = AVAudioFramePosition(start * rate)
        if first > 0, first < file.length { file.framePosition = first }
        while file.framePosition < file.length, meter.seconds < seconds {
            if Task.isCancelled { return .cutOff }
            guard (try? file.read(into: piece)) != nil, piece.frameLength > 0, let sound = Sound(piece) else { break }
            meter.take(sound.samples)
        }
        return .done(meter.seconds > 0 ? meter.reading : nil)
    }

    // MARK: Measuring what sounds

    /// A piece of sound with its channels made one.
    private struct Sound: Sendable {
        let samples: [Float], rate: Double

        init?(_ buffer: AVAudioPCMBuffer) {
            let frames = Int(buffer.frameLength), count = Int(buffer.format.channelCount), step = buffer.stride
            guard let channels = buffer.floatChannelData, frames > 0, count > 0 else { return nil }
            var mono = [Float](repeating: 0, count: frames)
            for channel in 0..<count { for i in 0..<frames { mono[i] += channels[channel][i * step] } }
            if count > 1 { for i in 0..<frames { mono[i] /= Float(count) } }
            (samples, rate) = (mono, buffer.format.sampleRate)
        }
    }

    /// A song that streams is measured as it comes in, for its next play: a minute of it says enough.
    private func hear(_ buffer: AVAudioPCMBuffer, of id: Int64) {
        if streaming?.id != id {
            streaming?.sound.finish()
            let (sounds, sound) = AsyncStream<Sound>.makeStream()
            streaming = (id, sound)
            Task.detached(priority: .utility) { [weak self] in
                var meter: TuningMeter?
                for await sound in sounds {
                    let now = meter ?? TuningMeter(rate: sound.rate)
                    meter = now
                    now.take(sound.samples)
                    if now.seconds >= 60 {
                        await self?.keep(now.reading, for: id)
                        return
                    }
                }
            }
        }
        if known[id] == nil, let sound = Sound(buffer) { streaming?.sound.yield(sound) }
    }

    private func keep(_ reading: TuningMeter.Reading, for id: Int64) async {
        guard let kept = try? await book?.keep(reading, for: id) else { return }
        known[id] = kept
    }

    /// While the sheet with the choices is open, what leaves Stash is measured as well: the check that a song landed where it should.
    func look(_ isOpen: Bool) {
        isLooking = isOpen
        listenAgain()
    }

    /// From the start: another song, or another pitch.
    private func listenAgain() {
        listening?.cancel()
        (listening, output) = (nil, nil)
        guard isLooking, Tuning.isRetuned(hz) else { return player.listen(with: nil) }
        let (sounds, sound) = AsyncStream<Sound>.makeStream(bufferingPolicy: .bufferingNewest(16)), wanted = hz
        player.listen { buffer in if let heard = Sound(buffer) { sound.yield(heard) } }
        listening = Task.detached(priority: .utility) { [weak self] in
            var meter: TuningMeter?, next = 4.0
            for await sound in sounds {
                if Task.isCancelled { return }
                let now = meter ?? TuningMeter(rate: sound.rate)
                meter = now
                now.take(sound.samples)
                // Every four seconds, until there is more than enough.
                guard now.seconds >= next else { continue }
                next += 4
                let reading = now.reading
                await self?.show(OutputTuning(reading, at: wanted), at: wanted)
                if now.seconds > 240 { return }
            }
        }
    }

    private func show(_ found: OutputTuning?, at wanted: Double) { if isLooking, hz == wanted { output = found } }
}
