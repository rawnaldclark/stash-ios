import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import StashKit

/// YouTube Music, as a station needs it: it has every song but the missing ones, and a radio after the videos a test names.
private final class Tube: @unchecked Sendable {
    private let lock = NSLock()
    /// "Artist Title" of what it doesn't have, what it has of an artist when it is searched by name, and what it plays after a video.
    var missing = Set<String>(), songs: [String: [(String, String)]] = [:], after: [String: [(String, String)]] = [:]
    private var searches = 0, radios = 0, ids: [String: String] = [:]
    var asked: (searches: Int, radios: Int) { lock.withLock { (searches, radios) } }

    func id(_ artist: String, _ title: String) -> String {
        lock.withLock {
            let key = "\(artist) \(title)"
            if let id = ids[key] { return id }
            let id = "v" + String(repeating: "0", count: 10 - "\(ids.count)".count) + "\(ids.count)"
            ids[key] = id
            return id
        }
    }

    private func row(_ artist: String, _ title: String) -> String {
        func column(_ runs: String) -> String { #"{"musicResponsiveListItemFlexColumnRenderer":{"text":{"runs":[\#(runs)]}}}"# }
        let by = #"{"text":"\#(artist)","navigationEndpoint":{"browseEndpoint":{"browseId":"UC1"}}}"#
        let picture = #"{"musicThumbnailRenderer":{"thumbnail":{"thumbnails":[{"url":"https://p.test/1","width":120}]}}}"#
        return #"{"musicResponsiveListItemRenderer":{"playlistItemData":{"videoId":"\#(id(artist, title))"},"thumbnail":\#(picture),"flexColumns":[\#(column(#"{"text":"\#(title)"}"#)),\#(column(by))]}}"#
    }
    private func queued(_ artist: String, _ title: String) -> String {
        #"{"playlistPanelVideoRenderer":{"videoId":"\#(id(artist, title))","title":{"runs":[{"text":"\#(title)"}]},"longBylineText":{"runs":[{"text":"\#(artist)"},{"text":" • "},{"text":"1M views"}]},"lengthText":{"runs":[{"text":"3:20"}]},"thumbnail":{"thumbnails":[{"url":"https://p.test/2","width":60}]}}}"#
    }

    private func answer(_ r: URLRequest) throws -> (Data, HTTPURLResponse) {
        let body = JSON(r.httpBody ?? Data()), text: String
        if r.url!.path.hasSuffix("next") {
            lock.withLock { radios += 1 }
            let rows = (after[body?["videoId"]?.text ?? ""] ?? []).map(queued).joined(separator: ",")
            text = #"{"contents":{"singleColumnMusicWatchNextResultsRenderer":{"tabbedRenderer":{"watchNextTabbedResultsRenderer":{"tabs":[{"tabRenderer":{"content":{"musicQueueRenderer":{"content":{"playlistPanelRenderer":{"contents":[\#(rows)]}}}}}}]}}}}}"#
        } else {
            guard body?["params"]?.text == YouTubeSound.songsFilter, let query = body?["query"]?.text else { throw URLError(.badServerResponse) }
            lock.withLock { searches += 1 }
            // The songs in these tests are called "Artist 7", so an artist's name is all but the last word of a question.
            let words = query.split(separator: " "), half = words.count / 2, artist = words.prefix(half).joined(separator: " "), title = words.dropFirst(half).joined(separator: " ")
            let rows = songs[query]?.map(row) ?? (missing.contains(query) || half == 0 ? [] : [row(artist, title)])
            text = #"{"contents":{"tabbedSearchResultsRenderer":{"tabs":[{"tabRenderer":{"content":{"sectionListRenderer":{"contents":[{"musicShelfRenderer":{"contents":[\#(rows.joined(separator: ","))]}}]}}}}]}}}"#
        }
        return (Data(text.utf8), HTTPURLResponse(url: r.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
    var sound: YouTubeSound { YouTubeSound(send: { try self.answer($0) }) }
}

final class RadioTests: XCTestCase {
    private typealias Song = LastFm.Song
    private var world: MusicWorld!
    private var tube: Tube!
    private var path = ""
    private var store: LibraryStore!

    override func setUpWithError() throws {
        world = MusicWorld()
        tube = Tube()
        path = NSTemporaryDirectory() + UUID().uuidString + ".db"
        store = try LibraryStore(path: path)
        // Names of one word and one letter, so that "A7 A7-3" is an artist and a title.
        for n in 0..<100 { world.songs(of: "A\(n)", songs("A\(n)", 30)) }
        world.artists(like: "Seed", all: (0..<100).map { "A\($0)" })
        world.songs(of: "Seed", songs("Seed", 30))
    }

    private func songs(_ artist: String, _ count: Int) -> [Song] { (0..<count).map { Song(artist, "\(artist)-\($0)") } }
    private func radio() throws -> Radio {
        try Radio(path: path, lastFm: world.lastFm(), youTube: tube.sound, musicBrainz: world.musicBrainz, now: { [world] in world!.now }, zone: .gmt)
    }
    private func artists(_ songs: [RemoteTrack]) -> [String] { songs.map { $0.artists.first ?? "" } }
    private let seed = RadioSeed(songs: [.init("Seed-0", by: "Seed")])

    func testAStationOpensWithItsSongAndThenWithArtistsLikeIt() async throws {
        let (_, songs) = try await radio().start(seed, .mixed)
        XCTAssertEqual(songs.count, 12)
        XCTAssertEqual(songs[0].title, "Seed-0")
        XCTAssertEqual(artists(songs).enumerated().filter { $0.element == "Seed" }.map(\.offset), [0, 6])
        // Past the nearest three, and nobody twice.
        let others = artists(songs).filter { $0 != "Seed" }
        XCTAssertEqual(Set(others).count, 10)
        XCTAssertTrue(others.allSatisfy { (3...39).contains(Int($0.dropFirst())!) }, "\(others)")
        XCTAssertTrue(songs.allSatisfy { !$0.id.isEmpty && $0.artURL != nil })
    }

    func testHowFarItGoes() async throws {
        let close = try await radio().start(seed, .close).songs, far = try await radio().start(seed, .far).songs
        XCTAssertTrue(artists(close).filter { $0 != "Seed" }.allSatisfy { Int($0.dropFirst())! < 12 })
        XCTAssertTrue(artists(far).filter { $0 != "Seed" }.allSatisfy { Int($0.dropFirst())! >= 14 })
    }

    func testTheSameAllDayAndAnotherTomorrow() async throws {
        let first = try await radio().start(seed, .mixed).songs
        world.pass(60)
        let again = try await radio().start(seed, .mixed).songs
        XCTAssertEqual(first, again)
        world.pass(86_400)
        let tomorrow = try await radio().start(seed, .mixed).songs
        XCTAssertNotEqual(first, tomorrow)
        XCTAssertEqual(tomorrow[0].title, "Seed-0")
    }

    func testItGoesOnWithoutSayingAnythingTwice() async throws {
        let radio = try radio()
        var (station, all) = try await radio.start(seed, .mixed)
        for _ in 0..<8 { all += await radio.more(of: station) }
        XCTAssertEqual(all.count, 108)
        XCTAssertEqual(Set(all.map(\.id)).count, 108)
        let names = artists(all)
        for (n, name) in names.enumerated() where name != "Seed" { XCTAssertFalse(names[max(0, n - 8)..<n].contains(name), "\(name) again at \(n)") }
        let other = await radio.more(of: station + 1)
        XCTAssertTrue(other.isEmpty)
    }

    /// The one that follows a queue may still be looked for when the listener starts their own.
    func testTwoThatStartAtOnceBothGoOn() async throws {
        let radio = try radio(), seed = seed
        async let one = radio.start(seed, .mixed), two = radio.start(seed, .mixed)
        for station in try await [one.station, two.station] {
            let more = await radio.more(of: station)
            XCTAssertEqual(more.count, 12)
        }
    }

    func testWhatWasHeardLatelyStaysOut() async throws {
        let first = try await radio().start(seed, .mixed).songs, heard = first[3]
        var listen = Listen(try store.add(Track(title: heard.title, artist: heard.artists[0], durationMs: 200_000, fileName: "a")), length: 200, at: world.now.addingTimeInterval(-3 * 86_400))
        XCTAssertTrue(listen.sounded(150))
        _ = try store.add(listen)
        let again = try await radio().start(seed, .mixed).songs
        XCTAssertFalse(again.contains { $0.title == heard.title })
        // The one it starts from plays all the same.
        XCTAssertEqual(again[0].title, "Seed-0")
    }

    func testSkipsTeachIt() async throws {
        let radio = try radio(), (station, songs) = try await radio.start(seed, .close), artist = songs[1].artists[0]
        for n in 0..<2 {
            let track = try store.add(Track(title: "\(artist) \(n)", artist: artist, durationMs: 200_000, fileName: "s\(n)"))
            try store.addSkip(of: track, at: 5, on: world.now.addingTimeInterval(1))
        }
        var more: [RemoteTrack] = []
        for _ in 0..<4 { more += await radio.more(of: station) }
        XCTAssertFalse(artists(more).contains(artist))
        XCTAssertEqual(more.count, 48)
    }

    func testWhatYouTubeDoesNotHaveIsMadeUpFor() async throws {
        let first = try await radio().start(seed, .mixed).songs
        for song in first[1...4] { tube.missing.insert("\(song.artists[0]) \(song.title)") }
        let again = try await radio().start(seed, .mixed).songs
        XCTAssertEqual(again.count, 12)
        XCTAssertTrue(Set(again.map(\.title)).isDisjoint(with: first[1...4].map(\.title)))
    }

    func testTheSamePeopleUnderOtherNamesAreNotNew() async throws {
        world.artists(like: "Seed", all: ["Alias", "Band"] + (0..<98).map { "A\($0)" })
        world.songs(of: "Alias", songs("Alias", 9))
        world.songs(of: "Band", songs("Band", 9))
        world.songs(of: "Solo", songs("Solo", 9))
        world.people("Seed", id: "1", [("Alias", "2", "is person", true), ("Band", "3", "member of band", false), ("Drummer", "4", "supporting musician", true)])
        let family = try await world.musicBrainz.family(of: "Seed")
        XCTAssertEqual(family, ["Seed", "Alias", "Band"])
        let songs = try await radio().start(seed, .close).songs
        XCTAssertTrue(Set(artists(songs)).isDisjoint(with: ["Alias", "Band"]))
    }

    func testABandsMembersBringTheirOtherBands() async throws {
        world.people("Band", id: "1", isPerson: false, [("Singer", "2", "member of band", true)])
        world.people("Singer", id: "2", [("Band", "1", "member of band", false), ("Solo", "3", "is person", true)])
        let family = try await world.musicBrainz.family(of: "Band"), nobody = try await world.musicBrainz.family(of: "Nobody")
        XCTAssertEqual(family, ["Band", "Singer", "Solo"])
        XCTAssertEqual(nobody, [])
    }

    func testAnArtistNobodyKnowsStillGetsAStation() async throws {
        tube.songs["Uploader"] = [("Uploader", "Own-1"), ("Stranger", "Other-1")]
        tube.after[tube.id("Uploader", "Own-1")] = (20..<34).map { ("A\($0)", "Radio-\($0)") }
        let radio = try radio(), (_, songs) = try await radio.start(RadioSeed(artists: ["Uploader"]), .far)
        XCTAssertEqual(songs[0].title, "Own-1")
        XCTAssertEqual(songs.count, 12)
        // The songs YouTube's radio played there come first, and are looked for no more.
        XCTAssertTrue(songs.dropFirst().allSatisfy { $0.title.hasPrefix("Radio-") }, "\(songs.map(\.title))")
        XCTAssertFalse(songs.contains { $0.artists == ["Stranger"] })
        XCTAssertEqual(tube.asked.radios, 1)
        XCTAssertEqual(tube.asked.searches, 1)
        _ = try await radio.start(RadioSeed(artists: ["Uploader"]), .close)
        XCTAssertEqual(tube.asked.radios, 1)
    }

    func testNothingIsLikeIt() async throws {
        let songs = try await radio().start(RadioSeed(artists: ["Nobody"]), .mixed).songs
        XCTAssertTrue(songs.isEmpty)
    }

    func testWhatIsShownIsWhatStarts() async throws {
        world.artists(like: "Other", all: (0..<100).reversed().map { "A\($0)" })
        let seed = RadioSeed(songs: [.init("Seed-0", by: "Seed")], artists: ["Other"]), radio = try radio(), shown = try await radio.preview(seed, .mixed)
        XCTAssertEqual(shown.leans.count, 4)
        XCTAssertEqual(shown.firstUp.count, 3)
        XCTAssertTrue(shown.firstUp.allSatisfy { !$0.near.isEmpty && Set($0.near).isSubset(of: ["Seed", "Other"]) })
        let asked = tube.asked.searches, songs = try await radio.start(seed, .mixed).songs
        XCTAssertEqual(tube.asked.searches, asked)
        XCTAssertEqual(songs.filter { $0.artists[0].hasPrefix("A") }.prefix(3).map(\.id), shown.firstUp.map(\.track.id))
        XCTAssertEqual(Radio.first("MF DOOM feat. Ghostface Killah"), "MF DOOM")
        XCTAssertEqual(Radio.first("Simon & Garfunkel"), "Simon & Garfunkel")
    }

    func testARowOfYouTubesQueue() throws {
        let text = """
        {"playlistPanelVideoWrapperRenderer":{"primaryRenderer":{"playlistPanelVideoRenderer":{"videoId":"bbbbbbbbbbb","title":{"runs":[{"text":"The Chain - 2004 Remaster"}]},
         "longBylineText":{"runs":[{"text":"Fleetwood Mac","navigationEndpoint":{"browseEndpoint":{"browseId":"UCa"}}},{"text":" • "},
          {"text":"Rumours","navigationEndpoint":{"browseEndpoint":{"browseId":"MPREb_a"}}},{"text":" • "},{"text":"1977"}]},"lengthText":{"runs":[{"text":"4:30"}]},
         "thumbnail":{"thumbnails":[{"url":"https://lh3.example/a=w60-h60","width":60},{"url":"https://lh3.example/a=w226-h226","width":226}]}}}}}
        """
        XCTAssertEqual(YouTubeSound.queued(try XCTUnwrap(JSON(Data(text.utf8)))), RemoteTrack(id: "bbbbbbbbbbb", title: "The Chain - 2004 Remaster", artists: ["Fleetwood Mac"], album: "Rumours",
                                                                                             artURL: "https://lh3.example/a=w544-h544", durationMs: 270_000))
    }
}
