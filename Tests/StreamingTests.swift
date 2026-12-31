import AVFoundation
import StashKit
import XCTest
@testable import Stash

/// Sounds on a server that knows ranges. It can hold back a stretch of a file.
private final class SoundServer: @unchecked Sendable {
    private let lock = NSLock()
    private var files: [String: Data] = [:], gaps: [String: Range<Int>] = [:], held: Range<Int>?, isGone = false, count = 0

    func put(_ data: Data, at path: String) { lock.withLock { files[path] = data } }
    /// This address doesn't have [bytes] of its file: an answer just ends where they begin.
    func lack(_ bytes: Range<Int>, of path: String) { lock.withLock { gaps[path] = bytes } }
    func hold(_ bytes: Range<Int>?) { lock.withLock { held = bytes } }
    func goAway(_ isGone: Bool) { lock.withLock { self.isGone = isGone } }
    var asked: Int { lock.withLock { count } }

    var send: Send {
        { request in
            let bounds = request.value(forHTTPHeaderField: "Range")?.dropFirst(6).split(separator: "-").compactMap { Int($0) } ?? []
            self.lock.withLock { self.count += 1 }
            while self.lock.withLock({ self.held?.contains(bounds.first ?? 0) == true }) { try await Task.sleep(for: .milliseconds(20)) }
            if self.lock.withLock({ self.isGone }) { throw URLError(.networkConnectionLost) }
            guard let file = self.lock.withLock({ self.files[request.url!.path] }), bounds.count == 2 else {
                return (Data(), HTTPURLResponse(url: request.url!, statusCode: 404, httpVersion: nil, headerFields: nil)!)
            }
            var part = file.subdata(in: min(bounds[0], file.count)..<min(bounds[1] + 1, file.count))
            if let gap = self.lock.withLock({ self.gaps[request.url!.path] }), bounds[0] < gap.upperBound { part = part.prefix(max(0, gap.lowerBound - bounds[0])) }
            return (part, HTTPURLResponse(url: request.url!, statusCode: 206, httpVersion: nil, headerFields: ["Content-Range": "bytes \(bounds[0])-\(bounds[1])/\(file.count)"])!)
        }
    }
}

/// Songs that aren't on the phone, through the real decoder and the real audio engine, in the simulator.
@MainActor
final class StreamingTests: XCTestCase {
    private var folder: URL!
    private var library: Library!
    private var player: Player!
    private var streams: Streams!
    private var server: SoundServer!
    private var defaults: UserDefaults!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defaults = UserDefaults(suiteName: "streaming-tests")
        defaults.removePersistentDomain(forName: "streaming-tests")
        library = Library(folder: folder)
        server = SoundServer()
        for name in ["streamed.flac", "streamed.m4a", "streamed-long.m4a"] { server.put(try Data(contentsOf: fixture(name)), at: "/" + name) }
        streams = model()
        streams.isOnline = true
        player = Player(library: library, streams: streams, rule: PlaybackTests.rule)
    }

    override func tearDown() async throws {
        player.pause()
        try? FileManager.default.removeItem(at: folder)
    }

    private func fixture(_ name: String) throws -> URL { try XCTUnwrap(Bundle(for: Self.self).url(forResource: name, withExtension: nil), name) }

    /// Each song's sound is the file that its album is called; one without an album isn't found. Asked again, it is at another address.
    private func model(_ cache: String = "Songs", loudness: Loudness? = nil) -> Streams {
        let finder = StreamFinder(tidal: nil, youtube: { song, again in
            if song.song.album.isEmpty { throw SoundProblem.noMatch }
            return SoundFile(url: URL(string: "https://s.invalid/" + (again ? "again/" : "") + song.song.album)!, length: nil, loudness: loudness)
        }, send: server.send, cache: SongCache(folder: folder.appending(path: cache), limit: 50 << 20))
        return Streams(source: nil, defaults: defaults, finder: finder, watchesNetwork: false)
    }

    private func songs(_ names: [(String, String)]) -> [Track] {
        library.file(names.map { title, file in RemoteTrack(id: "video-" + title, title: title, artists: ["Ann"], album: file, durationMs: 3000) })
    }

    private func wait(_ seconds: Double = 8, for what: String, _ met: () -> Bool) async throws {
        let end = Date().addingTimeInterval(seconds)
        while !met() {
            guard Date() < end else { return XCTFail("Waited \(seconds) s for: \(what); at \(player.position), \(library.message ?? "no message")") }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    // MARK: The sound itself

    /// What the reader gives, from a place on: the left channel.
    private func heard(_ reader: StreamReader, from sample: Int) async throws -> [Float] {
        try await reader.start(at: sample)
        var all: [Float] = []
        while let sound = try await reader.next() { all += UnsafeBufferPointer(start: sound.buffer.floatChannelData![0], count: Int(sound.buffer.frameLength)) }
        return all
    }

    private func file(_ name: String) throws -> [Float] {
        let file = try AVAudioFile(forReading: fixture(name)), buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
        try file.read(into: buffer)
        return Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
    }

    /// How far two sounds are apart, [a] moved by [offset], in the middle of what both have.
    private func distance(_ a: [Float], _ b: [Float], offset: Int = 0) -> Float {
        let range = 6000..<(min(a.count, b.count) - 6000)
        return (range.reduce(Float(0)) { $0 + pow(a[$1 + offset] - b[$1], 2) } / Float(range.count)).squareRoot()
    }

    func testAStreamSoundsLikeTheFileAndAtTheSamePlace() async throws {
        for name in ["streamed.flac", "streamed.m4a"] {
            let track = try XCTUnwrap(songs([(name, name)]).first), reader = try await streams.open(track), whole = try file(name)
            let all = try await heard(reader, from: 0)
            XCTAssertEqual(all.count, 132_300, name)
            XCTAssertEqual(all.count, reader.length, name)
            // A decoder that begins late, or drops the beginning, shows here: by how many samples.
            let off = [-2112, -1024, -512, 0, 512, 1024, 2112].min { distance(all, whole, offset: $0) < distance(all, whole, offset: $1) }
            XCTAssertEqual(off, 0, name)
            XCTAssertLessThan(distance(all, whole), 0.01, name)
            for place in [44_100, 100_001] {
                let rest = try await heard(reader, from: place)
                XCTAssertEqual(rest.count, 132_300 - place, name)
                XCTAssertLessThan(distance(rest, Array(whole[place...])), 0.01, "\(name) from \(place)")
            }
            await reader.close()
        }
    }

    // MARK: The player

    func testSongsStreamOneAfterTheOtherAndStopAtTheEnd() async throws {
        let list = songs([("One", "streamed.flac"), ("Two", "streamed.m4a")])
        player.play(list)
        XCTAssertTrue(player.isPlaying)
        XCTAssertTrue(player.isBuffering, "nothing is here yet")
        try await wait(for: "sound") { !player.isBuffering && player.position > 0.3 }
        XCTAssertEqual(player.duration, 3, accuracy: 0.01)
        XCTAssertEqual(player.about, SoundAbout(source: "youtube", codec: "AAC"))
        try await wait(for: "the second song") { player.current?.title == "Two" && player.position > 0.1 }
        XCTAssertLessThan(player.position, 1.5)
        try await wait(for: "the end") { !player.isPlaying }
        XCTAssertEqual(player.position, 0)
        XCTAssertEqual(player.current?.title, "Two")
        XCTAssertEqual(songs([("One", "streamed.flac")]).first?.playCount, 1)
        XCTAssertNil(library.message)
        // Both are in the cache: they play with no network.
        server.goAway(true)
        streams.changed(to: .none)
        player.play(list)
        try await wait(for: "sound without a network") { player.position > 0.3 }
    }

    /// How loud its service says a stream is counts once the listener wants streams evened out too.
    func testAStreamPlaysAsLoudAsTheOtherSongsWhenItIsToBe() async throws {
        streams = model("Loud", loudness: Loudness(lufs: -8, peak: 0))
        streams.isOnline = true
        player = Player(library: library, streams: streams, rule: PlaybackTests.rule)
        let evenness = Evenness(player: player, library: library, defaults: defaults) { false }
        XCTAssertFalse(evenness.evensStreams, "off at first, as on Android")
        player.play(songs([("One", "streamed.flac"), ("Two", "streamed.m4a")]))
        try await wait(for: "sound") { !player.isBuffering && player.position > 0.1 }
        XCTAssertEqual(player.songVolume, 1)
        evenness.evensStreams = true
        XCTAssertEqual(player.songVolume, 0.501, accuracy: 0.001, "6 decibels down, under the song that plays")
        evenness.isOn = false
        XCTAssertEqual(player.songVolume, 1, "it is a part of loudness normalization")
        evenness.isOn = true
        XCTAssertEqual(player.songVolume, 0.501, accuracy: 0.001)
        try await wait(for: "the second song") { player.current?.title == "Two" && player.position > 0.1 }
        XCTAssertEqual(player.songVolume, 0.501, accuracy: 0.001)
        XCTAssertTrue(Evenness(player: Player(library: library, rule: PlaybackTests.rule), library: library, defaults: defaults) { false }.evensStreams, "the next run has it")
    }

    /// stash-desktop #93: some of YouTube's addresses have only the first minute of a song. It goes on from another one.
    func testASongPlaysPastThePlaceWhereItsAddressEnds() async throws {
        server.put(try Data(contentsOf: fixture("streamed-long.m4a")), at: "/again/streamed-long.m4a")
        server.lack(66_000..<150_000, of: "/streamed-long.m4a")
        player.play(songs([("Long", "streamed-long.m4a")]))
        try await wait(for: "sound") { !player.isBuffering && player.position > 0.3 }
        XCTAssertEqual(player.duration, 20, accuracy: 0.1)
        player.seek(to: 12)
        try await wait(for: "the sound after that place") { !player.isBuffering && player.position > 12.5 }
        XCTAssertNil(library.message)
        XCTAssertTrue(player.isPlaying)
    }

    func testAFileAndAStreamRunTogether() async throws {
        await library.add([try fixture("tagged.flac")])
        let own = try XCTUnwrap(library.tracks.first)
        player.play([own] + songs([("Two", "streamed.m4a")]) + [own])
        try await wait(for: "the stream") { player.current?.title == "Two" && player.position > 0.1 }
        try await wait(for: "the file after it") { player.current?.id == own.id && player.position > 0.1 }
        XCTAssertNil(player.about)
        try await wait(for: "the end") { !player.isPlaying }
        XCTAssertEqual(library.tracks.first?.playCount, 2)
    }

    func testPauseSeekAndSkipInAStream() async throws {
        player.play(songs([("Long", "streamed-long.m4a"), ("Two", "streamed.m4a")]))
        try await wait(for: "sound") { player.position > 0.3 }
        XCTAssertEqual(player.duration, 20, accuracy: 0.01)
        player.seek(to: 15)
        XCTAssertEqual(player.position, 15, accuracy: 0.01)
        try await wait(for: "playing on from there") { player.position > 15.4 }
        player.pause()
        let paused = player.position
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(player.position, paused)
        XCTAssertFalse(player.isBuffering)
        player.resume()
        try await wait(for: "playing on") { player.position > paused + 0.3 }
        XCTAssertLessThan(player.position, paused + 1.5)
        player.seek(to: 2)
        player.seek(to: 7.9)
        try await wait(for: "playing over the edge of a part") { player.position > 8.6 }
        player.next()
        XCTAssertEqual(player.current?.title, "Two")
        try await wait(for: "the next song") { player.position > 0.2 }
        // Paused before its sound is here: it stays so.
        player.previous()
        player.pause()
        try await Task.sleep(for: .milliseconds(800))
        XCTAssertFalse(player.isPlaying)
        XCTAssertEqual(player.position, 0)
        player.resume()
        try await wait(for: "sound after that") { player.position > 0.2 }
    }

    func testAStreamThatRunsDryWaitsAndGoesOnWhereItWas() async throws {
        let bytes = try Data(contentsOf: fixture("streamed-long.m4a")).count
        // The first eight seconds are here, the rest hangs. What says where everything is stands at this file's end, and is here too.
        server.hold(bytes * 3 / 10..<bytes * 9 / 10)
        player.play(songs([("Long", "streamed-long.m4a")]))
        try await wait(for: "sound") { player.position > 0.2 }
        player.seek(to: 6.5)
        try await wait(for: "the end of what is here") { player.isBuffering && player.position > 7 }
        let stopped = player.position
        XCTAssertTrue(player.isPlaying)
        try await Task.sleep(for: .seconds(1))
        XCTAssertEqual(player.position, stopped, "the clock stands still meanwhile")
        server.hold(nil)
        try await wait(for: "playing on") { !player.isBuffering && player.position > stopped + 0.3 }
        XCTAssertLessThan(player.position, stopped + 1.5)
    }

    func testWhatCantStreamSaysWhyAndSongsHereStillPlay() async throws {
        await library.add([try fixture("tagged.flac")])
        let own = try XCTUnwrap(library.tracks.first), one = songs([("One", "streamed.m4a")])
        for (reach, isOnline, words) in [(Downloads.Reach.free, false, Streams.Refusal.offline), (.metered, true, .cellular), (.none, true, .connection)] {
            streams.changed(to: reach)
            streams.isOnline = isOnline
            // Tapped: nothing plays in its place.
            player.play(one + [own])
            try await wait(for: "the refusal") { !player.isPlaying }
            XCTAssertEqual(library.message, words.words)
            XCTAssertEqual(player.current?.title, "One")
            // Come to in the queue: the next song that is here does.
            player.play([own] + one + [own])
            player.next()
            try await wait(for: "the song that is here") { player.queue.index == 2 }
            XCTAssertTrue(player.isPlaying)
            player.play([own] + one)
            player.next()
            try await wait(for: "the end of it") { !player.isPlaying }
            XCTAssertEqual(library.message, words.rest)
            library.message = nil
        }
        // Allowed on mobile data.
        streams.changed(to: .metered)
        streams.isOnline = true
        streams.onCellular = true
        player.play(one)
        try await wait(for: "sound") { player.position > 0.2 }
    }

    func testASongNobodyHasIsPassedOverAndThreeInARowStop() async throws {
        player.play(songs([("Nowhere", ""), ("Two", "streamed.m4a")]))
        try await wait(for: "the song after it") { player.current?.title == "Two" && player.position > 0.1 }
        XCTAssertEqual(library.message, "Couldn't play Nowhere")
        player.play(songs([("A", ""), ("B", ""), ("C", ""), ("D", "streamed.m4a")]))
        try await wait(for: "a stop") { !player.isPlaying }
        XCTAssertEqual(player.current?.title, "C")
    }

    func testTheQueueComesBackAndAStreamedSongComesToThePhone() async throws {
        let list = songs([("One", "streamed-long.m4a"), ("Two", "streamed.m4a")])
        player.play(list)
        try await wait(for: "sound") { player.position > 0.2 }
        player.seek(to: 9)
        player.pause()
        let asked = server.asked
        let again = Player(library: Library(folder: folder), streams: model())
        XCTAssertEqual(again.current?.title, "One")
        XCTAssertEqual(again.position, 9, accuracy: 0.05)
        XCTAssertFalse(again.isPlaying)
        XCTAssertEqual(server.asked, asked, "nothing is asked for before it is to play")
        again.resume()
        try await wait(for: "playing on") { again.position > 9.2 }
        XCTAssertLessThan(again.position, 11)
        again.pause()

        // Its download comes in while it streams.
        player.resume()
        let song = try XCTUnwrap(list[0].stream?.id), path = folder.appending(path: "library.db").path(percentEncoded: false)
        let name = "one.m4a", track = Track(title: "One", artist: "Ann", durationMs: 20_000, fileName: name, format: "AAC")
        try FileManager.default.copyItem(at: fixture("streamed-long.m4a"), to: library.fileURL(track))
        let queue = try DownloadQueue(path: path)
        try await queue.want([song])
        let next = try await queue.next()
        XCTAssertEqual(next?.id, song)
        let done = try await queue.finish(song, with: track), here = try XCTUnwrap(done)
        library.arrived(here, for: song)
        XCTAssertEqual(player.current?.id, here.id)
        XCTAssertEqual(library.current(list[0]).id, here.id)
        try await wait(for: "the stream to go on") { player.position > 9.3 }
        player.previous()
        streams.isOnline = false
        player.play([list[0]])
        try await wait(for: "its file") { player.position > 0.2 }
        XCTAssertNil(player.about, "no stream any more")
    }

    func testWhatIsAskedForFollowsTheSettingsAndTheNetwork() {
        let some = Lossless(find: { _ in nil }, sound: { _, _ in throw TidalProblem.miss }, pieces: { _ in "" }, allowance: { _ in nil })
        let streams = Streams(source: some, defaults: defaults, watchesNetwork: false)
        XCTAssertEqual(streams.choice, DownloadChoice(quality: .lossless, hiRes: true))
        streams.changed(to: .metered)
        XCTAssertEqual(streams.choice, DownloadChoice(quality: .lossless, hiRes: false), "CD on mobile data")
        streams.savesData = true
        XCTAssertEqual(streams.choice.quality, .youtube)
        streams.changed(to: .free)
        XCTAssertEqual(streams.choice.quality, .lossless, "Data saver is for mobile data")
        streams.prefersAAC = true
        XCTAssertEqual(streams.choice.quality, .aac)
        streams.isLossless = false
        XCTAssertEqual(streams.choice.quality, .youtube)
        streams.cacheLimit = 1024
        let again = Streams(source: some, defaults: defaults, watchesNetwork: false)
        XCTAssertTrue(again.savesData && again.prefersAAC && !again.isLossless && !again.onCellular && again.isOnline)
        XCTAssertEqual(again.cacheLimit, 1024)
        XCTAssertEqual(StoragePage.size(500 << 20), "500 MB")
        XCTAssertEqual(StoragePage.size(1536 << 20), "1.5 GB")
        XCTAssertEqual(StoragePage.size(10_240 << 20), "10 GB")
        XCTAssertEqual(SoundAbout(source: "tidal", codec: "FLAC", bitDepth: 24, sampleRate: 96_000).line, "FLAC · 24-bit/96.0 kHz")
        XCTAssertEqual(SoundAbout(source: "youtube", codec: "AAC").line, "AAC · via YT")
    }
}
