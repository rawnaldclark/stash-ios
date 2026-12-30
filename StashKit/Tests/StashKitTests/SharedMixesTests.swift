import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import StashKit

/// Sharing a mix by link and following one, against a made-up server: from Android's SharedMixRepositoryTest and ShareLinksTest.
final class SharedMixesTests: XCTestCase {
    /// Keeps mixes as the real one does: whole, with a version that goes up, and a mark where one was taken down.
    private final class Site: @unchecked Sendable {
        struct Mix { var doc: [String: Any], key: String, version = 1, isGone = false }
        private let lock = NSLock()
        private var kept: [String: Mix] = [:], log: [String] = [], down = false, code: Int?, isNameUnknown = false

        var mixes: [String: Mix] { lock.withLock { kept } }
        var asked: [String] { lock.withLock { defer { log = [] }; return log } }
        func set(down: Bool = false, code: Int? = nil, isNameUnknown: Bool = false) { lock.withLock { (self.down, self.code, self.isNameUnknown) = (down, code, isNameUnknown) } }
        func change(_ id: String, _ work: (inout Mix) -> Void) { lock.withLock { work(&kept[id]!) } }

        func answer(_ request: URLRequest) throws -> (Data, HTTPURLResponse) {
            try lock.withLock {
                let url = request.url!, path = url.path, method = request.httpMethod ?? "GET", parts = path.split(separator: "/").map(String.init)
                log.append("\(method) \(path)")
                if down { throw URLError(.timedOut) }
                if isNameUnknown, url.host == "stashfm.app" { throw URLError(.cannotFindHost) }
                func reply(_ code: Int, _ fields: [String: Any] = [:]) throws -> (Data, HTTPURLResponse) {
                    (try JSONSerialization.data(withJSONObject: fields), HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: nil)!)
                }
                if let code { return try reply(code) }
                let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:], doc = body["doc"] as? [String: Any] ?? [:]
                XCTAssertEqual(parts.prefix(2), ["v1", "mixes"])
                if method == "POST" {
                    let key = body["editKey"] as? String ?? ""
                    XCTAssertNotNil(key.range(of: "^[A-Za-z0-9_-]{43}$", options: .regularExpression), key)
                    XCTAssertFalse(kept.values.contains { $0.key == key })
                    let id = "Mix0000\(kept.count + 1)"
                    kept[id] = Mix(doc: doc, key: key)
                    return try reply(201, ["id": id, "version": 1])
                }
                guard let id = parts.dropFirst(2).first, let mix = kept[id] else { return try reply(404) }
                if mix.isGone { return try reply(410) }
                switch method {
                case "PUT", "DELETE":
                    guard request.value(forHTTPHeaderField: "X-Stash-Edit-Key") == mix.key else { return try reply(403) }
                    if method == "DELETE" {
                        kept[id]?.isGone = true
                        return try reply(200)
                    }
                    let version = max(mix.version, body["baseVersion"] as? Int ?? 0) + 1
                    (kept[id]!.doc, kept[id]!.version) = (doc, version)
                    return try reply(200, ["version": version])
                default:
                    if parts.last == "version" { return try reply(200, ["version": mix.version]) }
                    return try reply(200, mix.doc.merging(["id": id, "version": mix.version, "updatedAt": 1_797_000_000]) { a, _ in a })
                }
            }
        }
    }

    /// One phone: a library in a file, and what shares from it.
    private final class Phone {
        let store: LibraryStore, shared: SharedMixes, path: String
        var now: Date { clock.now }
        private let clock: Clock
        final class Clock: @unchecked Sendable { var now = Date(timeIntervalSince1970: 1_797_500_000) }

        init(_ site: Site) throws {
            path = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).db").path
            store = try LibraryStore(path: path)
            let clock = Clock()
            self.clock = clock
            shared = try SharedMixes(path: path, send: { try site.answer($0) }, now: { clock.now })
        }
        deinit { for end in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + end) } }

        func wait(hours: Double) { clock.now += hours * 3600 }
        func song(_ n: Int, of service: String = "spotify", art: String? = nil) throws -> Int64 {
            let id = service == "spotify" ? String(format: "%022d", n) : String(format: "video%06d", n)
            return -(try store.file(RemoteTrack(id: id, title: "Song \(n)", artists: ["Act \(n)", "Guest"], album: "Album \(n)", artURL: art, durationMs: 200_000 + n), of: service))
        }
        func playlist(_ name: String, _ songs: [Int64]) throws -> Int64 { try XCTUnwrap(try store.makePlaylist(name, with: songs, at: now)) }
        func names(_ playlist: Int64) throws -> [String] { try store.songs(in: playlist).map(\.song.title) }
        func find(_ id: Int64) throws -> Playlist { try XCTUnwrap(try store.playlists().first { $0.id == id }) }
    }

    private func titles(_ doc: [String: Any]) -> [String] { (doc["tracks"] as? [[String: Any]] ?? []).compactMap { $0["t"] as? String } }

    func testWhatALinkTells() async throws {
        let site = Site(), phone = try Phone(site)
        let songs = [try phone.song(1, art: "https://i.scdn.co/image/ab"), try phone.song(2, of: "youtubeMusic", art: "https://example.com/tracks.me"), try phone.song(3, art: "https://i.scdn.co/image/ab")]
        let list = try phone.playlist("Late Drives", songs)
        let link = try await phone.shared.share(.playlist(list), as: "  Late Drives  ", by: " ", keepsUpdated: true)
        XCTAssertEqual(link.address, "https://stashfm.app/m/Mix00001")
        XCTAssertTrue(link.isMine)
        XCTAssertNil(link.by, "no name was given, so none goes along")
        let doc = try XCTUnwrap(site.mixes["Mix00001"]).doc
        XCTAssertEqual(doc["v"] as? Int, 1)
        XCTAssertEqual(doc["name"] as? String, "Late Drives")
        XCTAssertNil(doc["sharedBy"])
        XCTAssertEqual(doc["covers"] as? [String], ["https://i.scdn.co/image/ab"], "each one once, and none from anywhere else")
        let tracks = try XCTUnwrap(doc["tracks"] as? [[String: Any]])
        XCTAssertEqual(tracks[0] as NSDictionary, ["t": "Song 1", "a": "Act 1, Guest", "al": "Album 1", "d": 200_001, "sp": "0000000000000000000001"] as NSDictionary)
        XCTAssertEqual(tracks[1]["yt"] as? String, "video000002")
        XCTAssertEqual(tracks.map { Set($0.keys).subtracting(["t", "a", "al", "d", "sp", "yt"]).count }, [0, 0, 0])

        // Asked again there is the same link, and no second one.
        let again = try await phone.shared.share(.playlist(list), as: "Other", by: nil, keepsUpdated: false)
        XCTAssertEqual(again, link)
        XCTAssertEqual(site.mixes.count, 1)
        let links = try await phone.shared.links()
        XCTAssertEqual(links, [.playlist(list): link])
    }

    func testOnlyWhatChangedIsSent() async throws {
        let site = Site(), phone = try Phone(site), first = try phone.song(1), second = try phone.song(2)
        let list = try phone.playlist("Late Drives", [first]), quiet = try phone.playlist("Quiet", [first])
        _ = try await phone.shared.share(.playlist(list), as: "Late Drives", by: "Ines", keepsUpdated: true)
        _ = try await phone.shared.share(.playlist(quiet), as: "Quiet", by: nil, keepsUpdated: false)
        _ = site.asked
        var isDone = await phone.shared.publish()
        XCTAssertTrue(isDone)
        XCTAssertEqual(site.asked, [], "nothing is new")

        try phone.store.save([second], to: list, at: phone.now)
        try phone.store.save([second], to: quiet, at: phone.now)
        site.set(down: true)
        isDone = await phone.shared.publish()
        XCTAssertFalse(isDone, "it is tried again")
        site.set()
        isDone = await phone.shared.publish()
        XCTAssertTrue(isDone)
        XCTAssertEqual(titles(site.mixes["Mix00001"]!.doc), ["Song 1", "Song 2"])
        XCTAssertEqual(site.mixes["Mix00001"]!.version, 2)
        XCTAssertEqual(titles(site.mixes["Mix00002"]!.doc), ["Song 1"], "that one isn't kept up to date")
        // Switched on, what was changed meanwhile goes out.
        try await phone.shared.setUpdated(.playlist(quiet), true)
        await phone.shared.publish()
        XCTAssertEqual(titles(site.mixes["Mix00002"]!.doc), ["Song 1", "Song 2"])

        // A new name goes along, where the link had the same one.
        try phone.store.rename(list, to: "Night Drives")
        await phone.shared.publish()
        XCTAssertEqual(site.mixes["Mix00001"]!.doc["name"] as? String, "Night Drives")
        // Its followers keep what they have when it is emptied.
        for song in try phone.store.songs(in: list) { try phone.store.take(song.id, from: list) }
        _ = site.asked
        isDone = await phone.shared.publish()
        XCTAssertTrue(isDone)
        XCTAssertEqual(site.asked, [])
    }

    func testALinkIsTakenDown() async throws {
        let site = Site(), phone = try Phone(site), song = try phone.song(1)
        let list = try phone.playlist("One", [song]), other = try phone.playlist("Two", [song])
        for id in [list, other] { _ = try await phone.shared.share(.playlist(id), as: "A mix", by: nil, keepsUpdated: true) }
        site.set(down: true)
        do {
            try await phone.shared.stop(.playlist(list))
            XCTFail("it is still up")
        } catch { XCTAssertEqual(error as? ShareTrouble, .notStopped) }
        var links = try await phone.shared.links()
        XCTAssertEqual(links.count, 2)
        // The playlist that is removed takes its link along, now or later.
        try phone.store.removePlaylist(other)
        await phone.shared.tidy()
        XCTAssertFalse(site.mixes["Mix00002"]!.isGone)
        site.set()
        await phone.shared.tidy()
        XCTAssertTrue(site.mixes["Mix00002"]!.isGone)
        try await phone.shared.stop(.playlist(list))
        XCTAssertTrue(site.mixes["Mix00001"]!.isGone)
        links = try await phone.shared.links()
        XCTAssertEqual(links, [:])
        _ = site.asked
        await phone.shared.tidy()
        XCTAssertEqual(site.asked, [], "each once")
        // Shared again it gets a new one.
        let link = try await phone.shared.share(.playlist(list), as: "A mix", by: nil, keepsUpdated: true)
        XCTAssertEqual(link.id, "Mix00003")
        // Taken down with another copy of the library: this one lets go of it.
        site.change("Mix00003") { $0.isGone = true }
        try phone.store.save([try phone.song(2)], to: list, at: phone.now)
        await phone.shared.publish()
        links = try await phone.shared.links()
        XCTAssertEqual(links, [:])
        await phone.shared.tidy()
        XCTAssertEqual(site.asked.filter { $0.hasPrefix("DELETE") }, [])
    }

    func testAFollowedMixIsAsItsOwnerHasIt() async throws {
        let site = Site(), owner = try Phone(site), friend = try Phone(site)
        let list = try owner.playlist("Late Drives", [try owner.song(1, art: "https://i.scdn.co/image/ab"), try owner.song(2, of: "youtubeMusic"), try owner.song(3)])
        let id = try await owner.shared.share(.playlist(list), as: "Late Drives", by: "Ines", keepsUpdated: true).id
        // The friend has two of them: one from Spotify too, one as a file.
        let same = try friend.song(1), file = try friend.store.add(Track(title: "Song 3", artist: "Act 3, Guest", album: "Album 3", durationMs: 200_003, fileName: "three.m4a", addedAt: friend.now))

        let mix = try await friend.shared.open(id)
        XCTAssertEqual(mix.by, "Ines")
        XCTAssertEqual(mix.songs.count, 3)
        XCTAssertEqual(mix.durationMs, 600_006)
        XCTAssertEqual(mix.updatedAt, Date(timeIntervalSince1970: 1_797_000_000))
        let followed = try await friend.shared.follow(mix), again = try await friend.shared.follow(mix)
        XCTAssertEqual(followed, again)
        var here = try friend.find(followed)
        XCTAssertTrue(here.isFollowed)
        XCTAssertFalse(here.isOwn)
        XCTAssertFalse(here.isOn, "nothing is downloaded by that")
        XCTAssertNotNil(here.syncedAt)
        XCTAssertEqual(here.artURL, "https://i.scdn.co/image/ab")
        let songs = try friend.store.songs(in: followed)
        XCTAssertEqual(songs.map(\.song.title), ["Song 1", "Song 2", "Song 3"])
        XCTAssertEqual(songs[0].id, -same)
        XCTAssertEqual(songs[1].service, "youtubeMusic")
        XCTAssertEqual(songs[1].song.artURL, "https://i.ytimg.com/vi/video000002/hqdefault.jpg")
        XCTAssertEqual(songs[2].trackID, file.id)
        var place = try await friend.shared.place(of: id)
        XCTAssertEqual(place?.what, .playlist(followed))
        XCTAssertEqual(place?.isMine, false)
        place = try await owner.shared.place(of: id)
        XCTAssertEqual(place?.isMine, true)

        // Not asked for again within six hours, unless a sync asks.
        _ = site.asked
        try owner.store.take(-(try owner.song(2, of: "youtubeMusic")), from: list)
        try owner.store.save([try owner.song(4)], to: list, at: owner.now)
        await owner.shared.publish()
        _ = site.asked
        friend.wait(hours: 5)
        var isNew = await friend.shared.look()
        XCTAssertFalse(isNew)
        XCTAssertEqual(site.asked, [])
        friend.wait(hours: 2)
        isNew = await friend.shared.look()
        XCTAssertTrue(isNew)
        XCTAssertEqual(try friend.names(followed), ["Song 1", "Song 3", "Song 4"])
        XCTAssertEqual(try friend.store.songs(in: followed).map(\.joinedAt), [Date(timeIntervalSince1970: 1_797_500_000), Date(timeIntervalSince1970: 1_797_500_000), friend.now], "a song keeps the day it came")
        isNew = await friend.shared.look(all: true)
        XCTAssertFalse(isNew)
        XCTAssertEqual(site.asked.last, "GET /v1/mixes/\(id)/version")

        // The owner's name for it is the one it has here.
        try friend.store.rename(followed, to: "Mine")
        here = try friend.find(followed)
        XCTAssertEqual(here.name, "Late Drives")
        try friend.store.save([same], to: followed, at: friend.now)
        XCTAssertEqual(try friend.names(followed).count, 3)
        try await friend.shared.unfollow(followed)
        XCTAssertNil(try friend.store.playlists().first { $0.id == followed })
        await friend.shared.tidy()
        XCTAssertFalse(site.mixes[id]!.isGone, "that takes nobody's link down")
    }

    func testWhenItsOwnerStopsTheFollowerKeepsACopy() async throws {
        let site = Site(), owner = try Phone(site), friend = try Phone(site), list = try owner.playlist("Late Drives", [try owner.song(1)])
        let id = try await owner.shared.share(.playlist(list), as: "Late Drives", by: "Ines", keepsUpdated: true).id
        let followed = try await friend.shared.follow(try await friend.shared.open(id))
        // Trouble at the server, or an answer that it knows no such mix, changes nothing.
        for code in [404, 500, 403] {
            site.set(code: code)
            let isNew = await friend.shared.look(all: true)
            XCTAssertFalse(isNew)
        }
        site.set()
        XCTAssertTrue(try friend.find(followed).isFollowed)
        try await owner.shared.stop(.playlist(list))
        let isNew = await friend.shared.look(all: true)
        XCTAssertTrue(isNew)
        let here = try friend.find(followed)
        XCTAssertTrue(here.isOwn)
        XCTAssertEqual(try friend.names(followed), ["Song 1"])
        var said = try await friend.shared.news(of: followed)
        XCTAssertEqual(said, "Ines stopped sharing this mix. You keep your copy.")
        said = try await friend.shared.news(of: followed)
        XCTAssertNil(said, "said once")
        do {
            _ = try await friend.shared.open(id)
            XCTFail("it is gone")
        } catch { XCTAssertEqual(error as? ShareTrouble, .over) }
        // It can be shared by its new owner.
        let new = try await friend.shared.share(.playlist(followed), as: "Mine now", by: nil, keepsUpdated: true)
        XCTAssertTrue(new.isMine)
    }

    func testACopyIsTheListenersOwn() async throws {
        let site = Site(), owner = try Phone(site), friend = try Phone(site), list = try owner.playlist("Late Drives", [try owner.song(1), try owner.song(2)])
        let id = try await owner.shared.share(.playlist(list), as: "Late Drives", by: nil, keepsUpdated: true).id
        let mix = try await friend.shared.open(id)
        let made = try await friend.shared.copy(mix), copy = try XCTUnwrap(made)
        XCTAssertTrue(try friend.find(copy).isOwn)
        XCTAssertEqual(try friend.names(copy), ["Song 1", "Song 2"])
        let place = try await friend.shared.place(of: id)
        XCTAssertNil(place)
        let songs = try await friend.shared.songs(of: mix)
        XCTAssertEqual(songs, try friend.store.songs(in: copy).map { -$0.id }, "played, they are the same songs")
    }

    func testABlockedSongStaysOut() async throws {
        let site = Site(), owner = try Phone(site), friend = try Phone(site), list = try owner.playlist("Late Drives", [try owner.song(1), try owner.song(2)])
        let id = try await owner.shared.share(.playlist(list), as: "Late Drives", by: nil, keepsUpdated: true).id
        try friend.store.block([Track(id: try friend.song(2), title: "Song 2", artist: "Act 2, Guest", durationMs: 200_002, fileName: "")], at: friend.now)
        let followed = try await friend.shared.follow(try await friend.shared.open(id))
        XCTAssertEqual(try friend.names(followed), ["Song 1"])
        for song in try friend.store.blocked() { try friend.store.unblock(song) }
        let isNew = await friend.shared.look()
        XCTAssertTrue(isNew, "it comes back without waiting for a new version")
        XCTAssertEqual(try friend.names(followed), ["Song 1", "Song 2"])
    }

    func testAMixOfStashsOwnIsShared() async throws {
        let site = Site(), phone = try Phone(site), songs = [try phone.song(1), try phone.song(2)]
        let mix = try phone.store.addMix(MixForm(), at: phone.now)
        try phone.store.fill(mix: mix, with: songs)
        let link = try await phone.shared.share(.mix(mix), as: "Rainy", by: "Ines", keepsUpdated: true)
        XCTAssertEqual(titles(site.mixes[link.id]!.doc), ["Song 1", "Song 2"])
        try phone.store.fill(mix: mix, with: songs.reversed())
        await phone.shared.publish()
        XCTAssertEqual(titles(site.mixes[link.id]!.doc), ["Song 2", "Song 1"], "it goes along with its mix")
        try phone.store.deleteMix(mix)
        await phone.shared.tidy()
        XCTAssertTrue(site.mixes[link.id]!.isGone)
    }

    func testWhatCantBeMadeOrOpenedSaysWhy() async throws {
        let site = Site(), phone = try Phone(site), empty = try phone.playlist("Empty", []), list = try phone.playlist("One", [try phone.song(1)])
        func trouble(_ work: () async throws -> Void) async -> ShareTrouble? { do { try await work(); return nil } catch { return error as? ShareTrouble } }
        var why = await trouble { _ = try await phone.shared.share(.playlist(empty), as: "Empty", by: nil, keepsUpdated: true) }
        XCTAssertEqual(why, .noSongs)
        for (code, expected) in [(429, ShareTrouble.busy), (500, .notMade), (400, .notMade)] {
            site.set(code: code)
            why = await trouble { _ = try await phone.shared.share(.playlist(list), as: "One", by: nil, keepsUpdated: true) }
            XCTAssertEqual(why, expected)
        }
        site.set()
        why = await trouble { _ = try await phone.shared.open("Nothing0") }
        XCTAssertEqual(why, .isNone)
        let link = try await phone.shared.share(.playlist(list), as: "One", by: nil, keepsUpdated: true)
        site.change(link.id) { $0.doc["v"] = 2 }
        why = await trouble { _ = try await phone.shared.open(link.id) }
        XCTAssertEqual(why, .isNewer)
        site.set(down: true)
        why = await trouble { _ = try await phone.shared.open(link.id) }
        XCTAssertEqual(why, .away)
        XCTAssertEqual(why?.isPassing, true)
    }

    /// Only a name that the network doesn't know sends it to the old address: what may have arrived is never sent twice.
    func testTheOldAddressStandsIn() async throws {
        let site = Site(), phone = try Phone(site), list = try phone.playlist("One", [try phone.song(1)])
        site.set(isNameUnknown: true)
        let link = try await phone.shared.share(.playlist(list), as: "One", by: nil, keepsUpdated: true)
        XCTAssertEqual(site.asked, ["POST /v1/mixes", "POST /v1/mixes"])
        XCTAssertTrue(link.address.hasPrefix("https://stashfm.app/m/"))
        site.set(down: true)
        try phone.store.save([try phone.song(2)], to: list, at: phone.now)
        await phone.shared.publish()
        XCTAssertEqual(site.asked, ["PUT /v1/mixes/\(link.id)"])
    }

    /// Anybody can make a link: what is in it is cut and sifted.
    func testAnOddMixDoesNoHarm() throws {
        let odd: [String: Any] = ["v": 1, "name": String(repeating: "a", count: 99) + "👩‍👩‍👧‍👧", "sharedBy": String(repeating: "b", count: 60), "version": 3,
                                  "covers": ["http://i.scdn.co/a", "https://i.scdn.co.example.com/a", "https://user@i.scdn.co/a", "https://i.scdn.co/image/1"],
                                  "tracks": [["t": "A", "a": "B", "sp": "../../x", "yt": "not a video", "d": -4, "art": "https://example.com/a"], ["t": " ", "a": "B"], ["a": "B"], ["t": String(repeating: "t", count: 900), "a": "B"]]]
        let mix = try XCTUnwrap(SharedMix(try XCTUnwrap(JSON(try JSONSerialization.data(withJSONObject: odd))), id: "Mix00001"))
        XCTAssertEqual(mix.name, String(repeating: "a", count: 99), "never half an emoji")
        XCTAssertEqual(mix.by?.count, 40)
        XCTAssertEqual(mix.covers.last, "https://i.scdn.co/image/1")
        XCTAssertFalse(mix.covers.contains { !$0.hasPrefix("https://") || $0.contains("example.com") })
        XCTAssertEqual(mix.songs.count, 2)
        XCTAssertNil(mix.songs[0].spotify)
        XCTAssertNil(mix.songs[0].youTube)
        XCTAssertNil(mix.songs[0].durationMs)
        XCTAssertNil(mix.songs[0].picture)
        XCTAssertEqual(mix.songs[1].title.count, 500)
    }

    func testStashsOwnLinks() throws {
        XCTAssertEqual(MusicLink.find(in: "Late Drives: 3 tracks on Stash · https://stashfm.app/m/Mix00001"), .stashMix("Mix00001"))
        XCTAssertEqual(MusicLink("https://stash-share.rawnaldclark.workers.dev/m/Mix00001/"), .stashMix("Mix00001"))
        XCTAssertEqual(MusicLink("https://stashfm.app/t/abcd1234"), .stashSong("abcd1234"))
        for wrong in ["https://stashfm.app/m/short", "http://stashfm.app/m/Mix00001", "https://stashfm.app/l/ABCDEFGH", "https://stashfm.app/", "https://stashfm.app/t?t=&a=B", "https://stashfm.app/m/Mix00001/x"] {
            XCTAssertNil(MusicLink(wrong), wrong)
        }
        // As Android writes it, and as the iPhone does.
        let song = try XCTUnwrap(SharedSong(title: "C'est la vie & more", artist: "Zoë + Co", album: "50% off", durationMs: 214_000, spotify: "0000000000000000000001", youTube: "video000001"))
        XCTAssertEqual(MusicLink("https://stashfm.app/t?t=C%27est+la+vie+%26+more&a=Zo%C3%AB+%2B+Co&al=50%25+off&d=214000&isrc=X&sp=0000000000000000000001&yt=video000001"), .stashNamed(song))
        XCTAssertEqual(MusicLink(song.longLink), .stashNamed(song))
    }

    func testASongsLinkOpens() async throws {
        let answers: Send = { request in
            let body = #"{"track":{"t":"Night Ferry","a":"Vesper Line","al":"Harbour","d":214000,"yt":"video000007","art":"https://i.scdn.co/image/7"}}"#
            let code = request.url?.path == "/v1/tracks/abcd1234" ? 200 : 404
            return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil, headerFields: nil)!)
        }
        let reader = LinkReader(send: answers, youTube: YouTubeSound(send: answers))
        let found = try await reader.read(.stashSong("abcd1234"))
        XCTAssertEqual(found.kind, .song)
        XCTAssertEqual(found.name, "Night Ferry")
        XCTAssertEqual(found.by, "Vesper Line")
        XCTAssertEqual(found.cover, "https://i.scdn.co/image/7")
        XCTAssertEqual(found.songs.first?.id, "video000007")
        let store = try LibraryStore(path: ":memory:"), day = Date(timeIntervalSince1970: 1_797_500_000)
        let added = try store.add(found, at: day)
        XCTAssertEqual(added.songs, 1)
        XCTAssertEqual(try store.songs(in: added.playlist).map(\.service), ["youtubeMusic"])
        // One that no service knows is found by its names.
        let named = try await reader.read(.stashNamed(try XCTUnwrap(SharedSong(title: "Tin Roof", artist: "Ada Voss"))))
        XCTAssertEqual(try store.add(named, at: day), LinkAdded(playlist: added.playlist, songs: 1))
        XCTAssertEqual(try store.add(named, at: day).songs, 0)
        do {
            _ = try await reader.read(.stashSong("gone0000"))
            XCTFail("there is no such song")
        } catch { XCTAssertEqual(error as? LinkTrouble, .cantOpen) }
    }

    func testABackupKeepsTheLinksAndTheirKeys() async throws {
        let site = Site(), old = try Phone(site), new = try Phone(site), list = try old.playlist("Late Drives", [try old.song(1)])
        let id = try await old.shared.share(.playlist(list), as: "Late Drives", by: "Ines", keepsUpdated: true).id
        let gone = try old.playlist("Gone", [try old.song(1)])
        let goneID = try await old.shared.share(.playlist(gone), as: "Gone", by: nil, keepsUpdated: true).id
        try old.store.removePlaylist(gone)
        let friend = try Phone(site), friendsID = try await friend.shared.share(.playlist(try friend.playlist("Theirs", [try friend.song(5)])), as: "Theirs", by: "Tom", keepsUpdated: true).id
        _ = try await old.shared.follow(try await old.shared.open(friendsID))

        let folder = FileManager.default.temporaryDirectory, file = folder.appendingPathComponent("\(UUID().uuidString).stashbackup")
        defer { try? FileManager.default.removeItem(at: file) }
        try Backup.write(.library, of: old.path, settings: nil, to: file, at: old.now)
        for _ in 0..<2 {
            let opened = try Backup.Opened(file, in: folder)
            _ = try opened.bring(into: new.path, replacing: false)
        }
        var links = try await new.shared.links()
        XCTAssertEqual(Set(links.values.map(\.id)), [id, friendsID])
        let here = try XCTUnwrap(try new.store.playlists().first { $0.name == "Late Drives" })
        try new.store.save([try new.song(2)], to: here.id, at: new.now)
        await new.shared.publish()
        XCTAssertEqual(titles(site.mixes[id]!.doc), ["Song 1", "Song 2"], "it can still be changed")

        // Replaced by the same backup: no link is taken down for that.
        _ = try Backup.Opened(file, in: folder).bring(into: new.path, replacing: true)
        await new.shared.tidy()
        XCTAssertFalse(site.mixes[id]!.isGone)
        XCTAssertFalse(site.mixes[goneID]!.isGone, "that one is the old phone's to take down")
        links = try await new.shared.links()
        XCTAssertEqual(links.count, 2)

        // The likes alone have none of it.
        try Backup.write(.likes, of: old.path, settings: nil, to: file, at: old.now)
        let opened = try Backup.Opened(file, in: folder)
        XCTAssertEqual(try opened.store.shares().count, 0)
        XCTAssertEqual(try opened.store.db.query("SELECT COUNT(*) FROM unshares") { $0.int(0) }, [0])
    }
}
