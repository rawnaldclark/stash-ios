import XCTest
@testable import StashKit

/// What the sleep timer says, as Android's SleepTimerReadout.
final class SleepTimerTests: XCTestCase {
    func testTheCaptionCountsMinutesThenSeconds() {
        let read: [Double: String] = [22 * 60 + 1: "23m", 22 * 60: "22m", 60 * 60: "1h", 65 * 60: "1h 5m", 180 * 60: "3h", 60.5: "2m", 60: "1:00", 59.2: "1:00", 45: "0:45", 4.1: "0:05", 0: "0:00", -3: "0:00"]
        for (left, words) in read { XCTAssertEqual(SleepWords.caption(left), words, "\(left)") }
    }

    func testTheClockOnTheSheet() {
        let read: [Double: String] = [22 * 60 + 41: "22:41", 3723: "1:02:03", 45: "0:45", 44.3: "0:45", 60: "1:00", 0: "0:00"]
        for (left, words) in read { XCTAssertEqual(SleepWords.clock(left), words, "\(left)") }
    }

    func testWhatIsReadOut() {
        let read: [Double: String] = [22 * 60 + 1: "23 minutes", 65 * 60: "1 hour 5 minutes", 120 * 60: "2 hours", 60: "1 minute", 45: "45 seconds", 1: "1 second", 0: "0 seconds"]
        for (left, words) in read { XCTAssertEqual(SleepWords.spoken(left), words, "\(left)") }
        XCTAssertEqual(SleepWords.spoken(22 * 60 + 41, toTheSecond: true), "22 minutes 41 seconds")
        XCTAssertEqual(SleepWords.spoken(3601, toTheSecond: true), "1 hour 1 second")
    }

    func testItIsDrawnAgainWhenTheWordsChange() throws {
        XCTAssertEqual(try XCTUnwrap(SleepWords.untilNext(22 * 60 + 1)), 1, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(SleepWords.untilNext(22 * 60)), 60, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(SleepWords.untilNext(45.25)), 0.25, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(SleepWords.untilNext(22 * 60 + 0.5, everySecond: true)), 0.5, accuracy: 0.001)
        XCTAssertNil(SleepWords.untilNext(0))
    }
}
