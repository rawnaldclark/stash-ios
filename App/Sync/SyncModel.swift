import Foundation
import Observation
import StashKit
import UIKit

/// Syncing, as the screens see it: the playlists the services have, which are picked, and how a sync is going.
@MainActor @Observable
final class SyncModel {
    enum Phase: Equatable { case fetching, reading(name: String, done: Int, total: Int) }

    private(set) var playlists: [Playlist] = []
    /// The playlists the listener made in Stash. No sync touches them.
    private(set) var own: [Playlist] = []
    /// Mixes of other people that the listener follows: they are as their owners have them.
    private(set) var followed: [Playlist] = []
    /// Counts the changes to those: one can have other songs than before and look the same.
    private(set) var ownChanges = 0
    /// The song that is being saved to a playlist, while the listener picks which.
    var saving: Saving?
    /// The songs that are liked on a service, as `Track` ids: those on this phone, of a service whose liked songs are kept, and while Stash is
    /// Online all of them.
    private(set) var serviceLikes: [Int64] = []
    /// The same, by service.
    private(set) var likes: [String: [Int64]] = [:]
    /// Nil when no sync is running.
    private(set) var phase: Phase?
    /// How far along the sync is, 0 to 1.
    private(set) var progress = 0.0
    private(set) var lastSync: Date?
    /// What the last sync couldn't do, for the line under the accounts.
    private(set) var trouble: String?
    /// What "Undo last sync" would put back; nil when there is nothing.
    private(set) var undoPoint: UndoPoint?
    /// The listener undid a sync: Auto-sync would only bring it all back, so it waits until they sync themselves.
    private(set) var isPaused: Bool {
        didSet { defaults.set(isPaused, forKey: "autoSyncPaused") }
    }
    /// When Auto-sync runs.
    var schedule: SyncSchedule {
        didSet {
            guard schedule != oldValue else { return }
            defaults.set(try? JSONEncoder().encode(schedule), forKey: "schedule")
            AutoSync.plan(schedule)
        }
    }

    @ObservationIgnored private var syncer: Syncer?
    @ObservationIgnored private let folder: URL
    @ObservationIgnored private let accounts: Accounts
    @ObservationIgnored private let client: (Service) -> (any MusicService)?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var task: Task<Void, Never>?
    /// Something was picked while a sync was running: look once more when it ends.
    @ObservationIgnored private var pickedMeanwhile = false
    /// Another profile was chosen while a sync was running: sync once more when it ends.
    @ObservationIgnored private var syncsAgain = false
    /// The service being read now. It is let go when its account changes: what the one before has is no longer wanted.
    @ObservationIgnored private var reading: (service: Service, work: Task<SyncReport, any Error>)?
    /// The library is being told whose lists it has.
    @ObservationIgnored private var telling: Task<Void, Never>?
    @ObservationIgnored private let isOnWifi: () async -> Bool
    /// Told when what should be on this phone may have changed.
    @ObservationIgnored var onChange: () -> Void = {}
    /// Told when songs that wait to be downloaded may not be wanted any more: their account has gone.
    @ObservationIgnored var onLeave: () -> Void = {}
    /// Whether songs that aren't on this phone play: then every playlist shows, and its songs are read.
    @ObservationIgnored var isOnline: () -> Bool = { false }
    /// Told when a playlist has the same songs in another order.
    @ObservationIgnored var onReorder: () -> Void = {}
    /// Told when a sync has ended.
    @ObservationIgnored var onSynced: () -> Void = {}
    /// Told what the services' playlists have that isn't on this phone.
    @ObservationIgnored var onStreams: ([Track]) -> Void = { _ in }
    /// When Auto-sync last tried, or picked playlists couldn't be read, so a service that's down isn't asked each time the app is opened.
    @ObservationIgnored private var lastTry = Date.distantPast
    /// The listener tapped Stop: what is left waits until they sync or pick again.
    @ObservationIgnored private var isHeld = false

    init(folder: URL, accounts: Accounts, defaults: UserDefaults = .standard, client: ((Service) -> (any MusicService)?)? = nil,
         isOnWifi: @escaping () async -> Bool = { await AutoSync.isOnWifi() }) {
        self.folder = folder
        self.accounts = accounts
        self.defaults = defaults
        self.isOnWifi = isOnWifi
        schedule = Self.schedule(in: defaults)
        isPaused = defaults.bool(forKey: "autoSyncPaused")
        modes = Self.modes(in: defaults)
        self.client = client ?? { accounts.client($0) }
        syncer = Self.syncer(in: folder)
        lastSync = defaults.object(forKey: "lastSync") as? Date
        accounts.onChange = { [weak self] in self?.accountChanged($0) }
        tellAccounts()
    }

    private static func schedule(in defaults: UserDefaults) -> SyncSchedule {
        defaults.data(forKey: "schedule").flatMap { try? JSONDecoder().decode(SyncSchedule.self, from: $0) } ?? SyncSchedule()
    }
    private static func syncer(in folder: URL) -> Syncer? { try? Syncer(path: folder.appending(path: "library.db").path(percentEncoded: false)) }

    /// Opens the library and reads the schedule when that didn't work before: see `StashApp.openAgain`.
    func open() {
        guard syncer == nil, let opened = Self.syncer(in: folder) else { return }
        syncer = opened
        schedule = Self.schedule(in: defaults)
        lastSync = defaults.object(forKey: "lastSync") as? Date
        isPaused = defaults.bool(forKey: "autoSyncPaused")
        modes = Self.modes(in: defaults)
        trouble = nil
        tellAccounts()
        Task {
            await load()
            await loadStreams()
        }
    }

    /// Reads the schedule again: see `StashApp.readSettings`.
    func read() {
        schedule = Self.schedule(in: defaults)
        for (service, mode) in Self.modes(in: defaults) { setMode(mode, of: service) }
    }

    /// `StashApp.openAgain`, for when iOS wakes Stash for a sync.
    @ObservationIgnored var openAgain: () -> Void = {}

    /// Asks iOS for the next Auto-sync. What was asked before stands while the schedule can't be read.
    func plan() { if syncer != nil { AutoSync.plan(schedule) } }

    var isSyncing: Bool { phase != nil }
    var picked: [Playlist] { playlists.filter(\.isOn) }
    /// The playlists to play from: the listener's own, then those kept on this phone, and all of them while Stash is Online. Saved albums are albums.
    var shown: [Playlist] { (own + followed + (isOnline() ? playlists : picked)).filter { !$0.isAlbum } }
    /// Every album that is saved, each copy by itself (see `SavedAlbum.cards`).
    private(set) var albums: [SavedAlbum] = []
    /// The playlist as it is now.
    func current(_ playlist: Playlist) -> Playlist { [playlists, own, followed].lazy.compactMap { $0.first { $0.id == playlist.id } }.first ?? playlist }
    func playlists(of service: Service) -> [Playlist] { playlists.filter { $0.service == service.rawValue } }

    func load() async {
        guard let syncer else { return trouble = "Your library couldn't be opened." }
        do {
            let found = try await syncer.playlists(), albums = try await syncer.savedAlbums(), likes = try await syncer.likesByService(isOnline: isOnline()), undo = try await syncer.undoPoint()
            let mine = found.filter(\.isOwn), others = found.filter(\.isFollowed), theirs = found.filter { !$0.isOwn && !$0.isFollowed }
            if others != followed { followed = others }
            if mine != own { own = mine }
            if theirs != playlists { playlists = theirs }
            if albums != self.albums { self.albums = albums }
            if likes != self.likes { (self.likes, serviceLikes) = (likes, likes.sorted { $0.key < $1.key }.flatMap(\.value)) }
            if undo != undoPoint { undoPoint = undo }
        } catch { trouble = "Your playlists couldn't be read. \(error)" }
    }

    /// Reads which songs there are to stream: after a sync, and when the listener goes Online or Offline.
    func loadStreams() async {
        guard let syncer, isOnline() else { return onStreams([]) }
        if let found = try? await syncer.streams(), isOnline() { onStreams(found) }
    }

    /// The listener went Online or Offline. Online, the songs of every playlist are there to play: those never read are read now.
    func modeChanged() async {
        await load()
        await loadStreams()
        guard isOnline(), !isSyncing, !isHeld, hasUnread else { return }
        run(onlyPicked: true)
    }

    /// Reads the songs of a playlist that was opened before a sync has come to it.
    func read(_ playlist: Playlist) async {
        guard let syncer, !isSyncing, playlist.syncedAt == nil, let service = Service(rawValue: playlist.service), await accounts.isReady(service), let client = client(service) else { return }
        _ = try? await syncer.readNew(client, named: service.rawValue, only: playlist.id, mode: mode(of: service))
        await load()
        await loadStreams()
    }

    func songs(in playlist: Int64) async -> [SyncedSong] { (try? await syncer?.songs(in: playlist)) ?? [] }

    func mixFacts() async -> [Int64: MixFacts] { (try? await syncer?.mixFacts()) ?? [:] }
    func history() async -> [SyncRun] { (try? await syncer?.runs()) ?? [] }

    func start() {
        isHeld = false
        isPaused = false
        run(onlyPicked: false)
    }

    // MARK: The listener's own playlists

    /// Makes a playlist with [songs] in it, or none yet. Nil when that didn't work.
    func make(_ name: String, with songs: [Track] = []) async -> Playlist? {
        guard let id = await changeOwn({ try await $0.makePlaylist(name, with: songs.map(\.id)) }) ?? nil else { return nil }
        return own.first { $0.id == id }
    }
    /// Puts [song] at the end of [playlist]. False when that didn't work, as for the others here.
    func save(_ song: Track, to playlist: Playlist) async -> Bool { await save([song], to: playlist) }
    func save(_ songs: [Track], to playlist: Playlist) async -> Bool { await changeOwn { try await $0.save(songs.map(\.id), to: playlist.id) } != nil }
    func take(_ song: SyncedSong, from playlist: Playlist) async -> Bool { await changeOwn { try await $0.take(song.id, from: playlist.id) } != nil }
    func rename(_ playlist: Playlist, to name: String) async -> Bool { await changeOwn { try await $0.rename(playlist.id, to: name) } != nil }
    func remove(_ playlist: Playlist) async -> Bool { await changeOwn { try await $0.removePlaylist(playlist.id) } != nil }

    /// A picture of the listener's own on a playlist of theirs; nil takes it off. True once it is there.
    func setPicture(_ picture: Data?, of playlist: Playlist, in library: Library) async -> Bool {
        guard let syncer else { return false }
        let files = library.musicFiles
        var name: String?
        if let picture {
            name = await Task.detached(priority: .userInitiated) { files.keepPicture(picture, for: playlist.id) }.value
            if name == nil { return false }
        }
        do {
            if let before = try await syncer.setPicture(playlist.id, name) { files.deleteCover(before) }
        } catch {
            if let name { files.deleteCover(name) }
            return false
        }
        await load()
        return true
    }

    /// Moves a song in a playlist, whose order is the listener's own from then on. False when that didn't work.
    func move(_ song: SyncedSong, in playlist: Playlist, before next: SyncedSong?, after last: SyncedSong?) async -> Bool {
        guard (try? await syncer?.move(song.id, in: playlist.id, before: next?.id, after: last?.id)) == true else { return false }
        await load()
        onReorder()
        return true
    }
    /// Back to the order that [playlist] came in.
    func forgetOrder(of playlist: Playlist) async -> Bool {
        guard let syncer, (try? await syncer.forgetOrder(of: playlist.id)) != nil else { return false }
        await load()
        onReorder()
        return true
    }

    /// The playlist that this link became before.
    func playlist(of link: FoundLink) async -> Playlist? { (try? await syncer?.playlist(of: link)).flatMap { id in own.first { $0.id == id } } }
    /// Brings what a link has into the library, and keeps it on this phone when [keeps]. Nil when that didn't work.
    func add(_ link: FoundLink, keeps: Bool) async -> LinkAdded? {
        guard let added = await changeOwn({ try await $0.add(link) }) else { return nil }
        if keeps { await pick([added.playlist], true) }
        return added
    }

    /// Takes an album out of the library, with every copy of it. False when that didn't work.
    func forget(_ album: SavedAlbum) async -> Bool {
        let copies = SavedAlbum.cards(albums, isOnline: true).first { $0.copies.contains { $0.id == album.id } }?.copies ?? [album.playlist]
        return await changeOwn { try await $0.forget(copies) } != nil
    }

    private func changeOwn<T: Sendable>(_ work: (Syncer) async throws -> T) async -> T? {
        guard let syncer, let done = try? await work(syncer) else { return nil }
        await load()
        ownChanges += 1
        await loadStreams()
        // One that is kept on this phone may want other songs now.
        onChange()
        return done
    }

    /// [playlist] on YouTube Music was made from this one here: a sync leaves it out.
    func keep(copy playlist: String, of what: Shareable) async { try? await syncer?.keep(copy: playlist, of: what) }

    /// A followed mix came, went or changed.
    func followedChanged() async { _ = await changeOwn { _ in true } }

    // MARK: Accounts

    /// Tells the library whose sign-ins these are, where they are known.
    private func tellAccounts() { for service in Service.allCases where accounts.account(service) != nil { tell(service) } }

    private func accountChanged(_ service: Service) {
        if reading?.service == service { reading?.work.cancel() }
        tell(service, isNew: true)
    }

    private func tell(_ service: Service, isNew: Bool = false) {
        guard let syncer else { return }
        let account = accounts.account(service)
        telling = Task { [telling] in
            await telling?.value
            do {
                guard let account else {
                    try await syncer.signedOut(of: service.rawValue)
                    return onLeave()
                }
                guard try await syncer.signedIn(account, to: service.rawValue) else {
                    // Connected again: its songs are waited for again.
                    if isNew { onChange() }
                    return
                }
                Journal.shared.note("sync", "\(service.name): another account's playlists are put aside")
                await load()
                await loadStreams()
                onLeave()
            } catch { trouble = "That couldn't be saved. \(error)" }
        }
    }

    /// Another profile of an account is in use: its library is brought in right away, after the sync that is running if there is one.
    func startAfterChoosing() {
        if isSyncing { (isHeld, syncsAgain) = (false, true) } else { start() }
    }

    // MARK: What becomes of a song that left its playlist

    /// Each service's own. It starts with Accumulate, as on Android: nothing that was synced disappears.
    private(set) var modes: [Service: SyncMode]
    /// Told after a sync when no service keeps such songs: a download that nothing holds any more goes too.
    @ObservationIgnored var onRefreshed: () -> Void = {}

    private static func key(_ service: Service) -> String { "syncMode." + service.rawValue }
    private static func modes(in defaults: UserDefaults) -> [Service: SyncMode] {
        var all: [Service: SyncMode] = [:]
        for service in Service.allCases { all[service] = defaults.string(forKey: key(service)).flatMap(SyncMode.init) ?? .accumulate }
        return all
    }

    func mode(of service: Service) -> SyncMode { modes[service] ?? .accumulate }

    func setMode(_ mode: SyncMode, of service: Service) {
        guard mode != self.mode(of: service) else { return }
        modes[service] = mode
        defaults.set(mode.rawValue, forKey: Self.key(service))
        Task { do { try await syncer?.readAgain(service.rawValue) } catch { trouble = "That couldn't be saved. \(error)" } }
    }

    /// The services whose mode counts: those that are connected, or whose playlists are still here.
    var counting: [Service] {
        let connected = accounts.connected
        return Service.allCases.filter { connected.contains($0) || !playlists(of: $0).isEmpty }
    }

    /// One service that keeps its songs is enough for no download to be deleted.
    private var isLettingGo: Bool {
        let services = counting
        return !services.isEmpty && services.allSatisfy { mode(of: $0) == .refresh }
    }

    // MARK: Stacks and undo

    /// Whether a mix keeps every song it brings.
    func setStacking(_ playlist: Int64, _ on: Bool) async {
        do { try await syncer?.setStacking(playlist, on) } catch { trouble = "That couldn't be saved. \(error)" }
        await load()
    }

    /// At the top of the Library's playlists, or among the others again.
    func setPinned(_ playlist: Int64, _ on: Bool) async {
        do { try await syncer?.setPinned(playlist, on) } catch { trouble = "That couldn't be saved. \(error)" }
        await load()
    }
    /// First in its row on Home, where it comes by itself, or not there at all.
    func place(_ playlist: Int64, _ place: HomePlace) async {
        do { try await syncer?.place(playlist, place) } catch { trouble = "That couldn't be saved. \(error)" }
        await load()
    }

    /// Puts the playlists back as they were before the last sync, and returns how many that was. Nil when it couldn't.
    func undo() async -> Int? {
        guard let syncer, !isSyncing else { return nil }
        do {
            let count = try await syncer.undo()
            if count > 0 { isPaused = true }
            Journal.shared.note("sync", "undone: \(count) playlists")
            await load()
            await loadStreams()
            onChange()
            return count
        } catch { return nil }
    }

    // MARK: When it runs

    /// Runs an Auto-sync that has come round and hasn't happened yet.
    func catchUp(at now: Date = Date()) async {
        guard !isPaused, schedule.isDue(at: now, lastSync: lastSync), now.timeIntervalSince(lastTry) > 600, !isSyncing else { return }
        if schedule.wifiOnly, await !isOnWifi() { return }
        lastTry = now
        run(onlyPicked: false)
    }

    /// Stash is on the screen again. Reading the songs of what was picked ends soon after Stash is left, so what has never been read is read
    /// now, whether Auto-sync is on or not.
    func comeBack(at now: Date = Date()) async {
        // One that iOS cut off may still be ending: Stash stood still in between.
        if task?.isCancelled == true { await finish() }
        await catchUp(at: now)
        await load()
        guard !isSyncing, !isHeld, now.timeIntervalSince(lastTry) > 600, hasUnread else { return }
        run(onlyPicked: true)
    }

    /// The listener's Stop.
    func stop() {
        isHeld = true
        syncsAgain = false
        task?.cancel()
    }

    /// iOS's time is up: the rest is for when Stash is on the screen again, however soon that is.
    func cutOff() {
        lastTry = .distantPast
        task?.cancel()
    }

    /// Something picked from a connected service has never been read.
    private var hasUnread: Bool { Service.allCases.contains { s in playlists(of: s).contains { ($0.isOn || isOnline()) && $0.syncedAt == nil } && client(s) != nil } }

    /// Picks playlists to keep on this phone, or lets them go. The songs of one that's new are read right away.
    func pick(_ ids: [Int64], _ on: Bool) async {
        guard let syncer else { return }
        do { try await syncer.setOn(ids, on) } catch { trouble = "That couldn't be saved. \(error)" }
        await load()
        onChange()
        guard on, picked.contains(where: { $0.syncedAt == nil }) else { return }
        isHeld = false
        guard isSyncing else { return run(onlyPicked: true) }
        pickedMeanwhile = true
    }

    /// Waits for the sync that's running, if any.
    func finish() async { await task?.value }

    private func run(onlyPicked: Bool) {
        guard phase == nil, let syncer else { return }
        let services = Service.allCases.filter { client($0) != nil }
        guard !services.isEmpty else { return }
        phase = .fetching
        progress = 0
        pickedMeanwhile = false
        let all = isOnline()
        // A phone that locks itself would stop the sync half a minute later. iOS heeds this only while Stash is on the screen.
        UIApplication.shared.isIdleTimerDisabled = true
        let started = Date()
        Journal.shared.note("sync", onlyPicked ? "reads the songs of what was picked" : "started")
        task = Task {
            // Half a minute or so to finish in when the app is left.
            let background = UIApplication.shared.beginBackgroundTask { [weak self] in self?.cutOff() }
            var reports: [(Service, SyncReport)] = [], stopped = false, failure: String?
            do {
                for (n, service) in services.enumerated() {
                    guard await accounts.isReady(service) else { continue }
                    await telling?.value
                    // Asked for only now: it may have been disconnected, or changed to another profile, since the sync began.
                    guard let client = client(service) else { continue }
                    let mode = mode(of: service)
                    let step: @Sendable (Syncer.Progress) async -> Void = { [weak self] p in await self?.show(p, service: n, of: services.count) }
                    let work = Task {
                        onlyPicked ? try await syncer.readNew(client, named: service.rawValue, all: all, mode: mode, progress: step)
                            : try await syncer.sync(client, named: service.rawValue, since: started, all: all, mode: mode, progress: step)
                    }
                    reading = (service, work)
                    defer { reading = nil }
                    do {
                        reports.append((service, try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }))
                    // Let go by itself, because its account changed: the other service goes on.
                    } catch is CancellationError where !Task.isCancelled {}
                }
                if reports.isEmpty { stopped = true }
            } catch is CancellationError { stopped = true } catch {
                failure = "The sync couldn't be saved on this phone. \(error)"
                trouble = failure
                stopped = true
            }
            await load()
            await loadStreams()
            if !stopped || failure != nil, hasUnread { lastTry = Date() }
            if !stopped {
                trouble = Self.describe(reports)
                // One that reached nobody isn't a sync.
                if !onlyPicked, reports.contains(where: { $0.1.problem == nil && !$0.1.isOffline }) {
                    lastSync = Date()
                    defaults.set(lastSync, forKey: "lastSync")
                }
                if reports.contains(where: { $0.1.problem == .signedOut }) { await accounts.check() }
            }
            for (service, r) in reports {
                Journal.shared.note("sync", "\(service.name): \(r.playlists) playlists, \(r.newSongs) new songs, \(r.troubled.count) not read whole\(r.problem.map { ", \($0)" } ?? "")\(r.isOffline ? ", offline" : "")")
            }
            Journal.shared.note("sync", failure ?? (stopped ? "stopped" : "over"))
            if !onlyPicked {
                let reached = reports.contains { $0.1.problem == nil && !$0.1.isOffline }
                let outcome: SyncRun.Outcome = failure != nil ? .failed : stopped ? .stopped : !reached ? .failed : trouble == nil ? .done : .partly
                let run = SyncRun(started: started, finished: Date(), outcome: outcome, newSongs: reports.reduce(0) { $0 + $1.1.newSongs },
                                  playlists: reports.reduce(0) { $0 + $1.1.playlists }, detail: failure ?? (stopped ? nil : trouble))
                try? await syncer.record(run)
            }
            phase = nil
            UIApplication.shared.isIdleTimerDisabled = false
            if !onlyPicked, !stopped, isLettingGo { onRefreshed() }
            onChange()
            if !onlyPicked, !stopped { onSynced() }
            UIApplication.shared.endBackgroundTask(background)
            if syncsAgain {
                syncsAgain = false
                start()
            } else if pickedMeanwhile, !stopped { run(onlyPicked: true) }
        }
    }

    private func show(_ p: Syncer.Progress, service n: Int, of count: Int) async {
        var part = 0.0
        switch p {
        case .listing: phase = .fetching
        case .reading(let name, let done, let total):
            phase = .reading(name: name, done: done, total: total)
            // The list is a tenth of the way.
            part = 0.1 + 0.9 * Double(done) / Double(max(total, 1))
        }
        progress = max(progress, (Double(n) + part) / Double(count))
        await load()
    }

    static func describe(_ reports: [(Service, SyncReport)]) -> String? {
        if reports.contains(where: { $0.1.isOffline }) { return "The sync couldn't finish: check your connection and try again." }
        let lines = reports.compactMap { service, report -> String? in
            switch report.problem {
            case .signedOut: return "\(service.name) didn't accept the sign-in."
            case .refused(429): return "\(service.name) asked Stash to slow down. Try again in a while."
            case .refused, .unreadable: return "\(service.name) couldn't be read this time. Try again in a while."
            case nil: break
            }
            guard !report.troubled.isEmpty else { return nil }
            let names = report.troubled.prefix(3).joined(separator: ", "), more = report.troubled.count - 3
            return "\(service.name): couldn't read all of \(names)\(more > 0 ? " and \(more) more" : ""). Nothing was removed."
        }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }
}

/// "12 songs", "1 mix".
func counted(_ n: Int, _ one: String, _ many: String) -> String { "\(n.formatted()) \(n == 1 ? one : many)" }

extension Playlist {
    /// "120 songs", or that they haven't been read when the service didn't say.
    var songsLine: String { syncedAt == nil && count == 0 ? "Songs not read yet" : counted(count, "song", "songs") }

    /// "120 songs · 80 on this phone".
    var keptLine: String {
        if onPhone == 0 { return songsLine }
        return onPhone == count ? "\(songsLine) · on this phone" : "\(songsLine) · \(onPhone.formatted()) on this phone"
    }
}
