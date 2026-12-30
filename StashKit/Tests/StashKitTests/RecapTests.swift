import XCTest
@testable import StashKit

/// Which recaps there are, what their cards say, and in which order: most of it from Android's RecapAvailabilityTest and RecapDeckTest.
final class RecapTests: XCTestCase {
    private let october = RecapPeriod.month(year: 2026, month: 10), english = Locale(identifier: "en_US")
    /// October 18, 2026.
    private let today = 20_744

    private func song(_ n: Int, _ plays: Int) -> Heard { Heard(id: "song \(n)\u{1}artist \(n)", title: "Song \(n)", artist: "Artist \(n)", plays: plays, ms: 60_000 * n, latest: Date(timeIntervalSince1970: 0), track: Int64(n)) }
    /// So many songs, each played once less than the one before.
    private func songs(_ count: Int) -> [Heard] { (1...count).map { song($0, 21 - $0) } }
    private func artist(_ name: String, _ plays: Int) -> Heard { Heard(id: fold(name), title: name, artist: "", plays: plays, ms: 3_600_000, latest: Date(timeIntervalSince1970: 0), track: nil) }

    private func full() -> RecapFacts {
        let days = october.days(to: today)
        var facts = RecapFacts(period: october, days: days, today: today)
        facts.all.plays = 142
        facts.all.ms = 38 * 3_600_000
        facts.all.isAbout = true
        facts.all.songs = songs(10)
        facts.all.artists = [artist("Taro", 41), artist("Mira", 30), artist("Ode", 20), artist("Lux", 10), artist("Kai", 5)]
        facts.all.hours = (0..<24).map { $0 == 21 ? 10 : 1 }
        facts.genres = Genres.Top(all: [Genres.Share(id: "jazz", share: 0.5, artists: ["Artist 7"]), Genres.Share(id: "soul", share: 0.3, artists: [])], known: 0.9)
        // The last is no day of it.
        facts.artistDays = [days.lowerBound, days.lowerBound + 3, days.lowerBound + 40]
        facts.longest = Days.Streak(days: days.lowerBound + 2...days.lowerBound + 7)
        facts.busiest = DayCount(days.lowerBound + 10, plays: 28, ms: 4_000_000)
        facts.busiestSongs = [song(1, 9), song(2, 6), song(3, 4)]
        (facts.onRepeat, facts.onRepeatDay) = (song(1, 9), days.lowerBound + 10)
        (facts.new, facts.finds) = (37, [song(4, 12), song(6, 3)])
        facts.first = FirstPlay(day: today - 400, minute: 1211)
        return facts
    }
    private func story(_ facts: RecapFacts) throws -> RecapStory { try XCTUnwrap(RecapStory(facts, english)) }
    private func page(_ name: String, _ facts: RecapFacts) throws -> RecapStory.Page { try XCTUnwrap(try story(facts).pages.first { $0.card.name == name }, name) }

    // MARK: Which there are

    func testPeriods() {
        XCTAssertEqual(october.allDays, 20_727...20_757)
        XCTAssertEqual(october.days(to: today), 20_727...today)
        XCTAssertEqual(RecapPeriod.month(year: 2026, month: 12).allDays.count, 31)
        XCTAssertEqual(RecapPeriod.month(year: 2028, month: 2).allDays.count, 29)
        XCTAssertEqual(RecapPeriod.year(2026).allDays, 20_454...20_818)
        XCTAssertEqual(RecapPeriod.month(year: 2026, month: 9).days(to: today).count, 30)
        XCTAssertEqual(october.title(today, english), "Your October so far")
        XCTAssertEqual(october.title(20_758, english), "Your October")
        XCTAssertEqual(october.playlistName(english), "Your October 2026")
        XCTAssertEqual(RecapPeriod.year(2026).title(today, english), "Your 2026 so far")
        XCTAssertEqual(RecapPeriod.year(2026).title(20_800, english), "Your 2026", "December is when the year is told")
        XCTAssertEqual(october.tileName(today, english), "October")
        XCTAssertEqual(october.tileName(today + 365, english), "October 2026")
    }

    func testWhatHomeOffers() {
        func day(_ year: Int, _ month: Int, _ day: Int) -> Day { RecapPeriod.day(year, month, day) }
        func month(_ year: Int, _ month: Int) -> RecapPeriod { .month(year: year, month: month) }
        XCTAssertEqual(Recaps.onHome(day(2026, 10, 18)), [month(2026, 10)])
        XCTAssertEqual(Recaps.onHome(day(2026, 10, 7)), [month(2026, 9), month(2026, 10)])
        XCTAssertEqual(Recaps.onHome(day(2026, 10, 8)), [month(2026, 10)])
        XCTAssertEqual(Recaps.onHome(day(2026, 12, 1)), [.year(2026), month(2026, 11), month(2026, 12)])
        XCTAssertEqual(Recaps.onHome(day(2027, 1, 3)), [.year(2026), month(2026, 12), month(2027, 1)])
        XCTAssertEqual(Recaps.onHome(day(2027, 1, 15)), [.year(2026), month(2027, 1)])
        XCTAssertEqual(Recaps.onHome(day(2027, 1, 16)), [month(2027, 1)])
        XCTAssertEqual(Recaps.onPage(day(2026, 10, 18), .month), [month(2026, 10)])
        XCTAssertEqual(Recaps.onPage(day(2026, 10, 18), .year), [.year(2026)])
        XCTAssertEqual(Recaps.onPage(day(2027, 1, 10), .all), [.year(2026)])
        XCTAssertEqual(Recaps.onPage(day(2027, 1, 20), .all), [.year(2027)])
    }

    func testPastRecaps() {
        func day(_ year: Int, _ month: Int, _ day: Int, _ plays: Int) -> DayCount { DayCount(RecapPeriod.day(year, month, day), plays: plays, ms: 0) }
        let past = Recaps.past([day(2025, 3, 1, 19), day(2025, 12, 31, 12), day(2026, 1, 1, 25), day(2026, 9, 2, 12), day(2026, 9, 30, 8), day(2026, 10, 1, 40), day(2026, 10, 18, 42)], today: today)
        XCTAssertEqual(past.map(\.period), [.month(year: 2026, month: 10), .month(year: 2026, month: 9), .month(year: 2026, month: 1), .year(2025)])
        XCTAssertEqual(past.map { $0.line(today) }, ["so far · 82 plays", "20 plays", "25 plays", "31 plays"])
    }

    func testTitlesLoseARemastersTag() {
        for (long, short) in [("Heroes (2017 Remaster)", "Heroes"), ("Heroes - Remastered 2011", "Heroes"), ("Heroes [Remastered]", "Heroes"), ("Heroes – 2004 Digital Remaster", "Heroes"),
                              ("Heroes (Remastered Version)", "Heroes"), ("Heroes - Remastered 2011 (2011 Remaster)", "Heroes"), ("Heroes (Live)", "Heroes (Live)"), ("Heroes - Single Version", "Heroes - Single Version"),
                              ("Remastered", "Remastered"), ("(2004 Remaster)", "(2004 Remaster)"), ("Heroes (Remix)", "Heroes (Remix)")] { XCTAssertEqual(Recaps.title(long), short) }
    }

    // MARK: The cards

    func testAFullMonthHasEveryCard() throws {
        let story = try story(full())
        XCTAssertEqual(story.pages.map(\.card.name), ["intro", "time", "genres", "top artist", "top artists", "quiz", "top song", "top songs", "on repeat", "clock", "streak", "new to you", "summary"])
        XCTAssertEqual(story.title, "Your October so far")
        guard case .topArtist(let first, let days, let of, _) = story.pages[3].card else { return XCTFail() }
        XCTAssertEqual(first.title, "Taro")
        XCTAssertEqual([days.count, of], [2, 18])
        guard case .summary(let time, let isAbout, let artists, let songs, let genre, let clock) = try XCTUnwrap(story.pages.last).card else { return XCTFail() }
        XCTAssertEqual([time.value, artists.count, songs.count], [38, 5, 5])
        XCTAssertTrue(isAbout)
        XCTAssertEqual(genre, "Jazz")
        XCTAssertEqual(clock?.title, "Evening listener")
    }

    func testThinCardsAreLeftOut() throws {
        var facts = full()
        facts.all.plays = 19
        XCTAssertNil(RecapStory(facts, english))
        facts.all.plays = 20
        facts.genres.known = 0.4
        facts.all.songs = songs(3)
        facts.all.artists = [artist("Taro", 2), artist("Mira", 1)]
        facts.onRepeat = song(1, 3)
        facts.longest = Days.Streak(days: today...today)
        facts.busiest = DayCount(today, plays: 4, ms: 1)
        facts.new = 2
        XCTAssertEqual(try story(facts).pages.map(\.card.name), ["intro", "time", "top song", "top songs", "clock", "summary"])
    }

    func testTheQuestion() throws {
        let all = songs(10)
        guard case .quiz(let options, let right)? = RecapStory.quiz(all, october) else { return XCTFail() }
        XCTAssertEqual(RecapStory.quiz(all, october), .quiz(options, right: right), "the same each time")
        XCTAssertEqual(options.count, 4)
        XCTAssertEqual(Set(options.map(\.id)).count, 4)
        XCTAssertEqual(options[right], all[0])
        XCTAssertTrue(Set(all[1...7].map(\.id)).isSuperset(of: options.filter { $0 != all[0] }.map(\.id)))
        // One that was played as often is no wrong answer.
        func played(_ plays: Int...) -> [Heard] { plays.enumerated().map { song($0 + 1, $1) } }
        XCTAssertNil(RecapStory.quiz(played(20, 20, 20, 5, 4), october))
        guard case .quiz(let others, _)? = RecapStory.quiz(played(20, 20, 6, 5, 4), october) else { return XCTFail() }
        XCTAssertFalse(others.contains { $0.track == 2 })
        XCTAssertNil(RecapStory.quiz(songs(3), october))
        XCTAssertNil(try page("quiz", full()).tint, "its colours would give the answer away")
    }

    func testTimesAndWhatTheyAreLike() {
        XCTAssertEqual([BigTime(38 * 3_600_000 + 20 * 60_000), BigTime(94 * 60_000), BigTime(20_000), BigTime(7_200_000)].map { "\($0.value) \($0.unit)" }, ["38 hours", "94 minutes", "1 minute", "2 hours"])
        XCTAssertEqual([38 * 60, 48 * 60, 11 * 60, 90, 10].map { BigTime.like($0 * 60_000) },
                       ["That's 1.6 days of music.", "That's 2 days of music.", "That's as long as 6 movies.", "That's about 2 albums, start to finish.", "That's about one album, start to finish."])
        XCTAssertEqual(Recaps.plays(7, 600_000, isAbout: true), "7 plays · about 10 min")
        XCTAssertEqual(Recaps.plays(7, 600_000, isAbout: false), "7 plays · 10 min")
        XCTAssertEqual(Recaps.plays(1, 0, isAbout: true), "1 play")
    }

    func testWhatTheHoursCallAListener() {
        func name(_ hours: [Int: Int]) -> ClockName? { ClockName.of((0..<24).map { hours[$0] ?? 0 }) }
        XCTAssertEqual(name([23: 20, 1: 15, 14: 65])?.title, "Night owl")
        XCTAssertEqual(name([23: 20, 1: 15, 14: 65])?.line, "35% of your listening after 10 PM")
        XCTAssertEqual(name([23: 34, 4: 1, 14: 65])?.title, "Afternoon listener", "4 AM is no night any more")
        XCTAssertEqual(name([6: 30, 15: 70])?.line, "30% of your listening before 9 AM")
        XCTAssertEqual(name([9: 60, 15: 40])?.title, "Morning listener")
        XCTAssertEqual(name([18: 50, 13: 30, 9: 20])?.title, "Evening listener")
        XCTAssertEqual(name([13: 60, 18: 40])?.line, "60% of your listening between noon and 5 PM")
        XCTAssertNil(name([:]))
    }

    func testWhatSoundsUnderEachCard() throws {
        var facts = full()
        facts.all.songs[2] = Heard(id: "song 3\u{1}taro", title: "Song 3", artist: "Taro, Mira", plays: 18, ms: 1, latest: Date(), track: 3)
        let sounds = Dictionary(uniqueKeysWithValues: try story(facts).pages.map { ($0.card.name, $0.song?.track) })
        XCTAssertEqual(sounds, ["intro": 5, "time": 5, "genres": 7, "top artist": 3, "top artists": 3, "quiz": nil, "top song": 1, "top songs": 2, "on repeat": 2, "clock": 2, "streak": 2, "new to you": 2, "summary": 1])
        // An artist with no other song than the first of all keeps the one before: it mustn't give the answer away.
        facts.all.songs[2] = song(3, 18)
        facts.all.songs[0] = Heard(id: "song 1\u{1}taro", title: "Song 1", artist: "Taro", plays: 20, ms: 1, latest: Date(), track: 1)
        XCTAssertFalse(try story(facts).pages.prefix { $0.card.name != "quiz" }.contains { $0.song?.track == 1 })
    }

    func testNoSongIsShownOffTwice() throws {
        func day(_ facts: RecapFacts) throws -> [Int64?] { if case .streak(_, _, let songs, _) = try page("streak", facts).card { songs.map(\.track) } else { [] } }
        func find(_ facts: RecapFacts) throws -> Int64? { if case .new(_, let best) = try page("new to you", facts).card { best?.track } else { nil } }
        XCTAssertEqual(try day(full()), [1, 2, 3], "the song on repeat that day: its covers instead")
        var facts = full()
        facts.busiest = DayCount(facts.days.lowerBound + 3, plays: 28, ms: 4_000_000)
        facts.busiestSongs = [song(4, 9)]
        XCTAssertEqual(try day(facts), [4])
        XCTAssertEqual(try find(facts), 6)
        facts.finds = [song(4, 12)]
        XCTAssertEqual(try find(facts), 4, "with no other one it is still the best")
    }

    // MARK: Going through it

    func testGoingThroughAStory() throws {
        let story = try story(full())
        var place = RecapPlace(story)
        place.pass(3)
        XCTAssertEqual([Double(place.card), place.past], [0, 0.5])
        place.pass(3)
        XCTAssertEqual([Double(place.card), place.past], [1, 0])
        place.go(to: -1)
        place.pass(2)
        place.go(to: -1)
        XCTAssertEqual([Double(place.card), place.past], [0, 0], "back on the first one its time begins again")
        place.answer(.picked(0))
        XCTAssertNil(place.answer, "there is no question yet")
        // The question waits, for as long as it takes.
        place.go(to: 5)
        place.pass(60)
        XCTAssertEqual([Double(place.card), place.past], [5, 0])
        place.answer(.picked(2))
        place.answer(.skipped)
        XCTAssertEqual(place.answer, .picked(2), "the first answer counts")
        place.pass(2.5)
        XCTAssertEqual(place.card, 5)
        place.pass(0.2)
        XCTAssertEqual(place.card, 6)
        place.pass(8.9)
        XCTAssertEqual(place.card, 6, "what is revealed stays longer")
        place.go(to: 99)
        place.pass(99)
        place.pass(99)
        XCTAssertEqual([Double(place.card), place.past], [12, 1], "the last one stays")
    }

    func testWhereASongBegins() {
        XCTAssertEqual([240, 30, 25, 0].map(Recaps.start), [72, 5, 0, 0])
    }

    // MARK: From the plays

    func testARecapFromThePlays() async throws {
        let path = NSTemporaryDirectory() + "stash-\(UUID().uuidString).db", store = try LibraryStore(path: path), reader = try ListeningReader(path: path)
        let utc = TimeZone(identifier: "UTC")!
        func play(_ title: String, _ artist: String, _ day: Day, _ hour: Int, _ times: Int = 1) throws {
            let track = try store.add(Track(title: title, artist: artist, durationMs: 200_000, fileName: "\(UUID().uuidString).mp3", format: "MP3"))
            for n in 0..<times {
                var listen = Listen(track, length: 200, at: Date(timeIntervalSince1970: Double(day) * 86_400 + Double(hour * 3600 + n * 240)))
                _ = listen.sounded(180)
                _ = try store.add(listen, in: utc)
            }
        }
        let first = october.allDays.lowerBound
        try play("Garden", "Taro", first - 90, 20)
        try play("Garden", "Taro", first + 1, 21, 6)
        var offer = try await reader.offer([october], today: today)
        XCTAssertNil(offer)
        try play("garden ", "TARO", first + 2, 21, 5)
        try play("Tide", "Taro, Mira", first + 2, 21, 4)
        for (n, title) in ["Low", "High", "Wide"].enumerated() { try play(title, "Ode \(n)", first + 9, 13, 3 - n) }
        offer = try await reader.offer([.month(year: 2026, month: 9), october], today: today)
        XCTAssertEqual(offer?.period, october)
        XCTAssertEqual(offer?.line, "1 h · #1 garden", "its latest spelling")
        let found = try await reader.facts(october, today: today), facts = try XCTUnwrap(found)
        XCTAssertEqual(facts.all.songs.first?.plays, 11)
        XCTAssertEqual(facts.artistDays, [first + 1, first + 2])
        XCTAssertEqual(facts.busiest?.day, first + 2)
        XCTAssertEqual(facts.busiestSongs.map(\.plays), [5, 4])
        XCTAssertEqual([facts.onRepeat?.plays, facts.onRepeatDay, facts.new], [6, first + 1, 4])
        XCTAssertEqual(facts.first, FirstPlay(day: first - 90, minute: 20 * 60), "long before this month")
        XCTAssertEqual(facts.song(of: "Taro")?.title, "Tide", "never the first of all")
        let made = try await reader.recap(october, today: today), story = try XCTUnwrap(made)
        XCTAssertEqual(story.pages.map(\.card.name), ["intro", "time", "top artist", "top artists", "quiz", "top song", "top songs", "on repeat", "clock", "streak", "new to you", "summary"])
        XCTAssertEqual(story.songs.count, 5)
        let past = try await reader.pastRecaps(today: today)
        XCTAssertEqual(past.map(\.period), [october])
        let glance = try await reader.glance(today: today)
        XCTAssertEqual(glance?.recap?.song?.title, "garden ")
    }
}
