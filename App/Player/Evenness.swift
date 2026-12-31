import AVFoundation
import Observation
import StashKit
import SwiftUI

/// Loudness normalization (Android's LoudnessController with its LoudnessBackfillWorker): every song that has been measured plays as loud as any other.
/// Songs are measured one at a time while the phone charges, and a song that plays unmeasured is measured then, for the next time.
@MainActor @Observable
final class Evenness {
    var isOn: Bool {
        didSet {
            guard isOn != oldValue else { return }
            defaults.set(isOn, forKey: "loudness")
            tell()
            if isOn { catchUp() } else { stop() }
        }
    }
    /// Songs that stream are evened out too, by what their service says of how loud they are. It counts only while [isOn]; off at first, as on Android.
    var evensStreams: Bool {
        didSet {
            guard evensStreams != oldValue else { return }
            defaults.set(evensStreams, forKey: "loudnessStreams")
            tell()
        }
    }
    /// How many songs are on this phone, and how many of them nobody has measured.
    private(set) var all = 0
    private(set) var left = 0
    @ObservationIgnored private var known: [Int64: Loudness] = [:]
    @ObservationIgnored private var book: LoudnessBook?
    @ObservationIgnored private(set) var work: Task<Void, Never>?
    @ObservationIgnored private let player: Player
    @ObservationIgnored private let library: Library
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let isCharging: @MainActor () -> Bool

    init(player: Player, library: Library, defaults: UserDefaults = .standard, isCharging: @escaping @MainActor () -> Bool = { [.charging, .full].contains(UIDevice.current.batteryState) }) {
        self.player = player
        self.library = library
        self.defaults = defaults
        self.isCharging = isCharging
        isOn = Self.kept(in: defaults)
        evensStreams = defaults.bool(forKey: "loudnessStreams")
        open()
        NotificationCenter.default.addObserver(forName: UIDevice.batteryStateDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.catchUp() }
        }
    }

    /// Opens the library when that didn't work before: see `StashApp.openAgain`.
    func open() {
        guard book == nil else { return }
        book = try? LoudnessBook(path: library.folder.appending(path: "library.db").path(percentEncoded: false))
        guard let book else { return }
        Task {
            let read = (try? await book.all()) ?? [:]
            known.merge(read) { mine, _ in mine }
            tell()
            await count()
        }
    }

    /// Reads the choice again: see `StashApp.openAgain`.
    func read() {
        isOn = Self.kept(in: defaults)
        evensStreams = defaults.bool(forKey: "loudnessStreams")
    }
    private static func kept(in defaults: UserDefaults) -> Bool { defaults.object(forKey: "loudness") == nil ? Included.loudnessAtFirst : defaults.bool(forKey: "loudness") }

    private func tell() { player.setLevels(isOn ? { [weak self] in self?.level($0, stated: $1) ?? 1 } : nil) }
    /// What was measured here goes before a service's word.
    private func level(_ track: Track, stated: Loudness?) -> Float { (known[track.id] ?? (evensStreams ? stated : nil))?.factor ?? 1 }
    private func count() async { if let now = try? await book?.counts() { (all, left) = (now.all, now.left) } }

    // MARK: Measuring

    /// Measures what is left, for as long as the phone charges.
    func catchUp() {
        guard isOn, work == nil, let book else { return }
        work = Task {
            await count()
            var last: Int64 = 0
            while !Task.isCancelled, isCharging(), let next = try? await book.next(after: last) {
                last = next.id
                await measure(next.id)
            }
            if !Task.isCancelled { work = nil }
        }
    }

    /// The same, for the time iOS gives Stash while nobody looks. When that is taken back, it ends.
    func finish() async {
        catchUp()
        guard let work else { return }
        await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
        // Cut off, it makes room for the next time.
        if work.isCancelled, self.work == work { self.work = nil }
    }

    private func stop() {
        work?.cancel()
        work = nil
    }

    /// The song that has just begun, whether the phone charges or not. It goes on as loud as it is: a change in the middle would be heard.
    func measureSoon(_ track: Track) {
        guard isOn, track.isHere, known[track.id] == nil, let book else { return }
        Task { if (try? await book.isMeasured(track.id)) == false { await measure(track.id) } }
    }

    private func measure(_ id: Int64) async {
        guard let book, let track = library.tracks.first(where: { $0.id == id }) else { return }
        let url = library.fileURL(track)
        // One whose file isn't here now is asked again another time.
        guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else { return }
        let reading = Task.detached(priority: .utility) { Self.loudness(of: url) }
        let found = await withTaskCancellationHandler { await reading.value } onCancel: { reading.cancel() }
        guard case .done(let loudness) = found else { return }
        try? await book.keep(loudness, for: id)
        known[id] = loudness
        await count()
    }

    private enum Found: Sendable { case done(Loudness?), cutOff }

    /// Reads a song's file from its start to its end.
    nonisolated private static func loudness(of url: URL) -> Found {
        guard let file = try? AVAudioFile(forReading: url), let piece = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 65_536) else { return .done(nil) }
        let count = Int(file.processingFormat.channelCount)
        var meter = LoudnessMeter(rate: file.processingFormat.sampleRate, channels: count)
        while file.framePosition < file.length {
            if Task.isCancelled { return .cutOff }
            guard (try? file.read(into: piece)) != nil, piece.frameLength > 0, let samples = piece.floatChannelData else { break }
            meter.take((0..<count).map { UnsafeBufferPointer(start: samples[$0], count: Int(piece.frameLength)) })
        }
        return .done(meter.result)
    }
}

/// Settings › Audio & Quality › Output: its switch, and while songs are still being measured, how many are done (Android's LoudnessRow); under it the one for streams.
struct EvennessRow: View {
    @Environment(Evenness.self) private var evenness
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album

    var body: some View {
        @Bindable var evenness = evenness
        VStack(alignment: .leading, spacing: 0) {
            SettingsToggleRow("Loudness normalization", "Plays every track at a consistent volume.", $evenness.isOn)
            if evenness.isOn, evenness.left > 0 {
                let done = evenness.all - evenness.left
                VStack(alignment: .leading, spacing: 6) {
                    Text("\(done) of \(evenness.all) \(evenness.all == 1 ? "track" : "tracks")").stashFont(.bodySmall).foregroundStyle(Color(palette.text))
                    ProgressView(value: Double(done), total: Double(evenness.all)).tint(album.accent).accessibilityHidden(true)
                    Text("Continues automatically while charging.").stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary))
                }
                .padding(.horizontal, 15)
                .padding(.bottom, 14)
            }
            SettingsLine()
            // Without the switch above it does nothing: it shows off then, and what was chosen comes back with it.
            SettingsToggleRow("Even out streamed songs", evenness.isOn ? "Streamed songs play at a consistent volume too. Loud ones get quieter." : "Turn on Loudness normalization first.",
                              Binding { evenness.isOn && evenness.evensStreams } set: { evenness.evensStreams = $0 })
                .disabled(!evenness.isOn)
                .opacity(evenness.isOn ? 1 : 0.6)
        }
    }
}
