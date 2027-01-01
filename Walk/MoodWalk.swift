import XCTest

/// Test only: Search by its tab. What its heading and its cards say after nine seconds, with one layer between the page and a card taken out at a time.
final class MoodWalk: XCTestCase {
    private func say(_ how: String) {
        let app = XCUIApplication()
        app.launchArguments = ["-moodTry", how, "-moodFresh", "YES", "-online", "YES"]
        app.launch(); sleep(2)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.497, dy: 0.921)).tap(); sleep(9)
        let all = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Moods ' OR label BEGINSWITH 'Chill' OR label BEGINSWITH 'Commute' OR label BEGINSWITH 'Party' OR label BEGINSWITH 'Sleep'"))
        var said: [String] = []
        for n in 0..<min(all.count, 14) { let l = all.element(boundBy: n).label; if !said.contains(l) { said.append(l) } }
        print("SAID \(how) :: \(said.joined(separator: " | "))")
    }
    func test1Now() { say("=now") }
    func test2Env() { say("=env") }
    func test3NoButton() { say("=nobutton") }
    func test4Bare() { say("=bare") }
    func test5Before() { say("=before") }
    func test6NoTask() { say("=notask") }
    func test7Later() { say("=later") }
    func test8Open() { say("=built") }
}
