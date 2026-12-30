@testable import StashKit
import XCTest

/// From Android's ArtGestureMathTest.
final class CoverHandTests: XCTestCase {
    private func skip(_ travel: Double, _ speed: Double = 0, next: Bool = true, previous: Bool = true) -> CoverHand.Skip? { CoverHand.skip(travel, speed: speed, width: 1000, hasNext: next, hasPrevious: previous) }

    func testASwipeSkips() {
        XCTAssertEqual(skip(-300), .next)
        XCTAssertEqual(skip(300), .previous)
        XCTAssertNil(skip(-299), "not far enough")
        XCTAssertEqual(skip(-80, -900), .next, "a flick")
        XCTAssertNil(skip(-79, -5000), "a tap that slid")
        XCTAssertNil(skip(-600, 900), "taken back")
        XCTAssertNil(skip(-600, next: false))
        XCTAssertNil(skip(600, previous: false))
        XCTAssertNil(CoverHand.skip(-300, speed: 0, width: 0, hasNext: true, hasPrevious: true))
        XCTAssertEqual(CoverHand.place(-100, hasNext: true, hasPrevious: false), -100)
        XCTAssertEqual(CoverHand.place(100, hasNext: true, hasPrevious: false), 30, accuracy: 0.001)
    }

    func testTwoTapsSeek() {
        XCTAssertEqual([10, 330, 340, 660, 670, 990].map { CoverHand.side($0, width: 1000) }, [-1, -1, 0, 0, 1, 1])
        let one = CoverHand.Seek(1, after: nil, at: 5, position: 100, duration: 200)
        XCTAssertEqual(one.target, 110)
        XCTAssertEqual(one.words, "+10 s")
        // The player still says 100.
        let two = CoverHand.Seek(1, after: one, at: 6, position: 100, duration: 200)
        XCTAssertEqual(two.target, 120)
        XCTAssertEqual(two.words, "+20 s")
        XCTAssertEqual(CoverHand.Seek(1, after: two, at: 7.3, position: 121, duration: 200).words, "+10 s", "too late for the run")
        let back = CoverHand.Seek(-1, after: two, at: 6.5, position: 4, duration: 200)
        XCTAssertEqual(back.target, 0)
        XCTAssertEqual(back.words, "−10 s")
        XCTAssertEqual(CoverHand.Seek(1, after: nil, at: 1, position: 195, duration: 200).target, 200)
        XCTAssertTrue(CoverHand.turns(after: nil, at: 1))
        XCTAssertFalse(CoverHand.turns(after: one, at: 6))
        XCTAssertTrue(CoverHand.turns(after: one, at: 6.3))
    }

    func testWhatIsBesideTheSong() {
        let songs = (1...3).map { Track(id: Int64($0), title: "Song \($0)", artist: "A", durationMs: 1000, fileName: "") }
        var queue = PlayQueue(), rng = SystemRandomNumberGenerator()
        XCTAssertFalse(queue.hasNext)
        queue.play(songs, from: 0, using: &rng)
        XCTAssertTrue(queue.hasNext)
        XCTAssertFalse(queue.hasPrevious)
        queue.repeatMode = .all
        XCTAssertTrue(queue.hasPrevious)
        // As the buttons do: one song that repeats doesn't hold them back.
        queue.repeatMode = .one
        XCTAssertTrue(queue.hasPrevious)
        queue.repeatMode = .off
        queue.play(songs, from: 2, using: &rng)
        XCTAssertFalse(queue.hasNext)
        XCTAssertTrue(queue.hasPrevious)
    }
}
