import XCTest

/// Test only: Search by its tab, with the fade between tabs made in several ways.
final class MoodWalk: XCTestCase {
    private func short(_ how: String) {
        let app = XCUIApplication()
        app.launchArguments = ["-moodTry", how, "-moodFresh", "YES", "-online", "YES"]
        app.launch(); sleep(2)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.497, dy: 0.921)).tap(); sleep(9)
    }
    func test1Now() { short("tap now") }
    func test2NoFade() { short("tap noanim") }
    func test3Scoped() { short("tap scoped") }
    func test4Still() { short("tap still") }
}
