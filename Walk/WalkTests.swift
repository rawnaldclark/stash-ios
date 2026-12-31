import UIKit
import XCTest

/// Opens Stash's screens one after the other, as scripts/screenshots.sh does in a simulator, on whatever iPhone this runs on. Each is looked over by itself:
/// what seems wrong stands in the log behind LOOK, since a device cloud shows the log and hides the pictures. They are kept too, twelve to a sheet.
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
        let app = XCUIApplication()
        var isDark: Bool?, seen = 0, odd = 0, sheets = 0, waiting: [(name: String, picture: UIImage)] = []
        func keepSheet() {
            guard let data = Looks.sheet(waiting) else { return }
            sheets += 1
            let sheet = XCTAttachment(data: data, uniformTypeIdentifier: "public.jpeg")
            sheet.name = "sheet \(sheets)"
            sheet.lifetime = .keepAlways
            add(sheet)
            waiting = []
        }
        let all = try shots().enumerated().filter { $0.offset % 2 == half }.map(\.element)
        for shot in all.prefix(most) {
            guard Date() < end else { break }
            let dark = !shot.name.hasPrefix("light")
            if dark != isDark { XCUIDevice.shared.appearance = dark ? .dark : .light; isDark = dark }
            app.launchArguments = shot.arguments
            app.launch()
            Thread.sleep(forTimeInterval: shot.wait)
            XCTAssertEqual(app.state, .runningForeground, "Stash isn't running on \(shot.name)")
            let picture = XCUIScreen.main.screenshot().image
            waiting.append((shot.name, picture))
            if waiting.count == 12 { keepSheet() }
            let wrong = look(at: app, picture)
            if !wrong.isEmpty {
                odd += 1
                for w in wrong.prefix(6) { print("LOOK", shot.name, "|", w) }
                if wrong.count > 6 { print("LOOK", shot.name, "|", wrong.count - 6, "more") }
            }
            seen += 1
        }
        keepSheet()
        print("LOOK over:", odd, "of", seen, "screens have something to look at,", sheets, "sheets of pictures")
        print("TEST walked", seen, "of", all.count, "screens in", Int(Date().timeIntervalSince(began)), "seconds")
    }

    @MainActor private func look(at app: XCUIApplication, _ picture: UIImage) -> [String] {
        var wrong: [String] = []
        if Looks.isBlank(picture) { wrong.append("the picture is one colour") }
        let alerts = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts
        if alerts.count > 0 { wrong.append("iOS asks something over it: \(alerts.firstMatch.label)") }
        do { wrong += Looks.wrong(on: Piece(try app.snapshot()), size: app.frame.size) } catch { wrong.append("couldn't be read: \(error.localizedDescription)") }
        var clipped: [String] = []
        do {
            try app.performAccessibilityAudit(for: .textClipped) { issue in
                clipped.append("cut off: \(issue.element.map { "\"\($0.label.prefix(40))\"" } ?? "something") \(issue.compactDescription)")
                return true
            }
        } catch { wrong.append("couldn't be checked for words that are cut off: \(error.localizedDescription)") }
        return wrong + clipped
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
        XCTAssertNotNil(Looks.sheet([("one", plain), ("two", drawn)]))
    }
}
