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
        var loudness: Loudness?
        func say(_ loudness: Loudness?) { self.loudness = loudness }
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
            return TidalSound(url: URL(string: "https://s.invalid\(path)")!, inPieces: false, codec: choice.quality == .aac ? "aac" : codec, bitDepth: 24, sampleRate: 44_100, loudness: loudness)
        }
        func file(_ length: Int) throws -> SoundFile {
            asked["youtube"]! += 1
            if let youtube { throw youtube }
            return SoundFile(url: URL(string: "https://s.invalid/aac")!, length: length, loudness: loudness)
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
        return (StreamFinder(tidal: tidal, youtube: { _, _ in try await sources.file(aac.count) }, send: server.send, cache: SongCache(folder: folder, limit: limit), now: { clock.now }), server)
    }

    private func song(_ id: String = "s1", _ ms: Int = 20_000) -> SyncedSong {
        SyncedSong(id: 7, service: "spotify", song: RemoteTrack(id: id, title: "Song", artists: ["Someone"], album: "", durationMs: ms), trackID: nil)
    }

    /// YouTube's own apps, each with an address of its own for the song, and the server that has the file.
    private func youTube(_ paths: [String: String], _ server: FileServer, length: Int) -> StreamFinder {
        let youtube = YouTubeSound(send: { request in
            guard request.url!.path.hasSuffix("/player") else { return try await server.send(request) }
            let name = JSON(request.httpBody ?? Data())?["context"]?["client"]?["clientName"]?.text ?? ""
            let answer = paths[name].map { #"{"playabilityStatus":{"status":"OK"},"streamingData":{"adaptiveFormats":[{"mimeType":"audio/mp4; codecs=\"mp4a.40.2\"","bitrate":130000,"url":"https://s.invalid\#($0)","contentLength":"\#(length)"}]}}"# }
                ?? #"{"playabilityStatus":{"status":"LOGIN_REQUIRED","reason":"Sign in to confirm you’re not a bot"}}"#
            return (Data(answer.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        })
        return StreamFinder(tidal: nil, youtube: { try await youtube.file(of: youtube.video(of: $0), again: $1) }, send: server.send, cache: SongCache(folder: folder, limit: 100 << 20))
    }

    /// stash-desktop #93: songs that stop after a minute, because the address gives the front of the file and no more. The next app's has all of it.
    func testAnAddressThatGivesOnlyTheFrontOfASong() async throws {
        let file = try Data(contentsOf: XCTUnwrap(Bundle.module.resourceURL).appendingPathComponent("Fixtures/stream/frag.m4a"))
        let apps = ["IOS_PRODUCER": "/producer", "VISIONOS": "/vision"]
        let song = SyncedSong(id: 7, service: "youtubeMusic", song: RemoteTrack(id: "dQw4w9WgXcQ", title: "Song", artists: ["Someone"], album: "", durationMs: 20_000), trackID: nil)
        func played(_ finder: StreamFinder) async throws -> Int {
            let stream = try await finder.stream(song, DownloadChoice(quality: .youtube))
            var count = 0
            while let chunk = try await stream.next() { count += chunk.count }
            await stream.close()
            return count
        }
        for (isRefused, givesLast) in [(true, false), (true, true), (false, false), (false, true)] {
            try? FileManager.default.removeItem(at: folder)
            let server = FileServer(["/producer": file, "/vision": file])
            server.end("/producer", at: 1 << 16, isRefused: isRefused, givesLast: givesLast)
            let count = try await played(youTube(apps, server, length: file.count))
            XCTAssertEqual(count, 882_000, accuracy: 1024, "\(isRefused) \(givesLast)")
            let sound = server.requests.filter { $0.range != "bytes=\(file.count - 1)-" }.map(\.path)
            if isRefused, !givesLast { XCTAssertEqual(Set(sound), ["/vision"], "its last byte is asked for first, so that address is never played") }
            XCTAssertEqual(sound.last, "/vision")
            // Nobody has more of it than that: then it says so, and isn't taken for a network that is gone.
            try? FileManager.default.removeItem(at: folder)
            server.end("/vision", at: 1 << 16, isRefused: isRefused, givesLast: givesLast)
            do {
                _ = try await played(youTube(apps, server, length: file.count))
                XCTFail("it can't be all there")
            } catch { XCTAssertFalse(error is URLError, "\(error)") }
        }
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

    /// How loud the service says the song is stays with its sound, also in the cache.
    func testASongsLoudnessComesWithItsSound() async throws {
        let (finder, _) = try finder(), youtube = DownloadChoice(quality: .youtube)
        await sources.say(Loudness(lufs: -9, peak: -0.5))
        for choice in [DownloadChoice(), youtube] {
            let id = "s-\(choice.quality)"
            for _ in 0..<2 {
                let stream = try await finder.stream(song(id), choice), about = await stream.about
                XCTAssertEqual(about?.loudness, Loudness(lufs: -9, peak: -0.5))
                try await playedThrough(stream)
            }
        }
        // Kept by a version of Stash that didn't ask: said the next time its service is asked where it is.
        await sources.say(nil)
        let old = try await finder.stream(song("old"), youtube)
        var about = await old.about
        XCTAssertNil(about?.loudness)
        await old.close()
        await sources.say(Loudness(lufs: -7, peak: 0))
        clock.now += 700
        let now = try await finder.stream(song("old"), youtube)
        about = await now.about
        XCTAssertEqual(about?.loudness?.lufs, -7)
        try await playedThrough(now)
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
