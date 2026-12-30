import XCTest
@testable import StashKit

final class PaletteTests: XCTestCase {
    func testChannels() {
        let c = ARGB(0x24FF8000)
        XCTAssertEqual(c.alpha, 36.0 / 255, accuracy: 1e-9)
        XCTAssertEqual([c.red, c.green, c.blue], [1, 128.0 / 255, 0])
    }

    func testContrastOfBlackOnWhiteIs21() {
        XCTAssertEqual(ARGB(0xFF000000).contrast(with: ARGB(0xFFFFFFFF)), 21, accuracy: 1e-9)
    }

    /// Android's rules R1, R2 and R4 (AccentRoles.kt), on every ground text can sit on.
    func testTextAndAccentReadOnEveryGround() {
        for p in [Palette.dark, .black, .light] {
            for ground in [p.background, p.surface, p.elevated] {
                XCTAssertGreaterThanOrEqual(p.text.contrast(with: ground), 7)
                XCTAssertGreaterThanOrEqual(p.textSecondary.contrast(with: ground), 4.5)
                XCTAssertGreaterThanOrEqual(p.accent.contrast(with: ground), 3)
            }
            XCTAssertGreaterThanOrEqual(p.onAccent.contrast(with: p.accent), 4.5)
        }
    }
}
