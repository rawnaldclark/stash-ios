@testable import StashKit
import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// From Android's BackCoverMatchingTest and AlbumBackCoverRepositoryTest.
final class AlbumBackTests: XCTestCase {
    private func json(_ text: String) -> JSON { JSON(Data(text.utf8))! }

    func testTitles() {
        for (a, b) in [("Rumours (Super Deluxe)", "Rumours"), ("Nevermind - Remastered", "Nevermind"), ("WHEN WE ALL FALL ASLEEP, WHERE DO WE GO?", "When We All Fall Asleep, Where Do We Go?"), ("Short n' Sweet", "Short n’ Sweet"),
                       ("Beyoncé", "Beyonce"), ("N/O/I/S/E", "N / O / I / S / E"), ("Bakesale: Deluxe Edition", "Bakesale"), ("Songs to No One 1991–1992", "Songs To No One"), ("1989 (Taylor's Version)", "1989 (Taylor’s version)")] {
            XCTAssertEqual(BackMatch.titleKey(a), BackMatch.titleKey(b))
        }
        for other in ["1989 (Taylor's Version)", "1989 [nightcore]", "1989 (Live)"] { XCTAssertNotEqual(BackMatch.titleKey(other), BackMatch.titleKey("1989")) }
        XCTAssertEqual(BackMatch.titleKey("[Untitled]"), "untitled")
        for (title, plain) in [("Bakesale: Deluxe Edition", "Bakesale"), ("Abbey Road: 50th Anniversary Super Deluxe Edition", "Abbey Road"), ("Rumours 35th Anniversary Edition", "Rumours"), ("Pet Sounds Remastered", "Pet Sounds"), ("[Untitled]", "[Untitled]"),
                               ("Rumours (Super Deluxe)", "Rumours"), ("Nevermind - Remastered", "Nevermind")] { XCTAssertEqual(BackMatch.plain(title), plain) }
        for own in ["OK Computer: OKNOTOK 1997 2017", "1999", "Blink-182: The Mark, Tom and Travis Show", "Deluxe", "Use Your Illusion 2", "Rumours 1977", "AM"] { XCTAssertEqual(BackMatch.plain(own), own) }
    }

    func testArtists() {
        for (artist, credit) in [("Nirvana", "Nirvana"), ("Kendrick Lamar", "Kendrick Lamar feat. SZA"), ("Tyler", "Tyler, The Creator"), ("Beyonce", "Beyoncé")] { XCTAssertTrue(BackMatch.isBy(artist, credit)) }
        XCTAssertFalse(BackMatch.isBy("Nirvana", "Pink Floyd"))
        XCTAssertFalse(BackMatch.isBy("Arc", "Arctic Monkeys"))
        XCTAssertNil(BackAlbum(Track(title: "A", artist: "B", durationMs: 1, fileName: "")))
        XCTAssertEqual(BackAlbum(Track(title: "A", artist: "Zara Larsson, Jo", album: " Poster Girl ", durationMs: 1, fileName: ""))?.key, "zara larsson\u{1F}poster girl")
    }

    private func groups(_ all: [(id: String, title: String, count: Int, types: [String])]) -> JSON {
        json("{\"release-groups\":[" + all.map { "{\"id\":\"\($0.id)\",\"score\":100,\"title\":\"\($0.title)\",\"count\":\($0.count),\"secondary-types\":[\($0.types.map { "\"\($0)\"" }.joined(separator: ","))],\"artist-credit\":[{\"name\":\"The Beatles\",\"joinphrase\":\"\"}]}" }.joined(separator: ",") + "]}")
    }
    private func beatles(_ title: String) -> BackAlbum { BackAlbum(artist: "The Beatles", title: title)! }

    func testWhichAlbum() {
        XCTAssertEqual(BackMatch.group(in: groups([("stray", "Help! (Deluxe)", 1, []), ("help", "Help!", 95, ["Soundtrack"])]), beatles("Help! (Remastered 2009)")), "help")
        XCTAssertEqual(BackMatch.group(in: groups([("live", "Abbey Road", 80, ["Live"]), ("studio", "Abbey Road", 5, [])]), beatles("Abbey Road")), "studio")
        XCTAssertNil(BackMatch.group(in: groups([("help", "Help!", 95, [])]), BackAlbum(artist: "Ryan Adams", title: "Help!")!))
        func release(_ title: String, _ group: String, _ artist: String = "Radiohead") -> String { "{\"id\":\"r\",\"score\":100,\"title\":\"\(title)\",\"artist-credit\":[{\"name\":\"\(artist)\"}],\"release-group\":{\"id\":\"\(group)\",\"secondary-types\":[]}}" }
        let named = json("{\"releases\":[" + [release("OK Computer: OKNOTOK 1997 2017", "okc"), release("OK Computer OKNOTOK 1997 2017", "okc"), release("OK Computer OKNOTOK 1997 2017", "stray"),
                                              release("OK Computer OKNOTOK 1997 2017", "tribute", "Some Band"), release("OK Computer", "plain")].joined(separator: ",") + "]}")
        XCTAssertEqual(BackMatch.group(ofReleasesIn: named, BackAlbum(artist: "Radiohead", title: "OK Computer OKNOTOK 1997 2017")!), "okc")
        XCTAssertNil(BackMatch.group(ofReleasesIn: named, BackAlbum(artist: "Radiohead", title: "Kid A")!))
    }

    func testReleasesAndScans() {
        let art = json("""
        {"releases":[{"id":"none","media":[{"format":"Digital Media"}],"cover-art-archive":{"artwork":false,"count":0,"front":false,"back":false}},
        {"id":"front","media":[{"format":"CD"}],"cover-art-archive":{"artwork":true,"count":1,"front":true,"back":false}},
        {"id":"six","media":[{"format":"12\\" Vinyl"}],"cover-art-archive":{"artwork":true,"count":6,"front":true,"back":true}},
        {"id":"pages","media":[{"format":"Cassette"}],"cover-art-archive":{"artwork":true,"count":3,"front":true,"back":false}},{"id":"unknown"}]}
        """)
        XCTAssertEqual(BackMatch.bareReleases(art), ["none", "front"])
        XCTAssertEqual(BackMatch.backless(art), ["none", "front", "pages"])
        XCTAssertEqual(BackMatch.ranked(art), ["six", "front", "pages", "unknown", "none"])

        func scan(_ types: String..., front: Bool = false, back: Bool = false) -> Scans.Scan { .init(types: types, isFront: front, isBack: back, url: types.joined(separator: "+")) }
        let all = Scans(all: [scan("Front", front: true), scan("Booklet", "Front"), scan("Booklet"), scan("Back", back: true), scan("Panel"), scan("Medium"), scan("Booklet", "Raw/Unedited"), scan("Liner"), scan("Tray"), scan("Obi")], release: nil)
        XCTAssertEqual(all.inside, ["Booklet", "Panel", "Liner", "Tray"])
        XCTAssertEqual(all.back, "Back")
        XCTAssertEqual(Scans(all: [scan("Back", "Raw/Unedited"), scan("Back")], release: nil).back, "Back")
        XCTAssertEqual(Scans(all: [scan("Back", "Raw/Unedited")], release: nil).back, "Back+Raw/Unedited")
        let read = Scans(json("{\"release\":\"https://musicbrainz.org/release/abc\",\"images\":[{\"types\":[\"Back\"],\"front\":false,\"back\":true,\"image\":\"http://x/1.jpg\",\"thumbnails\":{\"1200\":\"http://x/1-1200.jpg\",\"large\":\"http://x/1-500.jpg\"}}]}"))
        XCTAssertEqual(read, Scans(all: [.init(types: ["Back"], isBack: true, url: "https://x/1-1200.jpg")], release: "abc"))
    }

    /// Both places, made up: what each path answers, and what was asked.
    private final class Site: @unchecked Sendable {
        private let lock = NSLock()
        private var answers: [String: (Int, String)], log: [String] = []
        init(_ answers: [String: (Int, String)]) { self.answers = answers }
        var asked: [String] { lock.withLock { defer { log = [] }; return log } }
        func set(_ path: String, _ code: Int, _ body: String) { lock.withLock { answers[path] = (code, body) } }
        func answer(_ request: URLRequest) -> (Data, HTTPURLResponse) {
            lock.withLock {
                let path = request.url!.path.replacingOccurrences(of: "/ws/2/", with: "/"), (code, body) = answers[path] ?? (404, "{}")
                log.append(path)
                return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil, headerFields: nil)!)
            }
        }
    }
    private func scans(_ kinds: [String], of release: String) -> String {
        "{\"release\":\"https://musicbrainz.org/release/\(release)\",\"images\":[" + kinds.map { "{\"types\":[\"\($0)\"],\"front\":\($0 == "Front"),\"back\":\($0 == "Back"),\"image\":\"https://a/\(release)/\($0)\"}" }.joined(separator: ",") + "]}"
    }
    private func releases(_ ids: [String]) -> String { "{\"releases\":[" + ids.map { "{\"id\":\"\($0)\",\"media\":[{\"format\":\"CD\"}]}" }.joined(separator: ",") + "]}" }
    private func site() -> Site {
        Site(["/release-group": (200, "{\"release-groups\":[{\"id\":\"g\",\"score\":100,\"title\":\"Help!\",\"count\":9,\"artist-credit\":[{\"name\":\"The Beatles\"}]}]}"), "/release": (200, releases(["main", "b", "c"])),
              "/release-group/g": (200, scans(["Front"], of: "main")), "/release/main": (200, scans(["Front", "Back"], of: "main")), "/release/b": (200, scans(["Front"], of: "b")), "/release/c": (200, scans(["Back", "Booklet"], of: "c"))])
    }
    private final class Clock: @unchecked Sendable { var now = Date(timeIntervalSince1970: 1_800_000_000) }
    private func backs(_ site: Site, _ clock: Clock = Clock()) throws -> AlbumBacks {
        let send: Send = { site.answer($0) }, path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path
        return try AlbumBacks(path: path, brain: MusicBrainz(send: send, rest: { _ in }), send: send, now: { clock.now }, rest: { _ in })
    }

    func testFindingIt() async throws {
        let site = site(), clock = Clock(), backs = try backs(site, clock), help = beatles("Help!")
        actor Early { var seen: [AlbumBack] = []; func add(_ back: AlbumBack) { seen.append(back) } }
        let early = Early()
        let known = await backs.known(help)
        XCTAssertNil(known)
        let found = await backs.find(help) { await early.add($0) }
        // The main edition's back, which goes with the front on the screen, and another one's pages.
        XCTAssertEqual(found, AlbumBack(back: "https://a/main/Back", inside: ["https://a/c/Booklet"]))
        let seen = await early.seen
        XCTAssertEqual(seen, [AlbumBack(back: "https://a/main/Back", inside: [])], "the back is told first")
        XCTAssertFalse(site.asked.isEmpty)
        clock.now += 100 * 86_400
        let again = await backs.find(help)
        XCTAssertEqual(again, found)
        XCTAssertEqual(site.asked, [], "a whole answer is kept for good")
    }

    func testAnAlbumWithoutOne() async throws {
        let site = site(), clock = Clock(), backs = try backs(site, clock), help = beatles("Help!")
        site.set("/release-group/g", 404, "")
        let found = await backs.find(help)
        XCTAssertEqual(found, AlbumBack.nothing)
        _ = site.asked
        clock.now += 20 * 86_400
        let again = await backs.find(help)
        XCTAssertEqual(again, AlbumBack.nothing)
        XCTAssertEqual(site.asked, [])
        // Scans are added all the time.
        clock.now += 11 * 86_400
        site.set("/release-group/g", 200, scans(["Front"], of: "main"))
        let later = await backs.find(help)
        XCTAssertEqual(later?.back, "https://a/main/Back")
    }

    func testABadMoment() async throws {
        let site = site(), clock = Clock(), backs = try backs(site, clock), help = beatles("Help!")
        for path in ["main", "b", "c"] { site.set("/release/\(path)", 503, "") }
        let found = await backs.find(help)
        XCTAssertNil(found, "one of them may hold it")
        XCTAssertEqual(site.asked.filter { $0 == "/release/main" }.count, 3, "asked three times")
        let soon = await backs.find(help)
        XCTAssertNil(soon)
        XCTAssertEqual(site.asked, [], "the album rests")
        clock.now += 121
        site.set("/release/c", 200, scans(["Back"], of: "c"))
        let later = await backs.find(help)
        XCTAssertEqual(later, AlbumBack(back: "https://a/c/Back", inside: []), "a back that came is an answer, whatever else didn't")
    }

    /// From Android's FullArtMathTest.
    func testASongPacesThePages() {
        func pages(_ turns: FullArt.Turns, _ seconds: [Double]) -> [Int] { seconds.map { turns.page(turns.stretch(at: $0)) } }
        // Three pages over three minutes: twice round, 30 seconds each.
        XCTAssertEqual(pages(.init(length: 180, pages: 3, cycles: true), [0, 29, 31, 61, 91, 179, 500]), [0, 0, 1, 2, 0, 2, 2])
        // Half a minute has time for three of eight.
        XCTAssertEqual(pages(.init(length: 30, pages: 8, cycles: true), [0, 11, 29]), [0, 1, 2])
        XCTAssertEqual(pages(.init(length: 0, pages: 2, cycles: true), [0, 21, 41]), [0, 1, 0])
        XCTAssertEqual(pages(.init(length: 180, pages: 3, cycles: false), [0, 100, 179]), [0, 0, 0])
        XCTAssertEqual(pages(.init(length: 100, pages: 1, cycles: true), [0, 99]), [0, 0])
    }
}
