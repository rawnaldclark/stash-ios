import XCTest
@testable import StashKit

final class CrossfadeTests: XCTestCase {
    func testTheTwoTogetherAreAsLoudAsOne() {
        XCTAssertEqual(Crossfade.levels(0).out, 1)
        XCTAssertEqual(Crossfade.levels(0).in, 0)
        XCTAssertEqual(Crossfade.levels(1).out, 0, accuracy: 1e-6)
        XCTAssertEqual(Crossfade.levels(1).in, 1)
        for n in 0...20 {
            let (out, into) = Crossfade.levels(Double(n) / 20)
            XCTAssertEqual(out * out + into * into, 1, accuracy: 1e-5)
        }
        XCTAssertEqual(Crossfade.levels(-3).out, 1)
        XCTAssertEqual(Crossfade.levels(7).in, 1)
    }

    func testWhenItBeginsAndHowLongItIs() throws {
        for wanted in Crossfade.choices.map(Double.init) {
            XCTAssertNil(Crossfade.length(wanted, left: wanted + 0.4))
            // Looked at four times a second, every choice has its whole length, one second too.
            for late in [0.0, 0.1, 0.24] { XCTAssertEqual(try XCTUnwrap(Crossfade.length(wanted, left: wanted + 0.3 - late)), wanted, accuracy: 0.001) }
        }
        // A stream that was late: shorter, and none when it would be over before it is heard.
        XCTAssertEqual(try XCTUnwrap(Crossfade.length(6, left: 2)), 1.95, accuracy: 0.001)
        XCTAssertNil(Crossfade.length(6, left: 0.8))
        XCTAssertNil(Crossfade.length(0, left: 0.1))
    }

    func testAShortSongIsLeftWhole() {
        XCTAssertTrue(Crossfade.applies(6, to: 12.1))
        XCTAssertFalse(Crossfade.applies(6, to: 12))
        XCTAssertFalse(Crossfade.applies(0, to: 300))
    }
}
