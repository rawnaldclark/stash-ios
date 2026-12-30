import XCTest
@testable import StashKit

final class PlaybackSpeedTests: XCTestCase {
    func testASpeedInWords() {
        XCTAssertEqual(PlaybackSpeed.presets.map(PlaybackSpeed.label), ["0.25x", "0.5x", "0.75x", "Normal", "1.25x", "1.5x", "1.75x", "2x"])
        XCTAssertEqual([1, 0.1, 1.05, 4].map(PlaybackSpeed.words), ["1x", "0.1x", "1.05x", "4x"])
    }

    func testWhatTheFieldTakes() {
        for (typed, kept) in [("1.25", "1.25"), ("1,2", "1.2"), ("", ""), (".5", ".5"), ("2.", "2.")] { XCTAssertEqual(PlaybackSpeed.typed(typed), kept) }
        for typed in ["1.255", "1.2.", "x", "-1", "1 2"] { XCTAssertNil(PlaybackSpeed.typed(typed), typed) }
    }

    func testOnlySpeedsThatStashPlays() {
        XCTAssertEqual([".5", "2.", "0.1", "4", "1.25"].map(PlaybackSpeed.parse), [0.5, 2, 0.1, 4, 1.25])
        for text in ["", ".", "0", "0.05", "4.01", "12"] { XCTAssertNil(PlaybackSpeed.parse(text), text) }
    }
}
