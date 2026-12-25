import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import StashKit

/// The places a read has told of.
actor Places {
    private(set) var all: [ReadPlace] = []
    func keep(_ place: ReadPlace) { all.append(place) }
}

final class SpotifyLibraryTests: XCTestCase {
    /// A signed-in Spotify whose queries are answered by [answer] (nil = a server error).
    private func spotify(_ answer: @escaping @Sendable (_ operation: String, _ variables: JSON) -> String?) -> (SpotifyClient, FakeWeb) {
        let web = FakeWeb { r, _ in
            switch r.url!.path {
            case "/api/token": return (200, "{\"accessToken\":\"t\",\"accessTokenExpirationTimestampMs\":9999999999000,\"clientId\":\"c\"}", [:])
            case "/v1/clienttoken": return (200, "{\"granted_token\":{\"token\":\"ct\"}}", [:])
            case "/pathfinder/v1/query":
                let q = URLComponents(url: r.url!, resolvingAgainstBaseURL: false)!.queryItems!
                func value(_ n: String) -> String { q.first { $0.name == n }!.value! }
                return answer(value("operationName"), JSON(Data(value("variables").utf8))!).map { (200, $0, [:]) } ?? (500, "", [:])
            default: return (200, "", [:])
            }
        }
        return (SpotifyClient(cookie: "c", send: web.send), web)
    }

    private static func item(_ n: Int, uri: String? = nil) -> String {
        """
        {"addedAt":{"isoString":"2024-05-0\(n % 9 + 1)T12:00:00Z"},"itemV2":{"data":{"__typename":"Track","uri":"\(uri ?? "spotify:track:t\(n)")","name":"Song \(n)",
        "trackDuration":{"totalMilliseconds":61000},"artists":{"items":[{"profile":{"name":"A"}},{"profile":{"name":"B"}}]},"contentRating":{"label":"EXPLICIT"},
        "albumOfTrack":{"name":"Al","coverArt":{"sources":[{"url":"s","width":64},{"url":"l","width":640},{"url":"m","width":300}]}}}}}
        """
    }

    private static func playlist(_ items: [String], total: Int?) -> String {
        "{\"data\":{\"playlistV2\":{\"revisionId\":\"r1\",\"content\":{\(total.map { "\"totalCount\":\($0)," } ?? "")\"items\":[\(items.joined(separator: ","))]}}}}"
    }

    private static func page(_ all: [String], _ v: JSON) -> [String] {
        Array(all.dropFirst(Int(v["offset"]!.number!)).prefix(Int(v["limit"]!.number!)))
    }

    func testAPlaylistIsReadToItsEndPastThingsThatArentSongs() async throws {
        var all = (0..<230).map { Self.item($0) }
        all[5] = Self.item(5, uri: "spotify:episode:e")
        all[105] = Self.item(105, uri: "spotify:local:x")
        let items = all
        let (client, _) = spotify { _, v in Self.playlist(Self.page(items, v), total: 230) }
        let read = try await client.tracks(of: "p")
        XCTAssertEqual(read.items.count, 228)
        XCTAssertTrue(read.isComplete)
        XCTAssertEqual(read.revision, "r1")
        XCTAssertEqual(read.items[0], RemoteTrack(id: "t0", title: "Song 0", artists: ["A", "B"], album: "Al", artURL: "l", durationMs: 61000, explicit: true))
    }

    func testAMissingPieceIsNeverCalledComplete() async throws {
        let items = (0..<230).map { Self.item($0) }
        let (failing, _) = spotify { _, v in v["offset"] == .number(100) ? nil : Self.playlist(Self.page(items, v), total: 230) }
        var read = try await failing.tracks(of: "p")
        XCTAssertEqual(read.items.count, 100)
        XCTAssertFalse(read.isComplete)
        let (short, _) = spotify { _, _ in Self.playlist([Self.item(1)], total: 40) }
        read = try await short.tracks(of: "p")
        XCTAssertFalse(read.isComplete)
        let (strange, _) = spotify { _, _ in Self.playlist([Self.item(1), "{\"itemV3\":{}}"], total: 2) }
        read = try await strange.tracks(of: "p")
        XCTAssertFalse(read.isComplete)
    }

    private static func odd(_ wrapper: String, _ data: String) -> String { "{\"itemV2\":{\"__typename\":\"\(wrapper)\",\"data\":\(data)}}" }
    private static func odd(_ wrapper: String, type: String) -> String { odd(wrapper, "{\"__typename\":\"\(type)\"}") }

    /// iOS stops a sync half a minute after Stash is left: the next one goes on where it was.
    func testALongPlaylistIsReadOnFromWhereItWasCutOff() async throws {
        let items = (0..<1250).map { Self.item($0) }
        let (down, _) = spotify { _, v in Self.playlist(Self.page(items, v), total: 1250) }
        let kept = Places()
        _ = try await down.tracks(of: "p", from: nil) { await kept.keep($0) }
        let places = await kept.all, place = try XCTUnwrap(places.first)
        XCTAssertEqual(places.count, 1)
        XCTAssertEqual(place.next, "1000")
        XCTAssertEqual(place.songs.count, 1000)
        XCTAssertEqual(try JSONDecoder().decode(ReadPlace.self, from: JSONEncoder().encode(place)), place)

        let (client, web) = spotify { _, v in Self.playlist(Self.page(items, v), total: 1250) }
        let read = try await client.tracks(of: "p", from: place) { _ in }
        XCTAssertTrue(read.isComplete)
        XCTAssertEqual(read.revision, "r1")
        XCTAssertEqual(read.items.map(\.id), (0..<1250).map { "t\($0)" })
        XCTAssertEqual(web.requests(to: "/pathfinder/v1/query").count, 4, "one to see that it is the same list, and the three pages left")

        // It has changed since: from the start.
        let (changed, _) = spotify { _, v in Self.playlist(Self.page(Array(items.dropFirst()), v), total: 1249) }
        let anew = try await changed.tracks(of: "p", from: place) { _ in }
        XCTAssertTrue(anew.isComplete)
        XCTAssertEqual(anew.items.map(\.id), (1..<1250).map { "t\($0)" })
    }

    func testAReadThatIsStoppedSaysHowFarItGot() async throws {
        let items = (0..<500).map { Self.item($0) }, kept = Places()
        let (client, _) = spotify { _, v in
            if v["offset"] == .number(300) { withUnsafeCurrentTask { $0?.cancel() } }
            return Self.playlist(Self.page(items, v), total: 500)
        }
        do {
            _ = try await Task { try await client.tracks(of: "p", from: nil) { await kept.keep($0) } }.value
            XCTFail("it was stopped")
        } catch is CancellationError {}
        let next = await kept.all.last?.next
        XCTAssertTrue(["300", "400"].contains(next), next ?? "no place")
    }

    func testWhatSpotifyNoLongerHasDoesntMakeAPlaylistIncomplete() async throws {
        let gone = [Self.odd("TrackResponseWrapper", type: "NotFound"), Self.odd("LocalTrackResponseWrapper", type: "LocalTrack"),
                    Self.odd("EpisodeOrChapterResponseWrapper", type: "Chapter"), Self.odd("PodcastOrAudiobookResponseWrapper", type: "Audiobook")]
        var (client, _) = spotify { _, _ in Self.playlist([Self.item(1)] + gone + [Self.item(2)], total: 6) }
        var read = try await client.tracks(of: "p")
        XCTAssertEqual(read.items.map(\.id), ["t1", "t2"])
        XCTAssertTrue(read.isComplete)
        XCTAssertEqual(read.revision, "r1")
        (client, _) = spotify { _, _ in Self.playlist(gone, total: 4) }
        read = try await client.tracks(of: "p")
        XCTAssertTrue(read.items.isEmpty && read.isComplete, "nothing left that Stash could keep")
        // Too few of them is still too few.
        (client, _) = spotify { _, _ in Self.playlist([Self.item(1)] + gone, total: 6) }
        read = try await client.tracks(of: "p")
        XCTAssertFalse(read.isComplete)
    }

    func testWhatMayBeASongNextTimeIsReadAgainAndEmptiesNothing() async throws {
        let blanks = [Self.odd("TrackResponseWrapper", type: "GenericError"), Self.odd("TrackResponseWrapper", type: "RestrictedContent"),
                      Self.odd("TrackResponseWrapper", "null"), "{\"itemV2\":null}", "{\"itemV2\":{}}", "null",
                      "{\"itemV2\":{\"__typename\":\"UnknownType\",\"uri\":\"spotify:clip:x\"}}"]
        for blank in blanks {
            // On the second page, as the revision comes with the first.
            let items = (0..<100).map { Self.item($0) } + [blank]
            let (client, _) = spotify { _, v in Self.playlist(Self.page(items, v), total: 101) }
            let read = try await client.tracks(of: "p")
            XCTAssertEqual(read.items.count, 100)
            XCTAssertTrue(read.isComplete, blank)
            XCTAssertNil(read.revision, "with it, the next sync would skip the playlist")
            let (none, _) = spotify { _, _ in Self.playlist([blank], total: 1) }
            do { _ = try await none.tracks(of: "p"); XCTFail(blank) } catch {}
        }
        // Holes that come with an error: part of the page failed.
        let failed = Self.playlist([Self.item(1), "{\"itemV2\":null}"], total: 2).dropLast() + ",\"errors\":[{\"message\":\"x\"}]}"
        let (client, _) = spotify { _, _ in String(failed) }
        let read = try await client.tracks(of: "p")
        XCTAssertFalse(read.isComplete)
    }

    func testALikedSongSpotifyNoLongerHasIsLeftOut() async throws {
        @Sendable func liked(_ items: [String]) -> String { "{\"data\":{\"me\":{\"library\":{\"tracks\":{\"totalCount\":\(items.count),\"items\":[\(items.joined(separator: ","))]}}}}}" }
        @Sendable func gone(_ type: String) -> String { "{\"track\":{\"_uri\":\"spotify:track:gone\",\"data\":{\"__typename\":\"\(type)\"}}}" }
        var (client, _) = spotify { _, _ in liked([Self.item(1), gone("NotFound"), gone("GenericError")]) }
        var read = try await client.likedSongs()
        XCTAssertEqual(read.items.map(\.id), ["t1"])
        XCTAssertTrue(read.isComplete)
        (client, _) = spotify { _, _ in liked([gone("GenericError")]) }
        read = try await client.likedSongs()
        XCTAssertTrue(read.items.isEmpty && !read.isComplete)
    }

    func testEmptyIsOnlyBelievedWhenSpotifyCountsNothing() async throws {
        let (empty, _) = spotify { _, _ in Self.playlist([], total: 0) }
        let read = try await empty.tracks(of: "p")
        XCTAssertEqual(read, Remote([], isComplete: true, revision: "r1"))
        let (podcasts, _) = spotify { _, _ in Self.playlist([Self.item(1, uri: "spotify:episode:e")], total: 1) }
        let none = try await podcasts.tracks(of: "p")
        XCTAssertTrue(none.items.isEmpty && none.isComplete)
        for body in [Self.playlist([], total: nil), Self.playlist([], total: 12), "{\"errors\":[{\"message\":\"x\"}],\"data\":null}", "{\"data\":{\"playlistV2\":{}}}"] {
            let (bad, _) = spotify { _, _ in body }
            do { _ = try await bad.tracks(of: "p"); XCTFail(body) } catch {}
        }
    }

    func testPlaylistsInFoldersAreFound() async throws {
        func row(_ type: String, _ uri: String) -> String { "{\"item\":{\"data\":{\"__typename\":\"\(type)\",\"uri\":\"\(uri)\",\"name\":\"N\",\"images\":null,\"revisionId\":\"r\"}}}" }
        func library(_ rows: [String]) -> String { "{\"data\":{\"me\":{\"libraryV3\":{\"items\":[\(rows.joined(separator: ","))]}}}}" }
        let root = library([row("Playlist", "spotify:playlist:a"), row("Folder", "spotify:user:u:folder:1"), row("PseudoPlaylist", "spotify:collection:tracks")])
        let folder = library([row("Playlist", "spotify:playlist:b"), row("Playlist", "spotify:playlist:a"), row("Folder", "spotify:user:u:folder:1")])
        let (client, _) = spotify { _, v in v["folderUri"] == nil ? root : folder }
        let read = try await client.playlists()
        XCTAssertEqual(read.items.map(\.id), ["a", "b"])
        XCTAssertEqual(read.items[0].revision, "r")
        XCTAssertTrue(read.isComplete)
        let (broken, _) = spotify { _, v in v["folderUri"] == nil ? root : nil }
        let partial = try await broken.playlists()
        XCTAssertEqual(partial.items.map(\.id), ["a"])
        XCTAssertFalse(partial.isComplete)
    }

    func testLikedSongsAndTheirOrder() async throws {
        let items = [1, 3, 2].map { Self.item($0) }.joined(separator: ",")
        let (client, _) = spotify { _, _ in "{\"data\":{\"me\":{\"library\":{\"tracks\":{\"totalCount\":3,\"items\":[\(items)]}}}}}" }
        let read = try await client.likedSongs()
        XCTAssertTrue(read.isComplete)
        XCTAssertEqual(likedOrder(read.items).map(\.id), ["t3", "t2", "t1"])

        func song(_ id: String, _ at: Double? = nil) -> RemoteTrack { RemoteTrack(id: id, title: id, artists: [], addedAt: at.map(Date.init(timeIntervalSince1970:))) }
        let undated = [song("a"), song("b"), song("new"), song("dated", 5)]
        XCTAssertEqual(likedOrder(undated, before: ["b", "a"]).map(\.id), ["dated", "new", "b", "a"])
        XCTAssertEqual(likedOrder([song("a"), song("b")]).map(\.id), ["a", "b"])
    }

    func testDates() {
        let dates = AddedDates(), noon = Date(timeIntervalSince1970: 1_714_737_600)
        let same: [JSON] = [.string("2024-05-03T12:00:00Z"), .string("2024-05-03T12:00:00.000Z"), .string("2024-05-03T14:00:00+02:00"), .number(1_714_737_600), .string("1714737600000")]
        for value in same { XCTAssertEqual(dates.read(value), noon, "\(value)") }
        XCTAssertNil(dates.read(.string("yesterday")))
    }

    func testOnlyTheListenersOwnMixesAreMixes() async throws {
        func card(_ id: String, _ name: String, _ owner: String?) -> String {
            let by = owner.map { ",\"ownerV2\":{\"data\":{\"uri\":\"spotify:user:\($0)\"}}" } ?? ""
            return "{\"content\":{\"data\":{\"__typename\":\"Playlist\",\"uri\":\"spotify:playlist:\(id)\",\"name\":\"\(name)\"\(by)}}}"
        }
        let cards = [card("37i9dQZF1E1", "Daily Mix 1", "spotify"), card("37i9dQZF1Dx", "Disco Fever", "spotify"), card("37i9dQZF1E2", "Indie Mix", "spotify"),
                     card("mine", "My list", "rawn"), card("odd", "Jump back in", nil)].joined(separator: ",")
        let home = "{\"data\":{\"home\":{\"sectionContainer\":{\"sections\":{\"items\":[{\"sectionItems\":{\"items\":[\(cards)]}}]}}}}}"
        func result(_ id: String, _ name: String) -> String { "{\"data\":{\"uri\":\"spotify:playlist:\(id)\",\"name\":\"\(name)\"}}" }
        let results = [result("37i9dQZEVXa", "Discover Weekly"), result("stranger", "Your Top Songs 2015"), result("37i9dQZF1E1", "Daily Mix 1")].joined(separator: ",")
        let search = "{\"data\":{\"search\":{\"playlists\":{\"items\":[\(results)]}}}}"
        let (client, _) = spotify { operation, _ in operation == "home" ? home : search }
        let read = try await client.mixes()
        XCTAssertEqual(read.items.map(\.name), ["Daily Mix 1", "Indie Mix", "Discover Weekly"])
        XCTAssertTrue(read.isComplete && read.items.allSatisfy(\.isMix))
        let (noHome, _) = spotify { operation, _ in operation == "home" ? nil : search }
        let partial = try await noHome.mixes()
        XCTAssertEqual(partial.items.map(\.name), ["Discover Weekly", "Daily Mix 1"])
        XCTAssertFalse(partial.isComplete)
    }
}
