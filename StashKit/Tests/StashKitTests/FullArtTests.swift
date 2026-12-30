import XCTest
@testable import StashKit

/// Android's FullArtMathTest, as far as the iPhone has a cover's front alone.
final class FullArtTests: XCTestCase {
    private let art = CGSize(width: 390, height: 520), square = CGSize(width: 1200, height: 1200)
    private func panned(_ cover: CGSize, _ seconds: Double, back: Bool = false, hold: Double = 38, speed: Double = 16) -> CGRect {
        FullArt.pan(cover, over: art, after: seconds, back: back, hold: hold, speed: speed)
    }

    func testASquareCoverPansAcrossItsCropThenRests() {
        let start = panned(square, 0)
        XCTAssertEqual(start.minX, 0, accuracy: 0.01)
        XCTAssertEqual(start.width, 520, accuracy: 0.01)
        let end = panned(square, 9)
        XCTAssertEqual(end.maxX, 390, accuracy: 0.01)
        XCTAssertEqual(panned(square, 30).minX, end.minX, accuracy: 0.01)
        XCTAssertEqual(panned(square, 0, back: true).maxX, 390, accuracy: 0.01)
        XCTAssertEqual(FullArt.panTime(square, over: art, hold: 38, speed: 16), 130 / 16, accuracy: 0.01)
    }

    func testAPictureTooWideToCrossIsCrossedThroughItsMiddle() {
        let wide = CGSize(width: 1200, height: 600)
        XCTAssertEqual(panned(wide, 0).minX, -21, accuracy: 0.01)
        XCTAssertEqual(panned(wide, 38).minX, -629, accuracy: 0.01)
    }

    func testThePanNeverUncoversTheSides() {
        for step in 0...40 {
            for back in [false, true] {
                let there = panned(CGSize(width: 1169, height: 1200), Double(step) / 2, back: back, hold: 20)
                XCTAssertLessThanOrEqual(there.minX, 0.01)
                XCTAssertGreaterThanOrEqual(there.maxX, 389.99)
                XCTAssertEqual(there.minY, 0, accuracy: 0.01)
            }
        }
    }

    func testAtOneAllOfTheCoverFitsAcrossTheScreenAndNothingMoves() {
        let (box, zoom) = FullArt.box(on: CGSize(width: 412, height: 915), zoom: 1)
        XCTAssertEqual(box.height, 412, accuracy: 0.01)
        XCTAssertEqual(zoom, 1, accuracy: 0.0001)
        XCTAssertEqual(FullArt.pan(square, over: box.size, zoom: zoom, after: 5, hold: 38, speed: 16), CGRect(x: 0, y: 0, width: 412, height: 412))
        XCTAssertEqual(FullArt.panTime(square, over: box.size, zoom: zoom, hold: 38, speed: 16), 0)
    }

    func testPastTheTallestTheCoverIsScaledUpInsideTheArt() {
        let (box, zoom) = FullArt.box(on: CGSize(width: 412, height: 915), zoom: 2)
        XCTAssertEqual(box.height, 915 * 0.62, accuracy: 0.01)
        XCTAssertEqual(zoom, 824 / (915 * 0.62), accuracy: 0.0001)
        let there = FullArt.pan(square, over: box.size, zoom: zoom, after: 0, hold: 38, speed: 16)
        XCTAssertEqual(there.width, 824, accuracy: 0.5)
        XCTAssertEqual(there.minY, (box.height - there.height) / 2, accuracy: 0.01)
    }

    func testWithNoPanTheCoverSitsInTheMiddle() {
        XCTAssertEqual(panned(square, 5, speed: 0).minX, -65, accuracy: 0.01)
    }

    func testACoverIsHeldForAnEvenShareOfTheSong() {
        XCTAssertEqual(FullArt.hold(in: 30), 30)
        XCTAssertEqual(FullArt.hold(in: 100), 100 / 3, accuracy: 0.001)
        XCTAssertEqual(FullArt.hold(in: 0), 20)
    }

    func testTheSolidBlendIsTheFootOfTheCoverDarkened() {
        XCTAssertEqual(FullArt.solid([ARGB(0xFFFFFFFF), ARGB(0xFFFFFFFF)]), ARGB(0xFF9E9E9E))
        XCTAssertEqual(FullArt.solid([ARGB(0xFF640000), ARGB(0xFF000064)]), ARGB(0xFF1F001F))
        XCTAssertEqual(FullArt.solid([]), ARGB(0xFF000000))
        XCTAssertEqual(FullArt.between(CGRect(x: 0, y: 0, width: 10, height: 10), CGRect(x: 10, y: 20, width: 30, height: 50), 0.5), CGRect(x: 5, y: 10, width: 20, height: 30))
    }
}
