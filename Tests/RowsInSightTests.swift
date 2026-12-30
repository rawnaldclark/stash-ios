@testable import Stash
import XCTest

/// The way back to the playing song in a long list (from Android's NowPlayingJumpTest).
@MainActor
final class RowsInSightTests: XCTestCase {
    func testWhichWay() {
        let rows = RowsInSight()
        rows.lists(Array(1...100))
        XCTAssertNil(rows.way, "nothing shows yet")
        for song in 40...50 { rows.came(Int64(song)) }
        XCTAssertNil(rows.way, "nothing plays")
        rows.plays(45)
        XCTAssertNil(rows.way, "it is on the screen")
        rows.plays(7)
        XCTAssertEqual(rows.way, .up)
        rows.plays(80)
        XCTAssertEqual(rows.way, .down)
        // Scrolled there.
        for song in 40...50 { rows.went(Int64(song)) }
        for song in 75...85 { rows.came(Int64(song)) }
        XCTAssertNil(rows.way)
        // The list is put in another order.
        for song in 75...85 where song != 80 { rows.went(Int64(song)) }
        rows.went(80)
        rows.came(1)
        XCTAssertEqual(rows.way, .down)
        rows.lists(Array((1...100).reversed()))
        XCTAssertEqual(rows.way, .up)
        rows.lists([1, 2, 3])
        XCTAssertNil(rows.way, "it isn't in this list")
    }
}
