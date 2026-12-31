import Foundation
import Network
import Observation
import StashKit
import UIKit

/// Downloads the songs of the playlists kept on this phone, three at a time, as long as there are any.
@MainActor @Observable
final class Downloads {
    enum Step { case matching, downloading, saving }
    struct Active: Identifiable {
        let item: Download
        var step = Step.matching
        var progress: Double?
        var id: Int64 { item.id }
    }
    /// What the queue waits for.
    enum Hold: Equatable {
        case paused, wifi, connection, full
        /// Stash's Tidal is too busy, or gives nothing.
        case busy(until: Date)
        /// Today's Tidal allowance is used up, and there is more then.
        case spent(until: Date)
        /// Only songs that YouTube has to give are left, and it asked to wait.
        case youtube(until: Date)
    }
    enum Reach { case none, metered, free }

    /// [again]: the last file broke off, so another address is wanted.
    typealias Sound = @Sendable (SyncedSong, _ again: Bool) async throws -> SoundFile
    typealias Fetch = @Sendable (URLRequest, @escaping @Sendable (Double) async -> Void) async throws -> URL

    private(set) var active: [Active] = []
    /// The next hundred; `waitingCount` counts them all.
    private(set) var waiting: [Download] = []
    private(set) var ended: [Download] = []
    private(set) var waitingCount = 0
    private(set) var failedCount = 0
    private(set) var hold: Hold?
    /// Goes up each time the queue has been read again: a page that shows where songs stand looks again then.
    private(set) var changes = 0
    /// Songs whose file is being replaced by another version.
    private(set) var swapping: Set<Int64> = []

    @ObservationIgnored private let library: Library
    @ObservationIgnored private var queue: DownloadQueue?
    @ObservationIgnored private let sound: Sound
    @ObservationIgnored private let fetch: Fetch
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let settings: DownloadSettings
    /// The listener's answer to an allowance that is used up: until it is back, songs come from YouTube.
    @ObservationIgnored private var youtubeUntil = Date.distantPast
    /// Told when songs have come in.
    @ObservationIgnored var onArrival: () -> Void = {}
    @ObservationIgnored private var run: Task<Void, Never>?
    @ObservationIgnored private var works: [Int64: Task<Void, Never>] = [:]
    /// More may be waiting than when the run looked: look once more when it ends.
    @ObservationIgnored private var startAgain = false
    /// How often each song's download has broken off, in this run of the app.
    @ObservationIgnored private var breaks: [Int64: Int] = [:]
    /// Songs that Tidal couldn't give in the quality asked for then: they come from YouTube, and Tidal isn't asked, and doesn't count
    /// them, again.
    @ObservationIgnored private var leftTidal: [Int64: DownloadChoice] = [:]
    /// Where Tidal said a song's sound is, while its download isn't done: asked again, it would count the song again.
    @ObservationIgnored private var given: [Int64: (sound: TidalSound, listed: Int, choice: DownloadChoice, at: Date)] = [:]
    /// Stash's server is out: too busy to be waited for, or not to be reached. Until then songs that may come from YouTube don't ask it, and
    /// after that one of them asks first (see `isTidalOut`). Nil while it answers.
    @ObservationIgnored private var tidalOutUntil: Date?
    @ObservationIgnored private var asksFirst: Int64?
    /// Since when a song has been asked for on Tidal in vain, and when Tidal last gave a sound: whether it is the song, or Stash's server.
    @ObservationIgnored private var inVainSince: [Int64: Date] = [:]
    @ObservationIgnored private var gaveAt = Date.distantPast
    /// When a busy Tidal was to be asked again, or later: until when Stash was at work on other songs.
    @ObservationIgnored private var askAgainAt = Date.distantPast
    /// How long Stash's server is waited for, in seconds. Tests have less.
    @ObservationIgnored private let patience: TimeInterval
    /// The songs that YouTube didn't give are asked for again after that.
    @ObservationIgnored private var asideUntil = Date.distantPast
    @ObservationIgnored private var reach = Reach.free
    /// "Download now" while waiting for Wi-Fi: this run may use mobile data.
    @ObservationIgnored private var anyNetwork = false
    /// Done in this run, so the bar shows how far they are together.
    private var doneNow = 0

    init(library: Library, defaults: UserDefaults = .standard, settings: DownloadSettings? = nil, sound: Sound? = nil, fetch: Fetch? = nil, watchesNetwork: Bool = true,
         patience: TimeInterval = 300) {
        self.library = library
        self.patience = patience
        self.defaults = defaults
        self.settings = settings ?? DownloadSettings(source: nil, defaults: defaults)
        let youtube = YouTubeSound(send: Self.youTube)
        self.sound = sound ?? { song, again in
            let video = try await youtube.video(of: song)
            var file = try await youtube.file(of: video, again: again)
            file.video = video
            return file
        }
        self.fetch = fetch ?? { try await Fetcher.shared.fetch($0, progress: $1) }
        open()
        guard watchesNetwork else { return }
        Task { [weak self] in
            for await path in NWPathMonitor() {
                guard let self else { return }
                self.changed(to: path.status != .satisfied ? .none : path.isExpensive ? .metered : .free)
            }
        }
    }

    /// Opens the queue, and again when that didn't work before: see `StashApp.openAgain`.
    func open() {
        guard queue == nil else { return }
        queue = try? DownloadQueue(path: library.folder.appending(path: "library.db").path(percentEncoded: false))
        if defaults.bool(forKey: "downloadsPaused") { hold = .paused }
    }

    /// To YouTube and to Stash's Tidal, each answer noted in the log. What Tidal's addresses hold stays out of it.
    static let youTube = Journal.shared.noting("YouTube", plain), tidal = Journal.shared.noting("Tidal", unnamed: true, plain)

    /// Without cookies, and with nothing kept.
    static let plain: Send = {
        let c = URLSessionConfiguration.ephemeral
        c.httpCookieStorage = nil
        c.urlCache = nil
        let session = URLSession(configuration: c)
        return { request in
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw ServiceProblem.unreadable }
            return (data, http)
        }
    }()

    var isRunning: Bool { run != nil }

    /// How far the songs of this run are together; nil when nothing is being downloaded.
    var progress: Double? {
        guard !active.isEmpty else { return nil }
        let part = active.reduce(Double(doneNow)) { $0 + ($1.step == .saving ? 1 : $1.progress ?? 0) }
        return min(1, part / Double(max(doneNow + waitingCount, 1)))
    }

    // MARK: What the listener asks

    /// Downloads what is waiting, unless something holds the queue back.
    func start() {
        guard hold != .paused else { return refresh() }
        guard run == nil else { startAgain = true; return }
        // A wait for Tidal ends by itself; the others are looked at afresh: what YouTube doesn't give, Tidal may.
        switch hold {
        case .busy(let until), .spent(let until): if until > Date() { return refresh() }
        default: break
        }
        hold = nil
        startAgain = false
        doneNow = 0
        run = Task {
            // Half a minute or so more when the app is left; iOS ends an app that doesn't give it back.
            var background = UIBackgroundTaskIdentifier.invalid
            @MainActor func giveBack() {
                UIApplication.shared.endBackgroundTask(background)
                background = .invalid
            }
            background = UIApplication.shared.beginBackgroundTask { giveBack() }
            await queue?.lookAgain(all: Date() >= asideUntil)
            await load()
            if waitingCount > 0 { hold = blocked }
            Self.note("\(waitingCount) waiting, \(failedCount) failed\(hold.map { ", held: \($0)" } ?? "")")
            if hold == nil, waitingCount > 0 {
                await withTaskGroup(of: Void.self) { group in
                    for _ in 0..<3 { group.addTask { await self.work() } }
                }
            }
            await load()
            if hold == nil, waitingCount > 0, await queue?.hasAside == true, !startAgain, !Task.isCancelled { wait(.youtube(until: asideUntil), until: asideUntil) }
            if doneNow > 0 || waitingCount > 0 { Self.note("\(doneNow) came in, \(waitingCount) waiting\(hold.map { ", held: \($0)" } ?? "")") }
            onArrival()
            run = nil
            giveBack()
            if startAgain, hold == nil { start() } else if waitingCount == 0 { anyNetwork = false }
        }
    }

    func pause() {
        defaults.set(true, forKey: "downloadsPaused")
        stop(for: .paused)
    }

    /// Starts again whatever held the queue back. Over mobile data only when it waited for Wi-Fi: the listener wasn't told of it otherwise.
    func resume() {
        defaults.set(false, forKey: "downloadsPaused")
        anyNetwork = hold == .wifi || anyNetwork
        asideUntil = .distantPast
        hold = nil
        startAgain = true
        if run == nil { start() }
    }

    /// Whether YouTube may stand in for Tidal: the listener's own switch.
    var mayUseYouTube: Bool { settings.asked.youtubeFallback }

    /// The songs that wait for tomorrow's allowance come from YouTube instead.
    func useYouTube() {
        guard case .spent(let until) = hold else { return }
        youtubeUntil = until
        hold = nil
        startAgain = true
        if run == nil { start() }
    }

    /// Takes a song off the queue, until its playlist is picked again.
    func cancel(_ id: Int64) { change({ try await $0.cancel(id) }) { self.forget(id); self.works[id]?.cancel() } }
    func cancelAll() { change({ try await $0.cancelAll() }) { self.forget(); for work in self.works.values { work.cancel() } } }
    /// Wants these songs from Search on this phone: they wait with the rest. When none of them can come in now, the listener is told why.
    func pick(_ songs: [RemoteTrack]) {
        guard !songs.isEmpty else { return }
        change({ try await $0.pick(songs) }) {
            let why: Hold? = switch self.hold {
            case .paused, .busy, .spent: self.hold
            default: self.blocked
            }
            guard let why else { return }
            self.library.message = "\(Self.line(why)). \(why == .wifi ? "To download now, open" : "See") Downloads in the Sync tab."
        }
    }

    /// Wants a song of the library that isn't on this phone.
    func want(_ song: Int64) { want([song]) }
    func want(_ songs: [Int64]) { change { try await $0.want(songs) } }

    /// Where songs from Search stand, by their video.
    func standing(of videos: [String]) async -> [String: Standing] {
        guard let queue, !videos.isEmpty else { return [:] }
        return (try? await queue.standing(of: videos)) ?? [:]
    }

    func retry(_ id: Int64? = nil) {
        askTidalAgain()
        change { try await $0.retry(id) }
    }

    /// Stash's server may be back before its time is over, and has room for each network by itself: one song asks it now (see `isTidalOut`).
    private func askTidalAgain() { tidalOutUntil = tidalOutUntil.map { min($0, Date()) } }

    /// Forgets what went wrong with a song before, or with all of them. One that is off the queue comes back only when the listener asks for
    /// it, here or in Search: then it starts afresh.
    private func forget(_ id: Int64? = nil) {
        if let id { (breaks[id], leftTidal[id], given[id], inVainSince[id]) = (nil, nil, nil, nil) } else { (breaks, leftTidal, given, inVainSince) = ([:], [:], [:], [:]) }
    }

    private func change(_ work: @escaping @Sendable (DownloadQueue) async throws -> Void, then: @escaping () -> Void = {}) {
        guard let queue else { return }
        Task {
            // Off the queue first: a download stopped before that would be handed out again.
            do { try await work(queue); then() } catch { library.message = "That couldn't be saved. \(error)" }
            await load()
            start()
        }
    }

    /// Stops the songs that nobody waits for any more, as when the account they come from has gone.
    func letGo() {
        guard let queue else { return }
        Task {
            for id in (try? await queue.unwanted(Array(works.keys))) ?? [] { works[id]?.cancel() }
            await load()
        }
    }

    /// iOS is taking its time back: what is under way waits for the next start.
    func suspend() {
        startAgain = false
        run?.cancel()
        for work in works.values { work.cancel() }
    }

    /// Waits until nothing more can be downloaded now.
    func finish() async { while let run { await run.value } }

    func refresh() { Task { await load() } }

    private func load() async {
        guard let queue else { return }
        do {
            let (counts, next, last) = (try await queue.counts(), try await queue.waiting(), try await queue.ended())
            // One may have been taken up since the queue was read.
            let busy = Set(active.map(\.id))
            (waitingCount, failedCount, waiting, ended) = (counts.waiting, counts.failed, next.filter { !busy.contains($0.id) }, last)
            changes &+= 1
            library.readReviews()
        } catch { library.message = "The downloads couldn't be read. \(error)" }
    }

    // MARK: The network

    private var blocked: Hold? {
        switch reach {
        case .none: .connection
        case .metered: anyNetwork ? nil : .wifi
        case .free: nil
        }
    }

    func changed(to now: Reach) {
        guard now != reach else { return }
        reach = now
        askTidalAgain()
        // Mobile data was for the time away from Wi-Fi, not for the next time too.
        if now == .free { anyNetwork = false }
        if let blocked { if run != nil, waitingCount > 0 { stop(for: blocked) } } else if hold == .wifi || hold == .connection { resumeAfterWait() }
    }

    private func stop(for reason: Hold) {
        hold = reason
        suspend()
    }

    private func resumeAfterWait() {
        hold = nil
        startAgain = true
        if run == nil { start() }
    }

    // MARK: One song at a time

    private func work() async {
        while hold == nil, !Task.isCancelled, let queue {
            let item: Download
            do {
                guard let next = try await queue.next() else { return }
                item = next
            } catch {
                library.message = "The downloads couldn't be read. \(error)"
                return
            }
            active.append(Active(item: item))
            waiting.removeAll { $0.id == item.id }
            let work = Task { await download(item, queue) }
            works[item.id] = work
            // Stopped between the two lines above and the last look.
            if hold != nil || Task.isCancelled { work.cancel() }
            await work.value
            works[item.id] = nil
            active.removeAll { $0.id == item.id }
            await load()
        }
    }

    private func set(_ id: Int64, _ step: Step, _ progress: Double? = nil) {
        guard let n = active.firstIndex(where: { $0.id == id }) else { return }
        active[n].step = step
        active[n].progress = progress
    }

    private func came(_ part: Double, of id: Int64) {
        // Stash is at work: the time a long file takes is time in which a busy Tidal is waited for (see `busySince`).
        if !isLate(askAgainAt) { askAgainAt = max(askAgainAt, Date()) }
        // Word of the last bytes may come after the file itself.
        if active.first(where: { $0.id == id })?.step == .downloading { set(id, .downloading, part) }
    }

    private func download(_ item: Download, _ queue: DownloadQueue) async {
        let id = item.id, art = item.song.song.artURL
        let cover = Task { await Self.cover(art) }
        do {
            let files = library.musicFiles
            let (track, video) = try await made(item, cover)
            do {
                try Task.checkCancellation()
                if let added = try await queue.finish(id, with: track, from: video) {
                    forget(id)
                    library.arrived(added, for: id)
                    Self.note("song \(id) came in, \(added.format)")
                    doneNow += 1
                    onArrival()
                } else { files.deleteMusic(track.fileName) }
            } catch { files.deleteMusic(track.fileName); throw error }
        } catch {
            cover.cancel()
            await settle(error, id, queue)
        }
    }

    /// The song as a file of the library: from Stash's Tidal when the listener asks for that, and from YouTube when they don't, or when
    /// Tidal doesn't have the song and YouTube may stand in.
    private func made(_ item: Download, _ cover: Task<Data?, Never>) async throws -> (Track, video: String?) {
        let id = item.id, song = item.song.song, choice = settings.asked, files = library.musicFiles
        // The listener's own match is one video, and nothing else.
        let picked = try? await queue?.picked(for: id)
        if picked == nil, let source = settings.source, choice.quality != .youtube, Date() >= youtubeUntil, leftTidal[id] != choice, try await !isTidalOut(for: id, choice) {
            defer { if asksFirst == id { asksFirst = nil } }
            do {
                let (came, listed) = try await fromTidal(item, source, choice)
                defer { came.remove() }
                set(id, .saving)
                return (try await files.keep(came, as: song, cover: await cover.value, listed: listed), nil)
            } catch let error where choice.youtubeFallback && leavesYouTube(error, id) {
                Self.note("song \(id) not from Tidal (\(Journal.words(error))): YouTube instead")
                // Before a sound is given, only these two answers are about the one song.
                if [TidalProblem.miss, .refused].contains(error as? TidalProblem) || !isMatching(id) {
                    leftTidal[id] = choice
                    if asksFirst == id { tidalOutUntil = nil }
                } else {
                    // As long as Stash's server asked for.
                    let wait = if case TidalProblem.busy(let seconds) = error { Double(max(seconds, 5)) } else { patience }
                    tidalOutUntil = max(tidalOutUntil ?? .distantPast, Date().addingTimeInterval(wait))
                }
                set(id, .matching)
            }
        }
        let found = try await sound(picked.map(item.song.played(as:)) ?? item.song, breaks[id, default: 0] > 0)
        set(id, .downloading, 0)
        var request = found.request
        request.allowsCellularAccess = anyNetwork
        let file = try await fetch(request) { [weak self] part in await self?.came(part, of: id) }
        defer { try? FileManager.default.removeItem(at: file) }
        if let length = found.length, try file.resourceValues(forKeys: [.fileSizeKey]).fileSize != length { throw URLError(.networkConnectionLost) }
        set(id, .saving)
        return (try await files.keep(.m4a(file), as: song, cover: await cover.value), picked ?? found.video)
    }

    // MARK: Songs to review

    /// The listener's own match for a song that wasn't found: it is downloaded now.
    func pick(_ version: SongVersion, for song: Int64) {
        forget(song)
        change { try await $0.pick(version.id, for: song) }
    }

    /// Songs that needn't be looked for any more.
    func dismiss(_ songs: [Int64]) { change { for song in songs { try await $0.cancel(song) } } }

    /// Another version in the place of a file that is the wrong song. The old one stays until the new one is here.
    func swap(_ track: Track, for version: SongVersion) async {
        guard let queue, swapping.insert(track.id).inserted else { return }
        defer { swapping.remove(track.id) }
        do {
            guard let song = try await queue.download(of: track.id) else { return library.readReviews() }
            let cover = Task { await Self.cover(song.song.artURL) }, files = library.musicFiles
            let found = try await sound(song.played(as: version.id), false)
            var request = found.request
            request.allowsCellularAccess = anyNetwork
            let file = try await fetch(request) { _ in }
            defer { try? FileManager.default.removeItem(at: file) }
            if let length = found.length, try file.resourceValues(forKeys: [.fileSizeKey]).fileSize != length { throw URLError(.networkConnectionLost) }
            let new = try await files.keep(.m4a(file), as: song.song, cover: await cover.value)
            guard let (now, old) = try await queue.swap(track.id, for: new, picked: version.id) else { return files.deleteMusic(new.fileName) }
            library.swapped(now, for: old)
            Self.note("song \(song.id) has another file")
        } catch {
            Self.note("another file for a flagged song didn't come: \(Journal.words(error))")
            library.message = "Couldn't download '\(track.title)'. It's back in the list to try again."
        }
    }

    /// Whether "Find in FLAC" can do something for this song.
    func canFindInFlac(_ track: Track) -> Bool { settings.source != nil && track.format != "FLAC" }

    /// The song in FLAC in the place of a file that isn't, whatever downloads are to be otherwise. The old one stays when there is none.
    func findInFlac(_ track: Track) async {
        guard let queue, let source = settings.source, canFindInFlac(track), swapping.insert(track.id).inserted else { return }
        defer { swapping.remove(track.id) }
        library.message = "Looking for FLAC…"
        let choice = DownloadChoice(quality: .lossless, hiRes: settings.choice.hiRes, aacWhenNoFlac: false, youtubeFallback: false)
        do {
            guard let song = try await queue.download(of: track.id), let match = try await source.find(song.song) else { throw TidalProblem.miss }
            let cover = Task { await Self.cover(song.song.artURL) }, files = library.musicFiles
            let sound: TidalSound
            do { sound = try await source.sound(match.id, choice) } catch {
                settings.heard(await source.allowance(false))
                throw error
            }
            settings.heard(await source.allowance(false))
            guard sound.isLossless else { throw TidalProblem.miss }
            let came = try await fetched(sound, source, for: song.id)
            defer { came.remove() }
            let new = try await files.keep(came, as: song.song, cover: await cover.value, listed: match.song.durationMs > 0 ? match.song.durationMs : song.song.durationMs)
            guard let (now, old) = try await queue.swap(track.id, for: new, picked: nil) else { return files.deleteMusic(new.fileName) }
            library.swapped(now, for: old)
            library.message = "Upgraded to FLAC"
            Self.note("song \(song.id) is FLAC now")
        } catch {
            Self.note("no FLAC for a song: \(Journal.words(error))")
            let isMissing = [TidalProblem.miss, .refused].contains(error as? TidalProblem) || error is OnlyASample
            library.message = isMissing ? "No lossless match found" : "Couldn't check lossless sources"
        }
    }

    /// Whether Tidal has just said where the song's sound is, so that there is nothing to ask.
    private func hasSound(_ id: Int64, _ choice: DownloadChoice) -> Bool { given[id].map { $0.choice == choice && $0.at.timeIntervalSinceNow > -300 } ?? false }

    /// The song's sound from Stash's Tidal, downloaded, and how long Tidal says the song is (ms).
    private func fromTidal(_ item: Download, _ source: Lossless, _ choice: DownloadChoice) async throws -> (Came, listed: Int) {
        let id = item.id, song = item.song.song
        let sound: TidalSound, listed: Int
        if hasSound(id, choice), let kept = given[id] {
            // Used once more only: the address may be what is wrong.
            given[id] = nil
            (sound, listed) = (kept.sound, kept.listed)
        } else {
            guard let match = try await source.find(song) else { throw TidalProblem.miss }
            listed = match.song.durationMs > 0 ? match.song.durationMs : song.durationMs
            do { sound = try await source.sound(match.id, choice) } catch {
                settings.heard(await source.allowance(false))
                throw error
            }
            settings.heard(await source.allowance(false))
            given[id] = (sound, listed, choice, Date())
            (tidalOutUntil, asksFirst) = (nil, nil)
            inVainSince[id] = nil
            gaveAt = Date()
        }
        set(id, .downloading, 0)
        return (try await fetched(sound, source, for: id), listed)
    }

    private func fetched(_ sound: TidalSound, _ source: Lossless, for id: Int64) async throws -> Came {
        if sound.inPieces {
            let plan = try Dash.plan(try await source.pieces(sound.url), from: sound.url)
            let files = try await fetchAll([plan.first] + plan.pieces, id)
            return .pieces(first: files[0], rest: Array(files.dropFirst()), isFlac: sound.isLossless)
        }
        var request = URLRequest(url: sound.url, timeoutInterval: 60)
        request.allowsCellularAccess = anyNetwork
        let file = try await fetch(request) { [weak self] part in await self?.came(part, of: id) }
        return sound.isLossless ? .flac(file) : .m4a(file)
    }

    /// Downloads a stream's pieces, six at a time, through the same door as whole files: iOS carries on with the ones under way
    /// while Stash is in the background. In the order asked for; nothing is left behind when one of them fails.
    private func fetchAll(_ urls: [URL], _ id: Int64) async throws -> [URL] {
        let fetch = fetch, cellular = anyNetwork
        return try await withThrowingTaskGroup(of: (Int, URL).self, returning: [URL].self) { group in
            var files = [URL?](repeating: nil, count: urls.count)
            var next = 0, done = 0
            do {
                while done < urls.count {
                    while next < urls.count, next - done < 6 {
                        let n = next
                        var request = URLRequest(url: urls[n], timeoutInterval: 60)
                        request.allowsCellularAccess = cellular
                        let piece = request
                        group.addTask { (n, try await fetch(piece) { _ in }) }
                        next += 1
                    }
                    guard let (n, file) = try await group.next() else { break }
                    files[n] = file
                    done += 1
                    await self.came(Double(done) / Double(urls.count), of: id)
                }
            } catch {
                group.cancelAll()
                while let result = await group.nextResult() {
                    if case .success(let late) = result { try? FileManager.default.removeItem(at: late.1) }
                }
                for file in files.compactMap({ $0 }) { try? FileManager.default.removeItem(at: file) }
                throw error
            }
            return files.compactMap { $0 }
        }
    }

    nonisolated private static func note(_ what: String) { Journal.shared.note("downloads", what) }

    private static func isFull(_ error: any Error) -> Bool {
        let cocoa = error as NSError
        return (error as? CocoaError)?.code == .fileWriteOutOfSpace || (cocoa.domain == NSPOSIXErrorDomain && cocoa.code == Int(ENOSPC))
    }

    private func isMatching(_ id: Int64) -> Bool { active.first { $0.id == id }?.step == .matching }

    /// Whether what went wrong with Tidal leaves YouTube to try: not the phone, or an allowance that is used up. When the connection breaks
    /// off or Stash's server is in trouble, only on the last try, and when Tidal is busy, only when that lasts: a short break still ends in
    /// what was asked for.
    private func leavesYouTube(_ error: any Error, _ id: Int64) -> Bool {
        if Task.isCancelled || error is CancellationError || error is DatabaseError || Self.isFull(error) { return false }
        if [.notConnectedToInternet, .cancelled].contains((error as? URLError)?.code) { return false }
        // Out, or it was until just now: there is no waiting for it all over again.
        let isOut = tidalOutUntil.map { !isLate($0) } ?? false
        switch error {
        case TidalProblem.spent(_): return false
        case TidalProblem.busy(let seconds): return isOut || Date().addingTimeInterval(Double(seconds)) > busySince(id).addingTimeInterval(patience)
        case is URLError, is ServiceProblem: return isOut || breaks[id, default: 0] >= 3
        default: return true
        }
    }

    /// Whether Tidal is asked more than a minute after it was to be asked again: the app was left meanwhile, had no Wi-Fi or was paused.
    private func isLate(_ due: Date) -> Bool { Date() > due.addingTimeInterval(patience / 4) }

    /// Since when Tidal has been too busy for this song. Time in which Stash wasn't asking doesn't count: the wait starts afresh then, for
    /// every song.
    private func busySince(_ id: Int64) -> Date {
        if isLate(askAgainAt) { inVainSince = [:] }
        return inVainSince[id] ?? Date()
    }

    /// Whether this song leaves Stash's server alone, because that is out and YouTube may stand in. When the time is over one song asks first,
    /// and the others wait for what it hears.
    private func isTidalOut(for id: Int64, _ choice: DownloadChoice) async throws -> Bool {
        guard choice.youtubeFallback, !hasSound(id, choice) else { return false }
        while let until = tidalOutUntil, until <= Date() {
            // The whole queue waits now, and this song with it.
            if hold != nil { throw CancellationError() }
            if asksFirst == nil {
                asksFirst = id
                return false
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        return tidalOutUntil != nil
    }

    /// Whether every song has to come from YouTube now.
    private var onlyYouTube: Bool { settings.asked.quality == .youtube || Date() < max(youtubeUntil, tidalOutUntil ?? .distantPast) }

    /// Holds the queue until then, when it starts again by itself. What is under way still comes in: Tidal has already counted it.
    private func wait(_ reason: Hold, until: Date) {
        if hold == nil {
            hold = reason
            startAgain = false
        }
        Task {
            try? await Task.sleep(for: .seconds(max(0, until.timeIntervalSinceNow) + 1))
            if hold == reason { resumeAfterWait() }
        }
    }

    /// What a download that didn't work means: for the song, or for the whole queue.
    private func settle(_ error: any Error, _ id: Int64, _ queue: DownloadQueue) async {
        func fail(_ reason: String) async {
            forget(id)
            do { try await queue.fail(id, because: reason) } catch {
                library.message = "That couldn't be saved. \(error)"
                // Asked for again and again otherwise.
                suspend()
            }
        }
        /// The song waits, and the others with it: they would only hear the same.
        func waitForTidal(_ seconds: Double) async {
            await queue.release(id)
            let until = Date().addingTimeInterval(seconds)
            askAgainAt = max(askAgainAt, until)
            wait(.busy(until: until), until: until)
        }
        if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled { return await queue.release(id) }
        Self.note("song \(id) didn't come in: \(Journal.words(error))")
        let isFull = Self.isFull(error)
        switch error {
        case SoundProblem.noMatch:
            let isUnasked = tidalOutUntil != nil && leftTidal[id] == nil && settings.asked.quality != .youtube
            await fail(isUnasked ? LibraryStore.notFound + ", and Tidal was busy. Try again later." : LibraryStore.notFound)
        case SoundProblem.refused(let why): await fail(why.isEmpty ? "YouTube didn't give a file for this song" : "YouTube won't play this song: \(why)")
        case SoundProblem.botCheck, SoundProblem.busy:
            // The others go on: Tidal may have them, and YouTube asks this of some songs only.
            let isRefused = error as? SoundProblem == .botCheck
            if await queue.setAside(id, refused: isRefused) >= 3 { return await fail("YouTube asked us to wait. Try again later.") }
            if asideUntil <= Date() { asideUntil = Date().addingTimeInterval(300) }
            if isRefused { return }
            // YouTube is left alone now: only songs that Tidal may have are worth a look.
            if onlyYouTube { wait(.youtube(until: asideUntil), until: asideUntil) } else { await queue.passOver(Array(leftTidal.keys)) }
        case TidalProblem.busy(let seconds):
            let since = busySince(id)
            inVainSince[id] = since
            // Others had theirs long after that: it is this song, and they don't go on waiting for it.
            if gaveAt.timeIntervalSince(since) > patience { return await fail("Tidal didn't give a file for this song") }
            await waitForTidal(Double(max(seconds, 5)))
        case TidalProblem.spent(let until):
            await queue.release(id)
            wait(.spent(until: until), until: until)
        case TidalProblem.miss, is OnlyASample: await fail("Not found on Tidal in that quality")
        case TidalProblem.off, is StashConfig.Problem: await waitForTidal(patience)
        case TidalProblem.refused, is DashProblem, is NotFlac: await fail("Tidal didn't give a file for this song")
        case _ where isFull:
            await queue.release(id)
            stop(for: .full)
        case is DatabaseError:
            await queue.release(id)
            library.message = "The download couldn't be saved. \(error)"
            suspend()
        case is URLError, is ServiceProblem:
            if (error as? URLError)?.code == .notConnectedToInternet {
                await queue.release(id)
                // The network itself says when it is back.
                return stop(for: .connection)
            }
            breaks[id, default: 0] += 1
            let tries = breaks[id]!, choice = settings.asked, isTidalAlone = choice.quality != .youtube && !choice.youtubeFallback
            let isInVain = isTidalAlone && isMatching(id), since = inVainSince[id] ?? Date()
            if isInVain { inVainSince[id] = since }
            // Where YouTube stands in for Tidal, it gets as many tries.
            if tries < (choice.quality == .youtube || isTidalAlone ? 4 : 7) {
                try? await Task.sleep(for: .seconds(2 * min(tries, 3)))
                await queue.release(id)
            } else if isInVain, gaveAt.timeIntervalSince(since) < 5 {
                // No other song had its sound meanwhile, but for one that was asked for just before: Stash's server is away.
                breaks[id] = nil
                await waitForTidal(patience)
            } else { await fail(isInVain ? "Tidal didn't give a file for this song" : "The download kept breaking off") }
        default: await fail("The file that came in couldn't be read")
        }
    }

    /// A song without its cover is still the song.
    nonisolated private static func cover(_ address: String?) async -> Data? {
        guard let url = address.flatMap({ URL(string: $0) }), let (data, response) = try? await URLSession.shared.data(from: url),
              (response as? HTTPURLResponse)?.statusCode ?? 200 == 200, UIImage(data: data) != nil else { return nil }
        return data
    }
}

extension Downloads {
    private static func line(_ hold: Hold) -> String {
        switch hold {
        case .paused: "Paused"
        case .wifi: "Waiting for Wi-Fi"
        case .connection: "Waiting for a connection"
        case .full: "Paused: your phone is out of space"
        case .busy(let until): "Waiting for Tidal · Trying again at \(until.formatted(date: .omitted, time: .shortened))"
        case .spent(let until): "Today's Tidal allowance is used up until \(until.formatted(date: .omitted, time: .shortened))"
        case .youtube(let until): "YouTube asked us to wait · Trying again at \(until.formatted(date: .omitted, time: .shortened))"
        }
    }

    private var holdLine: String? { hold.map(Self.line) }

    /// What the songs wait for, while none is being downloaded.
    var held: String? { active.isEmpty ? holdLine : nil }

    /// Whether the Downloads page has anything on it.
    var hasAny: Bool { waitingCount > 0 || !ended.isEmpty }

    /// Those waiting, without the ones being downloaded.
    var queued: Int { max(0, waitingCount - active.count) }

    /// The Sync tab's row: "3 downloading · 37 waiting · 1 failed".
    var summary: String {
        var parts: [String] = []
        if !active.isEmpty { parts.append("\(active.count) downloading") }
        if queued > 0 { parts.append("\(queued.formatted()) waiting") }
        if failedCount > 0 { parts.append("\(failedCount.formatted()) failed") }
        if hold == .full { parts.append("Out of space") } else if waitingCount > 0, let holdLine { parts.append(holdLine) }
        return parts.isEmpty ? "None running" : parts.joined(separator: " · ")
    }

    /// The line under the page's title.
    var status: String {
        if hold == .full { return holdLine ?? "" }
        var parts: [String] = []
        if !active.isEmpty { parts.append("\(active.count) downloading") }
        if queued > 0 { parts.append("\(queued.formatted()) queued") }
        if parts.isEmpty { return "Queue and recent download history" }
        if let holdLine { parts.append(holdLine) }
        return parts.joined(separator: " · ")
    }
}
