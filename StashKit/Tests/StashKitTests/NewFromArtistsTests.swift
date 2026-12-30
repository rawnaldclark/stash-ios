import XCTest
@testable import StashKit

/// "New from your artists": the cases of Android's NewFromArtistsTest and NewFromArtistsRepositoryTest that say what the row holds and when YouTube Music is asked.
final class NewFromArtistsTests: XCTestCase {
    private func album(_ id: String, _ year: String?, _ title: String? = nil) -> FoundAlbum { FoundAlbum(id: id, title: title ?? id, artist: "", year: year) }
    private func heard(_ name: String, plays: Int, ms: Int, _ latest: Double = 0) -> Heard { Heard(id: name, title: name, artist: "", plays: plays, ms: ms, latest: Date(timeIntervalSince1970: latest), track: nil) }

    func testYourArtistsAreThoseHeardLongest() {
        let all = [heard("A", plays: 1, ms: 500, 9), heard("B", plays: 2, ms: 500, 1), heard("C", plays: 2, ms: 500, 5), heard("D", plays: 1, ms: 900)]
        XCTAssertEqual(NewFromArtists.top(all).map(\.title), ["D", "C", "B", "A"])
        XCTAssertEqual(NewFromArtists.top(all, 2).map(\.title), ["D", "C"])
    }

    func testThisYearsAndLastYearsWithEveryonesNewestBeforeAnyonesSecond() {
        let row = NewFromArtists.pick([
            ArtistReleases(artist: "Most played", albums: [album("a-2025", "2025"), album("a-2019", "2019")], singles: [album("s-2026", "2026"), album("s-2025", "2025"), album("s-2024", "2024")]),
            ArtistReleases(artist: "Second", albums: [album("b-2026", "2026")], singles: [album("t-2026", "2026"), album("t-2025", "2025")]),
        ], year: 2026)
        XCTAssertEqual(row.map(\.id), ["s-2026", "b-2026", "t-2026", "a-2025", "s-2025", "t-2025"])
        XCTAssertEqual(row.prefix(2).map(\.artist), ["Most played", "Second"])
    }

    func testWhatIsOnTwoPagesShowsOnceAndNobodyFillsTheRow() {
        let row = NewFromArtists.pick([ArtistReleases(artist: "Prolific", singles: (1...9).map { album("x\($0)", "2026") } + [album("collab", "2026")]),
                                       ArtistReleases(artist: "Other", albums: [album("collab", "2026"), album("y", "2026")])], year: 2026)
        XCTAssertEqual(row.count, 6)
        XCTAssertEqual(row.filter { $0.id == "collab" }.count, 1)
        XCTAssertEqual(row.filter { $0.id.hasPrefix("x") }.count, 4)
        let many = (1...10).map { a in ArtistReleases(artist: "A\(a)", singles: (1...4).map { album("\(a)-\($0)", "2026") }) }
        XCTAssertEqual(NewFromArtists.pick(many, year: 2026).count, 20)
    }

    func testAnAlbumStandsForItsTitleSingleAndUndatedOnesAreLeftOut() {
        let page = ArtistReleases(artist: "Sabrina", albums: [album("album", "2026", "Short n' Sweet"), album("undated", nil)],
                                  singles: [album("single", "2026", "Short n' sweet"), album("old", "2025", "Short n' Sweet"), album("Espresso", "2025")])
        XCTAssertEqual(NewFromArtists.pick([page], year: 2026).map(\.id), ["album", "old", "Espresso"])
        XCTAssertTrue(NewFromArtists.pick([ArtistReleases(artist: "A", albums: [album("a", "2026"), album("b", "2025")])], year: 2026).isEmpty, "two cards look like a broken row")
        let saved = [album("a", "2025"), album("b", "2025"), album("c", "2026"), album("d", "2026"), album("e", "2026")]
        XCTAssertEqual(NewFromArtists.stillNew(saved, year: 2026), saved)
        XCTAssertEqual(NewFromArtists.stillNew(saved, year: 2027).map(\.id), ["c", "d", "e"])
        XCTAssertTrue(NewFromArtists.stillNew(saved, year: 2028).isEmpty)
    }

    /// A made-up YouTube Music: every artist's page has three singles of this year.
    private final class World: @unchecked Sendable {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString), lock = NSLock()
        var time = Date(timeIntervalSince1970: 1_793_000_000), searched: [String] = [], read: [String] = [], down: Set<String> = [], names: [String: String] = [:], songs: [String: [String]] = [:]
        init() { try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        deinit { try? FileManager.default.removeItem(at: folder) }
        var path: String { folder.appendingPathComponent("library.db").path }
        func maker() throws -> ReleaseMaker {
            try ReleaseMaker(path: path, file: folder.appendingPathComponent("new.json"), now: { self.time }, find: { name in
                try self.lock.withLock {
                    self.searched.append(name)
                    if self.down.contains("search") { throw URLError(.timedOut) }
                    let theirs = self.names[name] ?? name
                    return theirs.isEmpty ? nil : (FoundArtist(id: "UC" + theirs, name: theirs), theirs == name)
                }
            }, page: { id in
                try self.lock.withLock {
                    self.read.append(id)
                    if self.down.contains(id) { throw URLError(.timedOut) }
                    let name = String(id.dropFirst(2))
                    return ArtistPage(artist: FoundArtist(id: id, name: name), songs: (self.songs[name] ?? []).map { RemoteTrack(id: $0, title: $0, artists: [name]) },
                                      singles: (1...3).map { FoundAlbum(id: "\(name) \($0)", title: "\(name) \($0)", artist: "", year: "2026") })
                }
            })
        }
        func hear(_ title: String, _ artist: String, daysAgo: Double = 0) throws {
            let store = try LibraryStore(path: path), at = time - daysAgo * 86_400
            let track = try store.add(Track(title: title, artist: artist, durationMs: 200_000, fileName: UUID().uuidString + ".m4a", addedAt: at))
            var listen = Listen(track, length: 200, at: at, rule: Listen.Rule())
            _ = listen.sounded(150)
            _ = try store.add(listen)
        }
    }

    func testTheRowIsMadeOnceADayAndAPageIsLookedUpOnceAMonth() async throws {
        let world = World(), maker = try world.maker()
        let none = await maker.releases()
        XCTAssertTrue(none.isEmpty)
        XCTAssertTrue(world.searched.isEmpty)
        try world.hear("One", "Ann, Ben")
        try world.hear("Two", "Cleo", daysAgo: 200)
        let row = await maker.releases()
        XCTAssertEqual(row.map(\.id), ["Ann 1", "Cleo 1", "Ann 2", "Cleo 2", "Ann 3", "Cleo 3"], "who was heard lately comes first, and all time fills up")
        XCTAssertEqual(world.searched.sorted(), ["Ann", "Cleo"])
        // Another start of Stash, the same day.
        let again = try world.maker(), kept = await again.releases()
        XCTAssertEqual(kept, row)
        XCTAssertEqual(world.read.count, 2)
        world.time += 86_400
        _ = await again.releases()
        XCTAssertEqual([world.searched.count, world.read.count], [2, 4], "the pages are known, and are read once a day")
        world.time += 30 * 86_400
        _ = await again.releases()
        XCTAssertEqual(world.searched.count, 4)
    }

    func testAnArtistWhosePageFailsKeepsWhatWasKnown() async throws {
        let world = World(), maker = try world.maker()
        for name in ["Ann", "Ben", "Cleo"] { try world.hear("Song", name) }
        let row = await maker.releases()
        XCTAssertEqual(row.count, 9)
        world.time += 86_400
        world.down = ["UCBen"]
        let next = await maker.releases()
        XCTAssertEqual(Set(next.map(\.id)), Set(row.map(\.id)))
        world.time += 86_400
        world.down = []
        _ = await maker.releases()
        XCTAssertEqual(world.searched.filter { $0 == "Ben" }.count, 2, "the others' pages answered, so Ben's may be the wrong one")
        // Nothing answers: the row stays, and the next try waits an hour.
        world.time += 86_400
        world.down = ["UCAnn", "UCBen", "UCCleo"]
        let asked = world.read.count
        for _ in 0..<2 { let now = await maker.releases(); XCTAssertEqual(now.count, 9) }
        XCTAssertEqual(world.read.count, asked + 3)
        world.time += 3601
        world.down = []
        _ = await maker.releases()
        XCTAssertEqual(world.read.count, asked + 6)
    }

    func testAPageOfNearlyThatNameIsTheirsOnlyWithASongThatWasHeard() async throws {
        let world = World(), maker = try world.maker()
        world.names = ["Bon": "Bon Iver", "Sault": "Sault Band", "Nobody": ""]
        world.songs = ["Bon Iver": ["Holocene"], "Sault Band": ["Someone Else's Song"]]
        for (title, artist) in [("Holocene (Live)", "Bon"), ("Wildfires", "Sault"), ("Demo", "Nobody")] { try world.hear(title, artist) }
        let row = await maker.releases()
        XCTAssertEqual(Set(row.map(\.artist)), ["Bon Iver"])
        world.time += 86_400
        _ = await maker.releases()
        XCTAssertEqual(world.searched.count, 3, "that there is none is remembered too")
    }

    func testClearingTheHistoryTakesItAway() async throws {
        let world = World(), maker = try world.maker()
        try world.hear("One", "Ann")
        let row = await maker.releases()
        XCTAssertEqual(row.count, 3)
        _ = try LibraryStore(path: world.path).removeAllPlays()
        await maker.forget()
        let saved = await maker.saved(), now = await maker.releases(), kept = await (try world.maker()).saved()
        XCTAssertEqual([saved, now, kept], [[], [], []])
        XCTAssertFalse(FileManager.default.fileExists(atPath: world.folder.appendingPathComponent("new.json").path))
    }
}
