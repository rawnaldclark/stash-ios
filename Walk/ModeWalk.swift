import XCTest

/// Test only: to Offline and back by hand, filmed.
final class ModeWalk: XCTestCase {
    func testThereAndBack() {
        let app = XCUIApplication()
        app.launchArguments = ["-tab", "home", "-accounts", "YES", "-connected", "YES", "-pretend", "YES", "-online", "YES", "-onlineExplained", "YES", "-everything", "YES"]
        app.launch(); sleep(5)
        for to in ["Offline", "Online", "Offline"] {
            app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Online.' OR label BEGINSWITH 'Offline.'")).firstMatch.tap(); sleep(2)
            app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@ AND NOT label CONTAINS 'songs'", to)).firstMatch.tap(); sleep(3)
        }
    }
}
