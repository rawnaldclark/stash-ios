@testable import StashKit
import XCTest

/// From Android's RecapBuilderTest, RecapShelfTest and SessionDecksUiTest.
final class SessionRecapTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_797_000_000)
    private func json(_ fields: [String: Any]) -> JSON { JSON(try! JSONSerialization.data(withJSONObject: fields))! }

    /// A public session of m0's as this phone sees it. [song] is also the song's number.
    private func room(_ people: [String] = ["m0", "m1", "m2"], me: Int = 1, song: Int = 1, by: String? = nil, isOnAir: Bool = true, listeners: Int = 2, crowd: [String: Any]? = nil, cohosts: [String] = [], decks: [String: Any]? = nil,
                      visits: [String: Int] = [:], regular: String? = nil) -> RoomNow {
        let members = people.enumerated().map { RoomMember(json(["id": $1, "name": "Name \($1)", "joinedAt": 100 + $0, "status": "ok", "regular": $1 == regular]))! }
        return RoomNow(code: "R2YHWS55", link: "", me: "m\(me)", isHost: me == 0, host: "m0", members: members, suggestions: [], isReconnecting: false, isUnavailable: false, waitsForHost: false, isOtherVersion: false,
                       isPausedHere: false, song: RoomSong(SharedSong(title: "Song \(song)", artist: "Act")!, by: by), number: song, queue: [], queueNumber: 1, names: ["m0": "Name m0"], knowsAdds: true, guestsAdd: false, isLively: true,
                       myGuestsAdd: true, isHostOutdated: false, air: RoomAir(json(["station": "Station1", "listeners": listeners, "cohosts": cohosts])), role: me == 0 ? .host : .listener, requests: [], isOnAir: isOnAir,
                       crowd: crowd.flatMap { RoomCrowd(json($0)) }, decks: decks.flatMap { RoomDecks(json($0)) }, visits: visits)
    }
    private func at(_ seconds: Double) -> Date { start.addingTimeInterval(seconds) }

    func testAListenersStay() throws {
        var tally = try XCTUnwrap(SessionTally(room(by: "m1"), at: start))
        tally.take(room(by: "m1", crowd: ["trackKey": 1, "reactions": 5, "saves": 2, "favourite": true]), at: at(60))
        tally.keep()
        tally.keep()
        // Paused on this phone for a while: that isn't listening.
        tally.take(room(by: "m1", isOnAir: false), at: at(100))
        tally.take(room(["m0", "m1", "m3"], song: 2, isOnAir: true), at: at(200))
        // One that was skipped as it began.
        tally.take(room(song: 3), at: at(400))
        tally.take(room(song: 4), at: at(405))
        let recap = try XCTUnwrap(tally.finish(at: at(500), hasEnded: true, name: "Night Bus"))
        XCTAssertEqual([recap.songs, recap.people, recap.requests], [3, 3, 0])
        XCTAssertEqual(recap.seconds, 400, accuracy: 0.01)
        XCTAssertEqual(recap.picks, [.init(title: "Song 1", artist: "Act", reactions: 5, keeps: 2)])
        XCTAssertEqual(recap.favorites.map(\.title), ["Song 1"])
        XCTAssertEqual(recap.kept.map(\.title), ["Song 1"])
        XCTAssertEqual([recap.title, recap.under, recap.length], ["That was Night Bus", "with Name m0", "6 min"])
        let saved = try JSONDecoder().decode(SessionRecap.self, from: JSONEncoder().encode(recap))
        XCTAssertEqual(saved, recap)
    }

    func testALookInIsNoStay() throws {
        var short = try XCTUnwrap(SessionTally(room(), at: start))
        XCTAssertNil(short.finish(at: at(300), hasEnded: false, name: nil), "left after five minutes")
        var long = try XCTUnwrap(SessionTally(room(), at: start))
        XCTAssertNotNil(long.finish(at: at(601), hasEnded: false, name: nil))
        var silent = try XCTUnwrap(SessionTally(room(), at: start))
        XCTAssertNil(silent.finish(at: at(10), hasEnded: true, name: nil), "nothing played")
    }

    func testAHostsSession() throws {
        var tally = try XCTUnwrap(SessionTally(room(me: 0, by: "m1", listeners: 1, visits: ["m1": 2, "m2": 5], regular: "m2"), at: start))
        // A turn on the decks was asked for by nobody, nor what a co-host adds.
        tally.take(room(me: 0, song: 2, by: "m2", listeners: 7, decks: ["open": true, "djs": [["id": "m2", "ready": true]], "line": [], "now": "m2"]), at: at(300))
        tally.take(room(me: 0, song: 2, by: "m2", crowd: ["trackKey": 2, "reactions": 0, "saves": 3, "favourite": false], decks: ["open": true, "djs": [["id": "m2", "ready": true]], "line": [], "now": "m2"]), at: at(310))
        tally.take(room(me: 0, song: 3, by: "m1", cohosts: ["m1"]), at: at(500))
        var recap = try XCTUnwrap(tally.finish(at: at(700), hasEnded: false, name: "Mine"))
        XCTAssertTrue(recap.wasHost)
        XCTAssertEqual([recap.songs, recap.requests, recap.peak, recap.regulars, recap.newRegulars], [3, 1, 7, 1, 1])
        XCTAssertEqual(recap.mostKept?.keeps, 3)
        XCTAssertEqual(recap.picks, [])
        XCTAssertEqual(recap.length, "11 min")
        XCTAssertEqual(recap.news, "+1 new regular")
        recap.newFollowers = 3
        XCTAssertEqual(recap.news, "+3 new followers · +1 new regular")
    }

    func testAWeekOfThem() throws {
        func recap(_ day: Double) throws -> SessionRecap {
            var tally = try XCTUnwrap(SessionTally(room(), at: at(day * 86_400)))
            return try XCTUnwrap(tally.finish(at: at(day * 86_400 + 700), hasEnded: true, name: nil))
        }
        let all = try [recap(8), recap(3)]
        XCTAssertEqual(try recap(9).added(to: all, now: at(9.5 * 86_400)).map(\.startedAt), [at(9 * 86_400), at(8 * 86_400), at(3 * 86_400)])
        XCTAssertEqual(try recap(9).added(to: all, now: at(10.5 * 86_400)).count, 2)
        XCTAssertEqual(try recap(8).added(to: all, now: at(9 * 86_400)).count, 2, "once each")
    }

    func testDecks() throws {
        XCTAssertNil(room().decksLook)
        XCTAssertEqual(room().wayWords, "Request a song")
        let djs: [[String: Any]] = [["id": "m2", "ready": true], ["id": "m1", "ready": false]]
        func look(_ me: Int, now: String, line: [String] = [], djs: [[String: Any]]) -> RoomNow { room(["m0", "m1", "m2", "m3"], me: me, decks: ["open": true, "djs": djs, "line": line, "now": now, "next": "m1"]) }
        let mine = look(1, now: "m0", djs: djs)
        XCTAssertEqual(mine.decksLook?.seats.map(\.id), ["m0", "m2", "m1"])
        XCTAssertEqual(mine.decksLook?.seats.map(\.isReady), [true, true, false])
        XCTAssertEqual(mine.decksLook?.place, .onDecks(turnsAway: 2, isReady: false))
        XCTAssertEqual(mine.decksLook?.standing, "Pick a song for your turn, or you'll be skipped.")
        XCTAssertEqual(mine.wayWords, "Your pick")
        XCTAssertEqual(look(2, now: "m0", djs: djs).decksLook?.standing, "You're up next.")
        XCTAssertEqual(look(2, now: "m1", djs: djs).decksLook?.standing, "Your turn in 2 songs.")
        XCTAssertEqual(look(2, now: "m2", djs: djs).decksLook?.standing, "Your song is playing. Pick your next one.")
        let waits = look(3, now: "m0", line: ["m9", "m3"], djs: djs)
        XCTAssertEqual(waits.decksLook?.standing, "You're number 2 in line for a spot.")
        XCTAssertEqual(waits.decksLook?.spots, "2 open spots · 2 waiting")
        XCTAssertTrue(waits.isOnDecks("m3"))
        XCTAssertEqual(look(3, now: "m0", djs: djs).wayWords, "Join the decks")
        XCTAssertEqual(look(0, now: "m0", djs: djs).decksLook?.place, .host)
    }

    func testEverythingThatHappened() {
        var log = RoomLog()
        log.add(.joined, of: "m1", name: "Maya", at: 10)
        log.add(.face("k:bear"), of: "m1", name: "Maya", at: 20)
        log.add(.face("nothing known"), of: "m1", name: "Maya", at: 20)
        log.add(.phrase("tune"), of: "m2", name: nil, at: 70)
        log.add(.asked("Low Tide · The Lanterns"), of: "m2", name: nil, at: 71)
        XCTAssertEqual(log.lines.map(\.id), [4, 3, 2, 1])
        XCTAssertEqual(log.lines[0].words(isPrivate: false).what, "Low Tide · The Lanterns")
        XCTAssertEqual(log.lines[3].words(isPrivate: false).verb, "tuned in")
        XCTAssertEqual(log.energy(at: 75, without: "m0"), 2)
        XCTAssertEqual(log.energy(at: 75, without: "m2"), 1)
        XCTAssertEqual(log.energy(at: 200, without: "m0"), 0)
    }
}
