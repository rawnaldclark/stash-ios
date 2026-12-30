import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import StashKit

/// Stations against a made-up server: from Android's StationsRepositoryTest, StationHeardTest and SessionsUiTest.
final class StationsTests: XCTestCase {
    private final class Site: @unchecked Sendable {
        private let lock = NSLock()
        private var log: [String] = [], bodies: [[String: Any]] = [], answers: [String: (Int, [String: Any])] = [:], isDown = false
        var asked: [String] { lock.withLock { defer { log = [] }; return log } }
        var sent: [String: Any] { lock.withLock { bodies.last ?? [:] } }
        func set(down: Bool) { lock.withLock { isDown = down } }
        /// What is answered to "GET live" and the like.
        func set(_ what: String, _ code: Int = 200, _ fields: [String: Any] = [:]) { lock.withLock { answers[what] = (code, fields) } }
        func answer(_ request: URLRequest) throws -> (Data, HTTPURLResponse) {
            try lock.withLock {
                let what = "\(request.httpMethod ?? "GET") \(request.url!.path.replacingOccurrences(of: "/v1/community/", with: ""))"
                log.append(what)
                if isDown { throw URLError(.timedOut) }
                if let body = request.httpBody, let fields = try JSONSerialization.jsonObject(with: body) as? [String: Any] { bodies.append(fields) }
                let (code, fields) = answers[what] ?? (404, ["error": "gone"])
                return (try JSONSerialization.data(withJSONObject: fields), HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil, headerFields: nil)!)
            }
        }
    }
    private final class Keys: @unchecked Sendable { var key: String? }

    private let site = Site(), keys = Keys(), start = Date(timeIntervalSince1970: 1_797_000_000)
    private var path = ""

    override func setUp() { path = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).db").path }
    override func tearDown() { try? FileManager.default.removeItem(atPath: path) }

    private func community(isOn: Bool = true) async throws -> Community {
        let site = site, keys = keys, start = start
        let community = try Community(path: path, key: CommunityKey(read: { keys.key }, save: { keys.key = $0 }), send: { try site.answer($0) }, now: { start })
        await community.turn(on: isOn)
        return community
    }
    private func station(_ id: String = "Station1", _ more: [String: Any] = [:]) -> [String: Any] {
        ["id": id, "name": "Night Bus", "hostName": "Jo", "vibe": " Slow ones ", "up": 5, "down": 1, "followers": 12].merging(more) { $1 }
    }
    private let live: [String: Any] = ["room": "R2YHWS55", "track": ["t": "Let It Happen", "a": "Tame Impala", "d": 467_000], "listeners": 14, "paused": false, "full": false, "crowd": [["i": "J", "id": "m1"], ["id": "m2"]]]

    private func trouble(_ work: () async throws -> Void) async -> CommunityTrouble? {
        do { try await work(); return nil } catch { return error as? CommunityTrouble }
    }

    func testWhoIsOnTheAir() async throws {
        let community = try await community()
        site.set("GET live", 200, ["sessions": [live.merging(["station": station()]) { $1 }, live.merging(["station": station("bad id!")]) { $1 }, ["station": station("Station2")]]])
        let found = try await community.live(most: 10)
        XCTAssertEqual(found.map(\.id), ["Station1"], "one without a room, or with an id that can't be one, isn't there")
        XCTAssertEqual(found[0].sentence.map(\.text).joined(), "Jo is live, playing Let It Happen")
        XCTAssertEqual(found[0].live?.hereWords, "14 here")
        XCTAssertEqual(found[0].live?.crowd.map(\.letter), ["J", nil])
        XCTAssertEqual([found[0].score, found[0].followers], [4, 12])
        XCTAssertEqual(found[0].vibe, "Slow ones")
        let hasSessions = await community.hasSessions
        XCTAssertEqual(hasSessions, true)
        XCTAssertNil(keys.key, "reading makes no key")
        // Nor is anything asked that needs one.
        let mine = try await community.myStation(), followed = try await community.followed()
        XCTAssertNil(mine)
        XCTAssertEqual(followed, [])
        XCTAssertEqual(site.asked, ["GET live"])
    }

    func testFrontRowWithStations() throws {
        func json(_ fields: [String: Any]) throws -> JSON { try XCTUnwrap(JSON(JSONSerialization.data(withJSONObject: fields))) }
        func post(_ n: Int) throws -> CommunityPost {
            try XCTUnwrap(CommunityPost(json(["id": "Post000\(n)", "kind": "song", "title": "Song \(n)", "name": "Maya", "artist": "The Lanterns", "count": 1, "createdAt": 1_797_000_000_000, "up": 1, "down": 0])))
        }
        func on(_ id: String, _ more: [String: Any] = [:], isFull: Bool = false) throws -> Station {
            try XCTUnwrap(Station(json(station(id, more)))).with(StationLive(json(live.merging(["full": isFull]) { $1 })))
        }
        let posts = try (1...6).map(post)
        let stations = try [on("StationA", isFull: true), on("StationB", ["mine": true]), on("StationC"), on("StationD", ["following": true]), on("StationE")]
        XCTAssertEqual(FrontItem.row(posts, stations).map(\.id), ["lStationD", "pPost0001", "pPost0002", "pPost0003", "lStationC", "pPost0004", "pPost0005"])
        XCTAssertEqual(FrontItem.row(posts, stations, mostPosts: 3, mostLive: 1).map(\.id), ["lStationD", "pPost0001", "pPost0002", "pPost0003"])
        XCTAssertEqual(FrontItem.row([], [stations[2]]).map(\.line), ["Tame Impala · 14 here"])
        XCTAssertEqual(FrontItem.row(posts, []).count, 5)
    }

    func testTheServersSwitch() async throws {
        let off = try await community(isOn: false)
        let no = await trouble { _ = try await off.live(most: 10) }
        XCTAssertEqual(no, .off)
        XCTAssertEqual(site.asked, [])
        let community = try await community()
        site.set(down: true)
        let away = await trouble { _ = try await community.live(most: 10) }
        XCTAssertEqual(away, .away)
        var hasSessions = await community.hasSessions
        XCTAssertNil(hasSessions, "it couldn't say")
        site.set(down: false)
        site.set("GET live", 503, ["error": "sessions_off"])
        let closed = await trouble { _ = try await community.live(most: 10) }
        XCTAssertEqual(closed?.stationText, "Sessions isn't available right now.")
        XCTAssertEqual(closed?.isNoStation, true)
        hasSessions = await community.hasSessions
        XCTAssertEqual(hasSessions, false)
        site.set("GET live", 502)
        _ = await trouble { _ = try await community.live(most: 10) }
        site.set("GET stations/Station1", 404, ["error": "gone"])
        let gone = await trouble { _ = try await community.station("Station1") }
        XCTAssertEqual(gone?.stationText, "This station is no longer available.")
        hasSessions = await community.hasSessions
        XCTAssertEqual(hasSessions, true, "a word about one station means that there are some")
    }

    func testAStationsPageAndFollowing() async throws {
        let community = try await community()
        site.set("GET stations/Station1", 200, ["station": station("Station1", ["next": ["start": 1_797_020_000_000, "end": 1_797_030_000_000]])])
        let resting = try await community.station("Station1")
        XCTAssertNil(resting.live)
        XCTAssertEqual(resting.sentence.map(\.text), ["Night Bus"])
        let zone = TimeZone(identifier: "UTC")!, english = Locale(identifier: "en_US")
        XCTAssertEqual(resting.nextWords(now: start, zone: zone, locale: english), "8:13 PM")
        XCTAssertEqual(resting.nextWords(now: start.addingTimeInterval(-86_400), zone: zone, locale: english), "Fri 8:13 PM")
        XCTAssertNil(resting.nextWords(now: start.addingTimeInterval(25_000), zone: zone, locale: english))
        XCTAssertEqual(resting.followed(true).followers, 13)
        site.set("PUT stations/Station1/follow", 200, ["following": true, "followers": 14])
        let answer = try await community.follow("Station1", true)
        XCTAssertEqual(answer.followers, 14)
        XCTAssertEqual(site.sent["on"] as? Bool, true)
        XCTAssertEqual(keys.key?.count, 43)
        site.set("PUT stations/Station1/follow", 409, ["error": "too_many"])
        let full = await trouble { _ = try await community.follow("Station1", true) }
        XCTAssertEqual(full?.stationText, "You follow 200 stations. Unfollow one to follow another.")
    }

    func testTwoMinutesBeforeAVote() async throws {
        let community = try await community()
        var isEnough = await community.listened(to: "Station1", ms: 70_000)
        XCTAssertFalse(isEnough)
        isEnough = await community.listened(to: "Station2", ms: 119_000)
        XCTAssertFalse(isEnough, "each has its own")
        isEnough = await community.listened(to: "Station1", ms: 50_000)
        XCTAssertTrue(isEnough)
        isEnough = await community.listened(to: "Station1", ms: 50_000)
        XCTAssertFalse(isEnough, "once")
        XCTAssertEqual(site.asked, [], "listening makes no key")

        // The vote makes one, and tells of the listening first.
        site.set("PUT stations/Station1/heard", 204)
        site.set("PUT stations/Station1/vote", 200, ["up": 6, "down": 1, "myVote": 1])
        let count = try await community.vote(station: "Station1", 1)
        XCTAssertEqual([count.up, count.down, count.mine], [6, 1, 1])
        XCTAssertEqual(site.asked, ["PUT stations/Station1/heard", "PUT stations/Station1/vote"])
        site.set("GET stations/Station1", 200, ["station": station()])
        let read = try await community.station("Station1")
        XCTAssertTrue(read.isHeard, "also where the server doesn't say so")

        // One that the server forgot is forgotten here too.
        site.set("PUT stations/Station1/vote", 403, ["error": "listen_first"])
        let first = await trouble { _ = try await community.vote(station: "Station1", 1) }
        XCTAssertEqual(first?.stationText, "Listen 2 minutes to vote")
        let again = try await community.station("Station1")
        XCTAssertFalse(again.isHeard)
    }

    func testAListenThatCouldNotBeTold() async throws {
        keys.key = String(repeating: "k", count: 43)
        let community = try await community()
        site.set("PUT stations/Station1/heard", 500)
        _ = await community.listened(to: "Station1", ms: 130_000)
        await community.stationRound?.value
        let notNow = await trouble { _ = try await community.vote(station: "Station1", 1) }
        XCTAssertEqual(notNow, .notNow)
        XCTAssertFalse(site.asked.contains("PUT stations/Station1/vote"))
        // Taken back it always goes.
        site.set("PUT stations/Station1/vote", 200, ["up": 5, "down": 1, "myVote": 0])
        _ = try await community.vote(station: "Station1", 0)
        // The next look at the list tells it again.
        site.set("PUT stations/Station1/heard", 204)
        site.set("GET live", 200, ["sessions": []])
        _ = try await community.live(most: 10)
        await community.stationRound?.value
        XCTAssertTrue(site.asked.contains("PUT stations/Station1/heard"))
        _ = try await community.live(most: 10)
        await community.stationRound?.value
        XCTAssertEqual(site.asked, ["GET live"])
    }

    func testOnesOwnStation() async throws {
        let community = try await community()
        site.set("POST stations", 201, ["id": "Station9"])
        let made = try await community.makeStation(StationEdit(name: " Night Bus ", host: "Rae", vibe: String(repeating: "x", count: 80)))
        XCTAssertEqual([made.id, made.name, made.host], ["Station9", "Night Bus", "Rae"])
        XCTAssertTrue(made.isMine)
        XCTAssertEqual(site.sent["name"] as? String, "Night Bus")
        XCTAssertEqual((site.sent["vibe"] as? String)?.count, 60)
        XCTAssertNil(site.sent["autoLive"])
        let hours = StationSchedule(zone: "America/New_York", windows: [.init(day: 5, start: "21:00", end: "01:00")])
        let own = station("Station9", ["mine": true, "heard": true, "autoLive": "schedule", "schedule": hours.fields, "hidden": true, "removed": false, "deleteAt": 1_797_600_000_000, "lastLiveAt": NSNull()])
        site.set("PATCH stations/Station9", 200, ["station": own])
        let changed = try await community.change(station: "Station9", StationEdit(vibe: "", goesLive: "schedule", schedule: hours))
        XCTAssertEqual(site.sent["vibe"] as? String, "", "taken away")
        XCTAssertEqual(changed.schedule, hours)
        XCTAssertTrue(changed.isHidden && changed.isMine)
        XCTAssertNil(changed.lastLive)
        XCTAssertEqual(changed.leavesAt, Date(timeIntervalSince1970: 1_797_600_000))
        XCTAssertEqual(changed.leavesWords(zone: TimeZone(identifier: "UTC")!, locale: Locale(identifier: "en_US")), "Fri, Dec 18")
        site.set("GET stations/mine", 200, ["station": NSNull()])
        let none = try await community.myStation()
        XCTAssertNil(none)
        // It is gone already: fine.
        try await community.delete(station: "Station9")
        site.set("DELETE stations/Station9", 403, ["error": "not_yours"])
        let other = await trouble { try await community.delete(station: "Station9") }
        XCTAssertEqual(other?.stationText, "That isn't your station.")
    }
}
