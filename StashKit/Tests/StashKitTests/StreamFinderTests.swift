import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import StashKit

/// Where a song that isn't on the phone is found: the cache, Stash's Tidal, YouTube.
final class StreamFinderTests: XCTestCase {
    private var folder: URL!
    override func setUp() { folder = FileManager.default.temporaryDirectory.appendingPathComponent("songs-\(UUID().uuidString)") }
    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    /// What Tidal is told to answer, and how often each source was asked.
    private actor Sources {
        var tidal: (any Error)?, youtube: (any Error)?
        var codec = "flac", path = "/flac"
        private(set) var asked = ["find": 0, "sound": 0, "youtube": 0]
        private(set) var tiers: [DownloadChoice.Quality] = []
        func set(tidal: (any Error)? = nil, youtube: (any Error)? = nil, codec: String = "flac", path: String = "/flac") { (self.tidal, self.youtube, self.codec, self.path) = (tidal, youtube, codec, path) }
        func find(_ song: RemoteTrack) throws -> TidalTrack? {
            asked["find"]! += 1
            if let tidal { throw tidal }
            return TidalTrack(id: "td:1", song: song, best: "hires")
        }
        func sound(_ choice: DownloadChoice) throws -> TidalSound {
            asked["sound"]! += 1
            tiers.append(choice.quality)
            return TidalSound(url: URL(string: "https://s.invalid\(path)")!, inPieces: false, codec: choice.quality == .aac ? "aac" : codec, bitDepth: 24, sampleRate: 44_100)
        }
        func file(_ length: Int) throws -> SoundFile {
            asked["youtube"]! += 1
            if let youtube { throw youtube }
            return SoundFile(url: URL(string: "https://s.invalid/aac")!, length: length)
        }
    }

    private let sources = Sources()
    private var time = Date(timeIntervalSince1970: 1_800_000_000)
    private let clock = Clock()
    private final class Clock: @unchecked Sendable { var now = Date(timeIntervalSince1970: 1_800_000_000) }

    private func finder(limit: Int = 100 << 20, spent: Bool = false) throws -> (StreamFinder, FileServer) {
        func fixture(_ name: String) throws -> Data { try Data(contentsOf: XCTUnwrap(Bundle.module.resourceURL).appendingPathComponent("Fixtures/stream/" + name)) }
        let aac = try fixture("frag.m4a"), server = FileServer(["/flac": try fixture("flacplain.mp4"), "/aac": aac]), sources = sources, clock = clock, resets = clock.now.addingTimeInterval(3600)
        let tidal = Lossless(find: { try await sources.find($0) }, sound: { try await sources.sound($1) }, pieces: { _ in "" },
                             allowance: { _ in Allowance(used: spent ? 300 : 1, limit: 300, resetsAt: resets) })
        return (StreamFinder(tidal: tidal, youtube: { _ in try await sources.file(aac.count) }, send: server.send, cache: SongCache(folder: folder, limit: limit), now: { clock.now }), server)
    }

    private func song(_ id: String = "s1", _ ms: Int = 20_000) -> SyncedSong {
        SyncedSong(id: 7, service: "spotify", song: RemoteTrack(id: id, title: "Song", artists: ["Someone"], album: "", durationMs: ms), trackID: nil)
    }

    private func playedThrough(_ stream: SoundStream) async throws {
        while try await stream.next() != nil {}
        await stream.close()
    }

    func testTidalFirstAndOnceItIsHereNobodyIsAskedAgain() async throws {
        let (finder, server) = try finder()
        let first = try await finder.stream(song(), DownloadChoice())
        var about = await first.about
        XCTAssertEqual(about, SoundAbout(source: "tidal", codec: "FLAC", bitDepth: 24, sampleRate: 44_100))
        try await playedThrough(first)
        let requests = server.requests.count
        let again = try await finder.stream(song(), DownloadChoice())
        about = await again.about
        XCTAssertEqual(about?.codec, "FLAC")
        try await playedThrough(again)
        let asked = await sources.asked
        XCTAssertEqual(asked, ["find": 1, "sound": 1, "youtube": 0], "the allowance counts each time Tidal is asked for a sound")
        XCTAssertEqual(server.requests.count, requests)
        // With no connection at all, too.
        let kept = try await finder.kept(song())
        XCTAssertNotNil(kept)
        let other = try await finder.kept(song("s2"))
        XCTAssertNil(other)
    }

    func testYouTubeStandsInForASongTidalHasNot() async throws {
        let (finder, _) = try finder()
        await sources.set(tidal: TidalProblem.miss)
        let first = try await finder.stream(song(), DownloadChoice())
        let about = await first.about
        XCTAssertEqual(about, SoundAbout(source: "youtube", codec: "AAC"))
        try await playedThrough(first)
        try await playedThrough(finder.stream(song(), DownloadChoice()))
        var asked = await sources.asked
        XCTAssertEqual(asked, ["find": 1, "sound": 0, "youtube": 1], "Tidal has said that it hasn't the song")

        // Tidal was only busy: it is left alone as long as it asked for, and then asked for this song after all.
        await sources.set(tidal: TidalProblem.busy(seconds: 60))
        try await playedThrough(finder.stream(song("s2"), DownloadChoice()))
        try await playedThrough(finder.stream(song("s3"), DownloadChoice()))
        asked = await sources.asked
        XCTAssertEqual(asked["find"], 2)
        clock.now += 700
        await sources.set()
        let better = try await finder.stream(song("s2"), DownloadChoice()), now = await better.about
        XCTAssertEqual(now?.source, "tidal")
        await better.close()
    }

    func testARecapTastesASongWithoutTidal() async throws {
        let (finder, _) = try finder()
        let taste = try await finder.taste(of: song())
        var about = await taste.about
        XCTAssertEqual(about?.source, "youtube")
        try await playedThrough(taste)
        // Played for good it is still looked for on Tidal, and that is what a recap plays from then on.
        let whole = try await finder.stream(song(), DownloadChoice())
        about = await whole.about
        XCTAssertEqual(about?.source, "tidal")
        try await playedThrough(whole)
        let again = try await finder.taste(of: song())
        about = await again.about
        XCTAssertEqual(about?.codec, "FLAC")
        await again.close()
        let asked = await sources.asked
        XCTAssertEqual(asked, ["find": 1, "sound": 1, "youtube": 1])
    }

    func testWhatIsAskedForIsWhatTheListenerPicked() async throws {
        let (finder, _) = try finder()
        // YouTube alone, as with Data saver on mobile data.
        try await playedThrough(finder.stream(song(), DownloadChoice(quality: .youtube)))
        var asked = await sources.asked
        XCTAssertEqual(asked, ["find": 0, "sound": 0, "youtube": 1])
        // Lossless is wanted now: YouTube's in the cache isn't good enough.
        let better = try await finder.stream(song(), DownloadChoice(hiRes: false))
        var about = await better.about
        XCTAssertEqual(about?.codec, "FLAC")
        try await playedThrough(better)
        // And FLAC that is here is good enough for anything.
        let least = try await finder.stream(song(), DownloadChoice(quality: .youtube))
        about = await least.about
        XCTAssertEqual(about?.codec, "FLAC")
        await least.close()
        asked = await sources.asked
        XCTAssertEqual(asked, ["find": 1, "sound": 1, "youtube": 1])
        await sources.set(path: "/aac")
        await finder.cache.clear()
        let smaller = try await finder.stream(song(), DownloadChoice(quality: .aac))
        about = await smaller.about
        XCTAssertEqual(about?.codec, "AAC")
        await smaller.close()
    }

    func testTidalsAllowanceIsUsedUpOrItsSoundIsOnlyASample() async throws {
        var (finder, _) = try finder(spent: true)
        try await playedThrough(finder.stream(song(), DownloadChoice()))
        var asked = await sources.asked
        XCTAssertEqual(asked, ["find": 0, "sound": 0, "youtube": 1])

        // Twenty seconds of a song of four minutes; YouTube's is as short here, and that is said.
        (finder, _) = try self.finder()
        do { _ = try await finder.stream(song("long", 240_000), DownloadChoice()); XCTFail("both are samples") } catch { XCTAssertTrue(error is UnknownSound) }
        asked = await sources.asked
        XCTAssertEqual(asked, ["find": 1, "sound": 1, "youtube": 2])
    }

    func testNothingHasTheSongOrThereIsNoConnection() async throws {
        let (finder, _) = try finder()
        await sources.set(tidal: TidalProblem.miss, youtube: SoundProblem.noMatch)
        do { _ = try await finder.stream(song(), DownloadChoice()); XCTFail("nobody has it") } catch { XCTAssertEqual(error as? SoundProblem, .noMatch) }
        await sources.set(tidal: URLError(.notConnectedToInternet))
        do { _ = try await finder.stream(song(), DownloadChoice()); XCTFail("there is no connection") } catch { XCTAssertEqual((error as? URLError)?.code, .notConnectedToInternet) }
        let asked = await sources.asked
        XCTAssertEqual(asked["youtube"], 1, "not asked in vain")
    }
}
