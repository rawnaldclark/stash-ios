import UIKit
import XCTest

/// Opens Stash's screens one after the other, as scripts/screenshots.sh does in a simulator, on whatever iPhone this runs on. Each is looked over by itself:
/// what seems wrong stands in the log behind LOOK, since a device cloud shows the log and hides the pictures. They are kept too, all in one file.
final class WalkTests: XCTestCase {
    private struct Shot { let name: String, wait: Double, arguments: [String] }

    /// The lines of screenshots.sh that open a screen.
    private func shots() throws -> [Shot] {
        let list = try String(contentsOf: XCTUnwrap(Bundle(for: Self.self).url(forResource: "screenshots", withExtension: "sh")), encoding: .utf8)
        return list.split(separator: "\n").filter { $0.hasPrefix("shot ") }.compactMap { line in
            // Words with a space in them stand between quotes.
            var words = [""], isQuoted = false
            for c in line {
                if c == "'" || c == "\"" { isQuoted.toggle() } else if c == " ", !isQuoted { words.append("") } else { words[words.count - 1].append(c) }
            }
            words.removeAll { $0.isEmpty }
            guard words.count > 2, let wait = Double(words[2]) else { return nil }
            return Shot(name: words[1], wait: wait, arguments: Array(words.dropFirst(3)))
        }
    }

    /// Every other screen: all of them take longer than a device is lent for, and both halves have something of everything.
    @MainActor func testOneHalf() throws { try walk(0) }
    @MainActor func testTheOtherHalf() throws { try walk(1) }

    @MainActor private func walk(_ half: Int) throws {
        continueAfterFailure = true
        let began = Date(), environment = ProcessInfo.processInfo.environment
        // A device in the cloud is lent for 45 minutes at most.
        let end = began.addingTimeInterval(60 * (environment["MINUTES"].flatMap(Double.init) ?? 38)), most = environment["SHOTS"].flatMap(Int.init) ?? .max
        let app = environment["APP"].map { XCUIApplication(bundleIdentifier: $0) } ?? XCUIApplication()
        var isDark: Bool?, seen = 0, odd = 0, pictures: [(name: String, jpeg: Data)] = []
        let all = try shots().enumerated().filter { $0.offset % 2 == half }.map(\.element).filter { shot in environment["SCREENS"].map { $0.isEmpty || shot.name.contains($0) } ?? true }
        let again = environment["AGAIN"].flatMap(Int.init) ?? 1
        for shot in Array(repeating: all.prefix(most), count: again).joined() {
            guard Date() < end else { break }
            let dark = !shot.name.hasPrefix("light")
            if dark != isDark { XCUIDevice.shared.appearance = dark ? .dark : .light; isDark = dark }
            // As in screenshots.sh: with the parts that wait for their first try, but for the last screens, which are Stash as people get it.
            app.launchArguments = ["-everything", shot.name.contains("-released-") ? "NO" : "YES"] + shot.arguments
            app.launch()
            Thread.sleep(forTimeInterval: shot.wait)
            XCTAssertEqual(app.state, .runningForeground, "Stash isn't running on \(shot.name)")
            let picture = XCUIScreen.main.screenshot().image
            if let jpeg = picture.jpegData(compressionQuality: 0.6) { pictures.append((shot.name, jpeg)) }
            let wrong = look(at: app, picture)
            if !wrong.isEmpty {
                odd += 1
                for w in wrong.prefix(6) { print("LOOK", shot.name, "|", w) }
                if wrong.count > 6 { print("LOOK", shot.name, "|", wrong.count - 6, "more") }
            }
            seen += 1
        }
        let book = Looks.book(pictures), file = XCTAttachment(data: book, uniformTypeIdentifier: "com.adobe.pdf")
        file.name = "every screen.pdf"
        file.lifetime = .keepAlways
        add(file)
        print("LOOK over:", odd, "of", seen, "screens have something to look at. All", pictures.count, "pictures are in one PDF of", book.count, "bytes")
        print("TEST walked", seen, "of", all.count, "screens in", Int(Date().timeIntervalSince(began)), "seconds")
    }

    @MainActor private func look(at app: XCUIApplication, _ picture: UIImage) -> [String] {
        var wrong: [String] = []
        if Looks.isBlank(picture) { wrong.append("the picture is one colour") }
        let alerts = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts
        if alerts.count > 0 { wrong.append("iOS asks something over it: \(alerts.firstMatch.label)") }
        do {
            let screen = Piece(try app.snapshot()), size = XCUIApplication(bundleIdentifier: "com.apple.springboard").frame.size
            let found = Looks.wrong(on: screen, size: size)
            wrong += found
            if ProcessInfo.processInfo.environment["TREE"] != nil || found.contains(where: { $0.hasPrefix("almost") }) {
                print("NAMES on", size, "and the app on", app.frame)
                for name in Looks.names(screen).prefix(60) { print("NAMES", name) }
            }
        } catch { wrong.append("couldn't be read: \(error.localizedDescription)") }
        return wrong
    }

    /// Whether the tabs behind the open one can be reached by VoiceOver, for each way to keep them from it.
    @MainActor func testTheTabsBehind() {
        let app = XCUIApplication()
        for way in 0...3 {
            app.launchArguments = ["-behind", "\(way)", "-tab", "home"]
            app.launch()
            let home = app.buttons["Get started"], settings = app.buttons["About & Help"].firstMatch
            print("BEHIND way", way, "| on Home: its button", home.waitForExistence(timeout: 10))
            for name in ["Library", "Settings", "Home", "Library"] {
                app.buttons[name].firstMatch.tap()
                Thread.sleep(forTimeInterval: 2)
                let tree = (try? Looks.names(Piece(app.snapshot()))) ?? []
                print("BEHIND way", way, "| on", name, "| Home's button in the tree:", tree.contains { $0.contains("Get started") }, "exists:", home.exists,
                      "| Settings' rows in the tree:", tree.contains { $0.contains("About & Help") }, "exists:", settings.exists, "| names in all:", tree.count)
            }
        }
    }

    /// The checks themselves, on screens that are wrong on purpose and on ones that aren't.
    @MainActor func testTheChecks() {
        let size = CGSize(width: 375, height: 667)
        func wrong(_ pieces: [Piece]) -> [String] {
            Looks.wrong(on: Piece(inside: [Piece(.text, "Home", CGRect(x: 16, y: 60, width: 60, height: 24)), Piece(.button, "Settings", CGRect(x: 320, y: 60, width: 40, height: 40))] + pieces), size: size)
        }
        XCTAssertEqual(wrong([]), [])
        XCTAssertEqual(Looks.wrong(on: Piece(), size: size).count, 1, "an empty screen")
        let wide = Piece(.text, "A title that is too long", CGRect(x: 100, y: 200, width: 300, height: 20))
        XCTAssertEqual(wrong([wide]).count, 1, "over the edge")
        XCTAssertEqual(wrong([Piece(.scroller, "", CGRect(x: 0, y: 180, width: 375, height: 667), inside: [wide])]).count, 1, "over the edge of a page that scrolls")
        XCTAssertEqual(wrong([Piece(.scroller, "", CGRect(x: 0, y: 180, width: 375, height: 200), inside: [wide])]), [], "a row that goes sideways")
        XCTAssertEqual(wrong([Piece(.text, "Squeezed", CGRect(x: 100, y: 200, width: 9, height: 200))]).count, 1)
        XCTAssertEqual(wrong([Piece(.text, "Optional(3) songs", CGRect(x: 100, y: 200, width: 90, height: 20))]).count, 1)
        let one = Piece(.button, "Play", CGRect(x: 100, y: 300, width: 80, height: 40)), other = Piece(.button, "Shuffle", CGRect(x: 120, y: 310, width: 80, height: 40))
        XCTAssertEqual(wrong([one, other]).count, 1, "on each other")
        XCTAssertEqual(wrong([Piece(.scroller, "", CGRect(x: 0, y: 100, width: 375, height: 567), inside: [one]), other]), [], "a bar over a list")
        XCTAssertEqual(wrong([Piece(.button, "Row", CGRect(x: 90, y: 290, width: 200, height: 60), inside: [one])]), [], "a button in a row that can be tapped")
        let plain = UIGraphicsImageRenderer(size: size).image { UIColor.black.setFill(); $0.fill(CGRect(origin: .zero, size: size)) }
        let drawn = UIGraphicsImageRenderer(size: size).image { UIColor.black.setFill(); $0.fill(CGRect(origin: .zero, size: size)); UIColor.white.setFill(); $0.fill(CGRect(x: 40, y: 300, width: 200, height: 60)) }
        XCTAssertTrue(Looks.isBlank(plain))
        XCTAssertFalse(Looks.isBlank(drawn))
        XCTAssertGreaterThan(Looks.book([("one", plain.jpegData(compressionQuality: 0.6)!), ("two", drawn.jpegData(compressionQuality: 0.6)!)]).count, 1000)
    }
}
