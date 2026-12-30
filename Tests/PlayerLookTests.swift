import XCTest
@testable import Stash

@MainActor
final class PlayerLookTests: XCTestCase {
    func testTheLookIsKept() throws {
        let name = "look-\(UUID().uuidString)", defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let look = PlayerLook(defaults: defaults)
        XCTAssertTrue(look.isAmbient)
        XCTAssertEqual(look.glow, .soft)
        XCTAssertFalse(look.isCentered)
        look.isAmbient = false
        look.glow = .classic
        look.isCentered = true
        let again = PlayerLook(defaults: defaults)
        XCTAssertFalse(again.isAmbient)
        XCTAssertEqual(again.glow, .classic)
        XCTAssertTrue(again.isCentered)
        // It goes into a backup with the other settings.
        XCTAssertTrue(["playerAmbient", "playerGlow", "playerCentered"].allSatisfy(Backups.settings.contains))
    }
}
