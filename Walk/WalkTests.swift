import XCTest

/// Opens Stash's screens one after the other, as scripts/screenshots.sh does in a simulator, on whatever iPhone this runs on, and keeps a picture of each.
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
        var isDark: Bool?, seen = 0
        let all = try shots().enumerated().filter { $0.offset % 2 == half }.map(\.element)
        for shot in all.prefix(most) {
            guard Date() < end else { break }
            let dark = !shot.name.hasPrefix("light")
            if dark != isDark { XCUIDevice.shared.appearance = dark ? .dark : .light; isDark = dark }
            app.launchArguments = shot.arguments
            app.launch()
            Thread.sleep(forTimeInterval: shot.wait)
            XCTAssertEqual(app.state, .runningForeground, "Stash isn't running on \(shot.name)")
            let picture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            picture.name = shot.name
            picture.lifetime = .keepAlways
            add(picture)
            seen += 1
        }
        print("TEST walked", seen, "of", all.count, "screens in", Int(Date().timeIntervalSince(began)), "seconds")
    }
}
