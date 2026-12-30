import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import StashKit

final class YouTubeLibraryTests: XCTestCase {
    /// [answer] gets what was browsed, or the next page's token, and how often it was asked for already (nil = a server error).
    private func youtube(_ answer: @escaping @Sendable (String, Int) -> String?) -> (YouTubeMusicClient, FakeWeb) {
        let asked = Counter()
        let web = FakeWeb { r, _ in
            let token = URLComponents(url: r.url!, resolvingAgainstBaseURL: false)!.queryItems!.first { $0.name == "ctoken" }?.value
            let what = token ?? JSON(r.httpBody!)!["browseId"]!.text!
            return answer(what, asked.add(what)).map { (200, $0, [:]) } ?? (503, "", [:])
        }
        return (YouTubeMusicClient(cookies: YouTubeCookies("SAPISID=a")!, send: web.send, retryAfter: [0, 0]), web)
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var counts: [String: Int] = [:]
        func add(_ key: String) -> Int { lock.withLock { defer { counts[key, default: 0] += 1 }; return counts[key, default: 0] } }
    }

    private static func song(_ n: Int, id: Bool = true) -> String {
        func column(_ runs: [String]) -> String {
            "{\"musicResponsiveListItemFlexColumnRenderer\":{\"text\":{\"runs\":[\(runs.map { "{\"text\":\"\($0)\"}" }.joined(separator: ","))]}}}"
        }
        return """
        {"musicResponsiveListItemRenderer":{\(id ? "\"playlistItemData\":{\"videoId\":\"v\(n)\"}," : "")
        "flexColumns":[\(column(["Song \(n)"])),\(column(["A", " & ", "B"])),\(column(["Al"]))],
        "fixedColumns":[{"musicResponsiveListItemFixedColumnRenderer":{"text":{"runs":[{"text":"1:01"}]}}}],
        "badges":[{"musicInlineBadgeRenderer":{"icon":{"iconType":"MUSIC_EXPLICIT_BADGE"}}}],
        "thumbnail":{"musicThumbnailRenderer":{"thumbnail":{"thumbnails":[{"url":"https://x/a=w60-h60-l90-rj","width":60},{"url":"https://x/a=w120-h120-l90-rj","width":120}]}}}}}
        """
    }

    private static func more(_ token: String) -> String { "{\"continuationItemRenderer\":{\"continuationEndpoint\":{\"continuationCommand\":{\"token\":\"\(token)\"}}}}" }

    private static func first(_ rows: [String], count: String? = nil) -> String {
        let header = count.map { "\"tabs\":[{\"h\":{\"musicResponsiveHeaderRenderer\":{\"secondSubtitle\":{\"runs\":[{\"text\":\"\($0)\"},{\"text\":\" • 2 hours\"}]}}}}]," } ?? ""
        return "{\"contents\":{\"twoColumnBrowseResultsRenderer\":{\(header)\"secondaryContents\":{\"sectionListRenderer\":{\"contents\":[{\"musicPlaylistShelfRenderer\":{\"contents\":[\(rows.joined(separator: ","))]}}]}}}}}"
    }

    private static func later(_ rows: [String]) -> String {
        "{\"onResponseReceivedActions\":[{\"appendContinuationItemsAction\":{\"continuationItems\":[\(rows.joined(separator: ","))]}}]}"
    }

    func testAPlaylistIsReadToItsEnd() async throws {
        let one = Self.first((0..<100).map { Self.song($0) } + [Self.more("p2%3D")], count: "1,02 songs"), two = Self.later([Self.song(100), Self.song(101, id: false)])
        let (client, _) = youtube { what, _ in what == "VLPL1" ? one : what == "p2=" ? two : nil }
        let read = try await client.tracks(of: "PL1")
        XCTAssertEqual(read.items.count, 101)
        XCTAssertTrue(read.isComplete, "one removed video is no reason to distrust the rest")
        XCTAssertEqual(read.items[0], RemoteTrack(id: "v0", title: "Song 0", artists: ["A", "B"], album: "Al", artURL: "https://x/a=w544-h544-l90-rj", durationMs: 61000, explicit: true))
    }

    func testTheOlderShapeOfLikedMusic() async throws {
        let shelf = "\"contents\":[\(Self.song(1))],\"continuations\":[{\"nextContinuationData\":{\"continuation\":\"n\"}}]"
        let one = "{\"contents\":{\"singleColumnBrowseResultsRenderer\":{\"tabs\":[{\"tabRenderer\":{\"content\":{\"sectionListRenderer\":{\"contents\":[{\"musicShelfRenderer\":{\(shelf)}}]}}}}]}}}"
        let two = "{\"continuationContents\":{\"musicShelfContinuation\":{\"contents\":[\(Self.song(2))]}}}"
        let (client, _) = youtube { what, _ in what == "VLLM" ? one : two }
        let read = try await client.likedSongs()
        XCTAssertEqual(read.items.map(\.id), ["v1", "v2"])
        XCTAssertTrue(read.isComplete)
    }

    func testAMissingPieceIsNeverCalledComplete() async throws {
        let one = Self.first([Self.song(1), Self.more("p2")])
        let (down, web) = youtube { what, _ in what == "p2" ? nil : one }
        var read = try await down.tracks(of: "PL1")
        XCTAssertEqual(read.items.count, 1)
        XCTAssertFalse(read.isComplete)
        XCTAssertEqual(web.requests.count, 4, "the failed page is tried three times")
        let (brief, _) = youtube { what, before in what == "p2" ? (before == 0 ? nil : Self.later([Self.song(2)])) : one }
        read = try await brief.tracks(of: "PL1")
        XCTAssertTrue(read.isComplete && read.items.count == 2)
        for body in [Self.first([Self.song(1)], count: "40 songs"), Self.first([])] {
            let (short, _) = youtube { _, _ in body }
            read = try await short.tracks(of: "PL1")
            XCTAssertFalse(read.isComplete)
        }
        for body in ["{}", Self.first([Self.song(1, id: false)])] {
            let (strange, _) = youtube { _, _ in body }
            do { _ = try await strange.tracks(of: "PL1"); XCTFail(body) } catch {}
        }
        let (empty, _) = youtube { _, _ in Self.first([], count: "0 songs") }
        read = try await empty.tracks(of: "PL1")
        XCTAssertEqual(read, Remote([], isComplete: true))
    }

    func testALongPlaylistIsReadOnFromWhereItWasCutOff() async throws {
        let kept = Places()
        @Sendable func page(_ what: String) -> String? {
            let n = what == "VLPL1" ? 0 : Int(what.dropFirst())!
            let rows = [Self.song(n)] + (n < 14 ? [Self.more("p\(n + 1)")] : [])
            return n == 0 ? Self.first(rows, count: "15 songs") : Self.later(rows)
        }
        let (whole, _) = youtube { what, _ in page(what) }
        _ = try await whole.tracks(of: "PL1", from: nil) { await kept.keep($0) }
        let places = await kept.all, place = try XCTUnwrap(places.first)
        XCTAssertEqual(place.songs.count, 10)
        XCTAssertEqual(place.next, "p10")
        let (client, web) = youtube { what, _ in page(what) }
        var read = try await client.tracks(of: "PL1", from: place) { _ in }
        XCTAssertTrue(read.isComplete)
        XCTAssertEqual(read.items.map(\.id), (0..<15).map { "v\($0)" })
        XCTAssertEqual(web.requests.count, 5)
        // YouTube no longer knows the place: from the start.
        let (forgetful, _) = youtube { what, before in what == "p10" && before == 0 ? "{}" : page(what) }
        read = try await forgetful.tracks(of: "PL1", from: place) { _ in }
        XCTAssertEqual(read.items.map(\.id), (0..<15).map { "v\($0)" })
    }

    func testARadioIsOnePageAndAListThatRepeatsEnds() async throws {
        let (radio, web) = youtube { _, _ in Self.first([Self.song(1), Self.more("again")]) }
        let read = try await radio.tracks(of: "RDTMAK5uy_x")
        XCTAssertTrue(read.isComplete)
        XCTAssertEqual(web.requests.count, 1)
        let (loop, loopWeb) = youtube { _, _ in Self.first([Self.song(1), Self.more("again")]) }
        _ = try await loop.tracks(of: "PL1")
        XCTAssertEqual(loopWeb.requests.count, 2)
    }

    private static func card(_ id: String, _ name: String, watch: Bool = false) -> String {
        let to = watch ? "\"watchPlaylistEndpoint\":{\"playlistId\":\"\(id)\"}" : "\"browseEndpoint\":{\"browseId\":\"\(id)\"}"
        return "{\"musicTwoRowItemRenderer\":{\"title\":{\"runs\":[{\"text\":\"\(name)\"}]},\"subtitle\":{\"runs\":[{\"text\":\"You • \"},{\"text\":\"1,204 songs\"}]},\"navigationEndpoint\":{\(to)}}}"
    }

    func testTheLibrarysPlaylists() async throws {
        let cards = [Self.card("VLLM", "Liked Music"), Self.card("VLSE", "Episodes"), Self.card("VLPL1", "Mine"), "{\"musicTwoRowItemRenderer\":{\"title\":{\"runs\":[{\"text\":\"New playlist\"}]}}}"]
        let grid = "{\"gridRenderer\":{\"items\":[\(cards.joined(separator: ","))],\"continuations\":[{\"nextContinuationData\":{\"continuation\":\"g2\"}}]}}"
        let one = "{\"contents\":{\"singleColumnBrowseResultsRenderer\":{\"tabs\":[{\"tabRenderer\":{\"content\":{\"sectionListRenderer\":{\"contents\":[{\"itemSectionRenderer\":{\"contents\":[\(grid)]}}]}}}}]}}}"
        let two = "{\"continuationContents\":{\"gridContinuation\":{\"items\":[\(Self.card("VLPL1", "Mine")),\(Self.card("VLPL2", "Other"))]}}}"
        let (client, _) = youtube { what, _ in what == "g2" ? two : one }
        let read = try await client.playlists()
        XCTAssertEqual(read.items, [RemotePlaylist(id: "PL1", name: "Mine", count: 1204), RemotePlaylist(id: "PL2", name: "Other", count: 1204)])
        XCTAssertTrue(read.isComplete)
    }

    /// YouTube doesn't always refuse a dead sign-in: it may answer as it answers a visitor, whose home page has mixes too.
    func testADeadSignInAnsweredAsAVisitorChangesNothing() async throws {
        let button = #"{"buttonRenderer":{"navigationEndpoint":{"signInEndpoint":{"hack":true}}}}"#
        func answer(loggedIn: Int, _ contents: String) -> String {
            #"{"responseContext":{"serviceTrackingParams":[{"service":"GFEEDBACK","params":[{"key":"logged_in","value":"\#(loggedIn)"}]}]},"# + contents.dropFirst()
        }
        func column(_ section: String) -> String {
            #"{"contents":{"singleColumnBrowseResultsRenderer":{"tabs":[{"tabRenderer":{"content":{"sectionListRenderer":{"contents":[\#(section)]}}}}]}}}"#
        }
        func home(_ cards: [String]) -> String { column(#"{"musicCarouselShelfRenderer":{"contents":[\#(cards.joined(separator: ","))]}}"#) }
        let mine = ["FEmusic_liked_playlists": column(#"{"gridRenderer":{"items":[\#(Self.card("VLPL1", "Mine"))]}}"#),
                    "FEmusic_liked_albums": column(#"{"gridRenderer":{"items":[\#(Self.card("MPREb_1", "Album"))]}}"#),
                    "FEmusic_home": home([Self.card("VLRDTMAK1", "Discover Mix"), Self.card("VLRDTMAK2", "My Mix 1")]),
                    "VLRDTMAK1": Self.first([Self.song(1), button])].mapValues { answer(loggedIn: 1, $0) }
        let visitors = ["FEmusic_liked_playlists": column(#"{"itemSectionRenderer":{"contents":[{"messageRenderer":{"button":\#(button)}}]}}"#),
                        "FEmusic_home": home([Self.card("VLRDCLAK9", "Everybody's"), button]),
                        "VLRDTMAK1": Self.first([Self.song(9), button]), "VLRDTMAK2": Self.first([Self.song(9), button])].mapValues { answer(loggedIn: 0, $0) }
        let path = NSTemporaryDirectory() + "stash-\(UUID().uuidString).db", store = try LibraryStore(path: path), syncer = try Syncer(path: path)
        func turnOn(_ ref: String) throws { try store.setOn(XCTUnwrap(store.playlists().first { $0.ref == ref }).id, true) }
        let (alive, _) = youtube { what, _ in mine[what] }, (dead, _) = youtube { what, _ in visitors[what] }
        _ = try await syncer.sync(alive, named: "y")
        try turnOn("RDTMAK1")
        var report = try await syncer.sync(alive, named: "y")
        XCTAssertTrue(report.isClean && report.newSongs == 1, "a sign-in button alone makes nobody a visitor")

        // Picked, but not read before the sign-in died.
        try turnOn("RDTMAK2")
        let before = try store.playlists()
        report = try await syncer.sync(dead, named: "y")
        XCTAssertEqual(report.problem, .signedOut)
        report = try await syncer.readNew(dead, named: "y")
        XCTAssertEqual(report.problem, .signedOut)
        XCTAssertEqual(try store.playlists(), before)
        XCTAssertEqual(try store.waitingCount(), 1, "a visitor's songs aren't downloaded")
    }

    func testTheLibrarysAlbums() async throws {
        let grid = #"{"contents":{"singleColumnBrowseResultsRenderer":{"tabs":[{"tabRenderer":{"content":{"sectionListRenderer":{"contents":[{"gridRenderer":{"items":[\#(Self.card("MPREb_1", "Album")),\#(Self.card("VLPL1", "Mine")),\#(Self.card("MPREb_1", "Album"))]}}]}}}}]}}}"#
        let page = try String(contentsOf: XCTUnwrap(Bundle.module.url(forResource: "catalog_album", withExtension: "json", subdirectory: "Fixtures")), encoding: .utf8)
        let (client, _) = youtube { what, _ in what == "FEmusic_liked_albums" ? grid : page }
        let read = try await client.albums()
        XCTAssertEqual(read.items, [RemotePlaylist(id: "MPREb_1", name: "Album", revision: "album")])
        XCTAssertTrue(read.isComplete)
        let songs = try await client.tracks(of: "MPREb_1")
        XCTAssertTrue(songs.isComplete)
        XCTAssertGreaterThan(songs.items.count, 3)
        XCTAssertFalse(songs.items.contains { $0.album.isEmpty || $0.artists.isEmpty })
        // No albums at all: a message stands where they would be.
        let (none, _) = youtube { _, _ in #"{"contents":{"singleColumnBrowseResultsRenderer":{"tabs":[{"tabRenderer":{"content":{"sectionListRenderer":{"contents":[]}}}}]}}}"# }
        let nothing = try await none.albums()
        XCTAssertEqual(nothing, Remote([], isComplete: false))
    }

    func testOnlyMixesAreTakenFromHome() async throws {
        func shelf(_ cards: [String]) -> String { "{\"musicCarouselShelfRenderer\":{\"contents\":[\(cards.joined(separator: ","))]}}" }
        let list = "\"contents\":[\(shelf([Self.card("VLRDCLAK1", "Chill"), Self.card("MPREb_1", "Album"), Self.card("VLPL9", "Somebody's")]))],\"continuations\":[{\"nextContinuationData\":{\"continuation\":\"h2\"}}]"
        let one = "{\"contents\":{\"singleColumnBrowseResultsRenderer\":{\"tabs\":[{\"tabRenderer\":{\"content\":{\"sectionListRenderer\":{\(list)}}}}]}}}"
        let two = "{\"continuationContents\":{\"sectionListContinuation\":{\"contents\":[\(shelf([Self.card("RDMM", "My Mix", watch: true), Self.card("VLRDCLAK1", "Chill")]))]}}}"
        let (client, _) = youtube { what, _ in what == "h2" ? two : one }
        let read = try await client.mixes()
        XCTAssertEqual(read.items.map(\.id), ["RDCLAK1", "RDMM"])
        XCTAssertTrue(read.isComplete && read.items.allSatisfy(\.isMix))
        let (half, _) = youtube { what, _ in what == "h2" ? nil : one }
        let partial = try await half.mixes()
        XCTAssertFalse(partial.isComplete)
    }
}
