import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import StashKit

/// Top genres by Android's rules, with its own tests' cases.
final class GenresTests: XCTestCase {
    private func top(_ tags: (String, Double)...) -> [SongTag] { Genres.of(tags.map { SongTag($0.0, $0.1) }) }

    func testATagIsReadAsTheGenreItStandsFor() {
        let read = ["Hip Hop": "hip-hop", "hiphop": "hip-hop", "rap": "hip-hop", "underground hip hop": "underground hip-hop", "Conscious Hiphop": "conscious hip-hop", "RnB": "r&b", "rhythm and blues": "r&b",
                    "Electronic Music": "electronic", "drum & bass": "drum and bass", "dnb": "drum and bass", "lo fi": "lo-fi", "lo-fi hip hop": "lo-fi", "alt rock": "alternative rock", "Rock & Roll": "rock and roll",
                    "OST": "soundtrack", "synthpop": "synth pop", "synth-pop": "synth pop", "K Pop": "k-pop", "neo soul": "neo-soul", "triphop": "trip-hop", "singer songwriter": "singer-songwriter",
                    "Classical Music": "classical", "  Indie   Pop  ": "indie pop", "Emo Rap": "emo rap"]
        for (tag, genre) in read { XCTAssertEqual(Genres.genre(tag), genre, tag) }
        for tag in ["seen live", "female vocalists", "british", "80s", "favorites", "piano", "", "music"] { XCTAssertNil(Genres.genre(tag), tag) }
    }

    func testAnArtistHasThreeGenresAtMostAndNoneTwice() {
        XCTAssertEqual(top(("Hip-Hop", 1), ("hip hop", 0.9), ("seen live", 0.9), ("soul", 0.75), ("trap", 0.5), ("jazz", 0.3)), [SongTag("hip-hop", 1), SongTag("soul", 0.75), SongTag("trap", 0.5)])
        XCTAssertEqual(top(("rock", 1), ("indie rock", 0.8), ("indie", 0.7)), [SongTag("indie rock", 1)], "the wide ones go, and what is left counts as 1")
        XCTAssertEqual(top(("rap", 1), ("cloud rap", 0.8), ("emo rap", 0.6)).map(\.name), ["cloud rap", "emo rap"])
        XCTAssertEqual(top(("pop", 0.4), ("jazz", 0.4), ("funk", 0.4)).map(\.name), ["funk", "jazz", "pop"], "as strong: by their names")
        XCTAssertEqual(top(("soul", 1), ("jazz", 0.2)).map(\.name), ["soul"], "a stray one")
        XCTAssertTrue(top(("seen live", 1), ("rock", 0.02)).isEmpty)
        XCTAssertTrue(Genres.covers("soul", "neo-soul"))
        XCTAssertTrue(Genres.covers("r&b", "alternative r&b"))
        XCTAssertFalse(Genres.covers("rock", "rockabilly"))
        XCTAssertFalse(Genres.covers("indie rock", "rock"))
    }

    func testGenresBelongToTheFirstAct() {
        let acts = ["Drake, 21 Savage": "Drake", "Drake feat. Rihanna": "Drake", "Drake (ft. Rihanna)": "Drake", "Earth, Wind & Fire, Chicago": "Earth, Wind & Fire", "Tyler, The Creator": "Tyler, The Creator",
                    "Daft Punk": "Daft Punk", "Mumford & Sons": "Mumford & Sons", "Someone - Topic": "Someone", "": ""]
        for (credit, act) in acts { XCTAssertEqual(Genres.act(credit), act) }
    }

    func testTimeIsSplitOverAnArtistsGenres() {
        let known = ["drake": [SongTag("hip-hop", 1), SongTag("r&b", 0.5)], "ann": [SongTag("r&b", 1)]]
        let found = Genres.top([("Drake, 21 Savage", 200), ("Drake", 400), ("Ann", 100), ("Ben", 300), ("Nobody", 0)], known)
        XCTAssertEqual(found.all.map(\.id), ["hip-hop", "r&b"])
        XCTAssertEqual(found.all[0].share, 0.4, accuracy: 1e-9)
        XCTAssertEqual(found.all[1].share, 0.3, accuracy: 1e-9)
        XCTAssertEqual(found.known, 0.7, accuracy: 1e-9)
        XCTAssertEqual(found.all[1].artists, ["Drake", "Ann"])
        XCTAssertEqual(found.all.map(\.name), ["Hip-Hop", "R&B"])
        XCTAssertTrue(found.isShown)
        XCTAssertEqual(found.credit, "Genre known for 70% of your listening · Genres from Last.fm")
        let little = Genres.top([("Ann", 100), ("Ben", 300)], known)
        XCTAssertFalse(little.isShown)
        XCTAssertEqual(little.thin(any: true), "We know the genre of 25% of your listening in this period so far. Genres show up here once that's half or more.")
        XCTAssertEqual(Genres.top([], known), Genres.Top())
        XCTAssertEqual([0.341, 0.004, 1].map(Genres.percent), ["34%", "<1%", "100%"])
    }

    /// A Last.fm that has tags for some, nothing for others, and trouble with one.
    private actor Asked {
        var artists: [String] = []
        var isDown = false
        func add(_ artist: String) -> Bool { artists.append(artist); return isDown }
        func go(down: Bool) { isDown = down; artists = [] }
    }

    func testEveryArtistIsAskedAboutOnceAndTheMostHeardFirst() async throws {
        let path = NSTemporaryDirectory() + "stash-\(UUID().uuidString).db", store = try LibraryStore(path: path), asked = Asked()
        for (n, artist) in ["Ann", "Ben", "Ann feat. Ben", "Cat", "Dan", "Ann"].enumerated() {
            let track = try store.add(Track(title: "\(n)", artist: artist, album: "", durationMs: 100_000, fileName: "\(n)", format: "MP3"))
            var listen = Listen(track, length: 100, at: Date(timeIntervalSince1970: 1_798_600_000 - Double(n)))
            _ = listen.sounded(60)
            _ = try store.add(listen)
        }
        let send: Send = { request in
            let artist = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "artist" }?.value ?? ""
            if await asked.add(artist) { throw URLError(.notConnectedToInternet) }
            let body = switch artist {
            case "Ann": #"{"toptags":{"tag":[{"name":"seen live","count":100},{"name":"indie rock","count":80},{"name":"rock","count":70}]}}"#
            case "Ben": #"{"toptags":{"tag":[{"name":"british","count":100}]}}"#
            case "Cat": #"{"error":6,"message":"The artist you supplied could not be found"}"#
            default: "what"
            }
            return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        let clock = Clock(), keys = LastFmKeys(key: "k", secret: "", server: "", version: "0")!
        func finder() throws -> GenreFinder { try GenreFinder(path: path, lastFm: LastFm(keys, path: nil, send: send, now: { clock.date }, rest: { _ in }), now: { clock.date }) }

        await asked.go(down: true)
        let offline = await (try finder()).look()
        XCTAssertFalse(offline)
        var names = await asked.artists
        XCTAssertEqual(names, ["Ann"], "without a network nobody else is asked about, and nothing is kept")

        await asked.go(down: false)
        let found = await (try finder()).look()
        XCTAssertTrue(found)
        names = await asked.artists
        XCTAssertEqual(names, ["Ann", "Ben", "Cat", "Dan"])
        XCTAssertEqual(try store.genres(), ["ann": [SongTag("indie rock", 1)]])

        // A day later only the one that failed, after 91 days those without a genre too.
        clock.date += 2 * 86_400
        await asked.go(down: false)
        await (try finder()).look()
        names = await asked.artists
        XCTAssertEqual(names, ["Dan"])
        clock.date += 89 * 86_400
        await asked.go(down: false)
        await (try finder()).look()
        names = await asked.artists
        XCTAssertEqual(names, ["Ben", "Cat", "Dan"])
        // The numbers have them.
        let reader = try ListeningReader(path: path), numbers = try await reader.numbers(.all, today: Calendar.current.day(of: Date(timeIntervalSince1970: 1_798_600_000)))
        XCTAssertEqual(numbers.genres.all.map(\.id), ["indie rock"])
        XCTAssertEqual(numbers.genres.known, 0.5, accuracy: 0.001)
    }

    private final class Clock: @unchecked Sendable { var date = Date(timeIntervalSince1970: 1_798_700_000) }
}
