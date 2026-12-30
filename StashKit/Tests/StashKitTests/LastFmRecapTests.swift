import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import StashKit

/// A listener's page on Last.fm, as far as recaps read it. Its clock only moves when a wait or a test moves it.
private final class LastFmPage: @unchecked Sendable {
    private let lock = NSLock()
    private var rows: [Scrobble] = [], asked: [(at: Date, fields: [String: String], request: URLRequest)] = [], trouble: [Trouble] = [], at: Date
    enum Trouble { case status(Int), said(Int), lost(URLError.Code) }
    /// Seconds since 1970; nil says nothing.
    var joined: Int? = 1
    var isHidden = false
    /// So many more than it lists.
    var missing = 0
    var tags: [String: String] = [:], lengths: [String: Int] = [:]
    var waited: [Double] = []

    init(_ now: Date) { at = now }
    var now: Date { lock.withLock { at } }
    func pass(_ seconds: Double) { lock.withLock { at += seconds } }
    func have(_ rows: [Scrobble]) { lock.withLock { self.rows = rows } }
    func fail(_ trouble: Trouble...) { lock.withLock { self.trouble = trouble } }
    var questions: [(at: Date, fields: [String: String], request: URLRequest)] { lock.withLock { asked } }
    func count(_ method: String) -> Int { questions.filter { $0.fields["method"] == method }.count }
    func forgetQuestions() { lock.withLock { asked = [] } }

    private func answer(_ r: URLRequest) throws -> (Data, HTTPURLResponse) {
        try lock.withLock {
            let f = MusicWorld.fields(r)
            asked.append((at, f, r))
            func give(_ status: Int, _ body: Any) throws -> (Data, HTTPURLResponse) {
                (try JSONSerialization.data(withJSONObject: body), HTTPURLResponse(url: r.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
            }
            if !trouble.isEmpty {
                switch trouble.removeFirst() {
                case .status(let status): return try give(status, [String: String]())
                case .said(let number): return try give(400, ["error": number])
                case .lost(let code): throw URLError(code)
                }
            }
            switch f["method"] {
            case "user.getInfo": return try give(200, ["user": joined.map { ["registered": ["unixtime": "\($0)"]] } ?? [:]])
            case "user.getRecentTracks":
                if isHidden && f["sk"] == nil { return try give(403, ["error": 17]) }
                let (from, to, page, limit) = (Int(f["from"]!)!, Int(f["to"]!)!, Int(f["page"]!)!, Int(f["limit"]!)!)
                let all = rows.filter { $0.at >= from && $0.at <= to }.sorted { $0.at > $1.at }, total = all.count + missing
                let shown = all.dropFirst((page - 1) * limit).prefix(limit).map { row -> [String: Any] in
                    ["name": row.title, "artist": ["#text": row.artist], "album": ["#text": row.album], "date": ["uts": "\(row.at)"], "image": [["size": "large", "#text": row.art ?? ""]]]
                }
                return try give(200, ["recenttracks": ["track": shown, "@attr": ["page": "\(page)", "totalPages": "\((total + limit - 1) / limit)", "total": "\(total)"]] as [String: Any]])
            case "artist.getTopTags":
                guard let tag = tags[f["artist"]!] else { return try give(200, ["error": 6]) }
                return try give(200, ["toptags": ["tag": [["name": tag, "count": 100]]]])
            case "track.getInfo":
                guard let length = lengths[f["track"]!] else { return try give(200, ["error": 6]) }
                return try give(200, ["track": ["duration": "\(length)"]])
            default: fatalError("nobody asks this")
            }
        }
    }

    static let session = LastFm.Session(name: "Ann", key: "her sign-in")
    var lastFm: LastFm {
        LastFm(LastFmKeys(key: "k", secret: "s", server: "", version: "0")!, path: nil, send: { try self.answer($0) }, now: { self.now }, rest: { self.wait($0) })
    }
    func wait(_ seconds: Double) { lock.withLock { at += seconds; waited.append(seconds) } }
}

/// The recaps of a Last.fm page: what is asked and how often, what is kept, and the story. Most of it is from Android's LastFmRecapRepositoryTest and LastFmRecapMapperTest.
final class LastFmRecapTests: XCTestCase {
    private var folder: URL!, page: LastFmPage!, history: LastFmHistory!, calendar = Calendar(identifier: .gregorian)
    private let september = RecapPeriod.month(year: 2026, month: 9), english = Locale(identifier: "en_US"), session = LastFmPage.session
    private var library: String { folder.appendingPathComponent("library.db").path }

    override func setUpWithError() throws {
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        page = LastFmPage(Date(timeIntervalSince1970: Double(at(10, 18, 12))))
        history = made()
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: folder) }

    private func made(_ calendar: Calendar? = nil) -> LastFmHistory {
        let page = page!
        return LastFmHistory(library: library, folder: folder.appendingPathComponent("lastfm"), lastFm: page.lastFm, calendar: calendar ?? self.calendar, now: { page.now }, rest: { page.wait($0) })
    }
    /// New York's.
    private func at(_ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0, year: Int = 2026) -> Int {
        Int(calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!.timeIntervalSince1970)
    }
    private func day(_ month: Int, _ day: Int) -> Day { RecapPeriod.day(2026, month, day) }
    private func many(_ count: Int, _ month: Int, year: Int = 2026) -> [Scrobble] { (0..<count).map { Scrobble(at: at(month, 1 + $0 % 28, 8, year: year) + $0, artist: "Artist \($0 % 7)", title: "Song \($0 % 30)") } }

    /// Android's September: Taro ten times, five of them on the 11th, Common Blue six times, Drowning four, ten more once each; one late on the 30th, already October in Greenwich, and one in August.
    private func played() -> [Scrobble] {
        var all = (0..<5).map { Scrobble(at: at(9, 11, 20, $0 * 5), artist: "alt-J", title: "Taro") } + [3, 5, 7, 9, 12].map { Scrobble(at: at(9, $0, 9), artist: "alt-J", title: "Taro") }
        all += (2...7).map { Scrobble(at: at(9, $0, 13), artist: "Warpaint", title: "Common Blue", album: "Common Blue", art: "https://lastfm.test/i/u/300x300/ab12.jpg") }
        all += (14...16).map { Scrobble(at: at(9, $0, 18), artist: "Slow Joy", title: "Drowning") } + [Scrobble(at: at(9, 30, 23, 30), artist: "Slow Joy", title: "Drowning")]
        all += (1...10).map { Scrobble(at: at(9, 20 + $0 % 5, 17), artist: "Artist \($0)", title: "One-off \($0)") }
        return all + [Scrobble(at: at(8, 31, 12), artist: "Old", title: "August song")]
    }

    // MARK: Reading a page

    func testAPageOfScrobbles() throws {
        let whole = ScrobblePage(JSON(Data(##"""
        {"recenttracks":{"track":[
          {"name":"Now","artist":{"#text":"Ann"},"@attr":{"nowplaying":"true"}},
          {"name":" Garden ","artist":{"#text":"Ann"},"album":{"#text":"One"},"date":{"uts":"1796500000"},"image":[{"size":"small","#text":"https://x.test/i/u/34s/ab12.png"},{"size":"extralarge","#text":"https://x.test/i/u/300x300/ab12.png"}]},
          {"name":"Tide","artist":{"name":"Bo"},"album":{"#text":""},"date":{"uts":"1796400000"},"image":[{"size":"large","#text":"https://x.test/2a96cbd8b46e442fc41c2b86b821562f.png"}]},
          {"name":"","artist":{"#text":"Ann"},"date":{"uts":"1"}},{"name":"No date","artist":{"#text":"Ann"}},{"name":"Nobody","artist":{"#text":""},"date":{"uts":"1"}}
        ],"@attr":{"page":"1","totalPages":"3","total":"512"}}}
        """##.utf8))!)
        XCTAssertEqual(whole.rows, [Scrobble(at: 1_796_500_000, artist: "Ann", title: "Garden", album: "One", art: "https://x.test/i/u/770x0/ab12.jpg"), Scrobble(at: 1_796_400_000, artist: "Bo", title: "Tide")])
        XCTAssertEqual([whole.pages, whole.total], [3, 512])
        let one = ScrobblePage(JSON(Data(##"{"recenttracks":{"track":{"name":"Garden","artist":{"#text":"Ann"},"date":{"uts":"5"}},"@attr":{"totalPages":"1","total":"1"}}}"##.utf8))!)
        XCTAssertEqual(one.rows.count, 1, "a list of one comes as the one")
        XCTAssertFalse(ScrobblePage(JSON(Data("{}".utf8))!).isGood)
    }

    // MARK: Which there are

    func testWhichPeriodsAreCounted() {
        let today = day(10, 18)
        XCTAssertEqual(LastFmHistory.periods(today, joined: day(9, 20)), [.month(year: 2026, month: 10), september, .year(2026)])
        let old = LastFmHistory.periods(today, joined: RecapPeriod.day(2004, 3, 1))
        XCTAssertEqual(old.count, 22, "twelve months and ten years")
        XCTAssertEqual([old[0], old[11], old[12], old[21]], [.month(year: 2026, month: 10), .month(year: 2025, month: 11), .year(2026), .year(2017)])
        XCTAssertEqual(LastFmHistory.periods(today, joined: nil).suffix(2), [.year(2026), .year(2025)])
    }

    func testTheRecapsThatAreOffered() async throws {
        page.joined = at(8, 20, 12)
        page.have(many(25, 9) + many(19, 10) + many(20, 8))
        var found = try await history.recaps(of: session)
        XCTAssertEqual(found.map(\.period), [september, .month(year: 2026, month: 8), .year(2026)], "19 make no recap")
        XCTAssertEqual(found.last?.line(day(10, 18), from: .lastFm), "so far · 63 scrobbles", "the one of tomorrow isn't there yet")
        XCTAssertEqual(Recaps.Past(period: september, plays: 1204).line(day(10, 18), from: .lastFm), "1,204 scrobbles")
        XCTAssertEqual(page.count("user.getRecentTracks"), 4)
        XCTAssertTrue(page.questions.filter { $0.fields["method"] == "user.getRecentTracks" }.allSatisfy { $0.fields["limit"] == "1" && $0.fields["sk"] == nil })
        // Another start of Stash: all is kept.
        history = made()
        page.forgetQuestions()
        page.pass(1700)
        _ = try await history.recaps(of: session)
        XCTAssertEqual(page.questions.count, 0)
        // Half an hour later what still moves is counted again: October, the year, and nothing of August, which was over for two weeks when it was counted.
        page.pass(200)
        found = try await history.recaps(of: session)
        XCTAssertEqual(page.count("user.getRecentTracks"), 2)
        XCTAssertEqual(found.count, 3)
        // Somewhere else the days begin at other times.
        var there = calendar
        there.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        page.forgetQuestions()
        _ = try await made(there).recaps(of: session)
        XCTAssertEqual(page.count("user.getRecentTracks"), 4)
        // Disconnected: nothing of it stays.
        await history.forget()
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("lastfm").path))
    }

    func testNotKnowingWhenSheJoinedCostsNoMoreThanQuestions() async throws {
        page.fail(.status(500), .status(500), .status(500), .status(500))
        page.have(many(25, 9))
        let found = try await history.recaps(of: session)
        XCTAssertEqual(found.map(\.period), [september, .year(2026)])
        XCTAssertEqual(page.count("user.getRecentTracks"), 14, "twelve months, this year and the last")
        page.pass(2000)
        _ = try await history.recaps(of: session)
        XCTAssertEqual(page.count("user.getInfo"), 5, "asked again the next time")
        page.fail(.said(6))
        await history.forget()
        do { _ = try await history.recaps(of: session); XCTFail("found recaps of nobody") } catch { XCTAssertEqual(LastFmTrouble(error), .unknown) }
    }

    // MARK: The scrobbles

    func testAMonthIsReadInPagesAndKept() async throws {
        page.have(many(450, 9) + many(3, 10) + many(3, 8))
        var steps: [LastFmStep] = []
        let told = Told()
        let rows = try await history.scrobbles(september, of: session) { await told.add($0) }
        steps = await told.steps
        XCTAssertEqual(rows.count, 450)
        XCTAssertEqual(rows.map(\.at), rows.map(\.at).sorted())
        XCTAssertEqual(page.questions.map { $0.fields["page"] }, ["1", "2", "3"])
        XCTAssertEqual(page.questions[0].fields["from"], "\(at(9, 1, 0))")
        XCTAssertEqual(page.questions[0].fields["to"], "\(at(10, 1, 0) - 1)")
        XCTAssertEqual(steps, [.reading(200, of: 0), .reading(400, of: 0), .reading(450, of: 0), .reading(450, of: 0)])
        for (one, next) in zip(page.questions, page.questions.dropFirst()) { XCTAssertGreaterThanOrEqual(next.at.timeIntervalSince(one.at), 0.219) }
        // It was over for more than two weeks: never again.
        page.pass(90 * 86_400)
        _ = try await made().scrobbles(september, of: session)
        XCTAssertEqual(page.questions.count, 3)
    }

    func testAMonthThatStillRunsIsReadAgainAfterTenMinutes() async throws {
        let october = RecapPeriod.month(year: 2026, month: 10)
        page.have(many(30, 10).filter { $0.at < Int(page.now.timeIntervalSince1970) })
        _ = try await history.scrobbles(october, of: session)
        XCTAssertEqual(page.questions[0].fields["to"], "\(Int(page.now.timeIntervalSince1970))", "no further than now")
        page.pass(500)
        _ = try await history.scrobbles(october, of: session)
        XCTAssertEqual(page.questions.count, 1)
        page.pass(200)
        _ = try await history.scrobbles(october, of: session)
        XCTAssertEqual(page.questions.count, 2)
    }

    func testAMonthThatDoesNotAddUpIsKeptOnlyBriefly() async throws {
        page.have(many(100, 9))
        page.missing = 5
        _ = try await history.scrobbles(september, of: session)
        page.pass(700)
        _ = try await history.scrobbles(september, of: session)
        XCTAssertEqual(page.questions.count, 2)
        XCTAssertTrue(LastFmHistory.isWhole(98, of: 100))
        XCTAssertFalse(LastFmHistory.isWhole(97, of: 100))
    }

    func testAYearIsReadMonthByMonth() async throws {
        page.joined = at(8, 20, 12)
        page.have(many(20, 8) + many(30, 9) + many(5, 10))
        _ = try await history.recaps(of: session)
        page.forgetQuestions()
        let told = Told()
        let rows = try await history.scrobbles(.year(2026), of: session) { await told.add($0) }
        XCTAssertEqual(rows.count, 55)
        XCTAssertEqual(page.questions.count, 3, "none before she joined, and none to come")
        let last = await told.steps.last
        XCTAssertEqual(last, .reading(55, of: 55))
    }

    func testAPageKeptPrivateIsReadWithHerOwnSignIn() async throws {
        page.isHidden = true
        page.have(many(250, 9))
        let rows = try await history.scrobbles(september, of: session)
        XCTAssertEqual(rows.count, 250)
        XCTAssertEqual(page.questions.map { $0.fields["sk"] }, [nil, "her sign-in", "her sign-in"], "the second page is signed at once")
        for one in page.questions.dropFirst() {
            XCTAssertEqual(one.request.httpMethod, "POST")
            XCTAssertNil(one.request.url?.query, "nothing of it is in an address")
            XCTAssertNotNil(one.fields["api_sig"])
        }
    }

    // MARK: Trouble

    func testABusyLastFmIsWaitedForAndAStumbleAskedAgain() async throws {
        page.have(many(20, 9))
        page.fail(.status(500), .said(11), .lost(.timedOut))
        _ = try await history.scrobbles(september, of: session)
        XCTAssertEqual(page.waited.filter { $0 > 1 }, [5, 10, 20])
        await history.forget()
        page.waited = []
        page.fail(.status(429))
        _ = try await history.scrobbles(september, of: session)
        XCTAssertEqual(page.waited.filter { $0 > 1 }, [60.25], "until Last.fm may be asked again")
        // Twice in a row, and the wait is too long for a story.
        await history.forget()
        page.fail(.status(429), .status(429))
        await assert(.busy)
    }

    func testWhatIsSaidWhenItCannotBeRead() async throws {
        page.fail(.lost(.notConnectedToInternet))
        await assert(.offline)
        page.fail(.said(6))
        await assert(.unknown)
        page.fail(.said(4))
        await assert(.failed)
        page.have(many(19, 9))
        await assert(.tooFew)
        page.isHidden = true
        page.fail(.said(17), .said(17))
        await history.forget()
        await assert(.hidden)
        XCTAssertEqual([LastFmTrouble.offline, .busy, .failed, .hidden, .unknown, .tooFew, .signedOut].map(\.canRetry), [true, true, true, false, false, false, false])
        XCTAssertEqual(LastFmStep.reading(0, of: 900).words, "Reading your scrobbles from Last.fm…")
        XCTAssertEqual(LastFmStep.reading(1400, of: 12_939).words, "Reading your scrobbles… 1,400 of 12,939")
        XCTAssertEqual(LastFmStep.reading(400, of: 0).words, "Reading your scrobbles… 400")
    }
    private func assert(_ trouble: LastFmTrouble, line: UInt = #line) async {
        do { _ = try await history.recap(september, of: session); XCTFail("told a story", line: line) } catch { XCTAssertEqual(error as? LastFmTrouble, trouble, line: line) }
    }

    // MARK: The story

    func testTheStoryOfAMonth() async throws {
        let store = try LibraryStore(path: library)
        let taro = try store.add(Track(title: "TARO", artist: "Alt-J", durationMs: 300_000, fileName: "taro.mp3", artName: "taro.jpg"))
        try store.setGenres([SongTag("indie rock", 1)], of: "alt-J", at: page.now)
        page.have(played())
        page.lengths = ["Common Blue": 240_000]
        page.tags = ["Warpaint": "dream pop"]
        let told = Told(), recap = try await history.recap(september, of: session) { await told.add($0) }, story = recap.story
        let steps = await told.steps
        XCTAssertEqual([steps.first, steps.last], [.reading(0, of: 0), .finishing])

        XCTAssertEqual(story.title, "Your \(september.name()) on Last.fm")
        XCTAssertEqual(story.source, .lastFm)
        XCTAssertEqual(story.pages.map(\.card.name), ["intro", "time", "genres", "top artist", "top artists", "quiz", "top song", "top songs", "on repeat", "clock", "streak", "summary"], "nothing that needs what came before")
        guard case .intro(let plays, _) = story.pages[0].card, case .time(let time, let isAbout, _) = story.pages[1].card else { return XCTFail("other cards") }
        XCTAssertEqual(plays, 30, "late on the 30th counts, August doesn't")
        XCTAssertTrue(isAbout, "how long a scrobble really sounded nobody knows")
        // Nobody knows the others' length: the average of the two that are known.
        let ms = 10 * 300_000 + 6 * 240_000 + 14 * 270_000
        XCTAssertEqual(time, BigTime(ms))
        XCTAssertEqual(story.songs.prefix(3).map(\.title), ["Taro", "Common Blue", "Drowning"])
        XCTAssertEqual(story.songs.prefix(3).map(\.plays), [10, 6, 4])
        guard case .topArtist(let first, let days, _, _) = story.pages[3].card, case .topSong(_, let firstPlay, _) = story.pages[6].card, case .onRepeat(let again, let on) = story.pages[8].card else { return XCTFail("other cards") }
        XCTAssertEqual(first.title, "alt-J")
        XCTAssertEqual(days, Set([3, 5, 7, 9, 11, 12].map { day(9, $0) }))
        XCTAssertNil(firstPlay)
        XCTAssertEqual([again.plays, on], [5, day(9, 11)])

        // The library's own song plays from this phone; the others are looked up, far from any number of the library's.
        let songs = story.songs.prefix(3).map { $0.track.flatMap { recap.songs[$0] } }
        XCTAssertEqual(songs[0]?.id, taro.id)
        XCTAssertEqual(songs[1]?.stream?.artURL, "https://lastfm.test/i/u/770x0/ab12.jpg")
        XCTAssertEqual(songs[1]?.durationMs, 240_000)
        XCTAssertEqual(songs[2]?.durationMs, 270_000)
        XCTAssertLessThan(try XCTUnwrap(songs[1]?.id), Int64(Int32.min))
        XCTAssertEqual(songs[1]?.asked?.song.artists, ["Warpaint"])
        XCTAssertEqual(try store.plays().count, 0, "nothing of it is listening here")
        XCTAssertNil(try store.genres()["warpaint"], "nor do Your listening's genres change")
        XCTAssertEqual(page.count("artist.getTopTags"), 12, "not alt-J's, which are known here")
        XCTAssertFalse(page.questions.contains { $0.fields["track"] == "TARO" || $0.fields["track"] == "Taro" }, "nor how long a song is that is here")
    }

    func testWithoutAnyLengthEachSongIsThreeAndAHalfMinutes() async throws {
        page.have(played())
        let recap = try await history.recap(september, of: session)
        guard case .time(let time, _, _) = recap.story.pages[1].card else { return XCTFail("another card") }
        XCTAssertEqual(time, BigTime(30 * 210_000))
    }

    func testAnArtistShowsASongThatHasACover() async throws {
        page.have(played() + [Scrobble(at: at(9, 17, 10), artist: "Slow Joy", title: "Lucky", art: "https://lastfm.test/i/u/300x300/cd34.jpg")])
        let recap = try await history.recap(september, of: session)
        guard case .topArtists(let artists)? = recap.story.pages.first(where: { $0.card.name == "top artists" })?.card else { return XCTFail("no such card") }
        let joy = try XCTUnwrap(artists.first { $0.title == "Slow Joy" }?.track)
        XCTAssertEqual(recap.songs[joy]?.title, "Lucky")
    }

    func testWhichOfTheLibrarysSongsStandsForAScrobble() {
        func song(_ id: Int64, _ artist: String, here: Bool, art: String? = nil) -> Track {
            var track = Track(id: id, title: "Taro", artist: artist, durationMs: 300_000, fileName: here ? "a.mp3" : "", artName: art)
            if !here { track.stream = StreamSong(id: -id, service: "spotify", ref: "x") }
            return track
        }
        let known = LastFmTelling.known([song(-3, "alt-J", here: false), song(9, "Alt-J", here: true), song(7, "ALT-J, Somebody", here: true, art: "a.jpg")])
        XCTAssertEqual(known.count, 1)
        XCTAssertEqual(known[Heard.id(ofSong: "taro ", "alt-j")]?.id, 7)
    }

    func testAYearOfScrobblesIsToldQuickly() async throws {
        let all = (0..<20_000).map { Scrobble(at: at(1, 1, 0) + $0 * 1200, artist: "Artist \($0 % 400)", title: "Song \($0 % 3000)", album: "Album \($0 % 900)") }
        let began = Date(), telling = LastFmTelling(all, [:], calendar), recap = try telling.recap(.year(2026), today: day(10, 18))
        XCTAssertEqual(recap?.story.songs.count, 50)
        XCTAssertLessThan(Date().timeIntervalSince(began), 10)
        print("20,000 scrobbles told in \(Date().timeIntervalSince(began)) s")
    }
}

private actor Told {
    private(set) var steps: [LastFmStep] = []
    func add(_ step: LastFmStep) { steps.append(step) }
}
