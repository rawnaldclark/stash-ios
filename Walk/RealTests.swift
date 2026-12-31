import XCTest

/// Uses Stash the way a listener does on the first day, with the real services and no account: nothing of it is made up. Each step says in the log how it went,
/// behind REAL. A step that fails doesn't stop the ones after it. Environment: APP, the app to use when it isn't the one this was built with.
final class RealTests: XCTestCase {
    @MainActor private lazy var app = ProcessInfo.processInfo.environment["APP"].map { XCUIApplication(bundleIdentifier: $0) } ?? XCUIApplication()
    private var began = Date(), failed: [String] = [], pictures: [(name: String, jpeg: Data)] = []

    private struct Missing: Error { let what: String }

    @MainActor private func step(_ name: String, _ work: () throws -> String) {
        let start = Date()
        do {
            print("REAL ok   |", name, "|", try work(), "|", String(format: "%.1f s", Date().timeIntervalSince(start)))
        } catch {
            failed.append(name)
            print("REAL FAIL |", name, "|", (error as? Missing)?.what ?? "\(error)")
            names(name == "The player" ? 80 : 25)
        }
        if let jpeg = XCUIScreen.main.screenshot().image.jpegData(compressionQuality: 0.6) { pictures.append((name, jpeg)) }
        if app.state != .runningForeground {
            print("REAL Stash is gone after:", name)
            failed.append("Stash is gone after \(name)")
            app.launch()
        }
    }
    /// What can be read on the screen now.
    @MainActor private func names(_ most: Int) {
        guard let screen = try? Piece(app.snapshot()) else { return }
        for name in Looks.names(screen).prefix(most) { print("REAL      ", name.prefix(120)) }
    }
    /// The first thing of a kind whose name fits.
    @MainActor private func find(_ kind: XCUIElementQuery, _ rule: String, _ words: String..., within seconds: Double = 12) throws -> XCUIElement {
        let one = kind.matching(NSPredicate(format: rule, argumentArray: words)).firstMatch
        guard one.waitForExistence(timeout: seconds) else { throw Missing(what: "nothing on the screen fits: \(rule) \(words)") }
        return one
    }
    @MainActor private func tap(_ kind: XCUIElementQuery, _ rule: String, _ words: String..., within seconds: Double = 12) throws {
        let one = kind.matching(NSPredicate(format: rule, argumentArray: words)).firstMatch
        guard one.waitForExistence(timeout: seconds) else { throw Missing(what: "nothing to tap fits: \(rule) \(words)") }
        if one.isHittable { one.tap() } else { one.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap() }
    }
    @MainActor private func tab(_ name: String) throws { try tap(app.buttons, "label == %@", name) }
    /// Where the song is, as the player says it: "0:12 of 4:24".
    @MainActor private func place() throws -> String { try find(app.descendants(matching: .any), "label == 'Playback position'").value as? String ?? "" }
    private func seconds(_ place: String) -> Int {
        let parts = (place.components(separatedBy: " of ").first ?? "").split(separator: ":").compactMap { Int($0) }
        return parts.reduce(0) { $0 * 60 + $1 }
    }
    private func length(_ place: String) -> Int { place.components(separatedBy: " of ").last.map { seconds($0) } ?? 0 }
    @MainActor private var isPlayerOpen: Bool { app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Playback position'")).firstMatch.exists }
    /// A tap on the small player, left of its own buttons.
    @MainActor private func openThePlayer() throws {
        let button = try find(app.buttons, "label == 'Pause' OR label == 'Play'").frame
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 100, dy: button.midY)).tap()
        _ = try place()
    }

    /// Only to find out what takes long on Home while a song plays: every touch and look by itself, with the card and without it.
    @MainActor func testHomeByTheClock() throws {
        continueAfterFailure = true
        func timed<T>(_ name: String, _ work: () throws -> T) rethrows -> T {
            let start = Date(), out = try work()
            print("REAL clock |", name, "|", String(format: "%.1f s", Date().timeIntervalSince(start)), "| at", start.formatted(.iso8601))
            return out
        }
        func home(_ when: String) throws {
            try timed("\(when): taps Home") { try tab("Home") }
            let ask = app.buttons.matching(NSPredicate(format: "label == 'Not now'")).firstMatch
            let isThere = timed("\(when): looks for the card") { ask.waitForExistence(timeout: 4) }
            print("REAL clock | the card is", isThere ? "there" : "not there")
            _ = timed("\(when): reads the whole screen") { try? app.snapshot() }
            if isThere { print("REAL clock | can be tapped:", timed("\(when): asks whether it can be tapped") { ask.isHittable }, ask.frame) }
            timed("\(when): swipes up") { app.swipeUp(velocity: .slow) }
            timed("\(when): swipes down") { app.swipeDown(velocity: .slow) }
            if when == "with the card", isThere {
                for _ in 0..<4 where !ask.isHittable { timed("swipes up to it") { app.swipeUp(velocity: .slow) } }
                timed("taps Not now") { ask.tap() }
            }
            try timed("\(when): taps Search") { try tab("Search") }
        }
        app.launch()
        try tap(app.buttons, "label BEGINSWITH 'Offline. '", within: 30)
        try tap(app.buttons, "label BEGINSWITH 'Online'")
        try tap(app.buttons, "label == 'Got it'")
        try tab("Search")
        try home("before any song")
        let field = try find(app.textFields, "placeholderValue BEGINSWITH 'Songs, artists'")
        field.tap()
        field.typeText("radiohead karma police\n")
        try tap(app.buttons, "label CONTAINS[c] 'Karma Police' AND label CONTAINS[c] 'Radiohead' AND NOT label BEGINSWITH 'Download'", within: 25)
        let pause = try find(app.buttons, "label == 'Pause'", within: 40)
        while (pause.value as? String) == "Loading" { Thread.sleep(forTimeInterval: 0.5) }
        let start = Date()
        print("REAL clock | sound at", start.formatted(.iso8601))
        try home("with the card")
        try home("without it")
        try openThePlayer()
        print("REAL clock | the song is at", try place(), "after", Int(Date().timeIntervalSince(start)), "s")
    }

    @MainActor func testTheFirstDay() throws {
        continueAfterFailure = true
        let quiet = addUIInterruptionMonitor(withDescription: "iOS asks something") { alert in
            print("REAL iOS asks:", alert.label.prefix(120))
            let no = alert.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'Allow' AND label CONTAINS[c] 'Don'")).firstMatch
            (no.exists ? no : alert.buttons.firstMatch).tap()
            return true
        }
        defer { removeUIInterruptionMonitor(quiet) }
        app.launch()
        step("Opens on Home") {
            _ = try find(app.buttons, "label == 'Home'", within: 30)
            _ = try find(app.buttons, "label BEGINSWITH 'Offline. '")
            if app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] 'Community'")).firstMatch.exists { throw Missing(what: "Home speaks of Community before a song was played") }
            return "Offline at first, and nothing about Community yet"
        }
        step("Goes Online") {
            try tap(app.buttons, "label BEGINSWITH 'Offline. '")
            try tap(app.buttons, "label BEGINSWITH 'Online'")
            try tap(app.buttons, "label == 'Got it'")
            _ = try find(app.buttons, "label BEGINSWITH 'Online. '")
            return "and says what that means, once"
        }
        step("Search has moods") {
            try tab("Search")
            _ = try find(app.buttons, "label == 'Chill'", within: 20)
            return "Chill is there"
        }
        step("A mood's page") {
            try tap(app.buttons, "label == 'Chill'")
            Thread.sleep(forTimeInterval: 6)
            let cards = app.buttons.count
            guard cards > 10 else { throw Missing(what: "only \(cards) things to tap") }
            try tap(app.buttons, "label == 'Back'")
            return "\(cards) things to tap"
        }
        step("Finds a song") {
            let field = try find(app.textFields, "placeholderValue BEGINSWITH 'Songs, artists'")
            field.tap()
            field.typeText("radiohead karma police\n")
            _ = try find(app.buttons, "label CONTAINS[c] 'Karma Police' AND label CONTAINS[c] 'Radiohead' AND NOT label BEGINSWITH 'Download'", within: 25)
            return "Karma Police by Radiohead"
        }
        step("Plays it") {
            try tap(app.buttons, "label CONTAINS[c] 'Karma Police' AND label CONTAINS[c] 'Radiohead' AND NOT label BEGINSWITH 'Download'")
            let start = Date()
            // The small player says so once there is sound.
            let pause = try find(app.buttons, "label == 'Pause'", within: 40), after = Date().timeIntervalSince(start)
            let end = Date().addingTimeInterval(40)
            while (pause.value as? String) == "Loading", Date() < end { Thread.sleep(forTimeInterval: 0.5) }
            guard (pause.value as? String) != "Loading" else { throw Missing(what: "still loading after 40 s") }
            return String(format: "the button changed after %.0f s, sound after %.0f s", after, Date().timeIntervalSince(start))
        }
        step("Home asks about Community, once a song was played") {
            // Home was there before the song, behind the tab that is open: it has to notice that it is in front again.
            defer { try? tab("Search") }
            try tab("Home")
            let ask = app.buttons.matching(NSPredicate(format: "label == 'Not now'")).firstMatch
            // On a small iPhone it can begin below the edge, where the list hasn't made it yet.
            for _ in 0..<4 where !(ask.waitForExistence(timeout: 4) && ask.isHittable) { app.swipeUp(velocity: .slow) }
            guard ask.exists else { throw Missing(what: "no card about it") }
            guard app.buttons["Turn on"].exists else { throw Missing(what: "no way to turn it on") }
            // Its other button would ask Stash's own server, which this walk leaves alone.
            ask.tap()
            Thread.sleep(forTimeInterval: 2)
            guard !ask.exists else { throw Missing(what: "it stays after Not now") }
            return "the card came, and went with Not now"
        }
        step("The player") {
            // The small player: the song's name, above the tabs.
            try openThePlayer()
            let one = try place()
            Thread.sleep(forTimeInterval: 6)
            let two = try place()
            guard seconds(two) > seconds(one) else { throw Missing(what: "the song stands still: \(one), then \(two)") }
            return "the song goes on: \(one), then \(two)"
        }
        step("Skips ahead in the song") {
            let bar = try find(app.descendants(matching: .any), "label == 'Playback position'")
            bar.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            Thread.sleep(forTimeInterval: 8)
            let now = try place()
            guard seconds(now) > length(now) * 2 / 5 else { throw Missing(what: "it is at \(now)") }
            Thread.sleep(forTimeInterval: 4)
            let later = try place()
            guard seconds(later) > seconds(now) else { throw Missing(what: "stands still after it: \(now), then \(later)") }
            return "\(now), then \(later)"
        }
        step("Every button of the player has a name") {
            var missing: [String] = []
            for name in ["Close", "More options", "Previous", "Pause", "Next", "Shuffle", "Repeat"] where !app.buttons[name].exists { missing.append(name) }
            guard missing.isEmpty else { throw Missing(what: "not there: \(missing.joined(separator: ", "))") }
            return "all there"
        }
        step("Lyrics") {
            if let open = try? find(app.buttons, "label CONTAINS[c] 'lyrics'", within: 6) { open.tap() } else {
                try tap(app.buttons, "label BEGINSWITH 'More options'"); try tap(app.buttons, "label == 'Lyrics'")
            }
            _ = try find(app.descendants(matching: .any), "label CONTAINS[c] 'karma police'", within: 20)
            Thread.sleep(forTimeInterval: 4)
            let lines = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] 'arrest this'")).count
            try tap(app.buttons, "label == 'Back to the cover'")
            guard lines > 0 else { throw Missing(what: "no words of the song") }
            return "its words are there"
        }
        step("Starts a radio") {
            // Where the queue ended, Autoplay radio has already begun one by itself.
            let radio = try find(app.buttons, "label IN {'Start radio', 'Stop radio', 'Tuning radio'}")
            for _ in 0..<40 where radio.exists && radio.label == "Tuning radio" { Thread.sleep(forTimeInterval: 0.5) }
            let onAir = try find(app.buttons, "label IN {'Start radio', 'Stop radio'}", within: 20)
            let wasOn = onAir.label == "Stop radio"
            if wasOn {
                onAir.tap()
                _ = try find(app.buttons, "label == 'Start radio'")
            }
            try tap(app.buttons, "label == 'Start radio'")
            // The sheet looks for what it opens with, and has a button of the same name.
            Thread.sleep(forTimeInterval: 14)
            let starts = app.buttons.matching(NSPredicate(format: "label == 'Start radio'")).allElementsBoundByIndex.filter { $0.isHittable }
            guard let go = starts.max(by: { $0.frame.width < $1.frame.width }) else { throw Missing(what: "no way to start it") }
            go.tap()
            _ = try find(app.buttons, "label == 'Stop radio'", within: 40)
            try tap(app.buttons, "label == 'Up next' OR label == 'Queue'")
            Thread.sleep(forTimeInterval: 2)
            let next = app.buttons.count
            _ = try? tap(app.buttons, "label == 'Close'", within: 3)
            guard next > 8 else { throw Missing(what: "only \(next) things in the queue's page") }
            return "\(wasOn ? "one was on by itself, and stopped; " : "")\(next) things to tap in the queue"
        }
        step("The artist's page") {
            if !isPlayerOpen { try openThePlayer() }
            try tap(app.buttons, "label BEGINSWITH 'More options'")
            try tap(app.buttons, "label CONTAINS[c] 'View Artist'")
            _ = try find(app.staticTexts, "label CONTAINS[c] 'albums' OR label CONTAINS[c] 'popular' OR label CONTAINS[c] 'top songs' OR label CONTAINS[c] 'singles'", within: 20)
            return "opens"
        }
        // From here on from a new start: what was opened last is out of the way, and it shows that Stash comes back as it was.
        app.terminate()
        app.launch()
        step("Opens again as it was") {
            _ = try find(app.buttons, "label BEGINSWITH 'Online. '", within: 20)
            return "Online still"
        }
        step("Adds a playlist from a link") {
            try tab("Library")
            try tap(app.buttons, "label == 'Add to library'")
            try tap(app.buttons, "label == 'Add from a link'")
            let field = try find(app.textFields, "placeholderValue == 'Paste a link'")
            field.tap()
            field.typeText("https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M")
            try tap(app.buttons, "label == 'Open'")
            _ = try find(app.staticTexts, "label CONTAINS[c] 'Top Hits'", within: 25)
            // On a small iPhone the button is behind the small player until one scrolls.
            app.swipeUp(velocity: .slow)
            let adds = app.buttons.matching(NSPredicate(format: "label == 'Add to library'")).allElementsBoundByIndex.filter { $0.isHittable }
            guard let add = adds.max(by: { $0.frame.width < $1.frame.width }) else { throw Missing(what: "no button to add it") }
            add.tap()
            _ = try find(app.descendants(matching: .any), "label CONTAINS[c] 'in your library' OR label CONTAINS[c] 'added'", within: 25)
            return "Today's Top Hits from Spotify"
        }
        let book = Looks.book(pictures), file = XCTAttachment(data: book, uniformTypeIdentifier: "com.adobe.pdf")
        file.name = "with the real services.pdf"
        file.lifetime = .keepAlways
        add(file)
        print("REAL over:", failed.isEmpty ? "every step went well" : "\(failed.count) failed: \(failed.joined(separator: "; "))", "in", Int(Date().timeIntervalSince(began)), "seconds")
        XCTAssertEqual(failed, [])
    }
}
