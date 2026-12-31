@testable import StashKit
import XCTest

/// The words between a phone and a session's room, as room.js and Android have them.
final class RoomTests: XCTestCase {
    private let xtal = SharedSong(title: "Xtal", artist: "Aphex Twin", durationMs: 294_000, youTube: "aaaaaaaaaaa", cover: "https://i.ytimg.com/vi/aaaaaaaaaaa/hqdefault.jpg")!

    private func fields(_ word: RoomWord) -> [String: Any] { try! JSONSerialization.jsonObject(with: Data(word.text.utf8)) as! [String: Any] }

    func testWhatAPhoneSays() {
        let hello = fields(.hello(name: "Rae", hostKey: nil, token: "tok", guestsAdd: false, key: nil))
        XCTAssertEqual(hello as NSDictionary, ["t": "hello", "v": 4, "name": "Rae", "resumeToken": "tok", "guestsAdd": false])
        let load = fields(.load(RoomSong(xtal), at: 12_000, then: [RoomSong(xtal, by: "m2")], why: "skip", number: 7))
        XCTAssertEqual((load["track"] as? [String: Any])?["yt"] as? String, "aaaaaaaaaaa")
        XCTAssertEqual((load["track"] as? [String: Any])?["art"] as? String, "https://i.ytimg.com/vi/aaaaaaaaaaa/hqdefault.jpg")
        XCTAssertEqual((load["queue"] as? [[String: Any]])?.first?["by"] as? String, "m2")
        XCTAssertEqual([load["positionMs"] as? Int, load["qv"] as? Int], [12_000, 7])
        XCTAssertEqual(load["why"] as? String, "skip")
        XCTAssertNil(fields(.load(RoomSong(xtal), at: 0, then: [], why: nil, number: nil))["qv"])
        XCTAssertEqual(fields(.status("ready", song: 3)) as NSDictionary, ["t": "status", "status": "ready", "trackKey": 3])
        XCTAssertEqual(fields(.answerSuggestion("s1", isTaken: false)) as NSDictionary, ["t": "suggestion", "id": "s1", "action": "dismiss"])
        XCTAssertEqual(fields(.isThere(false)) as NSDictionary, ["t": "presence", "state": "away"])
        XCTAssertEqual(fields(.skip) as NSDictionary, ["t": "command", "action": "skip"])
        XCTAssertEqual(fields(.cohost("m2", true)) as NSDictionary, ["t": "cohost", "memberId": "m2", "on": true])
        XCTAssertEqual((fields(.add([xtal, xtal], isNext: true))["tracks"] as? [Any])?.count, 2)
    }

    func testAWelcome() throws {
        let text = """
        {"t":"welcome","memberId":"m1","token":"tok","state":{"rev":4,"host":"m1","track":{"t":"Xtal","a":"Aphex Twin","d":294000,"yt":"aaaaaaaaaaa"},"trackKey":2,
         "timeline":{"positionMs":5000,"atRoomMs":100000,"playing":true},"queue":[{"t":"Ageispolis","a":"Aphex Twin","by":"m2"},{"t":""}],
         "members":[{"id":"m1","name":"Rae","joinedAt":1,"status":"ok","v":4},{"id":"m2","status":"buffering","regular":true}],"suggestions":[],
         "phase":{"kind":"preparing","trackKey":2,"deadlineMs":5},"v":3,"qv":9,"new":{"x":1},
         "session":{"station":"st1","listeners":4,"cohosts":["m2"],"autoAccept":true,"presence":"away"},"songStats":{"trackKey":2,"reactions":3,"saves":1,"favourite":true},
         "decks":{"open":true,"djs":[{"id":"m2","ready":true}],"line":["m3"],"now":"m2"}}}
        """
        guard case .welcome(let member, let token, let state)? = RoomNews(text) else { return XCTFail("It isn't read.") }
        XCTAssertEqual([member, token, state.host], ["m1", "tok", "m1"])
        XCTAssertEqual(state.song?.song.title, "Xtal")
        XCTAssertEqual(state.time.position(at: 103_000), 8_000)
        XCTAssertEqual(state.queue.map(\.by), ["m2"], "a song without a name is none")
        XCTAssertEqual(state.members.map(\.status), ["ok", "buffering"])
        XCTAssertEqual(state.members.map(\.isRegular), [false, true])
        XCTAssertTrue(state.isPreparing)
        XCTAssertEqual([state.version, state.queueNumber, state.number], [3, 9, 2])
        XCTAssertEqual(state.air?.cohosts, ["m2"])
        XCTAssertEqual(state.air?.isHostThere, false)
        XCTAssertEqual(state.air?.takesAll, true)
        XCTAssertEqual(state.crowd?.isFavorite, true)
        XCTAssertEqual(state.decks?.djs, [.init(id: "m2", isReady: true)])
        XCTAssertEqual(state.decks?.line, ["m3"])
        // An older server's says less.
        guard case .state(let old)? = RoomNews(#"{"t":"state","state":{"host":"m1"}}"#) else { return XCTFail("It isn't read.") }
        XCTAssertEqual([old.version, old.number, old.queue.count], [1, 0, 0])
        XCTAssertNil(old.queueNumber)
        XCTAssertNil(old.air)
        XCTAssertFalse(old.guestsAdd)
    }

    func testWhatElseTheRoomSays() {
        XCTAssertEqual(RoomNews(#"{"t":"pong","c":5,"r":1797000000000}"#), .pong(sent: 5, room: 1_797_000_000_000))
        XCTAssertEqual(RoomNews(#"{"t":"timeline","rev":1,"trackKey":2,"positionMs":10,"atRoomMs":20,"playing":false,"by":"m2"}"#), .time(RoomTime(song: 2, position: 10, at: 20, isPlaying: false, by: "m2")))
        XCTAssertEqual(RoomNews(#"{"t":"ended","reason":"last_song"}"#), .ended(.lastSong))
        XCTAssertEqual(RoomNews(#"{"t":"ended","reason":"a new one"}"#), .ended(nil))
        XCTAssertEqual(RoomNews(#"{"t":"added","by":"m2","next":true,"count":0,"suggested":2}"#), .added(by: "m2", isNext: true, count: 0, title: nil, suggested: 2))
        XCTAssertEqual(RoomNews(#"{"t":"decksState","open":false}"#), .decks(nil))
        XCTAssertEqual(RoomNews(#"{"t":"visits","visits":{"m2":3}}"#), .visits(["m2": 3]))
        XCTAssertEqual(RoomNews(#"{"t":"command","action":"skip","from":"m2","trackKey":4}"#), .skip(from: "m2", number: 4))
        XCTAssertEqual(RoomNews(#"{"t":"refused","what":"cohost","reason":"max_cohosts"}"#), .refused("cohost", "max_cohosts"))
        // What isn't known, or isn't whole, is nothing.
        for text in ["", "{}", "[]", #"{"t":"dance"}"#, #"{"t":"prepare","trackKey":1}"#, #"{"t":"welcome","memberId":"m1"}"#, #"{"t":"pong","c":"5","r":1}"#, #"{"t":"queue"}"#, #"{"t":"pong","c":1e300,"r":1}"#] {
            XCTAssertNil(RoomNews(text), text)
        }
    }

    func testASongGoesBackAsItCame() throws {
        let text = #"{"t":"queue","queue":[{"t":" Xtal ","a":"Aphex Twin","isrc":"GBAAA9200001","yt":"not a video","by":"m2","d":1}],"qv":3}"#
        guard case .queue(let songs, let number)? = RoomNews(text) else { return XCTFail("It isn't read.") }
        XCTAssertEqual(songs[0].song.title, "Xtal")
        XCTAssertNil(songs[0].song.youTube)
        let sent = try XCTUnwrap((fields(.queue(songs, number: number))["queue"] as? [[String: Any]])?.first)
        XCTAssertEqual(sent as NSDictionary, ["t": " Xtal ", "a": "Aphex Twin", "isrc": "GBAAA9200001", "yt": "not a video", "by": "m2", "d": 1])
        XCTAssertNil(songs[0].unsigned.fields["by"])
        XCTAssertEqual(songs[0].unsigned.fields["isrc"] as? String, "GBAAA9200001")
    }

    // MARK: The clock

    func testTheShortestTripSaysTheTime() {
        var offset = RoomOffset()
        XCTAssertNil(offset.room(at: 0))
        offset.add(sent: 1_000, room: 51_300, now: 1_600)
        XCTAssertEqual(offset.offset, 50_000)
        offset.add(sent: 2_000, room: 52_060, now: 2_040)
        XCTAssertEqual(offset.offset, 50_040)
        offset.add(sent: 3_000, room: 60_000, now: 4_000)
        offset.add(sent: 9_000, room: 1, now: 8_000)
        XCTAssertEqual(offset.room(at: 10_000), 60_040, "a slow one, and one from the future, change nothing")
        offset.add(sent: 400_000, room: 450_100, now: 400_200)
        XCTAssertEqual(offset.offset, 50_000, "what is older than five minutes is forgotten")
    }

    func testAGapIsClosedSlowly() {
        var drift = RoomDrift()
        XCTAssertEqual(drift.look(39, now: 0).act, .nothing)
        XCTAssertEqual(drift.look(40, now: 1_000).act, .speed(0.98))
        XCTAssertEqual(drift.look(-900, now: 2_000).act, .speed(1.03))
        XCTAssertEqual(drift.look(-21, now: 3_000).act, .speed(1.0105))
        XCTAssertEqual(drift.look(-19, now: 4_000).act, .speed(1))
        XCTAssertEqual(drift.look(-19, now: 5_000).act, .nothing)
        XCTAssertEqual(drift.look(1_001, now: 6_000).act, .jump)
        XCTAssertFalse(drift.look(251, now: 15_999).isFar)
        XCTAssertTrue(drift.look(-251, now: 16_000).isFar)
        XCTAssertFalse(drift.look(250, now: 17_000).isFar)
        XCTAssertFalse(drift.look(251, now: 27_500).isFar)
    }
}

/// A phone's connection to a room: when it comes back, and when it gives up.
@MainActor
final class RoomLineTests: XCTestCase {
    /// A server that answers as it is told, one connection after the other.
    @MainActor private final class Server {
        enum Turn { case refuses(RoomLoss), opens(upFor: Int, says: [String], then: RoomLoss) }
        var turns: [Turn], asked: [String] = [], heard: [String] = [], left = 0
        let time: Time
        init(_ time: Time, _ turns: [Turn]) { (self.time, self.turns) = (time, turns) }

        func dial(_ url: URL) throws -> any RoomSocket {
            asked.append(url.absoluteString)
            guard !turns.isEmpty else { throw RoomLoss.lost }
            switch turns.removeFirst() {
            case .refuses(let loss): throw loss
            case .opens(let up, let says, let end): return Socket(self, up, says, end)
            }
        }
    }
    @MainActor private final class Socket: RoomSocket {
        private let server: Server, up: Int, end: RoomLoss
        private var says: [String]
        init(_ server: Server, _ up: Int, _ says: [String], _ end: RoomLoss) { (self.server, self.up, self.says, self.end) = (server, up, says, end) }
        func send(_ text: String) { server.heard.append(text) }
        func next() async throws -> String {
            if !says.isEmpty { return says.removeFirst() }
            // One that stays open.
            if up < 0 { try await Task.sleep(nanoseconds: 60_000_000_000) }
            server.time.pass(up)
            throw end
        }
        func leave() { server.left += 1 }
    }
    /// It goes on only when somebody waits.
    private final class Time: @unchecked Sendable {
        private let lock = NSLock()
        private var now = 0, pauses: [Int] = []
        func pass(_ ms: Int) { lock.withLock { now += ms } }
        var waited: [Int] { lock.withLock { pauses } }
        var clock: RoomClock { RoomClock(now: { self.lock.withLock { self.now } }, wait: { ms in self.lock.withLock { self.now += ms; self.pauses.append(ms) } }) }
    }

    private var token: String?

    private func run(_ turns: [Server.Turn], jitter: Double = 1) async -> (events: [RoomLine.Event], server: Server, time: Time) {
        let time = Time(), server = Server(time, turns)
        let line = RoomLine("ABC123", clock: time.clock, jitter: { jitter }, dial: { try server.dial($0) }, hello: { .hello(name: "Rae", hostKey: nil, token: self.token, guestsAdd: true, key: nil) })
        var events: [RoomLine.Event] = []
        for await event in line.events { events.append(event) }
        return (events, server, time)
    }

    func testItSaysHelloAndHearsTheRoom() async {
        let (events, server, _) = await run([.opens(upFor: 10, says: [#"{"t":"pong","c":1,"r":2}"#, "what?", #"{"t":"ended","reason":"host_ended"}"#], then: .closed(4000, "ended"))])
        XCTAssertEqual(events, [.connected, .news(.pong(sent: 1, room: 2), at: 0), .news(.ended(.hostEnded), at: 0), .over(.ended)])
        XCTAssertEqual(server.asked, ["https://stashfm.app/v1/rooms/ABC123/ws"])
        XCTAssertEqual(server.heard.count, 1)
        XCTAssertTrue(server.heard[0].contains(#""t":"hello""#))
    }

    func testItComesBackALittleLaterEachTime() async {
        let (events, server, time) = await run([])
        XCTAssertEqual(Array(time.waited.prefix(7)), [1_000, 2_000, 4_000, 8_000, 15_000, 15_000, 15_000])
        XCTAssertEqual(events.last, .over(.gaveUp))
        XCTAssertEqual(time.waited.reduce(0, +), 120_000, "for two minutes")
        // The other address, when one can't be reached at all.
        XCTAssertEqual(server.asked.prefix(3).map { URL(string: $0)!.host }, ["stashfm.app", StashLinks.oldHost, "stashfm.app"])
    }

    func testAGoodConnectionStartsItOver() async {
        token = "tok"
        let drop = Server.Turn.opens(upFor: 6_000, says: [], then: .lost), short = Server.Turn.opens(upFor: 100, says: [], then: .lost), loud = Server.Turn.opens(upFor: 60_000, says: [], then: .closed(1008, "slow down"))
        let (events, server, time) = await run([drop, drop, short, loud, .refuses(.answered(409)), .refuses(.answered(500)), .refuses(.answered(404))])
        XCTAssertEqual(time.waited, [1_000, 1_000, 2_000, 4_000, 8_000, 15_000])
        XCTAssertEqual(events.last, .over(.ended))
        XCTAssertTrue(server.asked.allSatisfy { $0 == "https://stashfm.app/v1/rooms/ABC123/ws?r=1" }, "it was reached each time")
        XCTAssertEqual(events.filter { $0 == .dropped }.count, 6)
    }

    func testWhatIsForGood() async {
        for (loss, reason) in [(.answered(404), .ended), (.answered(409), .full), (.closed(4409, ""), .full), (.closed(4404, ""), .ended), (.closed(4426, ""), .update), (.closed(4401, ""), .key), (.closed(4403, ""), .booted),
                               (.closed(1000, "replaced"), .replaced)] as [(RoomLoss, RoomLine.Reason)] {
            let (events, server, _) = await run([.refuses(loss)])
            XCTAssertEqual(events, [.over(reason)], "\(loss)")
            XCTAssertEqual(server.asked.count, 1)
        }
    }

    func testLeaving() async throws {
        let time = Time(), server = Server(time, [.opens(upFor: -1, says: [#"{"t":"settings","guestsAdd":true}"#], then: .lost)])
        let line = RoomLine("ABC123", clock: time.clock, jitter: { 1 }, dial: { try server.dial($0) }, hello: { .ping(1) })
        XCTAssertFalse(line.send(.play), "there is no connection yet")
        var seen: [RoomLine.Event] = []
        for await event in line.events {
            seen.append(event)
            if case .news = event {
                XCTAssertTrue(line.send(.play))
                line.close()
            }
        }
        XCTAssertEqual(seen, [.connected, .news(.guestsAdd(true), at: 0)])
        XCTAssertFalse(line.send(.play))
        XCTAssertEqual(server.heard.last, #"{"t":"play"}"#)
        XCTAssertEqual(server.left, 1)
    }
}
