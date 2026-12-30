import AVFoundation
import StashKit
import XCTest
@testable import Stash

/// A Stash Tidal that answers as the test says. Its files are the test's own: a real FLAC stream in three pieces, whole files.
private actor PretendTidal {
    enum Gives { case pieces, whole(String), nothing }
    private var gives = Gives.pieces
    private var problem: TidalProblem?
    private var listed = 6_000
    private(set) var asked: [DownloadChoice] = []
    private var counted = 0

    func set(_ gives: Gives) { self.gives = gives }
    func set(problem: TidalProblem?) { self.problem = problem }
    func set(listed: Int) { self.listed = listed }

    func find(_ song: RemoteTrack) -> TidalTrack? {
        if case .nothing = gives { return nil }
        return TidalTrack(id: "td:" + song.id, song: RemoteTrack(id: "td:" + song.id, title: song.title, artists: song.artists, durationMs: listed), best: "lossless")
    }

    func sound(_ choice: DownloadChoice) throws -> TidalSound {
        asked.append(choice)
        if let problem { throw problem }
        counted += 1
        switch gives {
        case .pieces: return TidalSound(url: URL(string: "https://stash.invalid/t/list.mpd")!, inPieces: true, codec: "flac", bitDepth: 16, sampleRate: 44_100)
        case .whole(let name): return TidalSound(url: URL(string: "https://stash.invalid/t/" + name)!, inPieces: false, codec: name.hasSuffix(".m4a") ? "aac" : "flac")
        case .nothing: throw TidalProblem.miss
        }
    }

    var allowance: Allowance { Allowance(used: counted, limit: 300, resetsAt: Date().addingTimeInterval(3600)) }

    static let list = """
        <MPD xmlns="urn:mpeg:dash:schema:mpd:2011" type="static" mediaPresentationDuration="PT6S"><Period><AdaptationSet mimeType="audio/mp4">
        <Representation id="0" codecs="flac" bandwidth="100000" audioSamplingRate="44100">
        <SegmentTemplate timescale="44100" initialization="stream-first.mp4" media="stream-$Number$.m4s" startNumber="1">
        <SegmentTimeline><S d="88200" r="2"/></SegmentTimeline></SegmentTemplate>
        </Representation></AdaptationSet></Period></MPD>
        """
}

/// YouTube and the network: hands out the test's file of that name, and counts what YouTube was asked.
private actor PretendNet {
    private(set) var youtube: [String] = []
    private(set) var fetched: [String] = []

    func sound(_ song: SyncedSong) -> SoundFile {
        youtube.append(song.song.id)
        return SoundFile(url: URL(string: "https://stash.invalid/yt/fragments.m4a")!, length: nil)
    }

    func fetch(_ request: URLRequest) throws -> URL {
        let name = request.url!.lastPathComponent
        fetched.append(name)
        guard let file = Bundle(for: LosslessDownloadsTests.self).url(forResource: name, withExtension: nil) else { throw ServiceProblem.refused(404) }
        let copy = URL.temporaryDirectory.appending(path: UUID().uuidString + ".m4a")
        try FileManager.default.copyItem(at: file, to: copy)
        return copy
    }
}

@MainActor
final class LosslessDownloadsTests: XCTestCase {
    private var library: Library!
    private var syncer: Syncer!
    private var defaults: UserDefaults!
    private var tidal: PretendTidal!
    private var net: PretendNet!
    private var settings: DownloadSettings!

    override func setUp() async throws {
        library = Library(folder: .temporaryDirectory.appending(path: UUID().uuidString))
        syncer = try Syncer(path: library.folder.appending(path: "library.db").path(percentEncoded: false))
        defaults = UserDefaults(suiteName: "lossless-tests")
        defaults.removePersistentDomain(forName: "lossless-tests")
        tidal = PretendTidal()
        net = PretendNet()
        settings = DownloadSettings(source: source(), defaults: defaults)
    }

    private func source() -> Lossless {
        let tidal = tidal!
        return Lossless(find: { await tidal.find($0) }, sound: { _, choice in try await tidal.sound(choice) }, pieces: { _ in PretendTidal.list },
                        allowance: { _ in await tidal.allowance })
    }

    /// Counted under its own id as soon as that can be read, and never under one that takes its place.
    func testTheInstallIdIsTheOneThatWasKept() {
        let store = MemoryStore()
        XCTAssertEqual(Lossless.install(in: store, new: "first"), "first")
        XCTAssertEqual(Lossless.install(in: store, new: "second"), "first")
        store.broken = true
        XCTAssertEqual(Lossless.install(in: store, new: "second"), "second")
        store.broken = false
        XCTAssertEqual(Lossless.install(in: store, new: "second"), "first")
    }

    private struct Songs: MusicService {
        let ids: [String]
        func profile() -> AccountProfile { AccountProfile(id: "a", name: "A") }
        func playlists() -> Remote<RemotePlaylist> { Remote([RemotePlaylist(id: "p", name: "P")], isComplete: true) }
        func mixes() -> Remote<RemotePlaylist> { Remote([], isComplete: true) }
        func likedSongs() -> Remote<RemoteTrack> { Remote([], isComplete: true) }
        func tracks(of playlist: String) -> Remote<RemoteTrack> {
            Remote(ids.map { RemoteTrack(id: $0, title: "Song " + $0, artists: ["Ann", "Bob"], album: "Record", artURL: Self.art, durationMs: 6_000) }, isComplete: true)
        }
        static let art = "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=="
    }

    private func keep(_ ids: [String]) async throws {
        _ = try await syncer.sync(Songs(ids: ids), named: "spotify")
        let playlists = try await syncer.playlists()
        try await syncer.setOn(playlists.filter { $0.ref == "p" }.map(\.id), true)
        _ = try await syncer.readNew(Songs(ids: ids), named: "spotify")
    }

    private func downloads() -> Downloads {
        let net = net!
        return Downloads(library: library, defaults: defaults, settings: settings, sound: { song, _ in await net.sound(song) }, fetch: { request, _ in try await net.fetch(request) },
                         watchesNetwork: false)
    }

    private func run(_ downloads: Downloads) async {
        downloads.start()
        await downloads.finish()
    }

    private func wait(for what: String, _ met: () async -> Bool) async throws {
        let end = Date().addingTimeInterval(8)
        while !(await met()) {
            guard Date() < end else { return XCTFail("Waited 8 s for: \(what)") }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    private func plays(_ track: Track, from seconds: Double) async throws {
        let player = Player(library: library)
        player.play([track], from: 0)
        player.seek(to: seconds)
        try await wait(for: "the song to play") { player.position > seconds + 0.3 }
        player.pause()
    }

    private func reasons(_ downloads: Downloads) -> [String] {
        downloads.ended.compactMap { if case .failed(let why) = $0.state { why } else { nil } }
    }

    func testAStreamInPiecesComesInAsAFlacFileTaggedAndPlayable() async throws {
        try await keep(["a", "b"])
        let downloads = downloads()
        await run(downloads)
        XCTAssertNil(library.message)
        XCTAssertEqual(Set(library.tracks.map(\.title)), ["Song a", "Song b"], "\(downloads.ended.map(\.state))")
        let youtube = await net.youtube
        XCTAssertEqual(youtube, [], "YouTube wasn't needed")

        let track = try XCTUnwrap(library.tracks.first), url = library.fileURL(track)
        XCTAssertEqual(url.pathExtension, "flac")
        XCTAssertEqual(track.format, "FLAC")
        XCTAssertEqual(track.artist, "Ann, Bob")
        XCTAssertEqual(Double(track.durationMs), 6_000, accuracy: 20)
        // The file says what it is, to any player.
        let tags = try XCTUnwrap(FlacTags(try Data(contentsOf: url)))
        XCTAssertEqual([tags.title, tags.artist, tags.album], [track.title, "Ann, Bob", "Record"])
        XCTAssertNotNil(tags.cover)
        XCTAssertNotNil(track.artName)
        try await plays(track, from: 3)

        // What it asked for, and what that cost.
        let asked = await tidal.asked
        XCTAssertEqual(asked, [DownloadChoice(), DownloadChoice()])
        XCTAssertEqual(settings.allowance?.used, 2)
        XCTAssertEqual(settings.today()?.hasPrefix("Tidal today: 2 / 300 · resets "), true, settings.today() ?? "nothing")
        let fetched = await net.fetched
        XCTAssertEqual(fetched.filter { $0 == "stream-first.mp4" }.count, 2)
        XCTAssertEqual(fetched.count, 8)
    }

    func testAWholeHiResFileComesInAndPlays() async throws {
        await tidal.set(.whole("hires.flac"))
        try await keep(["a"])
        await run(downloads())
        let track = try XCTUnwrap(library.tracks.first, "\(library.message ?? "")"), url = library.fileURL(track)
        XCTAssertEqual(track.format, "FLAC")
        XCTAssertEqual(Double(track.durationMs), 3_000, accuracy: 20)
        XCTAssertEqual(try AVAudioFile(forReading: url).fileFormat.sampleRate, 96_000)
        XCTAssertEqual(FlacTags(try Data(contentsOf: url))?.title, "Song a")
        try await plays(track, from: 1)
    }

    /// "Find in FLAC": the file from YouTube gives its place to a FLAC one, which has what the song had.
    func testASongIsFoundInFlac() async throws {
        settings.choice.quality = .youtube
        try await keep(["a"])
        let downloads = downloads()
        await run(downloads)
        let track = try XCTUnwrap(library.tracks.first, "\(library.message ?? "")")
        XCTAssertTrue(downloads.canFindInFlac(track))
        library.toggleLike(track)
        library.flag(track)
        await tidal.set(.nothing)
        await downloads.findInFlac(track)
        XCTAssertEqual(library.message, "No lossless match found")
        XCTAssertEqual(library.tracks.map(\.fileName), [track.fileName])
        await tidal.set(.whole("hires.flac"))
        await tidal.set(problem: .busy(seconds: 60))
        await downloads.findInFlac(track)
        XCTAssertEqual(library.message, "Couldn't check lossless sources")

        await tidal.set(problem: nil)
        await downloads.findInFlac(track)
        XCTAssertEqual(library.message, "Upgraded to FLAC")
        let now = try XCTUnwrap(library.tracks.first), asked = await tidal.asked
        XCTAssertEqual(asked.last, DownloadChoice(quality: .lossless, hiRes: true, aacWhenNoFlac: false, youtubeFallback: false))
        XCTAssertEqual(now.id, track.id)
        XCTAssertEqual(now.format, "FLAC")
        XCTAssertTrue(now.isLiked)
        XCTAssertEqual(library.flagged.count, 0)
        XCTAssertFalse(downloads.canFindInFlac(now))
        XCTAssertFalse(FileManager.default.fileExists(atPath: library.fileURL(track).path(percentEncoded: false)), "the old file is gone")
    }

    func testTidalsAacIsAskedForWhenThatIsTheChoice() async throws {
        settings.choice.quality = .aac
        XCTAssertEqual(DownloadSettings(source: source(), defaults: defaults).choice.quality, .aac, "the choice is kept")
        XCTAssertEqual(settings.summary, "AAC 320")
        await tidal.set(.whole("fragments.m4a"))
        try await keep(["a"])
        await run(downloads())
        XCTAssertEqual(library.tracks.first?.format, "AAC")
        let (asked, youtube) = (await tidal.asked, await net.youtube)
        XCTAssertEqual(asked.map(\.quality), [.aac])
        XCTAssertEqual(youtube, [])
    }

    func testYouTubeAloneWhenThatIsTheChoice() async throws {
        settings.choice.quality = .youtube
        try await keep(["a"])
        await run(downloads())
        XCTAssertEqual(library.tracks.first?.format, "AAC")
        let (asked, youtube) = (await tidal.asked, await net.youtube)
        XCTAssertEqual(asked, [])
        XCTAssertEqual(youtube, ["a"])
        XCTAssertEqual(settings.summary, "From YouTube")
    }

    func testWhatTidalDoesNotHaveComesFromYouTube() async throws {
        await tidal.set(.nothing)
        try await keep(["a"])
        let downloads = downloads()
        await run(downloads)
        XCTAssertEqual(library.tracks.map(\.format), ["AAC"], "\(reasons(downloads))")
        XCTAssertEqual(library.fileURL(try XCTUnwrap(library.tracks.first)).pathExtension, "m4a")
    }

    func testASampleOfTheSongIsNotTheSong() async throws {
        // Tidal lists the song at over three minutes, and gives six seconds.
        await tidal.set(listed: 200_000)
        try await keep(["a"])
        let downloads = downloads()
        await run(downloads)
        XCTAssertEqual(library.tracks.map(\.format), ["AAC"], "\(reasons(downloads))")
        let music = try FileManager.default.contentsOfDirectory(atPath: library.folder.appending(path: "Music").path(percentEncoded: false))
        XCTAssertEqual(music.count, 1, "the sample isn't left behind")
    }

    func testWithoutYouTubeASongTidalLacksFailsAndSaysSo() async throws {
        settings.choice.youtubeFallback = false
        await tidal.set(.nothing)
        try await keep(["a"])
        let downloads = downloads()
        await run(downloads)
        XCTAssertEqual(library.tracks.count, 0)
        XCTAssertEqual(reasons(downloads), ["Not found on Tidal in that quality"])
        let youtube = await net.youtube
        XCTAssertEqual(youtube, [])
        XCTAssertFalse(downloads.mayUseYouTube)
    }

    func testAUsedUpAllowanceHoldsTheQueueUntilTheListenerTakesYouTube() async throws {
        let until = Date().addingTimeInterval(3600)
        await tidal.set(problem: .spent(until: until))
        try await keep(["a", "b"])
        let downloads = downloads()
        await run(downloads)
        XCTAssertEqual(downloads.hold, .spent(until: until))
        XCTAssertEqual(library.tracks.count, 0)
        XCTAssertEqual(downloads.waitingCount, 2)
        XCTAssertEqual(downloads.failedCount, 0)
        XCTAssertTrue(downloads.summary.hasPrefix("2 waiting · Today's Tidal allowance is used up until "), downloads.summary)
        var youtube = await net.youtube
        XCTAssertEqual(youtube, [], "not without being asked")

        // Opening the app again doesn't start it.
        await run(downloads)
        XCTAssertEqual(downloads.hold, .spent(until: until))
        XCTAssertEqual(library.tracks.count, 0)

        XCTAssertTrue(downloads.mayUseYouTube)
        downloads.useYouTube()
        await downloads.finish()
        XCTAssertNil(downloads.hold)
        XCTAssertEqual(library.tracks.map(\.format), ["AAC", "AAC"], "\(reasons(downloads))")
        youtube = await net.youtube
        XCTAssertEqual(Set(youtube), ["a", "b"])
    }

    /// A made-up config, signed as Stash's is (`openssl dgst -sha256 -sign`, the signature in base64 beside it) with a key made for
    /// this test and thrown away: the phone's own check takes it, and takes nothing else.
    func testThePhoneChecksTheConfigsSignature() async throws {
        let config = Data(#"{"updated_at": 1700000000, "relay_key": "made-up", "tidal_relay_url": "https://tidal.example/", "tidal_relay_token": "tok"}"#.utf8)
        let signature = "MEQCIDYIw0pa8kYXPGgz3OP4K6L8Y8G9SHkD268eas87oZSQAiBr1s3KjtBHfTTyyAM4pPoJlB3v24baYaL5fA4kKty0YA=="
        let key = "MFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAEXnxHfwgxiMD4KqANhI19qsRhw/aMKOZds3k4NLwEaQ+YFgpOF1UeGt4RBVkcVOCfsryjuVUq6UvnjOyO17gSxg=="
        func fetch(_ bytes: Data, _ signature: String, key: String) async throws -> StashConfig {
            try await StashConfig.fetch(from: URL(string: "https://stash.invalid/config.json")!, key: key, floor: 0, agent: "Stash/0 (iPhone)", send: { request in
                let body = request.url!.pathExtension == "sig" ? Data(signature.utf8) : bytes
                return (body, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }, verify: Lossless.verify).1
        }
        let read = try await fetch(config, signature + "\n", key: key)
        XCTAssertEqual(read.updatedAt, 1_700_000_000)
        XCTAssertEqual(read.tidalLinks.map(\.absoluteString), ["https://tidal.example/v1/tok/manifest.json"])

        // One byte changed, another key, or no signature at all: refused.
        var changed = config
        changed[changed.count - 3] ^= 1
        for (bytes, sig, with) in [(changed, signature, key), (config, String(signature.reversed()), key), (config, "", key),
                                   (config, signature, key.replacingOccurrences(of: "A", with: "B"))] {
            do {
                _ = try await fetch(bytes, sig, key: with)
                XCTFail("taken")
            } catch { XCTAssertEqual(error as? StashConfig.Problem, .notSigned) }
        }
    }

    func testABusyTidalIsWaitedFor() async throws {
        await tidal.set(problem: .busy(seconds: 90))
        try await keep(["a"])
        let downloads = downloads()
        await run(downloads)
        guard case .busy(let until) = downloads.hold else { return XCTFail("\(String(describing: downloads.hold))") }
        XCTAssertEqual(until.timeIntervalSinceNow, 90, accuracy: 5)
        XCTAssertEqual(downloads.waitingCount, 1)
        XCTAssertEqual(library.tracks.count, 0)
        // The listener needn't wait.
        await tidal.set(problem: nil)
        downloads.resume()
        await downloads.finish()
        XCTAssertEqual(library.tracks.map(\.format), ["FLAC"])
    }
}
