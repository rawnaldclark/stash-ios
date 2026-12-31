import BackgroundTasks
import StashKit
import UIKit
import XCTest
@testable import Stash

private actor PretendLibrary: MusicService {
    private var isOut = false, waits = false, fails = false
    private(set) var read: [String] = []
    func set(isOut: Bool) { self.isOut = isOut }
    func set(waits: Bool) { self.waits = waits }
    func set(fails: Bool) { self.fails = fails }
    /// The service's playlists.
    private var names = ["p", "q"]
    func set(names: [String]) { self.names = names }
    /// What every playlist has, in place of a song of its own.
    private var songs: [String]?
    func set(songs: [String]) { self.songs = songs }

    func profile() throws -> AccountProfile { AccountProfile(id: "a", name: "A") }
    func playlists() throws -> Remote<RemotePlaylist> {
        if isOut { throw ServiceProblem.signedOut }
        return Remote(names.map { RemotePlaylist(id: $0, name: $0, count: 9) }, isComplete: true)
    }
    func mixes() -> Remote<RemotePlaylist> { Remote([], isComplete: true) }
    func likedSongs() -> Remote<RemoteTrack> { Remote([RemoteTrack(id: "l", title: "L", artists: ["A"], durationMs: 200_000)], isComplete: true) }
    func tracks(of playlist: String) async throws -> Remote<RemoteTrack> {
        read.append(playlist)
        while waits { try await Task.sleep(for: .milliseconds(10)) }
        if fails { throw ServiceProblem.refused(500) }
        if let songs { return Remote(songs.map { RemoteTrack(id: $0, title: $0, artists: ["A"], durationMs: 1) }, isComplete: true) }
        return Remote([RemoteTrack(id: "s" + playlist, title: "S", artists: ["A"], album: "", artURL: nil, durationMs: 1, explicit: nil)], isComplete: true)
    }
}

private struct NoSignIns: SignInStore {
    func read(_ name: String) -> Data? { nil }
    func save(_ data: Data, as name: String) {}
    func remove(_ name: String) {}
}

@MainActor
final class SyncModelTests: XCTestCase {
    private var service: PretendLibrary!
    private var folder: URL!
    private var defaults: UserDefaults!

    override func setUp() async throws {
        service = PretendLibrary()
        folder = .temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defaults = UserDefaults(suiteName: "sync-tests")
        defaults.removePersistentDomain(forName: "sync-tests")
    }

    private func model(wifi: Bool = true) -> SyncModel {
        let service = service!
        let accounts = Accounts(store: NoSignIns(), isFresh: false) { _, _ in service }
        return SyncModel(folder: folder, accounts: accounts, defaults: defaults, client: { $0 == .spotify ? service : nil }, isOnWifi: { wifi })
    }

    private func id(_ ref: String, _ m: SyncModel) throws -> Int64 { try XCTUnwrap(m.playlists.first { $0.ref == ref }).id }

    func testASyncThenAPickReadsItsSongsAndSurvivesARestart() async throws {
        let m = model()
        XCTAssertNil(m.lastSync)
        m.start()
        XCTAssertTrue(m.isSyncing)
        await m.finish()
        XCTAssertFalse(m.isSyncing)
        XCTAssertNotNil(m.lastSync)
        XCTAssertEqual(m.playlists.map(\.ref), ["liked", "p", "q"])
        XCTAssertEqual(m.picked, [])
        let q = try id("q", m)
        await m.pick([q], true)
        await m.finish()
        XCTAssertEqual(m.picked.map(\.count), [1])
        let read = await service.read
        XCTAssertEqual(read, ["q"])

        let again = model()
        await again.load()
        XCTAssertEqual(again.picked.map(\.ref), ["q"])
        XCTAssertEqual(again.lastSync?.timeIntervalSince1970 ?? 0, m.lastSync?.timeIntervalSince1970 ?? 1, accuracy: 0.01)
        let songs = await again.songs(in: q)
        XCTAssertEqual(songs.map(\.song.id), ["sq"])
    }

    /// Accumulate, which it starts with, keeps what left a playlist. Refresh lets it go, and its download only once no service keeps songs.
    func testASongThatLeftItsPlaylistStaysUntilRefreshIsPicked() async throws {
        await service.set(names: ["p"])
        await service.set(songs: ["a", "b"])
        let m = model()
        var refreshed = 0
        m.isOnline = { true }
        m.onRefreshed = { refreshed += 1 }
        XCTAssertEqual(m.counting, [])
        m.start()
        await m.finish()
        let p = try id("p", m)
        await service.set(songs: ["b", "c"])
        m.start()
        await m.finish()
        var songs = await m.songs(in: p)
        XCTAssertEqual(songs.map(\.song.id), ["a", "b", "c"])
        XCTAssertEqual(refreshed, 0)
        XCTAssertEqual(m.counting, [.spotify])

        m.setMode(.refresh, of: .spotify)
        m.start()
        await m.finish()
        songs = await m.songs(in: p)
        XCTAssertEqual(songs.map(\.song.id), ["b", "c"])
        XCTAssertEqual(refreshed, 1)
        // The other service isn't connected and has nothing here, so its Accumulate doesn't count.
        XCTAssertEqual(m.mode(of: .youtubeMusic), .accumulate)
        XCTAssertEqual(model().mode(of: .spotify), .refresh, "still so after a restart")
        // A sync that was stopped may not have seen everything.
        m.start()
        m.stop()
        await m.finish()
        XCTAssertEqual(refreshed, 1)
    }

    /// Online every playlist shows and is read; Offline only what is kept on this phone does.
    func testOnlineEveryPlaylistIsThereWithItsSongs() async throws {
        var isOnline = false, streams: [Track] = []
        let m = model()
        m.isOnline = { isOnline }
        m.onStreams = { streams = $0 }
        m.start()
        await m.finish()
        XCTAssertEqual(m.shown, [])
        XCTAssertEqual(streams, [])
        isOnline = true
        await m.modeChanged()
        await m.finish()
        XCTAssertEqual(m.shown.map(\.ref), ["liked", "p", "q"])
        XCTAssertEqual(m.picked, [])
        XCTAssertEqual(Set(streams.map { $0.stream?.ref }), ["l", "sp", "sq"])
        XCTAssertEqual(m.serviceLikes, streams.filter { $0.title == "L" }.map(\.id))
        // A sync reads what is new, without its being picked.
        await service.set(names: ["p", "q", "r"])
        m.start()
        await m.finish()
        XCTAssertEqual(streams.count, 4)
        isOnline = false
        await m.modeChanged()
        XCTAssertEqual(streams, [])
        XCTAssertEqual(m.serviceLikes, [])
    }

    /// The listener's own playlists are there Online and Offline, and a sync leaves them alone.
    func testTheListenersOwnPlaylists() async throws {
        var isOnline = false, streams: [Track] = [], changes = 0
        let m = model()
        m.isOnline = { isOnline }
        m.onStreams = { streams = $0 }
        m.onChange = { changes += 1 }
        let store = try LibraryStore(path: folder.appending(path: "library.db").path(percentEncoded: false))
        let found = try store.file([RemoteTrack(id: "v", title: "Late", artists: ["A"], durationMs: 200_000)], from: "youtubeMusic")
        let streaming = Track(streaming: try XCTUnwrap(found.first)), here = try store.add(Track(title: "Here", artist: "A", durationMs: 200_000, fileName: "h.m4a", format: "AAC"))
        let unnamed = await m.make("  ")
        XCTAssertNil(unnamed)
        let made = await m.make(" Late Drives ", with: [streaming]), list = try XCTUnwrap(made)
        XCTAssertEqual(list.name, "Late Drives")
        XCTAssertEqual(m.shown, [list], "Offline too, though nothing of it is on this phone")
        XCTAssertEqual(m.playlists, [], "it is no service's")
        let isSaved = await m.save(here, to: list)
        XCTAssertTrue(isSaved)
        XCTAssertEqual(m.current(list).keptLine, "2 songs · 1 on this phone")
        // The first moves to the end: the playlist looks the same, but its page has to read it again.
        let before = m.ownChanges, looked = m.current(list)
        _ = await m.save(streaming, to: list)
        XCTAssertEqual(m.current(list), looked)
        XCTAssertEqual(m.ownChanges, before + 1)
        var songs = await m.songs(in: list.id)
        XCTAssertEqual(songs.map(\.song.title), ["Here", "Late"])
        XCTAssertGreaterThan(changes, 0, "kept on this phone, it may want other songs")

        m.start()
        await m.finish()
        isOnline = true
        await m.modeChanged()
        await m.finish()
        XCTAssertEqual(m.shown.map(\.name), ["Late Drives", "Liked Songs", "p", "q"])
        XCTAssertEqual(m.picked, [])
        XCTAssertTrue(streams.contains { $0.title == "Late" }, "a song saved to it is in the library while Online")
        await m.pick([list.id], true)
        XCTAssertTrue(m.current(list).isOn)
        XCTAssertEqual(m.picked, [], "the Sync tab counts the services' only")

        _ = await m.rename(list, to: "Night Shift")
        _ = await m.take(songs[0], from: list)
        songs = await m.songs(in: list.id)
        XCTAssertEqual(songs.map(\.song.title), ["Late"])
        XCTAssertEqual(m.own.map(\.name), ["Night Shift"])
        _ = await m.remove(list)
        XCTAssertEqual(m.own, [])
        XCTAssertEqual(try store.tracks().map(\.id), [here.id])
    }

    /// Library's Liked list shows them.
    func testAServicesLikedSongsAreKnownOnceTheyAreHere() async throws {
        let path = folder.appending(path: "library.db").path(percentEncoded: false), m = model()
        m.start()
        await m.finish()
        await m.pick([try id("liked", m)], true)
        await m.finish()
        XCTAssertEqual(m.picked.map(\.count), [1])
        XCTAssertEqual(m.serviceLikes, [])
        let track = try LibraryStore(path: path).add(Track(title: "L", artist: "A", durationMs: 200_000, fileName: "l.m4a", format: "AAC"))
        // Found on this phone, instead of downloaded.
        let next = try await DownloadQueue(path: path).next()
        XCTAssertNil(next)
        await m.load()
        XCTAssertEqual(m.serviceLikes, [track.id])
    }

    func testPickingWhileOneIsBeingRead() async throws {
        let m = model()
        m.start()
        await m.finish()
        await service.set(waits: true)
        let p = try id("p", m), q = try id("q", m)
        await m.pick([p], true)
        XCTAssertTrue(m.isSyncing)
        await m.pick([q], true)
        await service.set(waits: false)
        for _ in 0..<200 where m.isSyncing || m.picked.contains(where: { $0.syncedAt == nil }) { try await Task.sleep(for: .milliseconds(20)) }
        let read = await service.read
        XCTAssertEqual(read, ["p", "q"])
        XCTAssertEqual(m.picked.map(\.count), [1, 1])
    }

    private func read(_ wanted: [String]) async throws {
        var read = await service.read
        for _ in 0..<200 where read != wanted {
            try await Task.sleep(for: .milliseconds(20))
            read = await service.read
        }
        XCTAssertEqual(read, wanted)
    }

    /// A sync that has listed the playlists, and one of them picked and being read.
    private func reading(_ ref: String) async throws -> SyncModel {
        let m = model()
        m.start()
        await m.finish()
        await service.set(waits: true)
        try await m.pick([id(ref, m)], true)
        try await read([ref])
        return m
    }

    func testWhatIOSCutOffIsReadWhenStashComesBack() async throws {
        let m = try await reading("p")
        XCTAssertFalse(m.schedule.isOn)
        XCTAssertTrue(UIApplication.shared.isIdleTimerDisabled, "the phone stays awake while it reads")
        m.cutOff()
        await m.finish()
        XCTAssertFalse(UIApplication.shared.isIdleTimerDisabled)
        XCTAssertNil(m.picked.first?.syncedAt)
        await m.comeBack()
        XCTAssertTrue(m.isSyncing && UIApplication.shared.isIdleTimerDisabled)
        try await read(["p", "p"])
        // Again right away, before the one cut off has ended.
        m.cutOff()
        await m.comeBack()
        XCTAssertTrue(m.isSyncing && UIApplication.shared.isIdleTimerDisabled)
        try await read(["p", "p", "p"])
        await service.set(waits: false)
        await m.finish()
        XCTAssertEqual(m.picked.map(\.count), [1])
        XCTAssertFalse(UIApplication.shared.isIdleTimerDisabled)
        await m.comeBack(at: Date() + 3600)
        XCTAssertFalse(m.isSyncing, "all of it has been read")

        // Also when iOS ended Stash meanwhile.
        await service.set(waits: true)
        try await m.pick([id("q", m)], true)
        try await read(["p", "p", "p", "q"])
        m.cutOff()
        await m.finish()
        await service.set(waits: false)
        let again = model()
        await again.comeBack()
        await again.finish()
        XCTAssertEqual(again.picked.map(\.count), [1, 1])
    }

    /// A song waits to be downloaded. `service.read` has a "download" each time it is begun.
    private func downloads(for m: SyncModel) async throws -> Downloads {
        let service = service!, library = Library(folder: folder)
        try await DownloadQueue(path: folder.appending(path: "library.db").path(percentEncoded: false)).pick([RemoteTrack(id: "a", title: "A", artists: ["A"], durationMs: 200_000)])
        let downloads = Downloads(library: library, defaults: defaults, sound: { _, _ in
            _ = try await service.tracks(of: "download")
            throw CancellationError()
        }, watchesNetwork: false)
        m.onChange = { downloads.start() }
        return downloads
    }

    /// iOS takes its time back while the sync is still reading: no song is begun, and iOS hears at once that Stash is done.
    func testTheEndOfIOSsTimeStartsNoDownloads() async throws {
        let before = try await reading("p")
        before.cutOff()
        await before.finish()
        for isOnScreen in [false, true] {
            defaults.removeObject(forKey: "lastSync")
            let m = model(), downloads = try await downloads(for: m)
            m.schedule.isOn = true
            var isDone: Bool?
            let work = Task {
                await AutoSync.use(m, downloads, isOnScreen: { isOnScreen })
                isDone = !Task.isCancelled
            }
            try await read(isOnScreen ? ["p", "p", "p"] : ["p", "p"])
            m.cutOff()
            downloads.suspend()
            work.cancel()
            for _ in 0..<100 where isDone == nil { try await Task.sleep(for: .milliseconds(20)) }
            XCTAssertEqual(isDone, false)
            // Somebody who has opened Stash meanwhile sees their songs come in.
            if isOnScreen { try await read(["p", "p", "p", "download"]) }
            downloads.suspend()
            await downloads.finish()
            if !isOnScreen { try await read(["p", "p"]) }
        }
    }

    /// The sync is over and its songs are coming in when the listener opens Stash. Then iOS takes its time back: they go on coming in.
    func testTheEndOfIOSsTimeStopsNoDownloadsOnTheScreen() async throws {
        await service.set(waits: true)
        let m = model(), downloads = try await downloads(for: m)
        m.schedule.isOn = true
        let work = Task { await AutoSync.use(m, downloads, isOnScreen: { true }) }
        try await read(["download"])
        // What opening Stash does.
        downloads.start()
        m.cutOff()
        downloads.suspend()
        work.cancel()
        await work.value
        try await read(["download", "download"])
        downloads.suspend()
        await downloads.finish()
    }

    /// Auto-sync takes over what was picked and never read.
    func testThePhoneStaysAwakeForAnAutoSyncThatReadsWhatWasPicked() async throws {
        let before = try await reading("p")
        before.cutOff()
        await before.finish()
        defaults.removeObject(forKey: "lastSync")
        let m = model()
        m.schedule.isOn = true
        await m.comeBack()
        XCTAssertTrue(m.isSyncing && UIApplication.shared.isIdleTimerDisabled)
        await service.set(waits: false)
        await m.finish()
        XCTAssertEqual(m.picked.map(\.count), [1])
        XCTAssertFalse(UIApplication.shared.isIdleTimerDisabled)
    }

    func testWhatCantBeReadIsntTriedEachTimeStashComesBack() async throws {
        let m = try await reading("p")
        await service.set(fails: true)
        await service.set(waits: false)
        await m.finish()
        XCTAssertNotNil(m.trouble)
        for _ in 0..<3 { await m.comeBack() }
        XCTAssertFalse(m.isSyncing)
        await m.comeBack(at: Date() + 700)
        await m.finish()
        for _ in 0..<3 { await m.comeBack() }
        await m.finish()
        try await read(["p", "p"])
    }

    func testWhatTheListenerStoppedWaitsForThem() async throws {
        let m = try await reading("p")
        m.stop()
        await m.finish()
        XCTAssertFalse(UIApplication.shared.isIdleTimerDisabled)
        await m.comeBack(at: Date() + 700)
        XCTAssertFalse(m.isSyncing)
        await service.set(waits: false)
        try await m.pick([id("q", m)], true)
        await m.finish()
        XCTAssertEqual(m.picked.map(\.count), [1, 1])
    }

    func testTheBackgroundTaskHasTheNameThisCopyPermits() async {
        XCTAssertEqual(AutoSync.id, "app.stashfm.ios.sync")
        XCTAssertEqual(AutoSync.name(in: ["BGTaskSchedulerPermittedIdentifiers": ["app.stashfm.ios.AB12CD34EF.sync"]]), "app.stashfm.ios.AB12CD34EF.sync")
        // The simulator refuses every request, and the log says so. A real iPhone takes it.
        func refusals() -> Int { Journal.shared.text().components(separatedBy: "iOS won't wake Stash for it: BGTaskSchedulerErrorDomain").count }
        let before = refusals()
        var schedule = SyncSchedule()
        AutoSync.plan(schedule)
        XCTAssertEqual(refusals(), before, "Auto-sync is off")
        schedule.isOn = true
        AutoSync.plan(schedule)
        let asked: [String] = await withCheckedContinuation { done in
            BGTaskScheduler.shared.getPendingTaskRequests { @Sendable requests in done.resume(returning: requests.map(\.identifier)) }
        }
        #if targetEnvironment(simulator)
        XCTAssertEqual(refusals(), before + 1)
        XCTAssertEqual(asked, [])
        #else
        XCTAssertEqual(refusals(), before, "iOS refused it")
        XCTAssertEqual(asked, [AutoSync.id])
        schedule.isOn = false
        AutoSync.plan(schedule)
        #endif
    }

    func testStoppingAndARefusedSignIn() async throws {
        let m = model()
        m.start()
        m.stop()
        await m.finish()
        XCTAssertFalse(m.isSyncing)
        XCTAssertNil(m.lastSync)
        XCTAssertNil(m.trouble)
        var outcomes = await m.history().map(\.outcome)
        XCTAssertEqual(outcomes, [.stopped])
        await service.set(isOut: true)
        m.start()
        await m.finish()
        XCTAssertNil(m.lastSync)
        XCTAssertTrue(m.trouble?.contains("Spotify") == true)
        outcomes = await m.history().map(\.outcome)
        XCTAssertEqual(outcomes, [.failed, .stopped])
    }

    func testUndoingASyncPausesAutoSyncUntilTheListenerSyncs() async throws {
        let m = model(), tomorrow = Date() + 86_400
        m.schedule.isOn = true
        m.start()
        await m.finish()
        m.start()
        await m.finish()
        XCTAssertNil(m.undoPoint, "the last one changed nothing")
        await service.set(names: ["q", "new"])
        m.start()
        await m.finish()
        XCTAssertEqual(m.undoPoint?.changed, 2)
        let count = await m.undo()
        XCTAssertEqual(count, 2)
        XCTAssertEqual(m.playlists.map(\.ref), ["liked", "p", "q"])
        XCTAssertNil(m.undoPoint)
        // It would bring back what was undone.
        for m in [m, model()] {
            XCTAssertTrue(m.isPaused)
            await m.catchUp(at: tomorrow)
            XCTAssertFalse(m.isSyncing)
        }
        m.start()
        await m.finish()
        XCTAssertFalse(m.isPaused)
        XCTAssertEqual(m.playlists.map(\.ref), ["liked", "q", "new"])
        await m.catchUp(at: tomorrow)
        XCTAssertTrue(m.isSyncing)
        await m.finish()
    }

    /// The other service goes on when one's account is disconnected in the middle of a sync.
    func testDisconnectingEndsOnlyThatServicesPart() async throws {
        let store = MemoryStore(), one = PretendLibrary(), other = PretendLibrary()
        let accounts = Accounts(store: store, isFresh: false) { service, _ in service == .spotify ? one : other }
        for service in Service.allCases { await accounts.connect(service, with: "x") }
        let m = SyncModel(folder: folder, accounts: accounts, defaults: defaults)
        m.start()
        await m.finish()
        await one.set(waits: true)
        let mine = try XCTUnwrap(m.playlists(of: .spotify).first { $0.ref == "p" }).id, theirs = try XCTUnwrap(m.playlists(of: .youtubeMusic).first { $0.ref == "q" }).id
        var hasLeft = false
        m.onLeave = { hasLeft = true }
        await m.pick([mine, theirs], true)
        for _ in 0..<200 where await one.read.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        accounts.disconnect(.spotify)
        await m.finish()
        let read = await other.read
        XCTAssertEqual(read, ["q"])
        XCTAssertEqual(m.picked.map { $0.syncedAt == nil }, [true, false])
        XCTAssertTrue(hasLeft)
        XCTAssertNil(m.trouble)
    }

    func testAMissedAutoSyncRunsOnceWhenTheAppOpens() async throws {
        let tomorrow = Date() + 86_400
        let offline = model(wifi: false)
        await offline.catchUp(at: tomorrow)
        XCTAssertFalse(offline.isSyncing, "it's off")
        offline.schedule.isOn = true
        await offline.catchUp(at: tomorrow)
        XCTAssertFalse(offline.isSyncing, "Wi-Fi only")
        // The schedule is there after a restart.
        let m = model()
        XCTAssertTrue(m.schedule.isOn)
        await m.catchUp(at: tomorrow)
        XCTAssertTrue(m.isSyncing)
        XCTAssertTrue(UIApplication.shared.isIdleTimerDisabled, "a phone that locks itself would stop it")
        await m.finish()
        XCTAssertFalse(UIApplication.shared.isIdleTimerDisabled)
        let runs = await m.history()
        XCTAssertEqual(runs.map(\.outcome), [.done])
        XCTAssertEqual(runs.first?.playlists, 2)
        await m.catchUp(at: Date())
        XCTAssertFalse(m.isSyncing, "it has been done")
    }
}
