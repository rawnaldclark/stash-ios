@testable import StashKit
import XCTest

final class RoomFeedTests: XCTestCase {
    func testTheSameAgainJoinsItsLine() {
        var feed = RoomFeed()
        feed.add(.joined, of: "m1", name: "Ben", at: 0)
        feed.add(.said("tune"), of: "m1", name: "Ben", at: 1)
        feed.add(.reacted("k:bear"), of: "m2", name: "Sam", at: 2)
        feed.add(.said("tune"), of: "m2", name: "Sam", at: 3)
        XCTAssertEqual(feed.lines.map { $0.words(me: nil) }, ["Ben tuned in", "Sam  ʕ•ᴥ•ʔ", "Tune! ×2"])
        feed.add(.reacted("k:bear"), of: "m1", name: "Ben", at: 4)
        feed.add(.reacted("k:bear"), of: "m2", name: "Sam", at: 5)
        XCTAssertEqual(feed.lines.map { $0.words(me: nil) }, ["Ben tuned in", "Tune! ×2", "Ben  ʕ•ᴥ•ʔ", "Sam  ʕ•ᴥ•ʔ ×2"])
        feed.add(.reacted("k:bear"), of: "m2", name: "Sam", at: 16)
        feed.add(.reacted("k:new"), of: "m2", name: "Sam", at: 16)
        feed.add(.said("a new one"), of: "m2", name: "Sam", at: 16)
        XCTAssertEqual(feed.lines.count, 5, "ten seconds later it is a line of its own, and what isn't known is none")
        feed.add(.lastSong, at: 17)
        XCTAssertEqual(feed.lines.map(\.id), [2, 4, 3, 5, 6])
        XCTAssertEqual(feed.newest(at: 76)?.words(me: nil), "Last song")
        XCTAssertNil(feed.newest(at: 77))
    }

    func testWhatPeopleDid() {
        func words(_ kind: RoomDeed.Kind, song: String? = nil, count: Int = 1, me: String? = nil) -> String {
            var feed = RoomFeed()
            feed.add(.did(RoomDeed(kind: kind, member: "m1", name: "Maya", song: song, count: count)), of: "m1", name: "Maya", at: 0)
            return feed.lines[0].words(me: me)
        }
        XCTAssertEqual(words(.added, song: "Xtal"), "Maya added Xtal")
        XCTAssertEqual(words(.added, song: "Xtal", count: 3), "Maya added 3 songs")
        XCTAssertEqual(words(.hosts), "Maya is hosting now")
        XCTAssertEqual(words(.hosts, me: "m1"), "You're hosting now")
        XCTAssertEqual(words(.cantPlay, song: "Xtal"), "Skipped Xtal: Maya can't play it")
        XCTAssertEqual(words(.cantPlay, song: "Xtal", me: "m1"), "Skipped Xtal: you can't play it")
        var feed = RoomFeed()
        feed.add(.joined, at: 0)
        XCTAssertEqual(feed.lines[0].words(me: nil), "Someone tuned in")
    }

    func testFaces() {
        for id in Room.faces + RoomFace.quick { XCTAssertNotNil(RoomFace.text(id), id) }
        for id in Room.phrases { XCTAssertNotNil(RoomFace.phrase(id), id) }
        XCTAssertEqual(Room.faces.filter(RoomFace.isBig), ["k:tableflip", "k:unflip", "k:dance", "k:rockon", "k:sparkle"])
        XCTAssertEqual(RoomFace.name("k:shrug"), "/shrug")
        XCTAssertNil(RoomFace.name("🔥"))
        XCTAssertEqual(RoomFace.text("🔥"), "🔥")
        XCTAssertNil(RoomFace.text("🍕"))
    }

    func testCodes() {
        for typed in ["R2YHWS55", " r2yh-ws55 ", "R2YH WS55", "https://stashfm.app/l/r2yhws55", "Listen with me on Stash: https://stashfm.app/l/R2YHWS55", "stashfm.app/l/R2YHWS55?x=1"] { XCTAssertEqual(StashLinks.roomCode(typed), "R2YHWS55", typed) }
        for typed in ["", "R2YHWS5", "R2YHWS550", "O2YHWS55", "https://stashfm.app/m/R2YHWS55", "https://example.com/l/R2YHWS55"] { XCTAssertNil(StashLinks.roomCode(typed), typed) }
        XCTAssertEqual(StashLinks.words(code: "R2YHWS55"), "R2YH-WS55")
        XCTAssertEqual(StashLinks.stationID("Tune in to Night Bus on Stash: https://stashfm.app/s/Station1"), "Station1")
        XCTAssertNil(StashLinks.stationID("https://stashfm.app/l/R2YHWS55"))
        XCTAssertNil(StashLinks.stationID("https://example.com/s/Station1"))
    }
}
