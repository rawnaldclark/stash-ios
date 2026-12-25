import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import StashKit

/// Whose playlists are here, stacks and "Undo last sync".
final class LibraryAccountsTests: XCTestCase {
    private var store: LibraryStore!
    private var syncer: Syncer!
    private let time = TestTime()

    override func setUpWithError() throws {
        let path = NSTemporaryDirectory() + "stash-\(UUID().uuidString).db", time = time
        store = try LibraryStore(path: path)
        syncer = try Syncer(path: path) { time.now }
    }

    private final class TestTime: @unchecked Sendable {
        private let lock = NSLock()
        private var seconds = 1_000_000.0
        var now: Date { lock.withLock { seconds += 1; return Date(timeIntervalSince1970: seconds) } }
        func pass(_ more: Double) { lock.withLock { seconds += more } }
    }

    private func whole(_ ids: String...) -> Remote<RemoteTrack> {
        Remote(ids.map { RemoteTrack(id: $0, title: $0, artists: ["A"], durationMs: 200_000) }, isComplete: true)
    }
    private func service(_ lists: [String], liked: Remote<RemoteTrack>, _ songs: [String: Remote<RemoteTrack>]) async -> FakeService {
        let service = FakeService(lists.map { RemotePlaylist(id: $0, name: $0) })
        await service.set { $0.liked = liked; $0.songs = songs }
        return service
    }
    private var refs: [String] { get throws { try store.playlists().map(\.ref) } }
    private func songs(_ ref: String) throws -> [String] { try store.songs(in: XCTUnwrap(store.playlists().first { $0.ref == ref }, ref).id).map(\.song.id) }
    private func turnOn(_ refs: String...) throws { for p in try store.playlists() where refs.contains(p.ref) { try store.setOn(p.id, true) } }
    private var waiting: [String] { get throws { try store.waiting(limit: 100).map(\.song.song.id) } }

    // MARK: Accounts

    func testAnotherAccountsListsArePutAsideAndComeBackWithIt() async throws {
        let mine = await service(["p"], liked: whole("mine"), ["p": whole("a")]), theirs = await service(["q"], liked: whole("theirs"), ["q": whole("b")])
        var isOther = try await syncer.signedIn("Rawn", to: "spotify")
        XCTAssertFalse(isOther)
        for _ in 0..<2 {
            _ = try await syncer.sync(mine, named: "spotify")
            try turnOn("liked", "p")
        }
        XCTAssertEqual(Set(try waiting), ["mine", "a"])

        try await syncer.signedOut(of: "spotify")
        XCTAssertEqual(try waiting, [], "nobody is signed in to get them for")
        XCTAssertEqual(try refs, ["liked", "p"], "the lists stay on the screens")
        isOther = try await syncer.signedIn("spotify:user:rawn", to: "spotify")
        XCTAssertFalse(isOther, "the same account through another shape of its id")
        XCTAssertEqual(Set(try waiting), ["mine", "a"])

        isOther = try await syncer.signedIn("other", to: "spotify")
        XCTAssertTrue(isOther)
        XCTAssertEqual(try refs, [])
        XCTAssertEqual(try waiting, [])
        for _ in 0..<2 {
            _ = try await syncer.sync(theirs, named: "spotify")
            try turnOn("liked")
        }
        XCTAssertEqual(try refs, ["liked", "q"])
        XCTAssertEqual(try songs("liked"), ["theirs"], "not mixed with those of the account before")

        isOther = try await syncer.signedIn("rawn", to: "spotify")
        XCTAssertTrue(isOther)
        XCTAssertEqual(try refs, ["liked"])
        XCTAssertEqual(try songs("liked"), ["mine"])
        _ = try await syncer.sync(mine, named: "spotify")
        XCTAssertEqual(try refs, ["liked", "p"])
        XCTAssertEqual(Set(try waiting), ["mine", "a"], "kept on this phone as before")
    }

    func testAPickedMixOfAnotherAccountStaysAside() async throws {
        try await syncer.signedIn("a", to: "s")
        let service = FakeService([])
        await service.set { $0.mixed = Remote([RemotePlaylist(id: "m", name: "Daily Mix 1", isMix: true)], isComplete: true) }
        _ = try await syncer.sync(service, named: "s")
        try turnOn("m")
        try await syncer.signedIn("b", to: "s")
        await service.set { $0.mixed = Remote([], isComplete: true) }
        _ = try await syncer.sync(service, named: "s")
        XCTAssertEqual(try refs, ["liked"])
    }

    func testAnAccountThatIsntKnownYetPutsNothingAside() async throws {
        let service = await service(["p"], liked: whole(), [:])
        try await syncer.signedIn("", to: "s")
        _ = try await syncer.sync(service, named: "s")
        var isOther = try await syncer.signedIn("rawn", to: "s")
        XCTAssertFalse(isOther, "its own name, told later")
        isOther = try await syncer.signedIn("", to: "s")
        XCTAssertFalse(isOther)
        XCTAssertEqual(try refs, ["liked", "p"])
        XCTAssertEqual(try store.account(of: "s"), "rawn")
    }

    // MARK: Stacks

    func testOnlyTheMixesMadeForTheListenerStack() {
        func stacks(_ service: String, _ name: String, _ kind: Playlist.Kind = .mix) -> Bool {
            Playlist(id: 1, service: service, ref: "r", name: name, kind: kind, artURL: nil, count: 0, onPhone: 0, isOn: true, syncedAt: nil).isStackable
        }
        for name in ["Daily Mix 1", "daily mix 12", "Discover Weekly "] { XCTAssertTrue(stacks("spotify", name), name) }
        for name in ["Daily Mix", "Daily Mix 1 Radio", "Release Radar", "On Repeat", "My Mix 1"] { XCTAssertFalse(stacks("spotify", name), name) }
        for name in ["My Mix 3", "Discover Mix"] { XCTAssertTrue(stacks("youtubeMusic", name), name) }
        for name in ["Discover Weekly", "New Release Mix"] { XCTAssertFalse(stacks("youtubeMusic", name), name) }
        XCTAssertFalse(stacks("spotify", "Daily Mix 1", .playlist))
    }

    func testAStackKeepsWhatItHadUntilItStopsStacking() async throws {
        let service = FakeService([]), first = whole("a", "b"), next = whole("c", "b", "c")
        await service.set { $0.mixed = Remote([RemotePlaylist(id: "m", name: "Daily Mix 1", isMix: true)], isComplete: true); $0.songs["m"] = first }
        _ = try await syncer.sync(service, named: "spotify")
        let id = try XCTUnwrap(store.playlists().last).id
        try turnOn("m")
        try await syncer.setStacking(id, true)
        XCTAssertEqual(try store.playlists().map(\.stacks), [false, true])
        _ = try await syncer.sync(service, named: "spotify")
        await service.set { $0.songs["m"] = next }
        let report = try await syncer.sync(service, named: "spotify")
        XCTAssertEqual(try songs("m"), ["a", "b", "c"])
        XCTAssertEqual(report.newSongs, 1)
        try await syncer.setStacking(id, false)
        XCTAssertEqual(try songs("m"), ["a", "b", "c"], "until its next read")
        _ = try await syncer.sync(service, named: "spotify")
        XCTAssertEqual(try songs("m"), ["c", "b", "c"])
    }

    // MARK: Undo

    func testUndoPutsBackWhatTheLastSyncChanged() async throws {
        let service = await service(["p", "q", "r"], liked: whole(), ["p": whole("a", "b", "a"), "q": whole("x"), "r": whole("y")])
        _ = try await syncer.sync(service, named: "s")
        try turnOn("p", "q", "r")
        _ = try await syncer.sync(service, named: "s")
        _ = try await syncer.sync(service, named: "s")
        var point = try await syncer.undoPoint()
        XCTAssertNil(point, "a sync that changed nothing leaves nothing to undo")

        // One is emptied, one goes and two are new, of which the listener picks one.
        let emptied = whole(), lists = ["p", "r", "new", "picked"].map { RemotePlaylist(id: $0, name: $0) }
        await service.set { $0.lists = Remote(lists, isComplete: true); $0.songs["p"] = emptied }
        _ = try await syncer.sync(service, named: "s")
        try turnOn("picked")
        XCTAssertEqual(try refs, ["liked", "p", "r", "new", "picked"])
        point = try await syncer.undoPoint()
        XCTAssertEqual(point?.changed, 3)
        let undone = try await syncer.undo()
        XCTAssertEqual(undone, 3)
        XCTAssertEqual(try refs, ["liked", "p", "q", "r", "picked"])
        XCTAssertEqual(try songs("p"), ["a", "b", "a"], "in the order they were")
        XCTAssertEqual(try songs("q"), ["x"])
        point = try await syncer.undoPoint()
        XCTAssertNil(point, "once only")
        let again = try await syncer.undo()
        XCTAssertEqual(again, 0)
        // The next sync brings the service's state again.
        _ = try await syncer.sync(service, named: "s")
        XCTAssertEqual(try refs, ["liked", "p", "r", "new", "picked"])
        XCTAssertEqual(try songs("p"), [])
    }

    func testUndoTakesBackTheWholeSyncAndNotOnlyItsLastService() async throws {
        let one = await service(["p"], liked: whole(), [:]), two = await service(["q"], liked: whole(), [:]), began = time.now
        _ = try await syncer.sync(one, named: "s", since: began)
        _ = try await syncer.sync(two, named: "y", since: began)
        let count = try await syncer.undoPoint()?.changed
        XCTAssertEqual(count, 4)
        // One that reached nobody changes nothing about that.
        await one.set { $0.failure = URLError(.timedOut) }
        _ = try await syncer.sync(one, named: "s", since: time.now)
        let still = try await syncer.undoPoint()
        XCTAssertEqual(still, UndoPoint(at: began, changed: 4))
        try await syncer.undo()
        XCTAssertEqual(try refs, [])
    }

    func testAnotherAccountsSyncIsntUndone() async throws {
        let service = await service(["p"], liked: whole(), [:])
        try await syncer.signedIn("a", to: "s")
        _ = try await syncer.sync(service, named: "s")
        try await syncer.signedIn("b", to: "s")
        let point = try await syncer.undoPoint()
        XCTAssertNil(point)
    }

    // MARK: Reading on

    /// A service that is cut off at its second page, and tells where it was asked to go on.
    private actor LongList: MusicService {
        private(set) var from: [ReadPlace?] = []
        var isCutOff = true
        func open() { isCutOff = false }
        func profile() -> AccountProfile { AccountProfile(id: "a", name: "A") }
        func playlists() -> Remote<RemotePlaylist> { Remote([RemotePlaylist(id: "p", name: "P")], isComplete: true) }
        func mixes() -> Remote<RemotePlaylist> { Remote([], isComplete: true) }
        func likedSongs() -> Remote<RemoteTrack> { Remote([], isComplete: true) }
        func tracks(of playlist: String) async throws -> Remote<RemoteTrack> { Remote([], isComplete: true) }
        func tracks(of playlist: String, from place: ReadPlace?, keep: KeepPlace) async throws -> Remote<RemoteTrack> {
            from.append(place)
            var now = place ?? ReadPlace(next: "2")
            if place == nil { now.songs = [RemoteTrack(id: "a", title: "a", artists: ["A"], durationMs: 1)] }
            if isCutOff { await keep(now); throw CancellationError() }
            return Remote(now.songs + [RemoteTrack(id: "b", title: "b", artists: ["A"], durationMs: 1)], isComplete: true)
        }
    }

    func testAPlaylistThatWasCutOffIsReadOn() async throws {
        let service = LongList()
        _ = try await syncer.sync(service, named: "s")
        try turnOn("p")
        for _ in 0..<2 { do { _ = try await syncer.readNew(service, named: "s"); XCTFail("it was cut off") } catch is CancellationError {} }
        XCTAssertNil(try store.playlists().last?.syncedAt, "still to be read")
        await service.open()
        _ = try await syncer.readNew(service, named: "s")
        XCTAssertEqual(try songs("p"), ["a", "b"])
        _ = try await syncer.sync(service, named: "s")
        let from = await service.from.map { $0?.songs.map(\.id) }
        XCTAssertEqual(from, [nil, ["a"], ["a"], nil], "a list that was read whole starts at its beginning")
    }

    func testAPlaceIsForgottenAfterADay() async throws {
        let service = LongList()
        _ = try await syncer.sync(service, named: "s")
        try turnOn("p")
        do { _ = try await syncer.readNew(service, named: "s") } catch is CancellationError {}
        time.pass(90_000)
        do { _ = try await syncer.readNew(service, named: "s") } catch is CancellationError {}
        let from = await service.from
        XCTAssertEqual(from, [nil, nil])
    }
}
