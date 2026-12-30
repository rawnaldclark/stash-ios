import AVFoundation
import StashKit
import XCTest
@testable import Stash

/// A recap as it is told: its cards, the music under them, its pictures, and what can be done at the end.
@MainActor
final class RecapsTests: XCTestCase {
    private var folder: URL!
    private var defaults: UserDefaults!
    private var library: Library!
    private var listening: Listening!
    private var streams: Streams!
    private var player: Player!

    private struct NoSignIns: SignInStore {
        func read(_ name: String) -> Data? { nil }
        func save(_ data: Data, as name: String) {}
        func remove(_ name: String) {}
    }
    private lazy var sync = SyncModel(folder: folder, accounts: Accounts(store: NoSignIns(), isFresh: false) { _, _ in fatalError("nobody signs in here") }, defaults: defaults, client: { _ in nil })

    /// Six songs of 40 seconds without a sound in them, the first heard seven times this month, the next six times, and so on.
    override func setUp() async throws {
        folder = .temporaryDirectory.appending(path: UUID().uuidString)
        defaults = UserDefaults(suiteName: "recaps-tests")
        defaults.removePersistentDomain(forName: "recaps-tests")
        library = Library(folder: folder)
        let made = URL.temporaryDirectory.appending(path: UUID().uuidString), format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 8000, channels: 1))
        try FileManager.default.createDirectory(at: made, withIntermediateDirectories: true)
        var files: [URL] = []
        for n in 1...6 {
            let silence = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8000 * 40)), file = made.appending(path: "Artist \(n) - Song \(n).wav")
            silence.frameLength = silence.frameCapacity
            try AVAudioFile(forWriting: file, settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 8000, AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16]).write(from: silence)
            files.append(file)
        }
        await library.add(files)
        XCTAssertEqual(library.tracks.count, 6)
        library.message = nil
        listening = Listening(library: library, defaults: defaults)
        streams = Streams(source: nil, defaults: defaults, watchesNetwork: false)
        player = Player(library: library)
        let start = Date().addingTimeInterval(-40 * 200)
        for n in 1...6 {
            for time in 0..<(8 - n) {
                var listen = Listen(try song(n), length: 40, at: start.addingTimeInterval(Double(time * 6 + n) * 60))
                XCTAssertTrue(listen.sounded(39))
                XCTAssertNotNil(library.add(listen))
            }
        }
    }

    override func tearDown() async throws {
        player.pause()
        try? FileManager.default.removeItem(at: folder)
    }

    private func song(_ n: Int) throws -> Track { try XCTUnwrap(library.tracks.first { $0.title == "Song \(n)" }) }
    /// The year of the plays, which begin a few hours ago: on New Year's morning that is the one before.
    private var year: RecapPeriod { .year(Calendar.current.component(.year, from: Date().addingTimeInterval(-40 * 200))) }

    private func told() async throws -> RecapTeller {
        let teller = RecapTeller(year, listening, streams, player, defaults: defaults)
        await teller.read()
        // Around midnight on New Year's Eve the plays are in two years.
        let now = Calendar.current.dateComponents([.month, .day], from: Date())
        try XCTSkipIf(teller.story == nil && now.month == 1 && now.day == 1, "the plays are in two years")
        return teller
    }

    private func wait(for what: String, _ met: () -> Bool) async throws {
        var left = 10.0, last = ProcessInfo.processInfo.systemUptime
        while !met() {
            guard left > 0 else { return XCTFail("Waited 10 s for: \(what)") }
            try await Task.sleep(for: .milliseconds(10))
            let now = ProcessInfo.processInfo.systemUptime
            left -= min(now - last, 0.1)
            last = now
        }
    }
    private func card(_ name: String, _ teller: RecapTeller) throws -> Int { try XCTUnwrap(teller.story?.pages.firstIndex { $0.card.name == name }, name) }

    func testItGoesOnByItselfUntilAFingerHoldsIt() async throws {
        let teller = try await told()
        let names = teller.story?.pages.map(\.card.name)
        XCTAssertEqual(names?.prefix(5), ["intro", "time", "top artist", "top artists", "quiz"])
        XCTAssertEqual(names?.last, "summary")
        XCTAssertEqual(teller.tracks.first?.title, "Song 1")
        teller.pass(3)
        XCTAssertEqual(teller.past, 0.5, accuracy: 0.001)
        teller.isHeld = true
        teller.pass(30)
        XCTAssertEqual(teller.card, 0)
        teller.isHeld = false
        teller.pass(4)
        XCTAssertEqual(teller.card, 1)
        // The question waits. Then its answer is shown for a moment.
        teller.go(to: 4)
        teller.pass(60)
        XCTAssertEqual(teller.card, 4)
        teller.answer(.skipped)
        teller.pass(3)
        XCTAssertEqual(teller.card, 5)
        teller.goesOnItself = false
        teller.pass(60)
        XCTAssertEqual(teller.card, 5, "with VoiceOver no card goes away by itself")
        teller.end()
    }

    func testTooFewPlaysMakeNoStory() async throws {
        let teller = RecapTeller(.year(2019), listening, streams, player, defaults: defaults)
        await teller.read()
        XCTAssertNil(teller.story)
        XCTAssertTrue(teller.isRead)
        XCTAssertEqual(teller.title, "Your 2019")
    }

    func testItsMusicTakesTurnsWithWhatWasPlaying() async throws {
        player.play([try song(6)])
        XCTAssertTrue(player.isPlaying)
        let before = try LibraryStore(path: folder.appending(path: "library.db").path(percentEncoded: false)).plays(limit: 1000).count
        let teller = try await told(), music = teller.music
        XCTAssertFalse(player.isPlaying, "it pauses for the story")
        XCTAssertEqual(music.song?.title, "Song 5")
        try await wait(for: "the first card's song") { music.isSounding }
        teller.isHeld = true
        XCTAssertFalse(music.isSounding)
        teller.isHeld = false
        XCTAssertTrue(music.isSounding)
        // The question is silent, and what comes after it isn't.
        teller.go(to: try card("quiz", teller))
        XCTAssertFalse(music.isSounding)
        teller.go(to: try card("top song", teller))
        XCTAssertEqual(music.song?.title, "Song 1")
        try await wait(for: "the first song of all") { music.isSounding }
        teller.end()
        try await wait(for: "what was playing before") { self.player.isPlaying }
        XCTAssertFalse(music.isSounding)
        XCTAssertEqual(player.current?.title, "Song 6")
        XCTAssertEqual(try LibraryStore(path: folder.appending(path: "library.db").path(percentEncoded: false)).plays(limit: 1000).count, before, "a story is no listening")
    }

    func testWithoutItsMusicWhatPlaysGoesOn() async throws {
        player.play([try song(6)])
        let teller = try await told()
        teller.isMuted = true
        try await wait(for: "what was playing before") { self.player.isPlaying }
        teller.end()
        // Kept for the next one.
        let next = try await told()
        XCTAssertTrue(next.isMuted)
        XCTAssertFalse(next.music.isOn)
        XCTAssertTrue(player.isPlaying)
        next.isMuted = false
        XCTAssertFalse(player.isPlaying)
        XCTAssertTrue(next.music.isOn)
        next.end()
    }

    func testSomethingElseThatPlaysSilencesIt() async throws {
        let teller = try await told()
        teller.music.silence()
        teller.go(to: 1)
        XCTAssertNil(teller.music.song)
        player.play([try song(2)])
        teller.end()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(player.isPlaying)
        XCTAssertEqual(player.current?.title, "Song 2")
    }

    func testItsSongsBecomeAPlaylistOnce() async throws {
        let teller = try await told(), name = year.playlistName()
        await teller.save(to: sync)
        XCTAssertTrue(teller.isSaved)
        XCTAssertEqual(library.message, "Saved to your playlists")
        let playlist = try XCTUnwrap(sync.own.first { $0.name == name })
        var songs = await sync.songs(in: playlist.id)
        XCTAssertEqual(songs.map(\.song.title), (1...6).map { "Song \($0)" })
        // One is taken off. Saved again, it comes back at the end, and the others stay where they are.
        _ = await sync.take(songs[1], from: playlist)
        let again = try await told()
        await again.save(to: sync)
        XCTAssertEqual(library.message, "Updated your playlist")
        XCTAssertEqual(sync.own.filter { $0.name == name }.count, 1)
        songs = await sync.songs(in: playlist.id)
        XCTAssertEqual(songs.map(\.song.title), [1, 3, 4, 5, 6, 2].map { "Song \($0)" })
    }

    func testItsSongsPlay() async throws {
        player.play([try song(6)])
        let teller = try await told()
        XCTAssertTrue(teller.playTop(isOnline: false, on: player))
        XCTAssertEqual(player.queue.entries.map(\.track.title), (1...6).map { "Song \($0)" })
        XCTAssertTrue(player.isPlaying)
        XCTAssertFalse(teller.music.isOn)
    }

    func testEveryCardMakesAPicture() async throws {
        let teller = try await told(), story = try XCTUnwrap(teller.story)
        teller.end()
        for (n, page) in story.pages.enumerated() {
            let found = await RecapPicture.file(of: n, in: story, teller)
            let file = try XCTUnwrap(found, page.card.name), image = try XCTUnwrap(UIImage(contentsOfFile: file.path(percentEncoded: false)))
            XCTAssertEqual(file.lastPathComponent, "stash \(story.title) \(page.card.name).png")
            XCTAssertEqual([image.size.width * image.scale, image.size.height * image.scale], [1080, 1920], page.card.name)
            let attached = XCTAttachment(image: image)
            attached.name = page.card.name
            attached.lifetime = .keepAlways
            add(attached)
            try? FileManager.default.removeItem(at: file)
        }
    }

    // MARK: From Last.fm

    /// A page with thirty scrobbles in whatever is asked for: every second one of a song that is here too.
    private final class Page: @unchecked Sendable {
        private let lock = NSLock()
        private var gone = true
        var isGone: Bool {
            get { lock.withLock { gone } }
            set { lock.withLock { gone = newValue } }
        }
        func answer(_ request: URLRequest) throws -> (Data, HTTPURLResponse) {
            if isGone { throw URLError(.notConnectedToInternet) }
            let asked = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            func value(_ name: String) -> String { asked.first { $0.name == name }?.value ?? "" }
            let from = Int(value("from")) ?? 0
            let object: [String: Any] = switch value("method") {
            case "user.getInfo": ["user": ["registered": ["unixtime": "\(Int(Date().timeIntervalSince1970))"]]]
            case "user.getRecentTracks":
                ["recenttracks": ["track": (0..<30).map { n -> [String: Any] in
                    ["name": n % 2 == 0 ? "SONG 1" : "Elsewhere \(n % 3)", "artist": ["#text": n % 2 == 0 ? "Artist 1" : "Someone \(n % 3)"], "date": ["uts": "\(from + n * 7200)"]]
                }, "@attr": ["totalPages": "1", "total": "30"]] as [String: Any]]
            default: ["error": 6]
            }
            return (try JSONSerialization.data(withJSONObject: object), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
    }

    func testARecapFromLastFm() async throws {
        let page = Page(), kept = folder.appending(path: "lastfm"), month = Calendar.current.dateComponents([.year, .month], from: Calendar.current.date(byAdding: .month, value: -1, to: Date())!)
        let before = RecapPeriod.month(year: month.year!, month: month.month!)
        listening = Listening(library: library, defaults: defaults, history: Listening.history(of: library, keys: LastFmKeys(key: "k", secret: "s", server: "", version: "0")!, send: { try page.answer($0) }))
        let teller = RecapTeller(before, from: .lastFm, listening, streams, player, defaults: defaults)
        XCTAssertEqual(teller.title, "Your \(before.name()) on Last.fm")
        await teller.read()
        XCTAssertEqual(teller.trouble, .signedOut)
        var recaps = await listening.lastFmRecaps()
        XCTAssertEqual(recaps, [])
        listening.lastFm = { LastFm.Session(name: "ann", key: "x") }
        await teller.read()
        XCTAssertEqual(teller.trouble, .offline)
        XCTAssertNil(teller.step)
        page.isGone = false
        await teller.read()
        XCTAssertNil(teller.trouble)
        let story = try XCTUnwrap(teller.story)
        XCTAssertEqual(story.title, teller.title)
        XCTAssertFalse(story.source.hasEnd)
        // The song that is here sounds from here, the others are looked up when their card comes.
        XCTAssertEqual(teller.track(story.songs[0])?.id, try song(1).id)
        XCTAssertEqual(teller.track(story.songs[1])?.isHere, false)
        teller.go(to: try card("top song", teller))
        try await wait(for: "the first song of all") { teller.music.isSounding }
        teller.end()
        let picture = await RecapPicture.file(of: 0, in: story, teller), file = try XCTUnwrap(picture)
        XCTAssertEqual(file.lastPathComponent, "stash lastfm \(story.title) intro.png")
        try? FileManager.default.removeItem(at: file)

        recaps = await listening.lastFmRecaps()
        XCTAssertEqual(recaps.last?.plays, 30)
        XCTAssertTrue(FileManager.default.fileExists(atPath: kept.path(percentEncoded: false)))
        listening.forgetLastFm()
        try await wait(for: "what was read to be gone") { !FileManager.default.fileExists(atPath: kept.path(percentEncoded: false)) }
    }
}
