@testable import Stash
import StashKit
import XCTest

/// Public sessions in the app: who is on the air, following, voting, and tuning in. The rules are StashKit's.
@MainActor
final class OnAirTests: XCTestCase {
    /// Two stations on the air and one that rests, and what was asked.
    private final class Site: @unchecked Sendable {
        private let lock = NSLock()
        private var followed: Set<String> = ["Station2"], log: [String] = [], trouble: [String: (Int, String)] = [:]
        var asked: [String] { lock.withLock { defer { log = [] }; return log } }
        /// What every request whose path ends with [end] gets from now on.
        func set(_ end: String, _ code: Int, _ word: String) { lock.withLock { trouble[end] = (code, word) } }

        func answer(_ request: URLRequest) throws -> (Data, HTTPURLResponse) {
            try lock.withLock {
                let url = request.url!, parts = url.path.split(separator: "/").map(String.init), last = parts.last!
                log.append("\(request.httpMethod ?? "GET") \(last)")
                func reply(_ fields: [String: Any], _ code: Int = 200) throws -> (Data, HTTPURLResponse) {
                    (try JSONSerialization.data(withJSONObject: fields), HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: nil)!)
                }
                if let (code, word) = trouble[last] { return try reply(["error": word], code) }
                let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
                switch last {
                case "live": return try reply(["sessions": ["Station1", "Station2"].map { onAir($0).merging(["station": station($0)]) { $1 } }])
                case "following": return try reply(["stations": followed.sorted().map(station)])
                case "upcoming": return try reply(["stations": [station("Station3")]])
                case "mine": return try reply(["station": NSNull()])
                case "heard": return try reply([:])
                case "follow":
                    if body["on"] as? Bool == true { followed.insert(parts[3]) } else { followed.remove(parts[3]) }
                    return try reply(["following": followed.contains(parts[3]), "followers": 41])
                case "vote": return try reply(["up": 6, "down": 1, "myVote": body["value"] ?? 0])
                default: return try reply(last == "Station3" ? ["station": station(last)] : ["station": station(last), "live": onAir(last)])
                }
            }
        }
        private func station(_ id: String) -> [String: Any] { ["id": id, "name": "Night Bus \(id.suffix(1))", "hostName": "Jo", "up": 5, "down": 1, "followers": 40, "following": followed.contains(id)] }
        private func onAir(_ id: String) -> [String: Any] { ["room": "R2YHWS5\(id.suffix(1) == "1" ? 6 : 7)", "track": ["t": "Low Tide", "a": "The Lanterns"], "listeners": 2, "crowd": []] }
    }
    /// A station's room with nothing playing yet.
    @MainActor private final class Room: RoomSocket {
        private(set) var said: [[String: Any]] = []
        private var waiting: [String] = [], wake: CheckedContinuation<String, any Error>?
        func send(_ text: String) {
            guard let word = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any], let kind = word["t"] as? String else { return }
            said.append(word)
            guard kind == "hello" else { return }
            tell(["t": "welcome", "memberId": "m1", "token": "tok", "state": ["host": "m2", "v": 4, "qv": 1, "trackKey": 0, "session": ["station": "Station1", "listeners": 2, "presence": "booth"],
                                                                            "members": [["id": "m1", "name": "Rae", "status": "ok", "v": 4], ["id": "m2", "name": "Jo", "status": "ok", "v": 4]]] as [String: Any]])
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
    }

    private let site = Site(), suite = "on-air-tests"
    private var defaults: UserDefaults!, library: Library!, player: Player!, layout: HomeLayout!, community: CommunityModel!, sessions: Sessions!, onAir: OnAir!, room: Room!

    override func setUp() async throws {
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        library = Library(folder: .temporaryDirectory.appending(path: UUID().uuidString))
        let streams = Streams(source: nil, defaults: defaults, watchesNetwork: false)
        player = Player(library: library, streams: streams)
        layout = HomeLayout(defaults: defaults)
        let stations = Stations(player: player, library: library, streams: streams, defaults: defaults, make: nil), site = site, room = Room()
        self.room = room
        let key = CommunityKey(read: { String(repeating: "k", count: 43) }, save: { _ in })
        community = CommunityModel(library: library, player: player, streams: streams, stations: stations, layout: layout) { try Community(path: $0, key: key, send: { try site.answer($0) }) }
        sessions = Sessions(library: library, player: player, stations: stations, community: community, defaults: defaults, send: { _ in throw URLError(.timedOut) }, dial: { _ in room })
        onAir = OnAir(community: community, sessions: sessions, library: library, layout: layout, defaults: defaults)
    }
    override func tearDown() async throws {
        sessions.session.leave()
        player.empty()
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: library.folder)
    }

    private func until(_ what: String, _ isSo: () -> Bool) async throws {
        for _ in 0..<200 where !isSo() { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(isSo(), what)
    }
    private func station(_ n: Int) throws -> Station { try XCTUnwrap(onAir.live?.first { $0.id == "Station\(n)" }) }

    func testWhoIsOnTheAir() async throws {
        await onAir.look(all: true)
        XCTAssertNil(onAir.live)
        XCTAssertEqual(site.asked, [], "Community is off")
        layout.setShown(.community, true)
        await onAir.look()
        XCTAssertEqual(onAir.live?.map(\.id), ["Station1", "Station2"])
        XCTAssertEqual(onAir.followed.map(\.id), ["Station2"])
        XCTAssertEqual(onAir.soon, [], "Home doesn't show them")
        XCTAssertEqual(site.asked, ["GET live", "GET following"])
        await onAir.look(all: true)
        XCTAssertEqual(onAir.soon.map(\.id), ["Station3"])
        _ = site.asked
        await onAir.look(all: true)
        XCTAssertEqual(site.asked, [], "it was read a moment ago")

        layout.setShown(.community, false)
        XCTAssertNil(onAir.live)
        XCTAssertEqual(onAir.front, [])
    }

    func testAServerWithoutSessions() async throws {
        layout.setShown(.community, true)
        site.set("live", 503, "sessions_off")
        await onAir.look(all: true)
        XCTAssertEqual(onAir.isOn, false)
        XCTAssertFalse(onAir.hasFailed)
        _ = site.asked
        await onAir.load(isAsked: true)
        XCTAssertEqual(site.asked, [], "it said no")
    }

    func testFollowing() async throws {
        layout.setShown(.community, true)
        await onAir.look()
        onAir.follow(try station(1))
        XCTAssertTrue(try station(1).isFollowed, "at once")
        try await until("the server's own number") { (try? station(1).followers) == 40 && onAir.followed.count == 2 }
        site.set("follow", 409, "too_many")
        onAir.follow(try station(1))
        try await until("why not") { library.message == "You follow 200 stations. Unfollow one to follow another." }
        XCTAssertTrue(try station(1).isFollowed)
    }

    func testTuningInAndVoting() async throws {
        layout.setShown(.community, true)
        await onAir.look()
        // The first time it is said who sees the name.
        onAir.tuneIn(try station(1))
        XCTAssertEqual(onAir.naming?.id, "Station1")
        XCTAssertNil(onAir.tuning)
        onAir.tuneIn(try station(1), as: " Rae ")
        XCTAssertEqual(onAir.tuning, "Station1")
        try await until("the room") { sessions.now?.air?.station == "Station1" && onAir.tuning == nil }
        XCTAssertTrue(sessions.wantsPlayer)
        XCTAssertEqual(room.said.first?["name"] as? String, "Rae")
        XCTAssertEqual((room.said.first?["communityKey"] as? String)?.count, 43, "the key that lets it in")
        try await until("its station") { onAir.here?.name == "Night Bus 1" }

        // Two minutes before a vote counts.
        let here = try XCTUnwrap(onAir.here)
        onAir.vote(here, 1)
        XCTAssertEqual(library.message, "Listen 2 minutes to vote")
        let kit = try XCTUnwrap(community.kit)
        _ = await kit.listened(to: "Station1", ms: 130_000)
        sessions.onListened("Station1")
        XCTAssertEqual(onAir.here?.isHeard, true)
        onAir.vote(try XCTUnwrap(onAir.here), 1)
        XCTAssertEqual(onAir.here?.myVote, 1)
        try await until("the server's count") { onAir.here?.up == 6 && onAir.here?.down == 1 }

        // Whoever only looked in isn't asked how it was.
        sessions.leave()
        XCTAssertNil(sessions.now)
        XCTAssertNil(onAir.parting)
        // The second time it goes right in.
        onAir.tuneIn(try station(1))
        XCTAssertNil(onAir.naming)
        XCTAssertEqual(onAir.tuning, "Station1")
    }
}
