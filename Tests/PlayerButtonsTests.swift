@testable import Stash
import StashKit
import XCTest

@MainActor
final class PlayerButtonsTests: XCTestCase {
    func testWhatIsPinnedIsKept() throws {
        let name = UUID().uuidString, defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let buttons = PlayerButtons(defaults: defaults)
        XCTAssertEqual(buttons.pins, [.radio, .queue])
        XCTAssertEqual(buttons.title, .sleep)
        for action in [PlayerAction.lyrics, .save, .share] { XCTAssertTrue(buttons.toggle(action)) }
        XCTAssertFalse(buttons.toggle(.speed), "the bar is full")
        XCTAssertTrue(buttons.toggle(.radio))
        buttons.title = .action(.speed)
        let again = PlayerButtons(defaults: defaults)
        XCTAssertEqual(again.pins, [.lyrics, .queue, .save, .share])
        XCTAssertEqual(again.title, .action(.speed))
        again.reset()
        again.title = .nothing
        buttons.read()
        XCTAssertEqual(buttons.pins, PlayerAction.usualPins)
        XCTAssertEqual(buttons.title, .nothing)
    }

    func testAnEmptyBarIsKeptToo() throws {
        let name = UUID().uuidString, defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let buttons = PlayerButtons(defaults: defaults)
        buttons.toggle(.radio)
        buttons.toggle(.queue)
        XCTAssertEqual(PlayerButtons(defaults: defaults).pins, [])
    }

    /// A name that iOS has no picture for would leave a button empty.
    func testEveryButtonHasAPicture() {
        for icon in PlayerAction.allCases.map(\.icon) + TitleButton.all.map(\.icon) + ["checkmark.circle", "pin", "pin.fill"] { XCTAssertNotNil(UIImage(systemName: icon), icon) }
    }
}
