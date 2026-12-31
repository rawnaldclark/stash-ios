import XCTest

/// Test only: ways to Search, and parts of its cards taken out one at a time.
final class MoodWalk: XCTestCase {
    private func start(_ how: String, _ more: [String]) -> (Double, Double, UInt32) -> Void {
        let app = XCUIApplication()
        app.launchArguments = ["-moodTry", how, "-moodFresh", "YES"] + more
        app.launch(); sleep(2)
        return { x, y, wait in app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y)).tap(); sleep(wait) }
    }
    private func short(_ how: String) { let tap = start(how, ["-online", "YES"]); tap(0.497, 0.921, 9) }
    func test1Robot1stTab() { _ = start("robot1st", ["-online", "YES", "-firstTab", "search"]); sleep(9) }
    func test2Plain() { short("tap") }
    func test3Red() { short("tap-red") }
    func test4Grid() { short("tap-grid") }
    func test5Style() { short("tap-style") }
    func test6Id() { short("tap-id") }
    func test7Flat() { short("tap-flat") }
    func test8Own() { let _ = start("robot-own", ["-online", "YES", "-thenTab", "search"]); sleep(12) }
}
