@testable import Stash
import Network
import StashKit
import XCTest

/// The app's player led by a session's room, with real files, and a real socket on this Mac.
@MainActor
final class SessionsTests: XCTestCase {
    /// A room that answers as the real one does to what these tests say.
    @MainActor private final class Room: RoomSocket {
        var said: [[String: Any]] = [], number = 0, queue: [[String: Any]] = [], isHosted = true, holds = false
        private var waiting: [String] = [], wake: CheckedContinuation<String, any Error>?
        private let started = ProcessInfo.processInfo.systemUptime
        var time: Int { 5_000_000 + Int((ProcessInfo.processInfo.systemUptime - started) * 1000) }

        func send(_ text: String) {
            guard let word = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any], let kind = word["t"] as? String else { return }
            if kind != "ping" { said.append(word) }
            switch kind {
            case "hello":
                tell(["t": "welcome", "memberId": "m1", "token": "tok", "state": ["host": isHosted ? "m1" : "m2", "v": 4, "qv": 1, "guestsAdd": true, "trackKey": 0,
                                                                                "members": [["id": "m1", "name": "Rae", "status": "ok", "v": 4], ["id": "m2", "name": "Maya", "status": "ok", "v": 4]]]])
            case "ping": tell(["t": "pong", "c": word["c"]!, "r": time])
            case "load":
                number += 1
                queue = word["queue"] as? [[String: Any]] ?? []
                tell(["t": "prepare", "trackKey": number, "track": word["track"]!, "positionMs": word["positionMs"]!, "by": "m1"])
                tell(["t": "queue", "queue": queue, "qv": number + 1])
            case "status" where word["status"] as? String == "ready" && !holds: plays(at: position)
            case "pause": tell(["t": "timeline", "rev": 900, "trackKey": number, "positionMs": 700, "atRoomMs": time, "playing": false, "by": "m1"])
            case "react": tell(["t": "reaction", "from": "m1", "emoji": word["emoji"]!])
            default: break
            }
        }
        var position: Int { said.last { $0["t"] as? String == "load" }?["positionMs"] as? Int ?? 0 }
        /// The room's time at which the song was at its start.
        private(set) var lastStart = 0
        func plays(at position: Int, in ms: Int = 300) {
            lastStart = time + ms - position
            tell(["t": "timeline", "rev": number * 2, "trackKey": number, "positionMs": position, "atRoomMs": time + ms, "playing": true])
        }
        func tell(_ news: [String: Any]) {
            let text = String(decoding: try! JSONSerialization.data(withJSONObject: news), as: UTF8.self)
            if let wake {
                self.wake = nil
                wake.resume(returning: text)
            } else { waiting.append(text) }
        }
        func next() async throws -> String {
            if !waiting.isEmpty { return waiting.removeFirst() }
            return try await withCheckedThrowingContinuation { wake = $0 }
        }
        func leave() {
            wake?.resume(throwing: RoomLoss.lost)
            wake = nil
        }
        func last(_ kind: String) -> [String: Any]? { said.last { $0["t"] as? String == kind } }
    }

    private let suite = "sessions-tests"
    private var folder: URL!, defaults: UserDefaults!, library: Library!, player: Player!, sessions: Sessions!, room: Room!

    override func setUp() async throws {
        folder = .temporaryDirectory.appending(path: UUID().uuidString)
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        library = Library(folder: folder)
        let streams = Streams(source: nil, defaults: defaults, watchesNetwork: false)
        player = Player(library: library, streams: streams)
        let room = Room()
        self.room = room
        let send: Send = { request in
            (try JSONSerialization.data(withJSONObject: ["code": "R2YHWS55", "hostKey": "secret"]), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        sessions = Sessions(library: library, player: player, stations: Stations(player: player, library: library, streams: streams, defaults: defaults, make: nil), defaults: defaults, send: send, dial: { _ in room })
        await library.add(try ["tagged.flac", "tagged.m4a", "Someone - Untagged.wav"].map { try XCTUnwrap(Bundle(for: Self.self).url(forResource: $0, withExtension: nil), $0) })
    }
    override func tearDown() async throws {
        sessions.session.leave()
        player.empty()
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: folder)
    }

    private func until(_ what: String, _ seconds: Double = 8, _ isSo: () -> Bool) async throws {
        let end = Date().addingTimeInterval(seconds)
        while !isSo() {
            guard Date() < end else { return XCTFail("Waited for: \(what)") }
            try await Task.sleep(for: .milliseconds(20))
        }
    }
    private func song(_ title: String) throws -> Track { try XCTUnwrap(library.tracks.first { $0.title == title }, title) }

    func testAHostsQueueBecomesTheRooms() async throws {
        let list = [try song("Flac Song"), try song("ALAC Song"), try song("Untagged")]
        player.play(list)
        try await until("sound") { player.position > 0.2 }
        player.pause()
        player.seek(to: 0.5)
        sessions.name = " Rae "
        sessions.start()
        try await until("the room's first song") { player.current?.title == "Flac Song" && sessions.now?.song != nil && player.position > 0.7 }
        XCTAssertEqual(room.said.first?["name"] as? String, "Rae")
        XCTAssertEqual(room.said.first?["hostKey"] as? String, "secret")
        XCTAssertEqual(room.queue.map { $0["t"] as? String }, ["ALAC Song", "Untagged"])
        XCTAssertEqual(room.position, 500, "from where it was")
        XCTAssertTrue(player.isPlaying)
        XCTAssertEqual(player.queue.entries.count, 1, "the room has the queue")

        // Both clocks agree on where the song is.
        try await until("the second one, when the first is over") { player.current?.title == "ALAC Song" && player.position > 0.6 }
        XCTAssertEqual(room.last("load")?["why"] as? String, "end")
        // The buttons go to the room, and the player follows it.
        player.pause()
        XCTAssertFalse(player.isPlaying, "at once, for whoever looks at the button")
        XCTAssertNotNil(room.last("pause"))
        try await until("the room's place") { abs(player.position - 0.7) < 0.02 }
        player.playNext(try song("Untagged"))
        try await until("an add") { room.last("add") != nil }
        player.setSpeed(2)
        XCTAssertEqual(player.speed, 1)
        player.next()
        try await until("the third") { player.current?.title == "Untagged" && player.position > 0.2 }

        sessions.session.end()
        XCTAssertEqual(sessions.stage, .idle)
        XCTAssertNotNil(room.last("end"))
        XCTAssertNil(player.room)
        XCTAssertEqual(player.queue.entries.map(\.track.title), list.map(\.title), "one's own queue is back")
        XCTAssertEqual(player.current?.title, "Flac Song")
        XCTAssertEqual(player.position, 0.5, accuracy: 0.05)
        XCTAssertFalse(player.isPlaying)
        player.resume()
        try await until("and plays") { player.position > 0.7 }
    }

    func testAGuestFollows() async throws {
        room.isHosted = false
        sessions.join("R2YHWS55")
        try await until("the room") { sessions.now != nil }
        room.number = 1
        room.tell(["t": "prepare", "trackKey": 1, "track": ["t": "Flac Song", "a": "Test Artist", "d": 2_000], "positionMs": 0, "by": "m2"])
        try await until("the song") { player.position > 0.3 }
        // With the room's time. A phone that started late, as a slow Mac's does, plays a little faster until it is there.
        let time = try XCTUnwrap(sessions.now), at = room.time
        XCTAssertEqual(time.song?.song.title, "Flac Song")
        XCTAssertEqual(player.roomHears, Double(at - room.lastStart) / 1000, accuracy: 0.3)
        // A song that nothing here can play is said to be none.
        room.number = 2
        room.tell(["t": "prepare", "trackKey": 2, "track": ["t": "Not here", "a": "Nobody", "yt": "aaaaaaaaaaa"], "positionMs": 0, "by": "m2", "why": "skip"])
        try await until("that it is unavailable") { sessions.now?.isUnavailable == true }
        XCTAssertEqual(room.last("status")?["status"] as? String, "unavailable")
        XCTAssertEqual(sessions.feed.lines.last?.words(me: "m1"), "Maya skipped")
        sessions.session.react("k:bear")
        try await until("the face") { sessions.rising.map(\.face) == ["k:bear"] }
        XCTAssertEqual(sessions.feed.lines.last?.words(me: "m1"), "Rae  ʕ•ᴥ•ʔ")
        sessions.session.leave()
        XCTAssertNil(player.current, "there was no queue before")
    }

    func testInvites() {
        XCTAssertFalse(sessions.open("hello"))
        XCTAssertNil(sessions.joining)
        XCTAssertTrue(sessions.open("r2yh-ws55"))
        XCTAssertEqual(sessions.joining?.code, "R2YHWS55")
    }

    // MARK: The socket

    /// A server for one socket: what it says first, and with which code it closes.
    private func serve(_ says: [String], closes code: UInt16?) throws -> NWListener {
        let options = NWProtocolWebSocket.Options(), parameters = NWParameters.tcp
        options.autoReplyPing = true
        parameters.defaultProtocolStack.applicationProtocols.insert(options, at: 0)
        let listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { connection in
            connection.start(queue: .global())
            func say(_ rest: ArraySlice<String>) {
                guard let text = rest.first else {
                    guard let code else { return connection.cancel() }
                    let close = NWProtocolWebSocket.Metadata(opcode: .close)
                    close.closeCode = .privateCode(code)
                    return connection.send(content: nil, contentContext: .init(identifier: "close", metadata: [close]), completion: .idempotent)
                }
                connection.send(content: Data(text.utf8), contentContext: .init(identifier: "text", metadata: [NWProtocolWebSocket.Metadata(opcode: .text)]), completion: .contentProcessed { _ in say(rest.dropFirst()) })
            }
            // Once it has said hello.
            connection.receiveMessage { data, _, _, _ in say(ArraySlice(says + [data.map { String(decoding: $0, as: UTF8.self) } ?? ""])) }
        }
        return listener
    }
    private func port(of listener: NWListener) async throws -> UInt16 {
        listener.start(queue: .global())
        for _ in 0..<200 where (listener.port?.rawValue ?? 0) == 0 { try await Task.sleep(for: .milliseconds(20)) }
        return try XCTUnwrap(listener.port?.rawValue)
    }

    func testASocketAndHowItEnds() async throws {
        let listener = try serve(["one", "two"], closes: 4409)
        defer { listener.cancel() }
        let port = try await port(of: listener), url = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/v1/rooms/R2YHWS55/ws"))
        let socket = try await WebRoomSocket.dial(url)
        socket.send("hello")
        for wanted in ["one", "two", "hello"] {
            let text = try await socket.next()
            XCTAssertEqual(text, wanted)
        }
        do {
            _ = try await socket.next()
            XCTFail("It is closed.")
        } catch { XCTAssertEqual((error as? RoomLoss).map { if case .closed(let code, _) = $0 { code } else { 0 } }, 4409) }
    }

    func testNobodyThere() async throws {
        let listener = try serve([], closes: nil), port = try await port(of: listener)
        listener.cancel()
        try await Task.sleep(for: .milliseconds(300))
        do {
            _ = try await WebRoomSocket.dial(try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/")))
            XCTFail("It opened.")
        } catch { XCTAssertEqual(error as? RoomLoss, .lost) }
    }
}
