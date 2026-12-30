import AVFoundation
import StashKit
import XCTest
@testable import Stash

/// Another version in a song's place, through the real player in the simulator.
@MainActor
final class BetterMatchTests: XCTestCase {
    private var folder: URL!
    private var library: Library!
    private var player: Player!
    private var match: BetterMatch!
    private var list: [Track] = []

    /// Each song and each version has the file that its album is called; one without an album isn't found.
    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "better-match-tests"))
        defaults.removePersistentDomain(forName: "better-match-tests")
        library = Library(folder: folder)
        var files: [String: Data] = [:]
        for name in ["streamed.flac", "streamed.m4a", "streamed-long.m4a"] {
            files["/" + name] = try Data(contentsOf: XCTUnwrap(Bundle(for: Self.self).url(forResource: name, withExtension: nil), name))
        }
        let served = files
        let finder = StreamFinder(tidal: nil, youtube: { song, _ in
            if song.song.album.isEmpty { throw SoundProblem.noMatch }
            return SoundFile(url: URL(string: "https://s.invalid/" + song.song.album)!, length: nil, video: song.song.id)
        }, send: { request in
            let bounds = request.value(forHTTPHeaderField: "Range")?.dropFirst(6).split(separator: "-").compactMap { Int($0) } ?? []
            guard let file = served[request.url!.path], bounds.count == 2 else { return (Data(), HTTPURLResponse(url: request.url!, statusCode: 404, httpVersion: nil, headerFields: nil)!) }
            let part = file.subdata(in: min(bounds[0], file.count)..<min(bounds[1] + 1, file.count))
            return (part, HTTPURLResponse(url: request.url!, statusCode: 206, httpVersion: nil, headerFields: ["Content-Range": "bytes \(bounds[0])-\(bounds[1])/\(file.count)"])!)
        }, cache: SongCache(folder: folder.appending(path: "Songs"), limit: 50 << 20))
        let streams = Streams(source: nil, defaults: defaults, finder: finder, watchesNetwork: false)
        streams.isOnline = true
        player = Player(library: library, streams: streams, rule: PlaybackTests.rule)
        list = library.file([("One", "streamed-long.m4a"), ("Two", "streamed.m4a")].map { RemoteTrack(id: "video-" + $0, title: $0, artists: ["Ann"], album: $1, durationMs: 30_000) })
        match = BetterMatch(source: VersionSource(songs: { words in
            if words == "nothing" { throw URLError(.notConnectedToInternet) }
            return [Self.version("song", "One", "streamed.flac"), Self.version("other", "Something Else", "streamed.flac")]
        }, videos: { words in
            if words == "nothing" { throw URLError(.notConnectedToInternet) }
            return [Self.version("video-One", "One", "streamed-long.m4a", isSong: false), Self.version("gone", "One (Live)", "", isSong: false)]
        }), player: player, library: library, streams: streams)
    }

    override func tearDown() async throws {
        match.close()
        player.pause()
        try? FileManager.default.removeItem(at: folder)
    }

    private nonisolated static func version(_ id: String, _ title: String, _ file: String, isSong: Bool = true) -> SongVersion {
        SongVersion(song: RemoteTrack(id: id, title: title, artists: ["Ann"], album: file, durationMs: 3000), isSong: isSong)
    }

    private func wait(_ seconds: Double = 12, for what: String, _ met: () -> Bool) async throws {
        let end = Date().addingTimeInterval(seconds)
        while !met() {
            guard Date() < end else { return XCTFail("Waited \(seconds) s for: \(what); at \(player.position), \(library.message ?? "no message")") }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    private func start() async throws {
        player.play(list)
        try await wait(for: "sound") { !player.isBuffering && player.position > 0.3 }
        match.open(list[0])
        try await wait(for: "the search") { match.search.looking == .no }
    }

    func testWhatTheSheetLists() async throws {
        try await start()
        XCTAssertEqual(player.about?.video, "video-One")
        XCTAssertEqual(match.rows.playing?.id, "video-One", "the one that is on, by itself")
        XCTAssertEqual(match.rows.others.map(\.id), ["song", "gone"], "and only versions of this song")
        // Typed words find what they find.
        match.look(for: "anything")
        try await wait(for: "the typed search") { match.search.looking == .no && !match.search.found.isEmpty }
        XCTAssertEqual(match.rows.others.map(\.id), ["song", "other", "gone"])
        match.look(for: "nothing")
        try await wait(for: "the refusal") { match.search.hasFailed }
        XCTAssertEqual(match.search.found, [])
    }

    func testAPickPlaysInTheSongsPlaceAndCanBeTakenBack() async throws {
        try await start()
        let whole = player.duration, queue = player.queue.entries.map(\.id)
        let song = try XCTUnwrap(match.search.found.first { $0.id == "song" })
        let went = await match.pick(song)
        XCTAssertTrue(went)
        try await wait(for: "the version") { !player.isBuffering && player.about?.video == "song" }
        XCTAssertEqual(player.duration, 3, accuracy: 0.01)
        XCTAssertGreaterThan(player.position, 0.2, "from where the song was")
        XCTAssertTrue(player.isPlaying)
        XCTAssertEqual(player.queue.entries.map(\.id), queue)
        XCTAssertEqual(player.current?.id, list[0].id)
        XCTAssertEqual(player.version?.id, "song")
        let message = try XCTUnwrap(library.message)
        XCTAssertTrue(message.hasPrefix("Now playing the song from 0:0"), message)
        // The notice's button.
        player.pause()
        library.undo(of: message)?()
        try await wait(for: "the way back") { player.version == nil && player.about?.video == "video-One" }
        XCTAssertEqual(player.duration, whole, accuracy: 0.01)
        XCTAssertFalse(player.isPlaying, "a paused song stays paused")
        XCTAssertEqual(library.message, "Back to the version you had")
        XCTAssertNil(library.undo(of: "Back to the version you had"))
    }

    func testAVersionThatCantBeHadLeavesTheSongAlone() async throws {
        try await start()
        let went = await match.pick(try XCTUnwrap(match.search.found.first { $0.id == "gone" }))
        XCTAssertFalse(went)
        XCTAssertEqual(library.message, "Couldn't play that version. Your song keeps playing.")
        XCTAssertNil(player.version)
        XCTAssertTrue(player.isPlaying)
        XCTAssertEqual(player.about?.video, "video-One")
        // The original is there again however many picks ago, and the next song never hears of it.
        for id in ["song", "song"] { _ = await match.pick(try XCTUnwrap(match.search.found.first { $0.id == id })) }
        XCTAssertEqual(player.version?.id, "song")
        let back = await match.restore()
        XCTAssertTrue(back)
        XCTAssertNil(player.version)
        player.next()
        try await wait(for: "the next song") { player.about?.video == "video-Two" }
        let late = await match.pick(try XCTUnwrap(match.search.found.first { $0.id == "song" }))
        XCTAssertFalse(late, "another song is on")
        XCTAssertEqual(player.about?.video, "video-Two")
    }

    func testAListenPausesTheSongAndGivesItBack() async throws {
        try await start()
        let song = try XCTUnwrap(match.search.found.first { $0.id == "song" })
        match.preview.play(song)
        XCTAssertEqual(match.preview.loading, "song")
        XCTAssertFalse(player.isPlaying)
        try await wait(for: "the preview") { match.preview.sounding == "song" }
        match.preview.stop()
        XCTAssertNil(match.preview.sounding)
        try await wait(for: "the song again") { player.isPlaying }
        match.preview.play(try XCTUnwrap(match.search.found.first { $0.id == "gone" }))
        try await wait(for: "the refusal") { library.message == "Couldn't load that preview. Try again." }
        try await wait(for: "the song again") { player.isPlaying }
        XCTAssertEqual(player.current?.id, list[0].id)
    }
}
