import Observation
@testable import Stash
import StashKit
import XCTest

/// The listener's station on the air with their music. When that is due is StashKit's; here it's what the app does then.
@MainActor
final class SelfLiveTests: XCTestCase {
    @MainActor @Observable final class Music { var isPlaying = false }
    /// What was asked, and how the station goes on the air.
    private final class Site: @unchecked Sendable {
        private let lock = NSLock()
        private var log: [String] = [], mode = "always"
        var asked: [String] { lock.withLock { defer { log = [] }; return log } }
        func set(_ mode: String) { lock.withLock { self.mode = mode } }
        func answer(_ request: URLRequest) throws -> (Data, HTTPURLResponse) {
            try lock.withLock {
                let url = request.url!, last = url.lastPathComponent
                log.append("\(request.httpMethod ?? "GET") \(last)")
                var fields: [String: Any] = ["station": ["id": "Station9", "name": "Sam's Station", "hostName": "Sam", "mine": true, "autoLive": mode] as [String: Any]]
                if last == "rooms" { fields = ["code": "R2YHWS59", "hostKey": "key"] }
                return (try JSONSerialization.data(withJSONObject: fields), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
        }
    }
    /// The station's room, with its host alone in it.
    @MainActor private final class Room: RoomSocket {
        private var waiting: [String] = [], wake: CheckedContinuation<String, any Error>?
        func send(_ text: String) {
            guard let word = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any], word["t"] as? String == "hello" else { return }
            let state: [String: Any] = ["host": "m1", "v": 1, "qv": 1, "trackKey": 0, "session": ["station": "Station9", "listeners": 0, "presence": "booth"] as [String: Any], "members": [["id": "m1", "name": "Sam", "status": "ok", "v": 1] as [String: Any]]]
            let text = String(decoding: try! JSONSerialization.data(withJSONObject: ["t": "welcome", "memberId": "m1", "token": "tok", "state": state] as [String: Any]), as: UTF8.self)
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
    }

    private let site = Site(), music = Music(), suite = "self-live-tests"
    private var defaults: UserDefaults!, library: Library!, player: Player!, streams: Streams!, layout: HomeLayout!, sessions: Sessions!, onAir: OnAir!, selfLive: SelfLive!
    private var told: [String?] = []

    override func setUp() async throws {
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        library = Library(folder: .temporaryDirectory.appending(path: UUID().uuidString))
        streams = Streams(source: nil, defaults: defaults, watchesNetwork: false)
        player = Player(library: library, streams: streams)
        layout = HomeLayout(defaults: defaults)
        let stations = Stations(player: player, library: library, streams: streams, defaults: defaults, make: nil), site = site, music = music
        let key = CommunityKey(read: { String(repeating: "k", count: 43) }, save: { _ in })
        let community = CommunityModel(library: library, player: player, streams: streams, stations: stations, layout: layout) { try Community(path: $0, key: key, send: { try site.answer($0) }) }
        sessions = Sessions(library: library, player: player, stations: stations, community: community, defaults: defaults, send: { try site.answer($0) }, dial: { _ in Room() })
        onAir = OnAir(community: community, sessions: sessions, library: library, layout: layout, defaults: defaults)
        selfLive = SelfLive(onAir: onAir, sessions: sessions, streams: streams, layout: layout, defaults: defaults, isPlaying: { music.isPlaying }) { [weak self] in self?.told.append($0?.name) }
        streams.isOnline = true
        layout.setShown(.community, true)
    }
    override func tearDown() async throws {
        selfLive = nil
        sessions.session.leave()
        player.empty()
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: library.folder)
    }
    private func until(_ what: String, _ isSo: () -> Bool) async throws {
        for _ in 0..<200 where !isSo() { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(isSo(), what)
    }
    /// Long enough for something that shouldn't happen.
    private func aWhile() async throws { try await Task.sleep(for: .milliseconds(600)) }

    func testOnTheAirWithTheMusic() async throws {
        try await aWhile()
        XCTAssertEqual(site.asked, [], "nothing is asked while nothing plays")
        music.isPlaying = true
        try await until("on the air") { sessions.now?.air?.station == "Station9" }
        XCTAssertEqual(sessions.now?.isHost, true)
        XCTAssertFalse(sessions.wantsPlayer, "the player stays where it is")
        try await until("the notice") { told == ["Sam's Station"] }

        // Whoever ends it isn't put on again while the same music plays on.
        sessions.session.end()
        try await until("off the air") { sessions.stage == .idle && told == ["Sam's Station", nil] }
        _ = site.asked
        try await aWhile()
        XCTAssertNil(sessions.now)
        XCTAssertEqual(site.asked.filter { $0 == "POST rooms" }, [])
    }

    func testNotWhile() async throws {
        streams.isOnline = false
        music.isPlaying = true
        try await until("its station") { onAir.mine?.mode == .always }
        try await aWhile()
        XCTAssertNil(sessions.now, "Offline")
        streams.isOnline = true
        try await until("back online") { sessions.now?.isHost == true }
    }

    func testOnlyForWhoeverAskedForIt() async throws {
        site.set("off")
        music.isPlaying = true
        try await until("its station") { onAir.mine != nil }
        try await aWhile()
        XCTAssertEqual(sessions.stage, .idle)
        // The mode is changed while music plays.
        site.set("always")
        onAir.change(.always)
        try await until("on the air") { sessions.now?.isHost == true }
    }
}
