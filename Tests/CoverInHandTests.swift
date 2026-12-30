@testable import Stash
import StashKit
import XCTest

/// The player's cover under a finger. How far it has to go is StashKit's.
@MainActor
final class CoverInHandTests: XCTestCase {
    func testItGoesAndTheNextOneComes() async throws {
        let hand = CoverInHand()
        var song = UUID(), asked = 0
        hand.move(-120, hasNext: true, hasPrevious: false)
        XCTAssertTrue(hand.isHeld)
        XCTAssertEqual(hand.x, -120)
        // Let go too soon.
        hand.drop(nil, width: 300, song: { song }, isStill: true) { _ in asked += 1 }
        XCTAssertFalse(hand.isHeld)
        XCTAssertEqual(hand.x, 0)
        hand.move(-200, hasNext: true, hasPrevious: false)
        hand.drop(.next, width: 300, song: { song }, isStill: false) { skip in
            XCTAssertEqual(skip, .next)
            asked += 1
            song = UUID()
        }
        for _ in 0..<100 where hand.x != 0 { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(asked, 1)
        XCTAssertEqual(hand.x, 0)
        // Without motion it is there at once.
        hand.drop(.previous, width: 300, song: { song }, isStill: true) { _ in asked += 1 }
        XCTAssertEqual(asked, 2)
    }
}
