import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import StashKit

/// Community against a made-up server: from Android's CommunityRepositoryTest, CommunityHeardTest, CommunityListenHistoryTest, CommunityUiTest and CommunityListenTrackerTest.
final class CommunityTests: XCTestCase {
    /// Keeps posts, votes and listens as the real one does.
    private final class Site: @unchecked Sendable {
        struct Post { var fields: [String: Any], key: String, votes: [String: Int] = [:], heard: Set<String> = [], isGone = false }
        private let lock = NSLock()
        private var kept: [String: Post] = [:], log: [String] = [], codes: [String: (Int, String?)] = [:], isDown = false
        static let start = 1_797_000_000.0

        var asked: [String] { lock.withLock { defer { log = [] }; return log } }
        var posts: [String: Post] { lock.withLock { kept } }
        func set(down: Bool) { lock.withLock { isDown = down } }
        /// What every request whose path ends with [end] gets from now on.
        func set(_ end: String, _ code: Int?, _ word: String? = nil) { lock.withLock { codes[end] = code.map { ($0, word) } } }
        func change(_ id: String, _ work: (inout Post) -> Void) { lock.withLock { work(&kept[id]!) } }
        @discardableResult func add(_ fields: [String: Any], key: String = "other", hoursAgo: Double = 0) -> String {
            lock.withLock {
                let id = "Post000\(kept.count + 1)"
                kept[id] = Post(fields: fields.merging(["createdAt": (Self.start - hoursAgo * 3600) * 1000]) { a, _ in a }, key: key)
                return id
            }
        }

        func answer(_ request: URLRequest) throws -> (Data, HTTPURLResponse) {
            try lock.withLock {
                let url = request.url!, method = request.httpMethod ?? "GET", parts = url.path.split(separator: "/").map(String.init), key = request.value(forHTTPHeaderField: "X-Stash-Community-Key")
                log.append("\(method) \(url.path.replacingOccurrences(of: "/v1/community", with: ""))\(key == nil ? "" : " with a key")")
                if isDown { throw URLError(.timedOut) }
                XCTAssertEqual(url.host, "stashfm.app")
                XCTAssertEqual(parts.prefix(2), ["v1", "community"])
                if let key { XCTAssertNotNil(key.range(of: "^[A-Za-z0-9_-]{43}$", options: .regularExpression), key) }
                func reply(_ code: Int, _ fields: [String: Any] = [:]) throws -> (Data, HTTPURLResponse) {
                    (try JSONSerialization.data(withJSONObject: fields), HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: nil)!)
                }
                if let (code, word) = codes.first(where: { url.path.hasSuffix($0.key) })?.value {
                    return word.map { try! reply(code, ["error": $0]) } ?? (Data("<html>".utf8), HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: nil)!)
                }
                let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
                func shown(_ id: String, open: Bool) -> [String: Any] {
                    let post = kept[id]!, inside = post.fields["body"] as? [String: Any] ?? [:]
                    var all = post.fields.filter { $0.key != "body" }
                    (all["id"], all["up"], all["down"]) = (id, post.votes.values.filter { $0 == 1 }.count, post.votes.values.filter { $0 == -1 }.count)
                    if all["kind"] as? String == "song", let track = inside["track"] as? [String: Any] { (all["artist"], all["art"], all["count"]) = (track["a"], track["art"], 1) } else {
                        (all["covers"], all["count"]) = (inside["covers"] ?? [], (inside["tracks"] as? [Any])?.count ?? 1)
                    }
                    if let key { (all["myVote"], all["mine"], all["heard"]) = (post.votes[key] ?? 0, post.key == key, post.key == key || post.heard.contains(key)) }
                    if open { all.merge(inside) { a, _ in a } }
                    return all
                }
                switch (method, parts.dropFirst(2).first ?? "") {
                case ("GET", "feed"): return try reply(200, ["posts": kept.filter { !$0.value.isGone }.keys.sorted().map { shown($0, open: false) }])
                case ("GET", "mine"): return try reply(200, ["posts": kept.filter { !$0.value.isGone && $0.value.key == key }.keys.sorted().map { shown($0, open: false).merging(["hidden": false, "expiresAt": Self.start * 1000 + 86_400_000 * 26.5]) { a, _ in a } }])
                case ("GET", "me"): return try reply(200, ["postsLeftToday": 2, "spotsFree": 19, "blocked": false])
                case ("POST", "posts"):
                    let id = "Post000\(kept.count + 1)"
                    kept[id] = Post(fields: body.merging(["createdAt": Self.start * 1000]) { a, _ in a }, key: key ?? "")
                    return try reply(201, ["id": id])
                default: break
                }
                guard parts.count > 3, let post = kept[parts[3]], !post.isGone else { return try reply(404, ["error": "gone"]) }
                switch (method, parts.last!) {
                case ("PUT", "heard"): kept[parts[3]]!.heard.insert(key!); return try reply(204)
                case ("PUT", "vote"):
                    let vote = body["value"] as! Int
                    if vote != 0, !post.heard.contains(key!) { return try reply(403, ["error": "listen_first"]) }
                    kept[parts[3]]!.votes[key!] = vote == 0 ? nil : vote
                    let votes = kept[parts[3]]!.votes.values
                    return try reply(200, ["up": votes.filter { $0 == 1 }.count, "down": votes.filter { $0 == -1 }.count, "myVote": vote])
                case ("DELETE", _): kept[parts[3]]!.isGone = true; return try reply(204)
                default: return try reply(200, ["post": shown(parts[3], open: true)])
                }
            }
        }
    }

    private final class Kept: @unchecked Sendable {
        private let lock = NSLock()
        private var key: String?, fails = false
        var value: String? { lock.withLock { key } }
        func fail(_ on: Bool) { lock.withLock { fails = on } }
        var store: CommunityKey {
            CommunityKey(read: { try self.lock.withLock { if self.fails { throw URLError(.unknown) }; return self.key } }, save: { key in self.lock.withLock { self.key = key } })
        }
    }

    private struct Phone { let store: LibraryStore, community: Community, key: Kept, folder: URL }
    private func phone(_ site: Site, on: Bool = true, at now: Double = Site.start) async throws -> Phone {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let path = folder.appendingPathComponent("library.db").path, key = Kept()
        let community = try Community(path: path, key: key.store, send: { try site.answer($0) }, now: { Date(timeIntervalSince1970: now) })
        await community.turn(on: on)
        return Phone(store: try LibraryStore(path: path), community: community, key: key, folder: folder)
    }

    private static let alison: [String: Any] = ["t": "Alison", "a": "Slowdive", "d": 232_000, "yt": "aaaaaaaaaaa", "art": "https://i.scdn.co/image/a"]
    private static let sugar: [String: Any] = ["t": "Sugar for the Pill", "a": "Slowdive", "sp": "4iV5W9uYEdYUVa79Axb7Rh"]
    private static let song: [String: Any] = ["kind": "song", "name": "Maya", "title": "Alison", "body": ["track": alison]]
    private static let list: [String: Any] = ["kind": "playlist", "name": "Theo", "title": "Late night drive", "body": ["covers": ["https://i.scdn.co/image/a", "http://bad.example/x"], "tracks": [alison, sugar]]]

    private func plays(_ phone: Phone, _ track: Track, at date: Date, from list: PlayedFrom = .alone) throws {
        var listen = Listen(track, length: 60, at: date, from: list)
        _ = listen.sounded(60)
        _ = try phone.store.add(listen)
    }
    private func hears(_ phone: Phone, _ title: String, _ artist: String, hours: Double) throws {
        let track = try phone.store.add(Track(title: title, artist: artist, durationMs: 0, fileName: UUID().uuidString + ".m4a"))
        try plays(phone, track, at: Date(timeIntervalSince1970: Site.start + hours * 3600))
    }

    // MARK: Reading

    func testReadingMakesNoKeyAndNothingIsAskedWhileItIsOff() async throws {
        let site = Site(), phone = try await phone(site, on: false)
        let id = site.add(Self.list, hoursAgo: 5)
        func refused(_ work: () async throws -> Void) async { do { try await work(); XCTFail("It was asked.") } catch { XCTAssertEqual(error as? CommunityTrouble, .off) } }
        await refused { _ = try await phone.community.feed() }
        await refused { _ = try await phone.community.mine() }
        await refused { _ = try await phone.community.room() }
        await refused { _ = try await phone.community.open(id) }
        await refused { _ = try await phone.community.vote(id, 1) }
        await refused { try await phone.community.takeDown(id) }
        await refused { _ = try await phone.community.post(CommunityDraft(kind: .song, title: "A", covers: [], songs: [SharedSong(title: "A", artist: "B")!]), as: "Rae") }
        XCTAssertEqual(site.asked, [])

        await phone.community.turn(on: true)
        let posts = try await phone.community.feed(), opened = try await phone.community.open(id), mine = try await phone.community.mine(), room = try await phone.community.room()
        XCTAssertEqual(posts.map(\.title), ["Late night drive"])
        XCTAssertEqual(posts[0].covers, ["https://i.scdn.co/image/a"])
        XCTAssertEqual(posts[0].songs, [])
        XCTAssertEqual(posts[0].facts, "Playlist · 2 songs")
        XCTAssertEqual(opened.songs.map(\.title), ["Alison", "Sugar for the Pill"])
        XCTAssertEqual(opened.postedAt, Date(timeIntervalSince1970: Site.start - 5 * 3600))
        XCTAssertEqual(mine, [])
        XCTAssertEqual(room, CommunityRoom(leftToday: 3, free: 20, isBlocked: false))
        XCTAssertEqual(site.asked, ["GET /feed", "GET /posts/\(id)"])
        XCTAssertNil(phone.key.value)
    }

    func testAnAnswerThatIsNoPostIsLeftOut() {
        func post(_ change: [String: Any]) -> CommunityPost? {
            let fields: [String: Any] = ["id": "abcd1234", "kind": "song", "title": "Alison", "name": "Maya", "createdAt": 1_797_000_000_000, "count": 1, "up": 3, "down": 1, "artist": "Slowdive", "art": "https://i.scdn.co/a"]
            return JSON(try! JSONSerialization.data(withJSONObject: fields.merging(change) { $1 })).flatMap(CommunityPost.init)
        }
        XCTAssertEqual(post([:])?.score, 2)
        XCTAssertEqual(post([:])?.covers, ["https://i.scdn.co/a"])
        XCTAssertEqual(post(["art": "https://evil.example/a"])?.covers, [])
        XCTAssertEqual(post(["title": String(repeating: "a", count: 400)])?.title.count, 100)
        XCTAssertEqual(post(["count": 1e300, "up": -4])?.up, 0)
        XCTAssertNil(post(["id": "../me"]))
        XCTAssertNil(post(["kind": "video"]))
        XCTAssertNil(post(["name": " "]))
    }

    // MARK: Votes

    func testAVoteTellsOfTheListeningFirst() async throws {
        let site = Site(), phone = try await phone(site)
        let id = site.add(Self.song)
        await phone.community.hear(id)
        XCTAssertEqual(site.asked, [], "Listening makes no key.")
        let heard = try await phone.community.feed()[0].isHeard
        XCTAssertTrue(heard)
        _ = site.asked
        let vote = try await phone.community.vote(id, 1)
        XCTAssertEqual([vote.up, vote.down, vote.mine], [1, 0, 1])
        XCTAssertEqual(site.asked, ["PUT /posts/\(id)/heard with a key", "PUT /posts/\(id)/vote with a key"])
        XCTAssertNotNil(phone.key.value)
        // The server knows by now.
        let back = try await phone.community.vote(id, 0)
        XCTAssertEqual([back.up, back.mine], [0, 0])
        XCTAssertEqual(site.asked, ["PUT /posts/\(id)/vote with a key"])
    }

    func testAVoteWaitsForAListenThatCantGo() async throws {
        let site = Site(), phone = try await phone(site)
        let id = site.add(Self.song)
        await phone.community.hear(id)
        func vote(_ expected: CommunityTrouble) async { do { _ = try await phone.community.vote(id, 1); XCTFail("It went.") } catch { XCTAssertEqual(error as? CommunityTrouble, expected) } }
        for (code, word) in [(503, "unavailable"), (429, nil), (403, nil)] as [(Int, String?)] {
            site.set("/heard", code, word)
            _ = site.asked
            await vote(.notNow)
            XCTAssertEqual(site.asked, ["PUT /posts/\(id)/heard with a key"], "\(code)")
        }
        // A server from before listening counted can't want it.
        site.set("/heard", 404, "not_found")
        site.change(id) { $0.heard = [phone.key.value!] }
        _ = site.asked
        let went = try await phone.community.vote(id, 1)
        XCTAssertEqual(went.up, 1)
        XCTAssertEqual(try phone.store.heardPosts(waiting: true), [id])
        // Its own no: the vote goes, and gets the real answer.
        site.set("/heard", 403, "blocked")
        site.set("/vote", 403, "blocked")
        await vote(.refused("blocked"))
        XCTAssertEqual(try phone.store.heardPosts(waiting: true), [])
        XCTAssertEqual(CommunityTrouble.refused("blocked").text, "You can't post or vote in Community.")
        site.set("/vote", nil)
        site.set(down: true)
        await vote(.away)
    }

    func testOneThatTheServerHasNoRecordOfIsForgotten() async throws {
        let site = Site(), phone = try await phone(site)
        let id = site.add(Self.song)
        await phone.community.hear(id)
        _ = try await phone.community.vote(id, 1)
        site.change(id) { $0.heard = [] }
        do { _ = try await phone.community.vote(id, -1); XCTFail("It went.") } catch { XCTAssertEqual(error as? CommunityTrouble, .listenFirst) }
        let heard = await phone.community.heard()
        XCTAssertEqual(heard, [])
        // Heard again, it is told of again.
        await phone.community.hear(id)
        await phone.community.round?.value
        XCTAssertEqual(site.posts[id]?.heard.count, 1)
    }

    func testListensGoWithTheNextLook() async throws {
        let site = Site(), phone = try await phone(site)
        let ids = (0..<3).map { _ in site.add(Self.song) }
        _ = try? await phone.community.vote(ids[0], 0)
        site.set("/heard", 503, "unavailable")
        for id in ids { await phone.community.hear(id); await phone.community.round?.value }
        XCTAssertEqual(try phone.store.heardPosts(waiting: true).count, 3)
        _ = site.asked
        _ = try await phone.community.feed()
        await phone.community.round?.value
        XCTAssertEqual(site.asked.filter { $0.hasPrefix("PUT") }.count, 1, "One that can't go is enough to know.")
        site.set("/heard", nil)
        site.change(ids[1]) { $0.isGone = true }
        _ = try await phone.community.feed()
        await phone.community.round?.value
        XCTAssertEqual(site.asked.filter { $0.hasPrefix("PUT") }.count, 3)
        XCTAssertEqual(try phone.store.heardPosts(waiting: true), [])
        // Each is told of once, and is known here until it can't be up any more.
        await phone.community.hear(ids[0])
        await phone.community.round?.value
        XCTAssertEqual(site.asked, [])
        XCTAssertTrue(try phone.store.hear("Later000", at: Date(timeIntervalSince1970: Site.start + 92 * 86_400)))
        XCTAssertEqual(try phone.store.heardPosts(), ["Later000"])
    }

    func testAKeyThatCantBeReadIsntReplaced() async throws {
        let site = Site(), phone = try await phone(site)
        let id = site.add(Self.song)
        _ = try await phone.community.vote(id, 0)
        let key = phone.key.value
        phone.key.fail(true)
        do { _ = try await phone.community.vote(id, 0); XCTFail("It went.") } catch { XCTAssertEqual(error as? CommunityTrouble, .away) }
        phone.key.fail(false)
        _ = try await phone.community.vote(id, 0)
        XCTAssertEqual(phone.key.value, key)
    }

    // MARK: Heard elsewhere in Stash

    func testASongPlayedSinceItWasPostedCounts() async throws {
        let site = Site(), phone = try await phone(site)
        let song = site.add(Self.song, hoursAgo: 8), list = site.add(Self.list, hoursAgo: 8), posts = try await phone.community.feed()
        _ = site.asked
        try hears(phone, "Alison", "Slowdive", hours: -9)
        try hears(phone, "Alison (Live)", "Slowdive", hours: -2)
        try hears(phone, "Alison", "Somebody Else", hours: -2)
        var heard = await phone.community.wasHeard(posts[0])
        XCTAssertFalse(heard)
        XCTAssertEqual(site.asked, ["GET /posts/\(song)"])
        try hears(phone, "Sugar for the Pill", "Slowdive", hours: -1)
        heard = await phone.community.wasHeard(posts[1])
        XCTAssertTrue(heard)
        XCTAssertEqual(site.asked, ["GET /posts/\(list)"])
        try hears(phone, "Alison (2005 Remaster)", "Slowdive", hours: -1)
        heard = await phone.community.wasHeard(posts[0])
        XCTAssertTrue(heard)
        XCTAssertEqual(site.asked, [], "A song is known by its names.")
        let all = await phone.community.heard()
        XCTAssertEqual(all, [song, list])
    }

    func testASongIsKnownByAServicesId() async throws {
        let site = Site(), phone = try await phone(site), here = Date(timeIntervalSince1970: Site.start)
        let id = site.add(Self.list, hoursAgo: 8), post = try await phone.community.open(id)
        let ids = try await phone.community.songs(of: post)
        XCTAssertEqual(ids.count, 2)
        XCTAssertTrue(ids.allSatisfy { $0 < 0 })
        XCTAssertFalse(try phone.store.hasPlayed(post.songs, since: post.postedAt))
        let track = try XCTUnwrap(try phone.store.streams([-ids[1]]).first)
        try plays(phone, track, at: here, from: .post(post))
        try phone.store.db.run("UPDATE plays SET title = 'Something else'")
        XCTAssertTrue(try phone.store.hasPlayed(post.songs, since: post.postedAt))
        XCTAssertFalse(try phone.store.hasPlayed(post.songs, since: here.addingTimeInterval(1)))
        // A post isn't kept with the play.
        XCTAssertEqual(try phone.store.plays().map(\.from), [.alone])
    }

    // MARK: Posting

    func testPostingAndTakingDown() async throws {
        let site = Site(), phone = try await phone(site), other = site.add(Self.list, hoursAgo: 1)
        let theirs = try await phone.community.open(other), kept = try await phone.community.copy(theirs), playlist = try XCTUnwrap(kept)
        XCTAssertEqual(try phone.store.songs(in: playlist).count, 2)
        let draft = try await phone.community.draft(.playlist(playlist), as: "  Mine now ", isMix: false)
        XCTAssertEqual(draft.title, "Mine now")
        XCTAssertEqual(draft.songs.map(\.youTube), ["aaaaaaaaaaa", nil])
        do { _ = try await phone.community.post(draft, as: "  "); XCTFail("It went.") } catch { XCTAssertEqual(error as? CommunityTrouble, .refused("bad_request")) }
        XCTAssertNil(phone.key.value)
        _ = site.asked
        let id = try await phone.community.post(draft, as: " " + String(repeating: "R", count: 60))
        XCTAssertEqual(site.asked, ["POST /posts with a key"])
        let sent = try XCTUnwrap(site.posts[id]), body = try XCTUnwrap(sent.fields["body"] as? [String: Any])
        XCTAssertEqual((sent.fields["name"] as? String)?.count, 40)
        XCTAssertEqual(sent.fields["kind"] as? String, "playlist")
        XCTAssertEqual((body["tracks"] as? [[String: Any]])?.map { $0["art"] as? String }, ["https://i.scdn.co/image/a", nil])
        let mine = try await phone.community.mine(), room = try await phone.community.room()
        XCTAssertEqual(mine.map(\.id), [id])
        XCTAssertTrue(mine[0].isMine)
        XCTAssertEqual(CommunityAge.leaves(try XCTUnwrap(mine[0].leavesAt), now: Date(timeIntervalSince1970: Site.start)), "Leaves in 26 days")
        XCTAssertEqual(room.leftToday, 2)
        // One's own needs no listening, and isn't looked for.
        let isHeard = await phone.community.wasHeard(mine[0])
        XCTAssertFalse(isHeard)
        try await phone.community.takeDown(id)
        try await phone.community.takeDown(id)
        XCTAssertEqual(site.posts[id]?.isGone, true)
    }

    func testWhatCantBePosted() async throws {
        let site = Site(), phone = try await phone(site), date = Date(timeIntervalSince1970: 0)
        let empty = try XCTUnwrap(try phone.store.makePlaylist("Empty", with: [], at: date))
        do { _ = try await phone.community.draft(.playlist(empty), as: "Empty", isMix: false); XCTFail("It can.") } catch { XCTAssertEqual((error as? CommunityTrouble)?.text, "This playlist is empty.") }
        let many = (0..<501).map { SharedSong(title: "Song \($0)", artist: "Artist \($0)")! }
        let ids = try phone.store.db.transaction { try phone.store.file(many, at: date) }, big = try XCTUnwrap(try phone.store.makePlaylist("Big", with: ids, at: date))
        do { _ = try await phone.community.draft(.playlist(big), as: "Big", isMix: false); XCTFail("It can.") } catch { XCTAssertEqual((error as? CommunityTrouble)?.text, "Too many songs to post (500 at most).") }
        let track = try XCTUnwrap(try phone.store.streams([-ids[3]]).first), song = try await phone.community.draft(track)
        XCTAssertEqual([song.title, song.songs[0].artist], ["Song 3", "Artist 3"])
        XCTAssertEqual(song.kind, .song)
        XCTAssertEqual(try phone.store.heardPosts(), [])
    }

    func testWhatTheListenerIsToldBeforePosting() {
        func draft(_ kind: CommunityPost.Kind, _ count: Int) -> CommunityDraft {
            CommunityDraft(kind: kind, title: "A", covers: [], songs: (0..<count).map { SharedSong(title: "Song \($0)", artist: "Slowdive")! })
        }
        let stays = " It stays up for 90 days, and you can take it down any time."
        XCTAssertEqual(draft(.song, 1).promise, "Everyone with Community turned on will see this song." + stays)
        XCTAssertEqual(draft(.playlist, 1).promise, "Everyone with Community turned on will see this song exactly as it is now. Later changes to your playlist won't show." + stays)
        XCTAssertEqual(draft(.mix, 14).promise, "Everyone with Community turned on will see these 14 songs exactly as they are now. Later changes to your mix won't show." + stays)
        XCTAssertEqual([draft(.song, 1), draft(.playlist, 1), draft(.mix, 14)].map(\.facts), ["Song · Slowdive", "Playlist · 1 song", "Mix · 14 songs"])
    }

    // MARK: Lists

    private func post(_ id: Int, _ score: Int, days: Double, _ kind: CommunityPost.Kind = .playlist, mine: Bool = false) -> CommunityPost {
        CommunityPost(id: "Post\(1000 + id)", kind: kind, title: "Post \(id)", by: "Maya", artist: kind == .song ? "Slowdive" : nil, count: 12, postedAt: Date(timeIntervalSince1970: Site.start - days * 86_400),
                      up: max(0, score), down: max(0, -score), isMine: mine)
    }

    func testTheChart() {
        let now = Date(timeIntervalSince1970: Site.start), week = [post(1, 3, days: 1), post(2, 9, days: 6.9), post(3, 3, days: 0.5, .song), post(4, -2, days: -0.1), post(5, 0, days: 2), post(6, 1, days: 3)]
        let old = [post(7, 40, days: 8), post(8, 2, days: 30)]
        func ids(_ posts: [CommunityPost]) -> [Int] { posts.map { Int($0.id.dropFirst(4))! - 1000 } }
        var chart = CommunityChart(old + week, .everything, now: now)
        XCTAssertEqual(ids(chart.posts), [2, 3, 1, 6, 5, 4])
        XCTAssertEqual(chart.rows.map(\.rank), [1, 2, 3, 4, 5, 6])
        XCTAssertEqual(ids(chart.earlier), [7, 8])
        XCTAssertTrue(chart.isWeek)
        chart = CommunityChart(old + week, nil, now: now)
        XCTAssertEqual(ids(chart.posts), [2, 3, 1, 6, 5])
        XCTAssertEqual(chart.earlier, [])
        // Too little for a week's.
        chart = CommunityChart(old + week.prefix(4), .everything, now: now)
        XCTAssertEqual(ids(chart.posts), [7, 2, 3, 1, 8, 4])
        XCTAssertFalse(chart.isWeek)
        XCTAssertEqual(ids(CommunityChart(old + week, .new, now: now).posts), [4, 3, 1, 5, 6, 2, 7, 8])
        XCTAssertEqual(CommunityChart(old + week, .new, now: now).rows[0].rank, nil)
        XCTAssertEqual(ids(CommunityChart(old + week, .songs, now: now).posts), [3])
        XCTAssertEqual(ids(CommunityChart(old + week, .playlists, now: now).posts), [2, 1, 6, 5, 4])
        XCTAssertEqual(ids(CommunityChart(old + week, .yours, now: now).posts), [7, 8, 1, 2, 3, 4, 5, 6])
        XCTAssertTrue(CommunityChart([], .everything, now: now).isEmpty)
    }

    func testWords() {
        func plain(_ post: CommunityPost) -> String { post.sentence.map(\.text).joined() }
        XCTAssertEqual(plain(post(1, 0, days: 0)), "Maya made Post 1")
        XCTAssertEqual(plain(post(1, 0, days: 0, .song)), "Maya posted Post 1")
        XCTAssertEqual(plain(post(1, 0, days: 0, mine: true)), "You made Post 1")
        XCTAssertEqual(post(1, 0, days: 0, .song).facts, "Song · Slowdive")
        XCTAssertEqual(post(1, 0, days: 0, .mix).facts, "Mix · 12 songs")
        let now = Date(timeIntervalSince1970: Site.start)
        XCTAssertEqual(post(1, 0, days: 3.2).made(now: now), "Maya made this 3 days ago")
        XCTAssertEqual([30, 60, 7200, 90_000, -50].map { CommunityAge.words(now.addingTimeInterval(-$0), now: now) }, ["just now", "1 minute ago", "2 hours ago", "1 day ago", "just now"])
        XCTAssertEqual([60, 7200, 200_000].map { CommunityAge.words(now.addingTimeInterval(-$0), now: now, short: true) }, ["1m", "2h", "2d"])
        XCTAssertEqual(CommunityAge.leaves(now.addingTimeInterval(3600), now: now), "Leaves today")

        let words = LitWords.words(post(1, 0, days: 0).sentence)
        XCTAssertEqual(words.map(\.text), ["Maya", " ", "made ", "Post ", "1"])
        XCTAssertEqual(LitWords.light(0, at: 0.2), 0)
        XCTAssertEqual(LitWords.light(4, at: LitWords.length(5)), 1, accuracy: 1e-9)
        XCTAssertGreaterThan(LitWords.light(0, at: 0.6), LitWords.light(1, at: 0.6))
    }

    func testTheCoverFadesUnderTheWords() {
        for (top, first) in [(CoverFade.Top.header, 0.0), (.title, 0.2), (.back, 0.42)] {
            let stops = CoverFade.stops(height: 400, text: 260, top: top)
            XCTAssertEqual(stops[0].shown, first, accuracy: 0.001)
            XCTAssertEqual(stops.last!.shown, 0, accuracy: 0.001)
            XCTAssertGreaterThan(stops[11].shown, 0.99, "Whole above the words.")
            XCTAssertTrue(stops.filter { $0.place * 400 >= 260 }.allSatisfy { $0.shown <= 0.361 })
            XCTAssertTrue(zip(stops, stops.dropFirst()).allSatisfy { $0.place < $1.place })
        }
        XCTAssertEqual(CoverFade.stops(height: 0, text: 0, top: .back).map(\.shown), [0, 0])
    }

    // MARK: Listening

    func testHalfAMinuteOfAPostsSongs() {
        var listening = PostListening()
        let list = PlayedFrom.post(post(1, 0, days: 0)), radio = PlayedFrom.radio("Alison")
        listening.begin(at: 0)
        listening.add("a", [1, 2])
        XCTAssertEqual(listening.turn(to: 1, from: list, isSounding: false, at: 0), [])
        XCTAssertNil(listening.due, "One that is shown but doesn't sound.")
        XCTAssertEqual(listening.turn(to: 1, from: list, isSounding: true, at: 5), [])
        XCTAssertEqual(listening.due, 35)
        // A pause, the post's other song, a song that isn't the post's, and the same song from a radio.
        XCTAssertEqual(listening.turn(to: 1, from: list, isSounding: false, at: 15), [])
        XCTAssertEqual(listening.progress["a"], .init(banked: 10, since: nil))
        XCTAssertEqual(listening.turn(to: 2, from: list, isSounding: true, at: 100), [])
        XCTAssertEqual(listening.progress["a"]!.part(at: 105), 0.5, accuracy: 1e-9)
        XCTAssertEqual(listening.turn(to: 3, from: radio, isSounding: true, at: 110), [])
        XCTAssertEqual(listening.turn(to: 1, from: .alone, isSounding: true, at: 200), [])
        XCTAssertEqual(listening.progress["a"]?.banked, 20)
        // Something else, and the post again: it goes on from there.
        listening.begin(at: 300)
        listening.add("b", [9])
        XCTAssertEqual(listening.turn(to: 9, from: list, isSounding: true, at: 300), [])
        listening.begin(at: 305)
        listening.add("a", [1, 2])
        XCTAssertEqual(listening.turn(to: 2, from: list, isSounding: true, at: 305), [])
        XCTAssertEqual(listening.due, 315)
        XCTAssertEqual(listening.turn(to: 2, from: list, isSounding: true, at: 315), ["a"])
        XCTAssertNil(listening.due)
        XCTAssertNil(listening.progress["a"])
        XCTAssertEqual(listening.turn(to: 1, from: list, isSounding: true, at: 400), [], "Once.")
    }

    func testSeveralPostsAtOnce() {
        var listening = PostListening()
        let list = PlayedFrom.post(post(1, 0, days: 0))
        listening.begin(at: 0)
        listening.add("a", [1, 2])
        listening.add("b", [2, 3])
        XCTAssertEqual(listening.turn(to: 1, from: list, isSounding: true, at: 0), [])
        XCTAssertEqual(listening.turn(to: 3, from: list, isSounding: true, at: 20), [])
        XCTAssertEqual(listening.turn(to: 2, from: list, isSounding: true, at: 35), [], "Neither has half a minute of its own.")
        // The song that both have counts for both.
        XCTAssertEqual(listening.due, 45)
        XCTAssertEqual(listening.turn(to: 2, from: list, isSounding: true, at: 45), ["a"])
        XCTAssertEqual(listening.due, 50)
        XCTAssertEqual(listening.turn(to: 2, from: list, isSounding: true, at: 50), ["b"])
    }
}
