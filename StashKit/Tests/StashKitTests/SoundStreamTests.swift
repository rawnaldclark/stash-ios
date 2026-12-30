import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import StashKit

/// Files on a server that knows ranges, and what it was asked.
final class FileServer: @unchecked Sendable {
    private let lock = NSLock()
    private var files: [String: Data] = [:], asked: [(path: String, range: String?)] = [], trouble: [(Int, Int)] = []
    private var ends: [String: (at: Int, isRefused: Bool, givesLast: Bool)] = [:]

    init(_ files: [String: Data] = [:]) { self.files = files }
    subscript(_ path: String) -> Data? {
        get { lock.withLock { files[path] } }
        set { lock.withLock { files[path] = newValue } }
    }
    var requests: [(path: String, range: String?)] { lock.withLock { asked } }
    /// The next [times] answers are [status]; 0 is a network that is gone.
    func fail(_ status: Int, times: Int) { lock.withLock { trouble.append((status, times)) } }
    /// Of this file nothing comes from byte [at] on: such a request is refused, or its answer just ends there. [givesLast]: but the very last byte does.
    func end(_ path: String, at: Int, isRefused: Bool, givesLast: Bool) { lock.withLock { ends[path] = (at, isRefused, givesLast) } }

    var send: Send {
        { request in
            let path = request.url!.path, range = request.value(forHTTPHeaderField: "Range")
            let (status, file) = self.lock.withLock { () -> (Int?, Data?) in
                self.asked.append((path, range))
                guard let (status, times) = self.trouble.first else { return (nil, self.files[path]) }
                if times == 1 { self.trouble.removeFirst() } else { self.trouble[0].1 -= 1 }
                return (status, nil)
            }
            func answer(_ status: Int, _ body: Data, _ headers: [String: String] = [:]) -> (Data, HTTPURLResponse) {
                (body, HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: headers)!)
            }
            if status == 0 { throw URLError(.networkConnectionLost) }
            if let status { return answer(status, Data()) }
            guard let file else { return answer(404, Data()) }
            guard var bounds = range?.dropFirst(6).split(separator: "-").compactMap({ Int($0) }), let from = bounds.first else { return answer(200, file) }
            if bounds.count == 1 { bounds.append(file.count - 1) }
            if let end = self.lock.withLock({ self.ends[path] }), bounds[1] >= end.at, from < file.count - 1 || !end.givesLast {
                return end.isRefused ? answer(403, Data()) : answer(206, file.subdata(in: min(from, end.at)..<end.at))
            }
            let part = file.subdata(in: min(bounds[0], file.count)..<min(bounds[1] + 1, file.count))
            return answer(206, part, ["Content-Range": "bytes \(bounds[0])-\(bounds[1])/\(file.count)"])
        }
    }
}

final class SoundStreamTests: XCTestCase {
    private var folder: URL!
    override func setUp() { folder = FileManager.default.temporaryDirectory.appendingPathComponent("songs-\(UUID().uuidString)") }
    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private func fixture(_ name: String) throws -> Data { try Data(contentsOf: XCTUnwrap(Bundle.module.resourceURL).appendingPathComponent("Fixtures/" + name)) }

    private func stream(_ server: FileServer, _ path: String, cache: SongCache? = nil, length: Int? = nil, key: String = "k", codec: String = "FLAC") -> SoundStream {
        SoundStream(find: { _ in FoundSound(place: .file(URL(string: "https://s.invalid\(path)")!, length: length), about: SoundAbout(source: "tidal", codec: codec), key: key) },
                    send: server.send, cache: cache, retryAfter: [0, 0])
    }

    /// Everything a stream gives from here on, as one: the samples that are to be heard, or the packets.
    private func all(_ stream: SoundStream) async throws -> (samples: [[Float]], packets: [[UInt8]], skipped: Int, count: Int) {
        var samples: [[Float]] = [], packets: [[UInt8]] = [], skipped = 0, count = 0
        while let chunk = try await stream.next() {
            count += chunk.count
            switch chunk.body {
            case .samples(let channels):
                if samples.isEmpty { samples = channels.map { _ in [] } }
                for (n, channel) in channels.enumerated() { samples[n] += channel[chunk.skip..<chunk.skip + chunk.count] }
            case .packets(let bytes, let sizes):
                XCTAssertEqual(sizes.reduce(0, +), bytes.count)
                var at = 0
                for size in sizes { packets.append(Array(bytes[at..<at + size])); at += size }
                skipped += chunk.skip
            }
        }
        return (samples, packets, skipped, count)
    }

    /// A FLAC file unpacked at once.
    private func plain(_ file: Data) throws -> [[Float]] {
        let bytes = [UInt8](file), (blocks, sound) = try XCTUnwrap(Flac.blocks(bytes)), decoder = FlacDecoder(facts: try XCTUnwrap(FlacFacts(blocks[0].body)))
        var at = sound, out = [[Float]](repeating: [], count: decoder.facts.channels)
        while at < bytes.count {
            let (frame, end) = try decoder.frame(bytes, at: at)
            for (n, channel) in frame.channels.enumerated() { out[n] += channel.map { Float($0) / Float(1 << (frame.bitDepth - 1)) } }
            at = end
        }
        return out
    }

    func testAFlacFileComesOutWholeAndFromAnyPlace() async throws {
        for name in ["flac/hires.flac", "flac/mid-side.flac", "flac/mono.flac"] {
            let file = try fixture(name), sound = try plain(file), server = FileServer(["/a": file]), song = stream(server, "/a")
            let plan = try await song.open()
            XCTAssertEqual(plan.samples, sound[0].count, name)
            XCTAssertEqual(plan.channels, sound.count)
            XCTAssertTrue(plan.isLossless)
            let read = try await all(song)
            XCTAssertEqual(read.samples, sound, name)
            for place in [1, 4096, sound[0].count / 2, sound[0].count - 1] {
                try await song.seek(to: place)
                let rest = try await all(song)
                XCTAssertEqual(rest.samples[0], Array(sound[0][place...]), "\(name) from \(place)")
            }
        }
    }

    /// The same song as one FLAC file, in pieces and inside an MP4 file.
    func testFlacInPiecesAndInAnMP4File() async throws {
        let pieces = try (1...3).map { try fixture("flac_stream/piece\($0).m4s") }, first = try fixture("flac_stream/first.mp4")
        var server = FileServer(["/first": first])
        for (n, piece) in pieces.enumerated() { server["/\(n + 1)"] = piece }
        // What the pieces hold, put together as the downloads do it.
        let start = try FlacStream(firstPiece: first)
        var file = Data(), ticks: [Int] = []
        for piece in pieces {
            let read = try FlacStream.frames(of: piece)
            read.frames.forEach { file += $0 }
            ticks.append(Int(read.ticks))
        }
        file = start.start(ticks: UInt64(ticks.reduce(0, +)), tags: nil) + file
        let sound = try plain(file)
        func url(_ path: String) -> URL { URL(string: "https://s.invalid" + path)! }
        let plan = DashPlan(first: url("/first"), pieces: (1...3).map { url("/\($0)") }, durationMs: nil, ticks: ticks, timescale: start.timescale), sendPieces = server.send
        let song = SoundStream(find: { _ in FoundSound(place: .pieces(plan), about: SoundAbout(source: "tidal", codec: "FLAC"), key: "k") }, send: sendPieces, retryAfter: [0])
        var read = try await all(song)
        XCTAssertEqual(read.samples, sound)
        try await song.seek(to: sound[0].count - 5000)
        read = try await all(song)
        XCTAssertEqual(read.samples.map { $0.count }, [5000, 5000].prefix(sound.count).map { $0 })
        XCTAssertEqual(read.samples[0], Array(sound[0].suffix(5000)))

        server = FileServer(["/m": try fixture("stream/flacplain.mp4")])
        let whole = stream(server, "/m")
        let laidOut = try await whole.open()
        read = try await all(whole)
        XCTAssertEqual(read.count, 44_100)
        XCTAssertEqual(laidOut.samples, 44_100)
        try await whole.seek(to: 30_000)
        let rest = try await all(whole)
        XCTAssertEqual(rest.samples[0], Array(read.samples[0][30_000...]))
    }

    func testAACFromAnOrdinaryFileAndFromFragments() async throws {
        var found: [[[UInt8]]] = []
        for name in ["stream/plain.m4a", "stream/frag.m4a"] {
            let server = FileServer(["/a": try fixture(name)]), song = stream(server, "/a", codec: "AAC")
            let plan = try await song.open()
            guard case .aac(let config) = plan.kind else { return XCTFail(name) }
            XCTAssertEqual(MP4.aac(config)?.rate, 44_100)
            XCTAssertEqual(plan.channels, 2)
            XCTAssertEqual(plan.seconds, 20, accuracy: 0.03, name)
            let read = try await all(song)
            XCTAssertEqual(read.packets.count, 863, name)
            XCTAssertEqual(read.count, plan.samples)
            found.append(read.packets)
            // A place is reached by way of the packet before it.
            for place in [0, 1000, 220_500, 441_000, 800_000] {
                try await song.seek(to: place)
                let rest = try await all(song)
                XCTAssertEqual(rest.count, plan.samples - place, "\(name) from \(place)")
                XCTAssertLessThan(rest.skipped, 2048 + 1024)
                XCTAssertEqual(rest.packets, Array(read.packets.suffix(rest.packets.count)))
                let before = (plan.lead + place) / 1024 - (863 - rest.packets.count)
                XCTAssertTrue((min(1, (plan.lead + place) / 1024)...2).contains(before), "\(before) packets early")
            }
        }
        XCTAssertEqual(found[0], found[1])
        // The ordinary one starts with a packet that isn't the song's.
        let plan = try await stream(FileServer(["/a": try fixture("stream/plain.m4a")]), "/a").open()
        XCTAssertEqual(plan.lead, 1024)
        XCTAssertEqual(plan.samples, 882_000)
    }

    func testABreakInTheNetworkAndAnAddressThatStopsWorking() async throws {
        let file = try fixture("stream/frag.m4a"), server = FileServer(["/1": file, "/2": file]), searches = Counted()
        let send = server.send
        let song = SoundStream(find: { _ in
            FoundSound(place: .file(URL(string: "https://s.invalid/\(await searches.next())")!, length: file.count), about: SoundAbout(source: "youtube", codec: "AAC"), key: "k")
        }, send: send, retryAfter: [0, 0])
        try await song.open()
        // Forbidden: the sound is looked up again, and goes on from the new address.
        server.fail(0, times: 1)
        server.fail(403, times: 1)
        _ = try await song.next()
        XCTAssertEqual(server.requests.last?.path, "/2")
        try await song.seek(to: 441_000)
        let read = try await all(song)
        XCTAssertEqual(read.count, 882_000 + 1024 - 441_000, accuracy: 1024)
        let times = await searches.count
        XCTAssertEqual(times, 2)
        // Nothing helps: it says so.
        let gone = stream(FileServer(), "/a", length: 1000)
        do { try await gone.open(); XCTFail("there is no such file") } catch { XCTAssertEqual(error as? ServiceProblem, .refused(404)) }
    }

    private actor Counted {
        private(set) var count = 0
        func next() -> Int { count += 1; return count }
    }

    func testAPlayedSongPlaysAgainWithoutTheNetwork() async throws {
        let file = try fixture("stream/frag.m4a"), server = FileServer(["/a": file]), cache = SongCache(folder: folder, limit: 1 << 20)
        let first = stream(server, "/a", cache: cache, length: file.count, codec: "AAC")
        let heard = try await all(first)
        var isWhole = await first.isWhole()
        XCTAssertTrue(isWhole)
        await first.close()
        server["/a"] = nil
        let count = server.requests.count
        let again = SoundStream(find: { _ in throw URLError(.notConnectedToInternet) }, send: server.send, cache: cache, kept: "k", retryAfter: [])
        let read = try await all(again)
        XCTAssertEqual(read.packets, heard.packets)
        XCTAssertEqual(server.requests.count, count)
        let about = await again.about
        XCTAssertEqual(about?.codec, "AAC")
        await again.close()

        // Too much for the limit: what was played longest ago goes, and what is playing stays.
        let size = await cache.size()
        XCTAssertGreaterThan(size, 60_000)
        await cache.setLimit(size + 1000)
        server["/b"] = file
        let other = stream(server, "/b", cache: cache, length: file.count, key: "k2")
        _ = try await all(other)
        isWhole = await cache.isWhole("k2")
        XCTAssertTrue(isWhole)
        isWhole = await cache.isWhole("k")
        XCTAssertFalse(isWhole)
        await cache.clear()
        isWhole = await cache.isWhole("k2")
        XCTAssertTrue(isWhole, "it is playing")
        await other.close()
        await cache.clear()
        let left = await cache.size()
        XCTAssertEqual(left, 0)
    }

    func testWhatStashCantPlayIsSaid() async throws {
        for body in [Data("not sound at all, but a page that says so".utf8), try fixture("flac_stream/first.mp4"), Data(repeating: 0, count: 100)] {
            do { try await stream(FileServer(["/a": body]), "/a").open(); XCTFail("\(body.count) bytes") } catch is UnknownSound {}
        }
        // Bytes that are damaged on their way don't end the song.
        var file = try fixture("flac/hires.flac")
        for n in 9000..<9100 { file[n] = 0x55 }
        let song = stream(FileServer(["/a": file]), "/a"), read = try await all(song)
        XCTAssertGreaterThan(read.count, 4096)
    }
}

private func XCTAssertEqual(_ a: Int, _ b: Int, accuracy: Int, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertLessThanOrEqual(abs(a - b), accuracy, "\(a) and \(b)", file: file, line: line)
}
