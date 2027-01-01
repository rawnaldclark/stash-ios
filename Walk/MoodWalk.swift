import XCTest

/// Test only: a new Stash, a tap on Search, and nothing else touched.
final class MoodWalk: XCTestCase {
    private func search() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-online", "YES"]
        app.launch(); sleep(2)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.497, dy: 0.921)).tap()
        return app
    }
    private func picture(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot(), quality: .medium); a.name = name; a.lifetime = .keepAlways; add(a)
    }
    func test1Waits() {
        let app = search()
        for s in [2, 4, 7, 10] { sleep(s == 2 ? 2 : s == 4 ? 2 : 3); picture("waits-\(s)s") }
        app.swipeUp(); sleep(6); picture("waits-further-down")
    }
    func test2DownAndBack() {
        let app = search(); sleep(1)
        app.swipeUp(velocity: .fast); app.swipeUp(velocity: .fast); app.swipeDown(velocity: .fast); app.swipeDown(velocity: .fast); app.swipeDown(velocity: .fast)
        sleep(7); picture("back-7s")
        app.swipeUp(velocity: .fast); app.swipeUp(velocity: .fast); sleep(7); picture("back-bottom")
    }
}
