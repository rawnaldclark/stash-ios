import StashKit
import SwiftUI
import XCTest
@testable import Stash

/// A song's words as the player shows them, with made-up sites.
@MainActor
final class LyricsPageTests: XCTestCase {
    private var folder: URL!
    private var defaults: UserDefaults!
    private let sites = Sites()

    /// What the sites have, by the song's title, and what they were asked.
    private actor Sites: LyricsGiver {
        var words: [String: Lyrics] = [:], better: [String: Lyrics] = [:], fails = false
        var asked: [String] = [], offsets: [Int] = []

        func set(_ title: String, _ lyrics: Lyrics?, better: Lyrics? = nil) { words[title] = lyrics; self.better[title] = better }
        func setFails(_ on: Bool) { fails = on }

        func kept(for track: Track) -> Lyrics? { nil }
        func find(_ track: Track, isWatched: Bool) throws -> Lyrics {
            asked.append(track.title + (isWatched ? "!" : ""))
            if fails { throw URLError(.notConnectedToInternet) }
            return words[track.title] ?? Lyrics()
        }
        func withWordTimes(_ track: Track, byHand: Bool) throws -> Lyrics? {
            if fails { throw URLError(.notConnectedToInternet) }
            return better[track.title]
        }
        func setOffset(_ ms: Int, of track: Track) { offsets.append(ms) }
    }

    private var output: (LyricsModel.Output, delay: Double)? = (.init(key: "speaker", name: "iPhone"), 0)

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defaults = UserDefaults(suiteName: "lyrics-tests")
        defaults.removePersistentDomain(forName: "lyrics-tests")
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    private func model(patience: Duration = .milliseconds(200)) -> LyricsModel {
        let sites = sites
        return LyricsModel(defaults: defaults, patience: patience, output: { [unowned self] in self.output }) { sites }
    }

    private func track(_ id: Int64, _ title: String) -> Track {
        var track = Track(title: title, artist: "Low", durationMs: 200_000, fileName: "")
        track.id = id
        return track
    }

    private func wait(_ seconds: Double = 5, for what: String, _ met: () async -> Bool) async throws {
        let end = Date().addingTimeInterval(seconds)
        while await !met() {
            guard Date() < end else { return XCTFail("Waited \(seconds) s for: \(what)") }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    private static let lines = Lyrics(lrc: "[00:00.00]one\n[00:02.00]two", source: "test")
    private static let words = Lyrics(ttml: #"<tt><body><div><p begin="0s" end="2s"><span begin="0s" end="1s">one</span> <span begin="1s" end="2s">two</span></p></div></body></tt>"#, source: "test")

    // MARK: When they are looked for

    func testASongThatIsSkippedIsNotAskedAboutUnlessThePlayerIsOpen() async throws {
        await sites.set("A", Self.lines)
        await sites.set("B", Lyrics(plain: "just words", source: "test"))
        let lyrics = model()
        lyrics.follow(track(1, "A"), isWatched: false, isOnScreen: true)
        lyrics.follow(track(2, "B"), isWatched: false, isOnScreen: true)
        try await wait(for: "B's words") { lyrics.text == "just words" }
        var asked = await sites.asked
        XCTAssertEqual(asked, ["B"], "A was gone before its time")

        // With nobody looking at Stash, nobody is asked.
        lyrics.follow(track(1, "A"), isWatched: false, isOnScreen: false)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(lyrics.state, .looking)
        lyrics.follow(track(1, "A"), isWatched: true, isOnScreen: true)
        try await wait(for: "A's words") { lyrics.isTimed }
        asked = await sites.asked
        XCTAssertEqual(asked, ["B", "A!"])
    }

    func testOpeningThePlayerEndsTheWait() async throws {
        await sites.set("A", Self.lines)
        let lyrics = model(patience: .seconds(600))
        lyrics.follow(track(1, "A"), isWatched: false, isOnScreen: true)
        try await Task.sleep(for: .milliseconds(50))
        lyrics.follow(track(1, "A"), isWatched: true, isOnScreen: true)
        try await wait(for: "the words") { lyrics.isTimed }
        // Closing it again asks nobody a second time.
        lyrics.follow(track(1, "A"), isWatched: false, isOnScreen: true)
        try await Task.sleep(for: .milliseconds(50))
        let asked = await sites.asked
        XCTAssertEqual(asked, ["A!"])
    }

    func testWhatCouldntBeLoadedIsTriedAgain() async throws {
        await sites.setFails(true)
        let lyrics = model()
        lyrics.follow(track(1, "A"), isWatched: true, isOnScreen: true)
        try await wait(for: "the failure") { lyrics.state == .failed }
        let said = { () async -> String? in await lyrics.getWordTimes() }
        let couldnt = await said()
        XCTAssertEqual(couldnt, "Couldn't reach the word-synced lyrics services.")
        await sites.setFails(false)
        lyrics.tryAgain()
        XCTAssertEqual(lyrics.state, .looking)
        try await wait(for: "the answer") { lyrics.state == .found(.none) }
        let none = await said()
        XCTAssertEqual(none, "No word-synced lyrics available for this song.")
        XCTAssertNil(lyrics.text)
    }

    func testLinesBecomeWordsWhenSomebodyHasThem() async throws {
        await sites.set("A", Self.lines, better: Self.words)
        let lyrics = model()
        lyrics.follow(track(1, "A"), isWatched: true, isOnScreen: true)
        try await wait(for: "a time for each word") { if case .words = lyrics.body { true } else { false } }
        XCTAssertEqual(lyrics.text, "one two")
    }

    func testADownloadsWordsAreFetchedToo() async throws {
        let lyrics = model()
        lyrics.fetch(track(3, "C"))
        lyrics.fetch(track(4, "D"))
        try await wait(for: "both songs") { await self.sites.asked == ["C", "D"] }
    }

    // MARK: Offsets

    func testTheSongsOffsetAndTheHeadphonesAddUp() async throws {
        await sites.set("A", Self.lines)
        output = (.init(key: "buds", name: "Studio buds"), 0.2)
        let lyrics = model()
        lyrics.follow(track(1, "A"), isWatched: true, isOnScreen: true)
        try await wait(for: "the words") { lyrics.isTimed }
        XCTAssertEqual(lyrics.clock(10), 9800, "the sound is on its way for a fifth of a second")
        lyrics.setOffset(500)
        lyrics.setOutputOffset(-200)
        XCTAssertEqual(lyrics.clock(10), 9500)
        XCTAssertEqual(lyrics.seek(to: 9500), 9.8, accuracy: 0.001)
        try await wait(for: "the offset to be kept") { await self.sites.offsets == [500] }

        // On this phone's own speaker the headphones' doesn't count, and it is back with them.
        output = (.init(key: "speaker", name: "iPhone"), 0)
        lyrics.routeChanged()
        XCTAssertEqual([lyrics.offset, lyrics.outputOffset], [500, 0])
        output = (.init(key: "buds", name: "Studio buds"), 0.2)
        XCTAssertEqual(model().outputOffset, -200)
        // The next song has its own.
        lyrics.follow(track(2, "B"), isWatched: true, isOnScreen: true)
        XCTAssertEqual(lyrics.offset, 0)
        lyrics.setOutputOffset(99_000)
        XCTAssertEqual(lyrics.outputOffset, 10_000)
    }

    func testWhatIsTypedAsAnOffset() {
        XCTAssertEqual(LyricsOffset.read(" 1,5 "), 1.5)
        XCTAssertEqual(LyricsOffset.read("−2"), -2)
        XCTAssertEqual(LyricsOffset.read("900"), 60)
        XCTAssertNil(LyricsOffset.read("late"))
        XCTAssertEqual(LyricsOffset.said(300), "+0.3 s")
        XCTAssertEqual(LyricsOffset.said(-12_000), "-12.0 s")
    }

    // MARK: On the page

    /// Forty lines, one every second, and a song of silence that is moved through them.
    func testThePageFollowsTheSong() async throws {
        let library = Library(folder: folder), player = Player(library: library), lyrics = model()
        var wav = Data("RIFF".utf8)
        func number(_ n: UInt32, _ bytes: Int = 4) { withUnsafeBytes(of: n.littleEndian) { wav.append(contentsOf: $0.prefix(bytes)) } }
        let count: UInt32 = 8000 * 2 * 40
        number(36 + count); wav.append(Data("WAVEfmt ".utf8)); number(16); number(1, 2); number(1, 2); number(8000); number(16_000); number(2, 2); number(16, 2)
        wav.append(Data("data".utf8)); number(count); wav.append(Data(count: Int(count)))
        let file = FileManager.default.temporaryDirectory.appending(path: "Low - Lines.wav")
        try wav.write(to: file)
        await library.add([file])
        await sites.set("Lines", Lyrics(lrc: (0..<40).map { String(format: "[00:%02d.00]", $0) + "la" }.joined(separator: "\n"), source: "test"))

        player.play(library.tracks)
        player.pause()
        player.seek(to: 10.5)
        lyrics.follow(player.current, isWatched: true, isOnScreen: true)
        try await wait(for: "the words") { lyrics.isTimed }

        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first), window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: LyricsPane().frame(width: 390, height: 500).stashTheme().environment(lyrics).environment(player).environment(library))
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        func list(in view: UIView) -> UIScrollView? { view as? UIScrollView ?? view.subviews.lazy.compactMap { list(in: $0) }.first }
        func top() -> Double { list(in: window).map { Double($0.contentOffset.y + $0.adjustedContentInset.top) } ?? -1 }
        /// Where the list has come to rest, and where it was on its way.
        func rest() async throws -> (at: Double, way: [Double]) {
            var way = [top()], still = 0
            for _ in 0..<300 where still < 25 {
                try await Task.sleep(for: .milliseconds(20))
                let now = top()
                if abs(now - way[way.count - 1]) < 0.5 { still += 1 } else { way.append(now); still = 0 }
            }
            return (top(), way)
        }
        try await wait(for: "the list to leave its start") { top() > 20 }
        let (tenth, way) = try await rest()
        // Every line is as high as the next, and the live one stands under the same anchor.
        let each = tenth / 10
        XCTAssertTrue((30...60).contains(each), "\(each) points a line: the list went \(way)")
        XCTAssertLessThan(way.count, 3, "it opens at the line, and doesn't run there: \(way)")
        for (seconds, row) in [(20.5, 20.0), (0.2, 0), (39.5, 39)] {
            player.seek(to: seconds)
            try await Task.sleep(for: .milliseconds(200))
            let (at, way) = try await rest()
            XCTAssertEqual(at, row * each, accuracy: 4, "line \(row), the last one too, gets to the same place: \(way)")
        }
        // While it plays, the list moves by itself.
        player.seek(to: 5.5)
        player.resume()
        try await wait(for: "the seventh line") { top() > 6.5 * each && top() < 12 * each }
        player.pause()
    }
}
