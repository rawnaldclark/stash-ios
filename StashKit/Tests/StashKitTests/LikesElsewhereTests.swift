import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import StashKit

/// Hearts that go to Spotify and YouTube Music too, against made-up services: from Android's LikeCoordinatorTest and LikeDestinationDispatcherOwnershipTest.
final class LikesElsewhereTests: XCTestCase {
    private var path = "", store: LibraryStore!

    override func setUpWithError() throws {
        path = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).db").path
        store = try LibraryStore(path: path)
    }
    override func tearDown() { try? FileManager.default.removeItem(atPath: path) }

    /// A service that keeps what it is told.
    private actor Taker: LikeTaker {
        var liked: Set<String>, told: [String] = [], tells = true, trouble: (any Error)?, knows: [String: String] = [:]
        init(_ liked: Set<String> = []) { self.liked = liked }
        func set(tells: Bool = true, trouble: (any Error)? = nil, knows: [String: String] = [:]) { (self.tells, self.trouble, self.knows) = (tells, trouble, knows) }
        func isLiked(_ song: String) async -> Bool? { tells ? liked.contains(song) : nil }
        func setLiked(_ song: String, _ isLiked: Bool) async throws {
            if let trouble { throw trouble }
            told.append((isLiked ? "+" : "-") + song)
            if isLiked { liked.insert(song) } else { liked.remove(song) }
        }
        func find(_ song: RemoteTrack) async throws -> String? { knows[song.title] }
    }
    private func likes(at date: Date = Date(timeIntervalSince1970: 1_000_000)) throws -> LikesElsewhere { try LikesElsewhere(path: path, now: { date }, rest: { _ in }) }
    /// A song that streams from [service].
    private func song(_ ref: String, on service: String = "youtubeMusic") throws -> Track {
        let song = try store.file([RemoteTrack(id: ref, title: "Song \(ref)", artists: ["Marlow Vane"], durationMs: 200_000)], from: service)[0]
        return Track(id: -song.id, title: "Song \(ref)", artist: "Marlow Vane", durationMs: 200_000, fileName: "")
    }

    /// Stash liked it in one account; in the next one the like is the listener's own.
    func testALikeInAnotherAccountIsntStashs() async throws {
        let likes = try likes(), before = Taker(), after = Taker(["a"]), a = try song("a", on: "spotify"), b = try song("b", on: "spotify")
        try store.signedIn("one", to: "spotify")
        await likes.want(true, a, on: ["spotify"])
        _ = await likes.send(to: "spotify", before)
        await likes.want(true, b, on: ["spotify"])
        try store.signedOut(of: "spotify")
        XCTAssertTrue(try store.signedIn("two", to: "spotify"))
        await likes.want(false, a, on: ["spotify"])
        let end = await likes.send(to: "spotify", after), told = await (before.told, after.told)
        XCTAssertEqual(told.0, ["+a"])
        XCTAssertEqual(told.1, [], "neither taken away, nor given a heart that was meant for the other account")
        XCTAssertEqual(end, .sent(0))
    }

    /// Signed out and in again as the same one: Stash still knows its own.
    func testTheSameAccountAgainKeepsStashsLikes() async throws {
        let likes = try likes(), there = Taker(), a = try song("a", on: "spotify")
        try store.signedIn("one", to: "spotify")
        await likes.want(true, a, on: ["spotify"])
        _ = await likes.send(to: "spotify", there)
        try store.signedOut(of: "spotify")
        XCTAssertFalse(try store.signedIn("one", to: "spotify"))
        await likes.want(false, a, on: ["spotify"])
        _ = await likes.send(to: "spotify", there)
        let told = await there.told
        XCTAssertEqual(told, ["+a", "-a"])
    }

    func testAHeartGoesOutAndIsTakenBack() async throws {
        let likes = try likes(), there = Taker(), a = try song("a")
        await likes.want(true, a, on: ["youtubeMusic"])
        var state = await likes.state("youtubeMusic")
        XCTAssertEqual(state, .init(.waiting, waiting: 1))
        var end = await likes.send(to: "youtubeMusic", there)
        XCTAssertEqual(end, .sent(1))
        state = await likes.state("youtubeMusic")
        XCTAssertEqual(state, .init())
        await likes.want(false, a, on: ["youtubeMusic"])
        end = await likes.send(to: "youtubeMusic", there)
        XCTAssertEqual(end, .sent(1))
        let told = await there.told
        XCTAssertEqual(told, ["+a", "-a"])
        // On and off before it went out: nothing is said.
        await likes.want(true, a, on: ["youtubeMusic"])
        await likes.want(false, a, on: ["youtubeMusic"])
        end = await likes.send(to: "youtubeMusic", there)
        XCTAssertEqual(end, .sent(0))
    }

    func testALikeThatWasThereStays() async throws {
        let likes = try likes(), there = Taker(["a"]), a = try song("a"), b = try song("b")
        await likes.want(true, a, on: ["youtubeMusic"])
        _ = await likes.send(to: "youtubeMusic", there)
        await likes.want(false, a, on: ["youtubeMusic"])
        _ = await likes.send(to: "youtubeMusic", there)
        var told = await there.told
        XCTAssertEqual(told, [], "it was the listener's own")
        // Where it can't be told it is sent, and never taken back.
        await there.set(tells: false)
        await likes.want(true, b, on: ["youtubeMusic"])
        _ = await likes.send(to: "youtubeMusic", there)
        await likes.want(false, b, on: ["youtubeMusic"])
        _ = await likes.send(to: "youtubeMusic", there)
        told = await there.told
        XCTAssertEqual(told, ["+b"])
    }

    /// The synced list still has a song that the listener has taken out there since: its heart goes out all the same.
    func testTheServiceIsAskedBeforeTheSyncedList() async throws {
        let read = Date(timeIntervalSince1970: 1_000_000), likes = try likes(at: read + 60), there = Taker(), a = try song("a", on: "spotify")
        try store.list(Remote([RemotePlaylist(id: "liked", name: "Liked", count: 1)], isComplete: true), kind: .liked, of: "spotify", at: read)
        try store.fill(try XCTUnwrap(store.playlists().first { $0.kind == .liked }), with: Remote([RemoteTrack(id: "a", title: "Song a", artists: ["Marlow Vane"], durationMs: 200_000)], isComplete: true), at: read)
        XCTAssertEqual(try store.isInLiked("a", of: "spotify", at: read + 60), true)
        for isWanted in [true, false] {
            await likes.want(isWanted, a, on: ["spotify"])
            _ = await likes.send(to: "spotify", there)
        }
        let told = await there.told
        XCTAssertEqual(told, ["+a", "-a"])
    }

    func testSpotifySaysWhetherASongIsSaved() async throws {
        let web = FakeWeb { r, _ in
            switch r.url!.path {
            case "/api/token": return (200, "{\"accessToken\":\"t\",\"accessTokenExpirationTimestampMs\":9999999999000,\"clientId\":\"c\"}", [:])
            case "/v1/clienttoken": return (200, "{\"granted_token\":{\"token\":\"ct\"}}", [:])
            case "/pathfinder/v1/query":
                let asked = URLComponents(url: r.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
                guard asked.first(where: { $0.name == "operationName" })?.value == "areEntitiesInLibrary" else { return (400, "", [:]) }
                let variables = asked.first { $0.name == "variables" }?.value ?? ""
                if variables.contains("spotify:track:half") { return (200, "{\"data\":{\"lookup\":[{\"__typename\":\"TrackResponseWrapper\",\"data\":{\"__typename\":\"Track\",\"saved\":false}}]},\"errors\":[{\"message\":\"no\"}]}", [:]) }
                if variables.contains("spotify:track:odd") { return (200, "{\"data\":{\"lookup\":[{\"__typename\":\"UnknownType\"}]}}", [:]) }
                return (200, "{\"data\":{\"lookup\":[{\"__typename\":\"TrackResponseWrapper\",\"data\":{\"__typename\":\"Track\",\"saved\":\(variables.contains("spotify:track:mine"))}}]}}", [:])
            default: return (200, "", [:])
            }
        }
        let spotify = SpotifyClient(cookie: "c", send: web.send)
        let mine = await spotify.isLiked("mine"), other = await spotify.isLiked("other"), odd = await spotify.isLiked("odd"), half = await spotify.isLiked("half")
        XCTAssertEqual([mine, other, odd, half], [true, false, nil, nil])
    }

    func testASongFromElsewhereIsLookedFor() async throws {
        let likes = try likes(), there = Taker(), a = try song("a"), b = try song("b")
        await there.set(knows: ["Song a": "spotifyA"])
        await likes.want(true, a, on: ["spotify"])
        await likes.want(true, b, on: ["spotify"])
        let end = await likes.send(to: "spotify", there)
        XCTAssertEqual(end, .sent(1))
        let told = await there.told, state = await likes.state("spotify")
        XCTAssertEqual(told, ["+spotifyA"])
        XCTAssertEqual(state, .init(missing: "Song b"), "one that isn't there is let go, and named")
        await likes.want(false, a, on: ["spotify"])
        await there.set()
        _ = await likes.send(to: "spotify", there)
        let after = await there.told, now = await likes.state("spotify")
        XCTAssertEqual(now, .init(), "that was about the heart before")
        XCTAssertEqual(after, ["+spotifyA", "-spotifyA"], "it is remembered which one it was")
    }

    func testTroubleHoldsTheRest() async throws {
        let likes = try likes(), there = Taker(), a = try song("a"), b = try song("b")
        await likes.want(true, a, on: ["youtubeMusic"])
        await likes.want(true, b, on: ["youtubeMusic"])
        await there.set(trouble: URLError(.notConnectedToInternet))
        var end = await likes.send(to: "youtubeMusic", there), state = await likes.state("youtubeMusic")
        XCTAssertEqual(end, .held(0))
        XCTAssertEqual(state, .init(.offline, waiting: 2))
        await there.set(trouble: ServiceProblem.signedOut)
        end = await likes.send(to: "youtubeMusic", there)
        state = await likes.state("youtubeMusic")
        XCTAssertEqual(end, .signedOut)
        XCTAssertEqual(state, .init(.signedOut, waiting: 2))
        await there.set(trouble: ServiceProblem.refused(429))
        for _ in 0..<20 { end = await likes.send(to: "youtubeMusic", there) }
        state = await likes.state("youtubeMusic")
        XCTAssertEqual(state, .init(.needsYou, waiting: 2), "both were tried ten times")
        await there.set()
        end = await likes.send(to: "youtubeMusic", there)
        XCTAssertEqual(end, .sent(0))
        end = await likes.send(to: "youtubeMusic", there, byHand: true)
        XCTAssertEqual(end, .sent(2))
        // Switched off, what waits goes nowhere, and what Stash liked is still known as its own.
        await likes.want(false, a, on: ["youtubeMusic"])
        await likes.forget("youtubeMusic")
        end = await likes.send(to: "youtubeMusic", there)
        XCTAssertEqual(end, .sent(0))
        await likes.want(false, a, on: ["youtubeMusic"])
        end = await likes.send(to: "youtubeMusic", there)
        XCTAssertEqual(end, .sent(1))
    }

    /// For when Spotify doesn't answer: its Liked list, as it was synced, says what it can.
    func testSpotifysLikedListSaysWhatIsThere() throws {
        let read = Date(timeIntervalSince1970: 1_000_000), song = { (id: String) in RemoteTrack(id: id, title: id, artists: ["A"], durationMs: 1) }
        XCTAssertNil(try store.isInLiked("a", of: "spotify", at: read), "it was never synced")
        try store.list(Remote([RemotePlaylist(id: "liked", name: "Liked", count: 1)], isComplete: true), kind: .liked, of: "spotify", at: read)
        let list = try XCTUnwrap(store.playlists().first { $0.kind == .liked })
        try store.fill(list, with: Remote([song("a")], isComplete: false), at: read)
        XCTAssertEqual(try store.isInLiked("a", of: "spotify", at: read), true)
        XCTAssertNil(try store.isInLiked("b", of: "spotify", at: read), "not all of it was read")
        try store.fill(list, with: Remote([song("a")], isComplete: true), at: read)
        XCTAssertEqual(try store.isInLiked("b", of: "spotify", at: read), false)
        XCTAssertNil(try store.isInLiked("b", of: "spotify", at: read + 3_700), "it may have been liked since")
        XCTAssertEqual(try store.isInLiked("a", of: "spotify", at: read + 86_400), true)
        XCTAssertNil(try store.isInLiked("a", of: "spotify", at: read + 8 * 86_400))
        XCTAssertNil(try store.isInLiked("a", of: "youtubeMusic", at: read))
    }

    /// Taken for "it isn't there", every heart was dropped and said to be up to date: seen on a real iPhone.
    func testASearchThatCantBeReadIsNoAnswer() throws {
        let song = "{\"__typename\":\"Track\",\"uri\":\"spotify:track:x1\",\"name\":\"Late Drives\"}"
        let songs = { (json: String) in SpotifyClient.searchedSongs(JSON(Data(json.utf8))!)?.map(\.id) }
        XCTAssertEqual(songs("{\"data\":{\"search\":{\"tracks\":{\"items\":[{\"track\":\(song)}]}}}}"), ["x1"])
        XCTAssertEqual(songs("{\"data\":{\"searchV2\":{\"tracksV2\":{\"items\":[{\"item\":{\"data\":\(song)}}]}}}}"), ["x1"])
        XCTAssertEqual(songs("{\"data\":{\"search\":{\"tracks\":{\"items\":[]}}}}"), [])
        XCTAssertNil(songs("{\"data\":{\"search\":{\"songs\":{\"items\":[{\"track\":\(song)}]}}}}"))
        XCTAssertNil(songs("{\"data\":{\"search\":{\"tracks\":{\"items\":[{\"song\":\(song)}]}}}}"))
        XCTAssertNil(songs("{\"errors\":[{\"message\":\"no\"}]}"))
    }

    func testHowTheServicesAreTold() async throws {
        let web = FakeWeb { r, _ in
            switch r.url!.path {
            case "/api/token": return (200, "{\"accessToken\":\"t\",\"accessTokenExpirationTimestampMs\":9999999999000,\"clientId\":\"c\"}", [:])
            case "/v1/clienttoken": return (200, "{\"granted_token\":{\"token\":\"ct\"}}", [:])
            case "/pathfinder/v1/query":
                if r.httpMethod == "POST" { return (200, "{\"data\":{}}", [:]) }
                return (200, "{\"data\":{\"search\":{\"tracks\":{\"items\":[{\"track\":{\"__typename\":\"Track\",\"uri\":\"spotify:track:x1\",\"name\":\"Late Drives\",\"duration\":{\"totalMilliseconds\":200000},\"artists\":{\"items\":[{\"profile\":{\"name\":\"Marlow Vane\"}}]}}}]}}}}", [:])
            default: return (200, "", [:])
            }
        }
        let spotify = SpotifyClient(cookie: "c", send: web.send)
        try await spotify.setLiked("x1", true)
        let found = try await spotify.find(RemoteTrack(id: "", title: "Late Drives", artists: ["Marlow Vane"], durationMs: 200_000))
        XCTAssertEqual(found, "x1")
        let none = try await spotify.find(RemoteTrack(id: "", title: "Another Song", artists: ["Marlow Vane"], durationMs: 200_000))
        XCTAssertNil(none)
        let sent = await web.requests, change = try XCTUnwrap(sent.first { $0.httpMethod == "POST" && $0.url?.path == "/pathfinder/v1/query" })
        XCTAssertNil(change.url?.query)
        let body = try XCTUnwrap(JSON(change.httpBody ?? Data()))
        XCTAssertEqual(body["operationName"]?.text, "addToLibrary")
        XCTAssertEqual(body["variables"]?["libraryItemUris"]?.array?.first?.text, "spotify:track:x1")
    }
}
