import StashKit
import XCTest
@testable import Stash

/// Your listening, History and clearing it, with songs on this phone and plays made up for them.
@MainActor
final class ListeningTests: XCTestCase {
    private var folder: URL!
    private var library: Library!
    private var listening: Listening!
    private var defaults: UserDefaults!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defaults = UserDefaults(suiteName: "listening-tests")!
        defaults.removePersistentDomain(forName: "listening-tests")
        library = Library(folder: folder)
        await library.add(try ["tagged.flac", "tagged.mp3", "tagged.m4a"].map { try XCTUnwrap(Bundle(for: Self.self).url(forResource: $0, withExtension: nil), $0) })
        XCTAssertEqual(library.tracks.count, 3)
        library.message = nil
        listening = Listening(library: library, defaults: defaults)
        library.keepsPlays = { [listening] in listening?.isPaused == false }
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    private var calendar: Calendar { .current }

    /// [track] is heard for a minute, so many days ago at noon and [n] minutes.
    @discardableResult
    private func play(_ track: Track, _ daysAgo: Int, _ n: Int = 0) -> Int64? {
        var listen = Listen(track, length: 100, at: calendar.noon(of: listening.today - daysAgo).addingTimeInterval(Double(n) * 60))
        XCTAssertTrue(listen.sounded(60))
        return library.add(listen)
    }

    func testHomeHasWhatWasHeardLast() async throws {
        await listening.load()
        XCTAssertNil(listening.glance, "nothing there before the first play")
        let songs = library.tracks
        for (track, day) in [(songs[0], 9), (songs[1], 2), (songs[0], 1), (songs[2], 1), (songs[2], 0)] { play(track, day) }
        await listening.load()
        XCTAssertEqual(Set(listening.recent.map(\.id)), Set(songs.map(\.id)))
        XCTAssertEqual(listening.recent.first?.id, songs[2].id)
        XCTAssertEqual(listening.recent.last?.id, songs[1].id)
        let glance = try XCTUnwrap(listening.glance)
        XCTAssertEqual([glance.plays, glance.today, glance.streak, glance.ms], [4, 1, 3, 240_000])
        XCTAssertNotNil(listening.top)
    }

    func testPausedNothingIsKept() async throws {
        listening.isPaused = true
        XCTAssertNil(play(library.tracks[0], 0))
        XCTAssertTrue(Listening(library: library, defaults: defaults).isPaused, "still paused after a restart")
        listening.isPaused = false
        XCTAssertNotNil(play(library.tracks[0], 0))
        let counts = await listening.dayCounts()
        XCTAssertEqual(counts?.map(\.plays), [1])
        XCTAssertEqual(library.tracks.map(\.playCount).reduce(0, +), 1)
    }

    func testClearingSomeDaysAndThenAll() async throws {
        let a = library.tracks[0], b = library.tracks[1]
        for day in 0..<5 { play(a, day); play(b, day, 5) }
        func count(_ track: Track) -> Int? { library.tracks.first { $0.id == track.id }?.playCount }
        XCTAssertEqual([count(a), count(b)], [5, 5])
        let before = listening.changes, today = listening.today
        await listening.clear(today - 2...today - 1)
        XCTAssertEqual(library.message, "Cleared 4 plays")
        XCTAssertEqual([count(a), count(b)], [3, 3], "Most played forgets them too")
        XCTAssertGreaterThan(listening.changes, before, "a page that is open reads again")
        await listening.clear(today - 2...today - 1)
        XCTAssertEqual(library.message, "Nothing to clear")
        await listening.clear(nil)
        XCTAssertEqual(library.message, "Cleared 6 plays")
        XCTAssertEqual([count(a), count(b)], [0, 0])
        await listening.load()
        XCTAssertNil(listening.glance)
        XCTAssertEqual(library.tracks.count, 3, "the songs stay")
    }

    func testASongThatOnlyStreamedForgetsToo() async throws {
        let song = try XCTUnwrap(library.file([RemoteTrack(id: "pretend0001", title: "Stream", artists: ["Someone"], album: "", artURL: nil, durationMs: 100_000)]).first)
        library.show(streams: [song])
        play(song, 0)
        XCTAssertEqual(library.streams.first?.playCount, 1)
        await listening.clear(nil)
        XCTAssertEqual(library.streams.first?.playCount, 0)
    }

    func testHistoryGrowsPageByPageAndJumps() async throws {
        let songs = library.tracks
        // 3 a day for 150 days.
        for day in (0..<150).reversed() { for n in 0..<3 { play(songs[n], day, n) } }
        let list = HistoryList(listening), today = listening.today
        await list.begin()
        XCTAssertEqual(list.plays.count, 200)
        XCTAssertEqual(list.days.first?.day, today)
        XCTAssertEqual(list.counts.count, 150)
        XCTAssertTrue(list.hasOlder)
        XCTAssertFalse(list.hasNewer)
        await list.older()
        await list.older()
        XCTAssertEqual(list.plays.count, 450)
        XCTAssertFalse(list.hasOlder)
        XCTAssertEqual(Set(list.plays.map(\.id)).count, 450, "nothing twice")
        // To a day that is far back, and up again from there.
        await list.begin(from: today - 100)
        XCTAssertEqual(list.days.first?.day, today - 100)
        XCTAssertTrue(list.hasNewer)
        let more = await list.newer()
        XCTAssertTrue(more)
        XCTAssertEqual(list.plays.map(\.startedAt), list.plays.map(\.startedAt).sorted(by: >))
        await list.begin(songs[1].title)
        XCTAssertEqual(list.plays.count, 150, "one song's")
        XCTAssertTrue(list.plays.allSatisfy { $0.title == songs[1].title })
    }

    func testTakingOneOutLeavesTheRest() async throws {
        let songs = library.tracks
        for n in 0..<3 { play(songs[n], 0, n) }
        play(songs[0], 1)
        let list = HistoryList(listening)
        await list.begin()
        await list.remove(list.plays[1])
        XCTAssertEqual(library.message, "Removed from history")
        XCTAssertEqual(list.plays.compactMap(\.track), [songs[2].id, songs[0].id, songs[0].id])
        await list.remove(day: listening.today)
        XCTAssertEqual(list.plays.compactMap(\.track), [songs[0].id])
        XCTAssertEqual(list.counts.values.map(\.plays), [1])
    }

    func testATapPlaysOnFromThere() async throws {
        let songs = library.tracks
        for (n, track) in [songs[0], songs[0], songs[1], songs[2]].enumerated() { play(track, 0, n) }
        let list = HistoryList(listening)
        await list.begin()
        let queue = try XCTUnwrap(list.queue(from: list.plays[1]))
        XCTAssertEqual(queue.songs.map(\.id), [songs[2].id, songs[1].id, songs[0].id], "twice in a row is there once")
        XCTAssertEqual(queue.at, 1)
        // A song that is gone can't be played; that it was heard stays.
        library.delete(songs[1])
        await list.begin()
        XCTAssertNil(list.queue(from: list.plays[1]))
        XCTAssertEqual(list.plays.count, 4)
    }

    func testOfflineOnlyWhatIsHerePlays() async throws {
        let player = Player(library: library, rule: PlaybackTests.rule), far = try XCTUnwrap(library.file([RemoteTrack(id: "pretend0002", title: "Far", artists: ["Someone"], album: "", artURL: nil, durationMs: 100_000)]).first)
        defer { player.pause() }
        listening.play([far], isOnline: false, on: player)
        XCTAssertEqual(library.message, Listening.noneHere)
        XCTAssertNil(player.current)
        listening.play([far, library.tracks[0]], tapped: 0, isOnline: false, on: player)
        XCTAssertNil(player.current, "no other song in its place")
        listening.play([far, library.tracks[0], library.tracks[1]], tapped: 2, isOnline: false, on: player)
        XCTAssertEqual(player.current?.id, library.tracks[1].id)
        XCTAssertEqual(player.queue.entries.count, 2)
    }

    func testTheDaysThatArePicked() {
        XCTAssertEqual(DaysPicker.picked(nil, 10), 10...10)
        XCTAssertEqual(DaysPicker.picked(10...10, 14), 10...14)
        XCTAssertEqual(DaysPicker.picked(10...10, 7), 7...7, "one before it begins again")
        XCTAssertEqual(DaysPicker.picked(10...14, 12), 12...12)
        XCTAssertEqual([0, 1, 5, 6, 9, 30].map { DayPicker.level($0, [1, 2, 5, 8, 20]) }, [0, 1, 2, 3, 4, 4])
    }

    func testTheQuestionSaysWhatGoes() {
        XCTAssertEqual(HistorySheet.Asked(days: nil, plays: 12).title, "Clear your whole listening history?")
        XCTAssertEqual(HistorySheet.Asked(days: nil, plays: 12).message, "12 plays leave this phone's history, and play counts are worked out again without them. This doesn't remove anything already sent to Last.fm or ListenBrainz.")
        XCTAssertTrue(HistorySheet.Asked(days: 20_810...20_817, plays: 1).message.hasPrefix("1 play leaves this phone's history"))
        let words = HeardWords.longDate(20_810) + " – " + HeardWords.longDate(20_817)
        XCTAssertEqual(HistorySheet.Asked(days: 20_810...20_817, plays: 1).title, "Clear \(words)?")
        XCTAssertEqual(HistorySheet.Asked(days: 20_817...20_817, plays: 0).title, "Clear \(HeardWords.longDate(20_817))?")
        XCTAssertTrue(HistorySheet.Asked(days: 20_817...20_817, plays: 0).message.hasPrefix("There are no listens on those days."))
    }
}
