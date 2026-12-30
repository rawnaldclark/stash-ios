import StashKit
import XCTest
@testable import Stash

/// A radio's buttons and what they do to the queue. Last.fm and YouTube are made up; the songs that play are files on this phone.
@MainActor
final class StationsTests: XCTestCase {
    private var folder: URL!
    private var library: Library!
    private var streams: Streams!
    private var player: Player!
    private var stations: Stations!
    private var defaults: UserDefaults!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defaults = UserDefaults(suiteName: "stations-tests")!
        defaults.removePersistentDomain(forName: "stations-tests")
        library = Library(folder: folder)
        streams = Streams(source: nil, defaults: defaults, finder: StreamFinder(tidal: nil, youtube: { _, _ in throw SoundProblem.noMatch }, send: { _ in throw URLError(.notConnectedToInternet) },
                                                                                 cache: SongCache(folder: folder.appending(path: "Songs"), limit: 1 << 20)), watchesNetwork: false)
        streams.isOnline = true
        player = Player(library: library, streams: streams, rule: PlaybackTests.rule)
        stations = Stations(player: player, library: library, streams: streams, defaults: defaults) { path in
            try Radio(path: path, keys: LastFmKeys(key: "pretend", secret: "", server: "", version: "0")!, send: PretendRadio.lastFm, youTube: PretendRadio.youTube)
        }
        await library.add(try ["tagged.flac", "tagged.mp3", "tagged.m4a"].map { try XCTUnwrap(Bundle(for: Self.self).url(forResource: $0, withExtension: nil), $0) })
        XCTAssertEqual(library.tracks.count, 3)
    }

    override func tearDown() async throws {
        player.pause()
        try? FileManager.default.removeItem(at: folder)
    }

    /// Lets a station that is looked for come in.
    private func settle() async {
        for _ in 0..<3 { await stations.settled() }
    }

    func testAStationFromTheSongThatPlaysLetsItPlayOn() async throws {
        stations.followsQueue = false
        player.play(library.tracks)
        let song = try XCTUnwrap(player.queue.current)
        let problem = await stations.start([.song(song.track)], keepsPlaying: true)
        XCTAssertNil(problem)
        XCTAssertEqual(player.queue.current?.id, song.id)
        XCTAssertGreaterThan(player.queue.upNext.count, 8)
        XCTAssertFalse(player.queue.upNext.contains { library.tracks.map(\.id).contains($0.track.id) }, "the rest of the queue is gone")
        XCTAssertEqual(stations.onAir, song.track.title)
        XCTAssertTrue(player.queue.upNext.allSatisfy { $0.track.art != nil })
    }

    func testItGoesOnByItselfUntilItIsStopped() async throws {
        player.play([library.tracks[0]])
        player.pause()
        _ = await stations.start([.song(library.tracks[0])], keepsPlaying: true)
        while player.queue.upNext.count > 4 { player.removeFromQueue(try XCTUnwrap(player.queue.upNext.first?.id)) }
        await settle()
        let grown = player.queue.upNext.count
        XCTAssertGreaterThan(grown, 10)
        XCTAssertEqual(Set(player.queue.entries.map { "\($0.track.artist) \($0.track.title)" }).count, grown + 1, "nothing twice")
        stations.stop()
        XCTAssertNil(stations.onAir)
        while player.queue.upNext.count > 2 { player.removeFromQueue(try XCTUnwrap(player.queue.upNext.first?.id)) }
        await settle()
        XCTAssertEqual(player.queue.upNext.count, 2)
    }

    func testAnotherQueueEndsIt() async throws {
        stations.followsQueue = false
        _ = await stations.start([.song(library.tracks[0])], keepsPlaying: false)
        XCTAssertNotNil(stations.onAir)
        XCTAssertEqual(player.current?.id, library.tracks[0].id, "the file that is here plays")
        player.play(library.tracks)
        XCTAssertNil(stations.onAir)
        await settle()
        XCTAssertEqual(player.queue.entries.count, 3)
    }

    func testAStationFollowsTheLastSong() async throws {
        player.play(library.tracks, from: 1)
        await settle()
        XCTAssertEqual(player.queue.entries.count, 3, "it isn't the last song yet")
        player.next()
        await settle()
        XCTAssertGreaterThan(player.queue.entries.count, 10)
        XCTAssertEqual(player.queue.entries.prefix(3).map(\.track.id), library.tracks.map(\.id), "what was queued stays")
        XCTAssertEqual(stations.onAir, library.tracks[2].title)
    }

    func testWhenNoneFollows() async throws {
        let last = [library.tracks[0]]
        stations.followsQueue = false
        player.play(last)
        await settle()
        XCTAssertEqual(player.queue.entries.count, 1, "the setting is off")
        XCTAssertFalse(Stations(player: player, library: library, streams: streams, defaults: defaults, make: nil).followsQueue, "it is kept")
        stations = Stations(player: player, library: library, streams: streams, defaults: defaults) { path in
            try Radio(path: path, keys: LastFmKeys(key: "pretend", secret: "", server: "", version: "0")!, send: PretendRadio.lastFm, youTube: PretendRadio.youTube)
        }
        stations.followsQueue = true
        await settle()
        XCTAssertGreaterThan(player.queue.entries.count, 1, "it was switched on while the last song plays")
        for off in 0..<3 {
            player.setRepeat(off == 0 ? .one : .off)
            streams.isOnline = off != 1
            streams.changed(to: off == 2 ? .metered : .free)
            player.play(last)
            await settle()
            XCTAssertEqual(player.queue.entries.count, 1, "repeat, Offline or mobile data: \(off)")
        }
    }

    func testRightAwayAndWhatStandsInTheWay() async throws {
        stations.followsQueue = false
        stations.ask(.artist("The Lanterns"))
        XCTAssertEqual(stations.opening?.pick.name, "The Lanterns")
        XCTAssertNil(player.current)
        stations.opening = nil
        stations.startsAtOnce = true
        streams.isOnline = false
        stations.ask(.artist("The Lanterns"))
        XCTAssertTrue(stations.isTuning)
        while stations.isTuning { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(library.message, "Radio streams. Switch to Online to start one.")
        XCTAssertNil(stations.opening)
        streams.isOnline = true
        stations.ask(.playlist("1", "Nothing", []))
        XCTAssertEqual(stations.opening?.pick.name, "Nothing", "a playlist always has the sheet")
        let empty = await stations.start([.playlist("1", "Nothing", [])], keepsPlaying: false)
        XCTAssertEqual(empty, .empty)
        let several = await stations.start([.artist("The Lanterns"), .song(library.tracks[1]), .artist("Otto Lund")], keepsPlaying: false)
        XCTAssertNil(several)
        XCTAssertEqual(stations.onAir, "The Lanterns + 2 more")
    }

    func testTheSheetsWords() async throws {
        XCTAssertEqual(RadioSheet.names(["A"]), "A")
        XCTAssertEqual(RadioSheet.names(["A", "B", "C"]), "A, B and C")
        XCTAssertEqual(RadioSheet.near(["A", "B"]), "A and B")
        XCTAssertEqual(RadioSheet.near(["A", "B", "C"]), "A and 2 more")
        let shown = await stations.preview([.song(library.tracks[0])])
        XCTAssertEqual(shown?.firstUp.count, 3)
        XCTAssertEqual(shown?.leans.count, 4)
        stations.reach = .far
        XCTAssertEqual(defaults.string(forKey: "radioReach"), "far")
    }
}
