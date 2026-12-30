import XCTest
@testable import StashKit

/// The numbers of Your listening, and History's pages.
final class HeardTests: XCTestCase {
    private var store: LibraryStore!
    private var calendar = Calendar(identifier: .gregorian)
    /// Wednesday, December 30, 2026.
    private let today = 20_817

    override func setUpWithError() throws {
        store = try LibraryStore(path: NSTemporaryDirectory() + "stash-\(UUID().uuidString).db")
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        calendar.firstWeekday = 1
    }

    private func own(_ title: String, _ artist: String = "Ann", _ album: String = "One") throws -> Track { try store.add(Track(title: title, artist: artist, album: album, durationMs: 200_000, fileName: title + ".mp3", format: "MP3")) }

    /// [track] is heard for [seconds] at [hour] on [day], New York's.
    @discardableResult
    private func play(_ track: Track, _ day: Day, _ hour: Double = 12, for seconds: Double = 120) throws -> Int64 {
        let midnight = calendar.startOfDay(for: calendar.noon(of: day))
        var listen = Listen(track, length: 200, at: midnight.addingTimeInterval(hour * 3600))
        _ = listen.sounded(seconds)
        return try store.add(listen, in: calendar.timeZone)
    }

    func testDaysAndSpans() {
        let new = Date(timeIntervalSince1970: 1_798_604_400) // December 30, 2026, 4:20 AM UTC: still the 29th in New York.
        XCTAssertEqual(calendar.day(of: new), today - 1)
        XCTAssertEqual(calendar.day(of: calendar.noon(of: today)), today)
        XCTAssertEqual(calendar.dateComponents([.year, .month, .day, .hour], from: calendar.noon(of: today)), DateComponents(year: 2026, month: 12, day: 30, hour: 12))
        XCTAssertEqual(Span.week.days(to: today, first: nil, calendar), today - 6...today)
        XCTAssertEqual(Span.month.days(to: today, first: 3, calendar), today - 29...today)
        // October 1 to December 30; December 31, 2025 to December 30, 2026.
        XCTAssertEqual(Span.quarter.days(to: today, first: nil, calendar), today - 90...today)
        XCTAssertEqual(Span.year.days(to: today, first: nil, calendar), today - 364...today)
        XCTAssertEqual(Span.all.days(to: today, first: today - 1000, calendar), today - 1000...today)
        XCTAssertEqual(Span.all.days(to: today, first: nil, calendar), today...today)
        XCTAssertEqual(Span.allCases.map(\.before), ["vs the week before", "vs the 30 days before", "vs the 3 months before", "vs the year before", "vs the all time before"])
    }

    func testASongWithAGuestCountsForItsMainAct() throws {
        let alone = try own("A", "Drake"), guest = try own("B", "Drake, Future"), other = try own("C", "Future"), band = try own("D", "Earth, Wind & Fire")
        for (track, plays) in [(alone, 1), (guest, 2), (other, 1), (band, 1)] { for n in 0..<plays { try play(track, today, 9 + Double(n)) } }
        let all = try store.listened()
        XCTAssertEqual(all.artists.map(\.title).sorted(), ["Drake", "Earth, Wind & Fire", "Future"])
        XCTAssertEqual(all.artists.first?.title, "Drake")
        XCTAssertEqual(all.artists.first?.plays, 3)
        XCTAssertEqual(all.artists.first?.track, guest.id, "the credit that was played most")
        XCTAssertEqual(all.songs.count, 4)
    }

    func testASongAndAnAlbumAreTheSameWithAGuestNamed() throws {
        let one = try own("Jumpman", "Drake", "What a Time"), other = try own("jumpman ", "Drake, Future", "What a Time"), last = try own("Live", "Drake, Future", "What a Time")
        for (n, track) in [one, other, last].enumerated() { try play(track, today, 9 + Double(n)) }
        let all = try store.listened()
        XCTAssertEqual(all.songs.map(\.plays), [2, 1])
        XCTAssertEqual(all.albums.map(\.plays), [3])
        XCTAssertEqual(all.albums.first?.artist, "Drake")
        let shelf = try store.tracks().byAlbum()
        XCTAssertEqual(shelf.map(\.tracks.count), [3])
        XCTAssertEqual(shelf.first?.id, all.albums.first?.id, "a tap on the album finds the library's")
        XCTAssertEqual(PlayedFrom.album("What a Time", "Drake, Future").key, PlayedFrom.album("what a time", "Drake").key)
    }

    func testWhatWasPlayedAddsUp() throws {
        XCTAssertNil(try store.firstDay())
        XCTAssertEqual(try store.listened(), Listened())
        let a = try own("A"), again = try own("a ", "ANN", "One "), b = try own("B", "Ben", ""), c = try own("C", "Ann", "Two")
        for (track, day, hour) in [(a, today, 9.0), (a, today - 1, 13), (again, today - 2, 23), (b, today, 18), (b, today - 1, 18.5), (c, today - 40, 3)] { try play(track, day, hour) }
        try store.db.run("UPDATE plays SET heard_ms = NULL WHERE title = 'B' AND local_day = ?", [.int(Int64(today))])
        let week = try store.listened(today - 6...today)
        XCTAssertEqual([week.plays, week.ms], [5, 4 * 120_000 + 200_000])
        XCTAssertTrue(week.isAbout, "one play's time is only the song's length")
        XCTAssertEqual(week.songs.map(\.title), ["A", "B"], "two spellings are one song, and the latest stands for it")
        XCTAssertEqual(week.songs.map(\.plays), [3, 2])
        XCTAssertEqual(week.songs.map(\.track), [a.id, b.id])
        XCTAssertEqual(week.artists.map(\.title), ["Ann", "Ben"])
        XCTAssertEqual(week.albums.map(\.title), ["One"], "a song without an album has none")
        XCTAssertEqual(week.hours.enumerated().filter { $0.element > 0 }.map { [$0.offset, $0.element] }, [[9, 1], [13, 1], [18, 2], [23, 1]])
        XCTAssertEqual(week.peak, 18)
        XCTAssertEqual(week.parts, [20, 20, 40, 20])
        let all = try store.listened()
        XCTAssertEqual(all.songs.count, 3)
        XCTAssertEqual(all.albums.map(\.title), ["One", "Two"])
        XCTAssertEqual(try store.firstDay(), today - 40)
        XCTAssertEqual(try store.dayCounts(today - 6...today), [DayCount(today - 2, plays: 1, ms: 120_000), DayCount(today - 1, plays: 2, ms: 240_000), DayCount(today, plays: 2, ms: 320_000)])

        // A song that is gone still counts; one of its name that is here gives it a cover.
        try store.remove(a.id)
        XCTAssertEqual(try store.listened(today - 6...today).songs[0].track, again.id)
        try store.remove(b.id)
        XCTAssertNil(try store.listened(today - 6...today).songs[1].track)
    }

    func testPartsMakeAHundred() {
        var some = Listened()
        XCTAssertNil(some.parts)
        XCTAssertNil(some.peak)
        some.plays = 3
        (some.hours[5], some.hours[12], some.hours[17]) = (1, 1, 1)
        XCTAssertEqual(some.parts, [34, 33, 33, 0])
        XCTAssertEqual(some.peak, 5)
        some.hours = [Int](repeating: 0, count: 24)
        (some.hours[4], some.hours[22]) = (1, 1)
        XCTAssertEqual(some.parts, [0, 0, 0, 100])
    }

    func testStreaksAndTheBusiestDay() {
        func days(_ all: [Day]) -> [DayCount] { all.map { DayCount($0, plays: 1, ms: 10) } }
        XCTAssertNil(Days.streak([], today: 10))
        XCTAssertNil(Days.streak(days([7, 8]), today: 10))
        XCTAssertEqual(Days.streak(days([7, 8, 9]), today: 10)?.length, 3, "today isn't over")
        XCTAssertEqual(Days.streak(days([5, 9, 10]), today: 10)?.days, 9...10)
        XCTAssertEqual(Days.longest(days([1, 2, 5, 6, 9]))?.days, 5...6, "the latest of several")
        XCTAssertEqual(Days.longest(days([3]))?.length, 1)
        XCTAssertNil(Days.longest([]))
        XCTAssertEqual(Days.busiest([DayCount(1, plays: 3, ms: 5), DayCount(2, plays: 3, ms: 9), DayCount(3, plays: 2, ms: 90)])?.day, 2)
        XCTAssertNil(Days.busiest([]))
    }

    func testBarsAndTheCalendar() {
        let some = [DayCount(today, plays: 4, ms: 40), DayCount(today - 3, plays: 1, ms: 10), DayCount(today - 60, plays: 2, ms: 20)]
        let week = Days.bars(some, today - 6...today, calendar)
        XCTAssertEqual(week.map(\.ms), [0, 0, 0, 10, 0, 0, 40])
        // By weeks: they start on Sunday, and the first and the last are cut.
        let quarter = Days.bars(some, today - 90...today, calendar)
        XCTAssertEqual(quarter.count, 14)
        XCTAssertEqual(quarter.first?.days, today - 90...today - 88, "Thursday, October 1 to Saturday")
        XCTAssertEqual(quarter.last?.days, today - 3...today, "from Sunday, December 27")
        XCTAssertEqual(quarter.last?.ms, 50)
        XCTAssertEqual(quarter.reduce(0) { $0 + $1.ms }, 70)
        // By months.
        let two = Days.bars(some, today - 500...today, calendar)
        XCTAssertEqual(two.last?.days, today - 29...today)
        XCTAssertEqual(two.map(\.days.count).reduce(0, +), 501)
        calendar.firstWeekday = 2
        XCTAssertEqual(Days.bars(some, today - 90...today, calendar).last?.days, today - 2...today, "from Monday")

        calendar.firstWeekday = 1
        let grid = Days.calendar(some, today - 90...today, calendar)
        XCTAssertEqual(grid.count, 14)
        XCTAssertTrue(grid.allSatisfy { $0.count == 7 })
        XCTAssertEqual(grid[0].map { $0?.day }, [nil, nil, nil, nil, today - 90, today - 89, today - 88])
        XCTAssertEqual(grid[13].map { $0?.level }, [1, 0, 0, 4, nil, nil, nil])
        XCTAssertEqual(Days.calendar(some, today - 6...today, calendar).count, 13, "never fewer")
        XCTAssertEqual(Days.calendar(some, today - 6...today, calendar)[0].compactMap { $0 }.count, 7)
    }

    func testEveryMonthSinceTheFirstPlay() {
        // October 31 to December 30, and only this month.
        XCTAssertEqual(Days.months(from: today - 60, to: today, calendar), [today - 90, today - 59, today - 29])
        XCTAssertEqual(Days.months(from: today + 3, to: today, calendar), [today - 29])
    }

    func testAgainstTheTimeBefore() {
        // 14 days: the first half 10 a day, the second 15, and today only 1.
        let some = (1...14).map { DayCount(today - $0, plays: 1, ms: $0 <= 7 ? 15 : 10) } + [DayCount(today, plays: 1, ms: 1)]
        let days = Span.week.days(to: today, first: nil, calendar)
        XCTAssertEqual(Days.change(some, .week, days, today: today, first: today - 14), 50)
        XCTAssertNil(Days.change(some, .week, days, today: today, first: today - 13), "nothing to go by yet")
        XCTAssertNil(Days.change(some, .week, days, today: today, first: nil))
        XCTAssertNil(Days.change(some, .all, today - 14...today, today: today, first: today - 14))
        XCTAssertNil(Days.change([some[0]], .week, days, today: today, first: today - 100), "nothing was heard before")
    }

    func testOnRepeat() throws {
        let a = try own("A"), b = try own("B")
        for _ in 0..<2 { try play(a, today) }
        XCTAssertNil(try store.onRepeat(today - 6...today))
        for hour in 0..<4 { try play(b, today - 2, Double(hour)) }
        for hour in 0..<3 { try play(a, today - 1, Double(hour)) }
        let most = try XCTUnwrap(try store.onRepeat(today - 6...today))
        XCTAssertEqual(most.song.title, "B")
        XCTAssertEqual([most.song.plays, most.day], [4, today - 2])
        XCTAssertEqual(try store.onRepeat(today - 1...today)?.song.track, a.id)
    }

    func testHistoryGoesPageByPage() throws {
        let a = try own("100% Real"), b = try own("Other", "Ben")
        var ids: [Int64] = []
        for n in 0..<7 { ids.append(try play(n % 2 == 0 ? a : b, today - n / 2, 12)) }
        // Newest first, and of two at the same moment the one that was kept last.
        let all = try store.history()
        XCTAssertEqual(all.map(\.id), [ids[1], ids[0], ids[3], ids[2], ids[5], ids[4], ids[6]])
        XCTAssertEqual(all.map(\.day), [today, today, today - 1, today - 1, today - 2, today - 2, today - 3])
        XCTAssertEqual(all[0].minute, 720)
        var pages: [Play] = []
        while true {
            let next = try store.history(before: pages.last, limit: 3)
            if next.isEmpty { break }
            pages += next
        }
        XCTAssertEqual(pages, all, "nothing twice and nothing left out")
        XCTAssertEqual(try store.history(after: all[4], limit: 2).map(\.id), [all[3].id, all[2].id])
        XCTAssertEqual(try store.history("ben").count, 3)
        XCTAssertEqual(try store.history("100%").count, 4, "a % is only a %")
        XCTAssertEqual(try store.history("_").count, 0)
        XCTAssertEqual(try store.lastPlay(upTo: today - 1)?.id, ids[3])
        XCTAssertEqual(try store.lastPlay(upTo: today - 1, "real")?.id, ids[2])
        XCTAssertNil(try store.lastPlay(upTo: today - 9))
        XCTAssertEqual(try store.plays(on: today - 1).map(\.id), [ids[2], ids[3]])

        try store.removePlay(ids[0])
        XCTAssertEqual(try store.removePlays(in: today - 1...today - 1), 2)
        XCTAssertEqual(try store.history().map(\.id), [ids[1], ids[5], ids[4], ids[6]])
    }

    func testASongsNumberForgetsWhatIsTakenOut() throws {
        // A was played three times before plays had a date.
        let a = try own("A"), song = try XCTUnwrap(try store.file([RemoteTrack(id: "x", title: "S", artists: ["Sam"], album: "", artURL: nil, durationMs: 200_000)], from: "youtubeMusic").first)
        for _ in 0..<3 { try store.countPlay(a.id) }
        let s = Track(streaming: song)
        func counts() throws -> [Int] { [try store.tracks().first { $0.id == a.id }?.playCount ?? -1, try store.streams([song.id]).first?.playCount ?? -1] }
        for day in 0..<4 { try play(a, today - day); try play(s, today - day) }
        let last = try play(s, today, 13)
        XCTAssertEqual(try counts(), [7, 5])
        try store.removePlay(last)
        XCTAssertEqual(try counts(), [7, 4])
        XCTAssertEqual(try store.removePlays(in: today - 2...today - 1), 4)
        XCTAssertEqual(try counts(), [5, 2])
        XCTAssertEqual(try store.removePlays(in: today - 90...today - 60), 0)
        try store.setGenres([SongTag("jazz", 1)], of: "Ann", at: Date())
        XCTAssertEqual(try store.removeAllPlays(), 4)
        XCTAssertTrue(try store.genres().isEmpty)
        XCTAssertEqual(try counts(), [0, 0], "nothing was ever played")
        XCTAssertNil(try store.firstDay())
    }

    func testTheWords() {
        XCTAssertEqual([0, 1, 29_999, 90_000, 3_600_000, 7_500_000, 4_442_700_000].map(HeardWords.time), ["0 min", "1 min", "1 min", "2 min", "1 h", "2 h 5 min", "1,234 h 5 min"])
        XCTAssertEqual([1, 12].map { HeardWords.count($0, "play") }, ["1 play", "12 plays"])
        XCTAssertEqual([999, 9999, 10_000, 12_345, 123_456, 2_500_000].map(HeardWords.short), ["999", "9,999", "10K", "12.3K", "123K", "2.5M"])
        calendar.locale = Locale(identifier: "en_US")
        XCTAssertEqual([0, 1, 4, 400].map { HeardWords.day(today - $0, today: today, calendar) }, ["Today", "Yesterday", "Sat, Dec 26", "Tue, Nov 25, 2025"])
        XCTAssertEqual(HeardWords.span(today - 6...today, today: today, calendar), "Dec 24 – Dec 30")
        XCTAssertEqual(HeardWords.longDate(today, calendar), "Dec 30, 2026")
        XCTAssertEqual(HeardWords.span(today - 364...today, today: today, calendar), "Dec 31, 2025 – Dec 30, 2026")
        XCTAssertEqual(HeardWords.span(today...today, today: today, calendar), "Dec 30")
        XCTAssertEqual(HeardWords.month(today, calendar), "December 2026")
        XCTAssertEqual(HeardWords.bar(Days.Bar(days: today - 29...today, ms: 1), .month, today: today, calendar), "Dec")
        XCTAssertEqual(HeardWords.bar(Days.Bar(days: today - 400...today - 396, ms: 1), .month, today: today, calendar), "Nov 2025")
        XCTAssertEqual(HeardWords.bar(Days.Bar(days: today - 3...today, ms: 1), .week, today: today, calendar), "Dec 27")
        XCTAssertEqual(HeardWords.summary(DayCount(1, plays: 12, ms: 2_820_000)), "12 plays · 47 min")
        let now = calendar.noon(of: today)
        XCTAssertEqual([10.0, 300, 7200, 80_000, 345_600, 777_600].map { HeardWords.ago(now.addingTimeInterval(-$0), now: now, calendar) },
                       ["just now", "5 min ago", "2 h ago", "yesterday", "4 days ago", "Dec 21"])
    }

    func testWhatThePagesRead() async throws {
        let path = NSTemporaryDirectory() + "stash-\(UUID().uuidString).db"
        store = try LibraryStore(path: path)
        let reader = try ListeningReader(path: path)
        let none = try await reader.glance(today: today, calendar)
        XCTAssertNil(none, "no section on Home before the first play")
        let a = try own("A"), b = try own("B", "Ben", "Two"), c = try own("C")
        try play(c, today - 20)
        for n in 0..<8 { try play(a, today - n) }
        for n in 0..<4 { try play(b, today, Double(n)) }
        let home = try await reader.glance(today: today, calendar), glance = try XCTUnwrap(home)
        XCTAssertEqual(Recent.cards(glance.last, most: 9).map(\.track), [a.id, b.id, c.id])
        XCTAssertEqual([glance.today, glance.plays, glance.songs, glance.streak], [5, 11, 2, 8])
        XCTAssertEqual(glance.ms, 11 * 120_000)
        XCTAssertFalse(glance.isAbout)
        XCTAssertEqual(glance.bars.map(\.ms), [120_000, 120_000, 120_000, 120_000, 120_000, 120_000, 600_000])
        XCTAssertEqual(glance.top?.title, "A")

        let week = try await reader.numbers(.week, today: today, calendar)
        XCTAssertEqual([week.new, week.streak, week.longest, week.daysHeard], [1, 8, 7, 7], "the streak goes back past the week")
        XCTAssertEqual(week.bestNew?.title, "B")
        XCTAssertFalse(week.isAll || week.isStart)
        XCTAssertEqual(week.onRepeat?.title, "B")
        XCTAssertEqual(week.onRepeatDay, today)
        XCTAssertEqual(week.busiest?.day, today)
        XCTAssertTrue(week.calendar.isEmpty)
        let all = try await reader.numbers(.all, today: today, calendar)
        XCTAssertEqual(all.days, today - 20...today)
        XCTAssertTrue(all.isAll)
        XCTAssertEqual(all.new, 0, "everything would be new")
        let quarter = try await reader.numbers(.quarter, today: today, calendar)
        XCTAssertEqual(quarter.calendar.count, 14)

        let from = try await reader.history(from: today - 5, "")
        XCTAssertEqual(from.map(\.day), [today - 5, today - 6, today - 7, today - 20])
        let nothing = try await reader.history(from: today - 30, "")
        XCTAssertTrue(nothing.isEmpty)
        let removed = try await reader.removeAll()
        XCTAssertGreaterThan(removed, 0)
        let gone = try await reader.glance(today: today, calendar)
        XCTAssertNil(gone)
    }
}
