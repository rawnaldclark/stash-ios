import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import StashKit

/// A service whose library the test sets.
actor FakeService: MusicService {
    var lists: Remote<RemotePlaylist>
    var mixed = Remote<RemotePlaylist>([], isComplete: true)
    var liked = Remote<RemoteTrack>([], isComplete: true)
    var songs: [String: Remote<RemoteTrack>] = [:]
    var failure: (any Error)?, mixFailure: (any Error)?
    private(set) var read: [String] = []

    init(_ lists: [RemotePlaylist]) { self.lists = Remote(lists, isComplete: true) }
    func set(_ change: @Sendable (isolated FakeService) -> Void) { change(self) }
    func clearRead() { read = [] }

    func profile() -> AccountProfile { AccountProfile(id: "a", name: "A") }
    func playlists() throws -> Remote<RemotePlaylist> { if let failure { throw failure }; return lists }
    func mixes() throws -> Remote<RemotePlaylist> { if let mixFailure { throw mixFailure }; return mixed }
    func likedSongs() -> Remote<RemoteTrack> { read.append("liked"); return liked }
    func tracks(of playlist: String) throws -> Remote<RemoteTrack> {
        read.append(playlist)
        guard let found = songs[playlist] else { throw ServiceProblem.refused(500) }
        return found
    }
}

final class SyncTests: XCTestCase {
    private var path = ""
    private var store: LibraryStore!
    private var syncer: Syncer!

    override func setUpWithError() throws {
        path = NSTemporaryDirectory() + "stash-\(UUID().uuidString).db"
        store = try LibraryStore(path: path)
        syncer = try Syncer(path: path)
    }

    private func song(_ id: String, _ title: String? = nil) -> RemoteTrack { RemoteTrack(id: id, title: title ?? id, artists: ["A", "B & C"], album: "Al", artURL: "u", durationMs: 5, explicit: true) }
    private func whole(_ ids: [String], _ revision: String? = nil) -> Remote<RemoteTrack> { Remote(ids.map { song($0) }, isComplete: true, revision: revision) }
    private func titles(_ ref: String) throws -> [String] {
        let p = try XCTUnwrap(store.playlists().first { $0.ref == ref }, ref)
        return try store.songs(in: p.id).map(\.song.id)
    }
    private func turnOn(_ ref: String) throws { try store.setOn(XCTUnwrap(store.playlists().first { $0.ref == ref }).id, true) }

    func testNothingIsReadUntilItIsSwitchedOn() async throws {
        let service = FakeService([RemotePlaylist(id: "p", name: "Mine", count: 3, revision: "1"), RemotePlaylist(id: "m", name: "Daily Mix 1")])
        let mixSongs = whole(["x"]), songs = whole(["a", "b", "a"], "1")
        await service.set { $0.mixed = Remote([RemotePlaylist(id: "m", name: "Daily Mix 1", isMix: true)], isComplete: true); $0.songs = ["p": songs, "m": mixSongs] }
        var report = try await syncer.sync(service, named: "spotify")
        XCTAssertEqual(report.newPlaylists, 2)
        XCTAssertEqual(try store.playlists().map(\.ref), ["liked", "p", "m"])
        XCTAssertEqual(try store.playlists().map(\.kind), [.liked, .playlist, .mix])
        XCTAssertEqual(try store.playlists().map(\.count), [0, 3, 0])
        var read = await service.read
        XCTAssertEqual(read, [])

        try turnOn("p")
        report = try await syncer.sync(service, named: "spotify")
        XCTAssertEqual(report.newSongs, 2)
        XCTAssertEqual(report.newPlaylists, 0)
        XCTAssertEqual(try titles("p"), ["a", "b", "a"], "a playlist may hold a song twice")
        let saved = try XCTUnwrap(store.songs(in: store.playlists()[1].id).first)
        XCTAssertEqual(saved.song, song("a"))
        XCTAssertNil(saved.trackID)

        // The same revision: not read again.
        await service.clearRead()
        _ = try await syncer.sync(service, named: "spotify")
        read = await service.read
        XCTAssertEqual(read, [])
    }

    func testAWholeReadMirrorsAndAPartialOneOnlyAdds() async throws {
        let service = FakeService([RemotePlaylist(id: "p", name: "P")])
        let all = whole(["a", "b", "c"]), part = Remote([song("d"), song("a")], isComplete: false), fewer = whole(["c", "a"])
        await service.set { $0.songs["p"] = all }
        _ = try await syncer.sync(service, named: "s")
        try turnOn("p")
        _ = try await syncer.sync(service, named: "s")
        await service.set { $0.songs["p"] = part }
        var report = try await syncer.sync(service, named: "s")
        XCTAssertEqual(try titles("p"), ["a", "b", "c", "d"])
        XCTAssertEqual(report.troubled, ["P"])
        XCTAssertEqual(report.newSongs, 1)
        await service.set { $0.songs["p"] = fewer }
        _ = try await syncer.sync(service, named: "s")
        XCTAssertEqual(try titles("p"), ["c", "a"])
        // A read that fails leaves it as it was.
        await service.set { $0.songs = [:] }
        report = try await syncer.sync(service, named: "s")
        XCTAssertEqual(try titles("p"), ["c", "a"])
        XCTAssertEqual(report.troubled, ["P"])
        XCTAssertNil(report.problem)
    }

    func testAPlaylistGoesOnlyWhenTheListIsWholeAndComesBackAsItWas() async throws {
        let service = FakeService([RemotePlaylist(id: "p", name: "P", artURL: "art"), RemotePlaylist(id: "q", name: "Q")])
        let songs = whole(["a"])
        await service.set { $0.songs["p"] = songs }
        _ = try await syncer.sync(service, named: "s")
        try turnOn("p")
        _ = try await syncer.sync(service, named: "s")
        let q = [RemotePlaylist(id: "q", name: "Q2")]
        await service.set { $0.lists = Remote(q, isComplete: false) }
        _ = try await syncer.sync(service, named: "s")
        XCTAssertEqual(try store.playlists().map(\.name), ["Liked Songs", "P", "Q2"])
        await service.set { $0.lists = Remote(q, isComplete: true) }
        _ = try await syncer.sync(service, named: "s")
        XCTAssertEqual(try store.playlists().map(\.ref), ["liked", "q"])
        let back = q + [RemotePlaylist(id: "p", name: "P")]
        await service.set { $0.lists = Remote(back, isComplete: true) }
        _ = try await syncer.sync(service, named: "s")
        let p = try XCTUnwrap(store.playlists().first { $0.ref == "p" })
        XCTAssertTrue(p.isOn && p.artURL == "art" && p.count == 1)
    }

    func testAPickedMixStaysWhenTheServiceDoesntListIt() async throws {
        let service = FakeService([])
        let both = ["m", "n"].map { RemotePlaylist(id: $0, name: $0, isMix: true) }, songs = whole(["a"])
        await service.set { $0.mixed = Remote(both, isComplete: true); $0.songs["m"] = songs }
        _ = try await syncer.sync(service, named: "s")
        try turnOn("m")
        await service.set { $0.mixed = Remote([], isComplete: true) }
        _ = try await syncer.sync(service, named: "s")
        XCTAssertEqual(try store.playlists().map(\.ref), ["liked", "m"], "the one nobody picked goes")
        XCTAssertEqual(try titles("m"), ["a"], "it is still kept up to date")
        XCTAssertEqual(try store.waitingCount(), 1, "and downloaded")
        // One that an earlier build let go comes back.
        try store.db.run("UPDATE playlists SET is_gone = 1 WHERE ref = 'm'")
        _ = try await syncer.sync(service, named: "s")
        XCTAssertEqual(try store.playlists().map(\.ref), ["liked", "m"])
        try store.setOn(XCTUnwrap(store.playlists().last).id, false)
        _ = try await syncer.sync(service, named: "s")
        XCTAssertEqual(try store.playlists().map(\.ref), ["liked"])
    }

    func testAListOfPlaylistsThatFailsDoesntStopTheRest() async throws {
        let service = FakeService([RemotePlaylist(id: "p", name: "P")])
        let songs = whole(["a"]), liked = whole(["l"])
        await service.set { $0.failure = ServiceProblem.unreadable; $0.songs["p"] = songs; $0.liked = liked }
        var report = try await syncer.sync(service, named: "s")
        XCTAssertEqual(try store.playlists().map(\.ref), ["liked"], "a first sync still offers Liked Songs")
        XCTAssertEqual(report.troubled, ["Playlists"])
        XCTAssertNil(report.problem)
        await service.set { $0.failure = nil }
        _ = try await syncer.sync(service, named: "s")
        for ref in ["p", "liked"] { try turnOn(ref) }
        await service.set { $0.failure = ServiceProblem.refused(500) }
        report = try await syncer.sync(service, named: "s")
        XCTAssertEqual(try titles("p") + titles("liked"), ["a", "l"])
        XCTAssertEqual(report.newSongs, 2)
        XCTAssertEqual(report.troubled, ["Playlists"])
        // No answer at all: that is the connection, and each request more would be waited for in vain.
        await service.set { $0.failure = URLError(.timedOut) }
        report = try await syncer.sync(service, named: "s")
        XCTAssertTrue(report.isOffline && report.troubled.isEmpty)
        // Neither list: that is the service, as before.
        await service.clearRead()
        await service.set { $0.failure = ServiceProblem.refused(500); $0.mixFailure = ServiceProblem.refused(503) }
        report = try await syncer.sync(service, named: "s")
        XCTAssertEqual(report.problem, .refused(500))
        let read = await service.read
        XCTAssertEqual(read, [])
    }

    func testLikedSongsKeepTheirOrderAndServicesDontMix() async throws {
        let one = FakeService([]), two = FakeService([])
        let first = whole(["a", "b"]), later = whole(["b", "new", "a"])
        await one.set { $0.liked = first }
        for (service, name) in [(one, "s"), (two, "y")] { _ = try await syncer.sync(service, named: name) }
        try turnOn("liked")
        _ = try await syncer.sync(one, named: "s")
        await one.set { $0.liked = later }
        _ = try await syncer.sync(one, named: "s")
        XCTAssertEqual(try titles("liked"), ["new", "a", "b"])
        let untouched = await two.read
        XCTAssertEqual(untouched, [])
    }

    func testAPlaylistPickedLaterIsReadWithoutReadingTheRestAgain() async throws {
        let service = FakeService([RemotePlaylist(id: "p", name: "P"), RemotePlaylist(id: "q", name: "Q"), RemotePlaylist(id: "r", name: "R")])
        let a = whole(["a"]), b = whole(["b", "c"])
        await service.set { $0.songs = ["p": a, "q": b] }
        _ = try await syncer.sync(service, named: "s")
        try turnOn("p")
        _ = try await syncer.sync(service, named: "s")
        await service.clearRead()
        try turnOn("q")
        try turnOn("r")
        let report = try await syncer.readNew(service, named: "s")
        let read = await service.read
        XCTAssertEqual(read, ["q", "r"], "one that can't be read is tried once, not for ever")
        XCTAssertEqual(report.newSongs, 2)
        XCTAssertEqual(report.troubled, ["R"])
        XCTAssertEqual(try titles("q"), ["b", "c"])
    }

    func testAStoppedSyncKeepsWhatItHad() async throws {
        let service = FakeService([RemotePlaylist(id: "p", name: "P")])
        _ = try await syncer.sync(service, named: "s")
        try turnOn("p")
        let syncer = syncer!
        let task = Task { try await syncer.sync(service, named: "s") { _ in withUnsafeCurrentTask { $0?.cancel() } } }
        do { _ = try await task.value; XCTFail("it was stopped") } catch is CancellationError {}
        XCTAssertEqual(try store.playlists().map(\.ref), ["liked", "p"])
    }

    func testTroubleIsToldApart() async throws {
        let service = FakeService([])
        await service.set { $0.failure = ServiceProblem.signedOut }
        var report = try await syncer.sync(service, named: "s")
        XCTAssertEqual(report.problem, .signedOut)
        await service.set { $0.failure = URLError(.notConnectedToInternet) }
        report = try await syncer.sync(service, named: "s")
        XCTAssertTrue(report.isOffline && report.problem == nil)
        await service.set { $0.failure = CancellationError() }
        do { _ = try await syncer.sync(service, named: "s"); XCTFail("a stopped sync isn't a finished one") } catch is CancellationError {}
        XCTAssertEqual(try store.playlists(), [])
    }

    /// A library made by the first version of the app, opened by this one.
    func testAnOlderLibraryKeepsItsSongs() throws {
        let old = NSTemporaryDirectory() + "stash-\(UUID().uuidString).db"
        do {
            let db = try Database(path: old)
            for sql in LibraryStore.schema[0] { try db.run(sql) }
            try db.run("INSERT INTO tracks (title, artist, album, duration_ms, file_name, format, added_at) VALUES ('T', 'A', '', 1, 'f.mp3', 'MP3', 5)")
            try db.run("PRAGMA user_version = 1")
        }
        let opened = try LibraryStore(path: old)
        XCTAssertEqual(try opened.tracks().map(\.title), ["T"])
        XCTAssertEqual(try opened.playlists(), [])
    }

    func testALargeLikedList() async throws {
        let service = FakeService([])
        let many = whole((0..<10_000).map { "t\($0)" })
        await service.set { $0.liked = many }
        _ = try await syncer.sync(service, named: "s")
        try turnOn("liked")
        for what in ["first", "unchanged"] {
            let start = Date()
            _ = try await syncer.sync(service, named: "s")
            let took = Date().timeIntervalSince(start)
            print("10,000 liked songs, \(what) sync: \(Int(took * 1000)) ms")
            XCTAssertLessThan(took, 10)
        }
        XCTAssertEqual(try titles("liked").count, 10_000)
    }
}
