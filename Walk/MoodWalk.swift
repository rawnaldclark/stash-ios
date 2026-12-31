import XCTest

/// Test only: Home, Online, Library, Search, by tapping, as on the rented iPhone.
final class MoodWalk: XCTestCase {
    private func walk(_ how: String) {
        let app = XCUIApplication()
        app.launchArguments = ["-moodTry", how, "-moodFresh", "YES", "-online", "NO"]
        app.launch()
        func tap(_ x: Double, _ y: Double, _ wait: UInt32 = 1) { app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y)).tap(); sleep(wait) }
        sleep(3)
        tap(0.837, 0.098); tap(0.269, 0.817); tap(0.497, 0.601)
        tap(0.296, 0.921, 2)
        print("WALK \(how) search"); tap(0.497, 0.921, 12)
        print("WALK \(how) end")
        app.terminate()
    }
    func test1Now() { walk("now") }
    func test2B() { walk("B") }
    func test3C() { walk("C") }
    func test4D() { walk("D") }
}
