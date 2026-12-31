@testable import Stash
import StashKit
import XCTest

/// Community in the app: turning it on, voting, playing and keeping. The rules are StashKit's.
@MainActor
final class CommunityTests: XCTestCase {
    /// A song, a playlist and a post of the listener's own, with their votes.
    private final class Site: @unchecked Sendable {
        private let lock = NSLock()
        private var votes = ["Post0001": 0, "Post0002": 0, "Post0003": 0], heard: Set<String> = [], log: [String] = [], isDown = false, mine = ["Post0003"], sent: [String: Any] = [:]

        var asked: [String] { lock.withLock { defer { log = [] }; return log } }
        func set(down: Bool) { lock.withLock { isDown = down } }
        func vote(_ id: String) -> Int { lock.withLock { votes[id] ?? 0 } }
        /// What was posted last: its name, and how many songs it had.
        var posted: String { lock.withLock { "\(sent["kind"] ?? "") \(sent["title"] ?? "") by \(sent["name"] ?? "")" } }

        func answer(_ request: URLRequest) throws -> (Data, HTTPURLResponse) {
            try lock.withLock {
                let url = request.url!, parts = url.path.split(separator: "/").map(String.init), last = parts.last!
                log.append("\(request.httpMethod ?? "GET") \(last)")
                guard !isDown else { throw URLError(.timedOut) }
                var fields: [String: Any] = [:], code = 200
                switch last {
                case "feed": fields = ["posts": (["Post0001", "Post0002"] + mine).map { post($0, isOpen: false) }]
                case "mine": fields = ["posts": mine.map { post($0, isOpen: false) }]
                case "me": fields = ["postsLeftToday": 3 - mine.count, "spotsFree": 20 - mine.count, "blocked": false]
                case "posts":
                    if mine.count > 1 { (code, fields) = (429, ["error": "live_limit"]) } else {
                        sent = try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any] ?? [:]
                        mine.append("Post0004")
                        fields = ["id": "Post0004"]
                    }
                case _ where request.httpMethod == "DELETE": mine.removeAll { $0 == last }
                case "heard": heard.insert(parts[3])
                case "vote":
                    let body = try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any], vote = body?["value"] as? Int ?? 0
                    if vote != 0, !heard.contains(parts[3]) { (code, fields) = (403, ["error": "listen_first"]) } else {
                        votes[parts[3]] = vote
                        fields = ["up": 4 + max(0, vote), "down": max(0, -vote), "myVote": vote]
                    }
                default: fields = ["post": post(last, isOpen: true)]
                }
                return (try JSONSerialization.data(withJSONObject: fields), HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: nil)!)
            }
        }

        private func post(_ id: String, isOpen: Bool) -> [String: Any] {
            let isSong = id == "Post0001", vote = votes[id] ?? 0
            let songs: [[String: Any]] = (0..<12).map { ["t": "Song \($0)", "a": "Ines Okoro", "d": 200_000, "yt": String(format: "video%06d", $0)] }
            var fields: [String: Any] = ["id": id, "kind": isSong ? "song" : "playlist", "title": isSong ? "Low Tide" : "Late Drives", "name": "Maya", "count": isSong ? 1 : 12]
            fields["createdAt"] = (Date().timeIntervalSince1970 - 7_300) * 1000
            fields["up"] = 4 + max(0, vote)
            fields["down"] = max(0, -vote)
            fields["myVote"] = vote
            fields["mine"] = id >= "Post0003"
            fields["heard"] = heard.contains(id)
            if isSong { fields["artist"] = "The Lanterns" }
            if isOpen, isSong { fields["track"] = ["t": "Low Tide", "a": "The Lanterns", "d": 200_000, "yt": "lowtide0001"] as [String: Any] }
            if isOpen, !isSong { fields["tracks"] = songs }
            return fields
        }
    }

    private var defaults: UserDefaults!
    private var library: Library!
    private var player: Player!
    private var layout: HomeLayout!
    private var streams: Streams!
    private var community: CommunityModel!
    private let site = Site(), suite = "community-tests"

    override func setUp() async throws {
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        library = Library(folder: .temporaryDirectory.appending(path: UUID().uuidString))
        // Every song is looked for as long as the test runs: one that couldn't play would be passed over, and quickly on a real iPhone.
        let finder = StreamFinder(tidal: nil, youtube: { _, _ in try await Task.sleep(for: .seconds(60)); throw SoundProblem.noMatch }, send: { _ in throw URLError(.notConnectedToInternet) },
                                  cache: SongCache(folder: library.folder.appending(path: "cache"), limit: 1 << 20))
        let streams = Streams(source: nil, defaults: defaults, finder: finder, watchesNetwork: false)
        self.streams = streams
        player = Player(library: library, streams: streams)
        layout = HomeLayout(defaults: defaults)
        let stations = Stations(player: player, library: library, streams: streams, defaults: defaults, make: nil), site = site
        let key = CommunityKey(read: { String(repeating: "k", count: 43) }, save: { _ in })
        community = CommunityModel(library: library, player: player, streams: streams, stations: stations, layout: layout) { try Community(path: $0, key: key, send: { try site.answer($0) }) }
    }

    override func tearDown() async throws {
        player.empty()
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: library.folder)
    }

    private func until(_ what: String, _ isSo: () -> Bool) async throws {
        for _ in 0..<200 where !isSo() { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(isSo(), what)
    }
    private func post(_ n: Int) throws -> CommunityPost { try XCTUnwrap(community.posts?.first { $0.id == "Post000\(n)" }) }

    func testNothingIsAskedUntilItIsTurnedOn() async throws {
        await community.look()
        XCTAssertNil(community.posts)
        XCTAssertEqual(site.asked, [])
        layout.setShown(.community, true)
        await community.look()
        XCTAssertEqual(community.posts?.count, 3)
        await community.look()
        XCTAssertEqual(site.asked, ["GET feed"], "it was read a moment ago")
        await community.load(mine: true)
        XCTAssertEqual(community.mine?.map(\.id), ["Post0003"])

        site.set(down: true)
        await community.load(isAsked: true)
        XCTAssertEqual(community.posts?.count, 3, "what is there stays")
        XCTAssertFalse(community.hasFailed)
        XCTAssertEqual(library.message, "Couldn't reach Community. Try again.")
        layout.setShown(.community, false)
        XCTAssertNil(community.posts)
        layout.setShown(.community, true)
        await community.load()
        XCTAssertTrue(community.hasFailed)
    }

    func testAVoteWaitsForListening() async throws {
        layout.setShown(.community, true)
        await community.load()
        community.vote(try post(1), 1)
        try await until("it says what is missing") { library.message == "Play it for 30 seconds to vote." }
        XCTAssertEqual(try post(1).score, 4)
        XCTAssertEqual(site.vote("Post0001"), 0)

        // The song was played, though not from here.
        let song = library.file([RemoteTrack(id: "lowtide0001", title: "Low Tide", artists: ["The Lanterns"], durationMs: 200_000)])[0]
        var listen = Listen(song, length: 200, at: Date())
        _ = listen.sounded(100)
        XCTAssertNotNil(library.add(listen))
        community.vote(try post(1), 1)
        try await until("then it goes") { site.vote("Post0001") == 1 }
        XCTAssertEqual(try post(1).score, 5)
        XCTAssertEqual(try post(1).myVote, 1)
        XCTAssertTrue(try post(1).isHeard)
        // Taps in a row end where the last one is.
        for _ in 0..<2 { community.vote(try post(1), 1) }
        community.vote(try post(1), -1)
        XCTAssertEqual(try post(1).score, 3)
        try await until("the last tap counts") { site.vote("Post0001") == -1 }
        // One that can't go is taken back.
        site.set(down: true)
        community.vote(try post(1), -1)
        XCTAssertEqual(try post(1).myVote, 0)
        try await until("as it was") { (try? post(1).myVote) == -1 }
        // One's own has no votes to give.
        site.set(down: false)
        _ = site.asked
        community.vote(try post(3), 1)
        community.wake(try post(3))
        XCTAssertEqual(try post(3).score, 4)
        XCTAssertEqual(site.asked, [])
    }

    func testPostingAndTakingDown() async throws {
        layout.setShown(.community, true)
        await community.load()
        await community.load(mine: true)
        let songs = library.file([RemoteTrack(id: "lowtide0001", title: "Low Tide", artists: ["The Lanterns"], durationMs: 200_000)]), room = await community.room()
        XCTAssertEqual(room?.leftToday, 2)
        let draft = try await community.draft(.song(songs[0]))
        XCTAssertEqual(draft.facts, "Song · The Lanterns")
        // Under no name it isn't sent.
        let nameless = await community.post(draft, as: "  ")
        XCTAssertEqual(nameless, .refused("bad_request"))
        XCTAssertEqual(community.mine?.count, 1)

        let trouble = await community.post(draft, as: " Rae ")
        XCTAssertNil(trouble)
        XCTAssertEqual(site.posted, "song Low Tide by Rae")
        XCTAssertEqual(library.message, "Posted to Community")
        try await until("both lists have it") { community.posts?.count == 4 && community.mine?.count == 2 }
        // The server has the last word on how many.
        let more = await community.post(draft, as: "Rae")
        XCTAssertEqual(more, .refused("live_limit"))

        let own = try post(4)
        site.set(down: true)
        let isDown = await community.takeDown(own)
        XCTAssertFalse(isDown)
        XCTAssertEqual(community.mine?.count, 2, "it is still up")
        site.set(down: false)
        let isGone = await community.takeDown(own)
        XCTAssertTrue(isGone)
        XCTAssertEqual(community.posts?.contains(own), false)
        XCTAssertEqual(community.mine?.map(\.id), ["Post0003"])
        XCTAssertEqual(library.message, "Post taken down")
    }

    func testPlayingAndKeeping() async throws {
        layout.setShown(.community, true)
        await community.load()
        // Stash starts Offline, and none of these is on this phone.
        community.play(try post(2))
        try await until("Offline it says so") { library.message == Listening.noneHere }
        XCTAssertNil(player.current)
        streams.isOnline = true
        community.play(try post(2))
        try await until("its songs play") { player.queue.entries.count == 12 }
        XCTAssertEqual(community.current, "Post0002")
        XCTAssertEqual(player.queue.current?.track.title, "Song 0")
        community.save(try post(1))
        try await until("a song is liked") { community.saved == ["Post0001"] }
        XCTAssertEqual(library.message, "Added to Liked Songs")
        XCTAssertEqual(library.songs.filter(\.isLiked).map(\.title), ["Low Tide"])
        let kept = await community.copy(try post(2))
        XCTAssertNotNil(kept)
        XCTAssertEqual(community.saved, ["Post0001", "Post0002"])

        // Play all has some of each, and leaves alone what was started since.
        community.playChart(community.posts ?? [], isShuffled: false)
        try await until("a taste of all three") { !community.isChartStarting && player.queue.entries.count == 21 }
        XCTAssertEqual(community.current, "Post0001")
        XCTAssertEqual(Set(player.queue.entries.compactMap(\.from.id)), ["Post0001", "Post0002", "Post0003"])
    }
}
