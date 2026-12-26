import XCTest
@testable import StashKit
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

final class ScrobblerTests: XCTestCase {
    private var folder: URL!
    private var path = ""
    private var store: LibraryStore!
    private let net = Net()
    private let session = LastFm.Session(name: "listener", key: "k1")

    /// Both services. What they answer can be set by what a request holds, and everything they were asked is kept.
    private final class Net: @unchecked Sendable {
        private let lock = NSLock()
        private var kept: [(what: String, url: URL, headers: [String: String])] = []
        private var answers: [(part: String, text: String, status: Int)] = []
        var isOffline = false

        func answer(_ part: String, _ text: String, _ status: Int = 200) { lock.withLock { answers.removeAll { $0.part == part }; answers.append((part, text, status)) } }
        /// The fields of each request that holds [part].
        func asked(_ part: String) -> [String] { lock.withLock { kept.map(\.what).filter { $0.contains(part) } } }
        func field(_ name: String, of request: String) -> String? {
            URLComponents(string: "x://x?" + request)?.queryItems?.first { $0.name == name }?.value
        }
        var all: [(what: String, url: URL, headers: [String: String])] { lock.withLock { kept } }

        var send: Send {
            { [self] request in
                let what = request.httpBody.map { String(decoding: $0, as: UTF8.self) } ?? request.url!.query ?? request.url!.path
                let answer = lock.withLock { () -> (part: String, text: String, status: Int)? in
                    kept.append((what, request.url!, request.allHTTPHeaderFields ?? [:]))
                    return answers.last { what.contains($0.part) || request.url!.path.contains($0.part) }
                }
                if isOffline { throw URLError(.notConnectedToInternet) }
                return (Data((answer?.text ?? "{}").utf8), HTTPURLResponse(url: request.url!, statusCode: answer?.status ?? 200, httpVersion: nil, headerFields: nil)!)
            }
        }
    }

    private final class Clock: @unchecked Sendable { var now = Date(timeIntervalSince1970: 1_800_000_000) }
    private let clock = Clock()

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        path = folder.appendingPathComponent("library.db").path
        store = try LibraryStore(path: path)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private func scrobbler() throws -> Scrobbler {
        let clock = clock
        return try Scrobbler(path: path, lastFm: LastFm(LastFmKeys(key: "key", secret: "secret", server: "https://server.invalid", version: "1")!, path: nil, send: net.send, now: { clock.now }),
                             listenBrainz: ListenBrainz(send: net.send), now: { clock.now }, rest: { _ in })
    }

    /// A song that was played [at] seconds after the clock's start.
    @discardableResult private func play(_ title: String, by artist: String = "Low", album: String = "", at: Double = 0) throws -> Int64 {
        let track = try store.add(Track(title: title, artist: artist, album: album, durationMs: 200_000, fileName: UUID().uuidString))
        var listen = Listen(track, length: 200, at: Date(timeIntervalSince1970: 1_800_000_000 + at))
        _ = listen.sounded(120)
        return try store.add(listen)
    }

    // MARK: Signing

    func testMD5() {
        XCTAssertEqual(MD5.hex(Data()), "d41d8cd98f00b204e9800998ecf8427e")
        XCTAssertEqual(MD5.hex(Data("abc".utf8)), "900150983cd24fb0d6963f7d28e17f72")
        XCTAssertEqual(MD5.hex(Data("12345678901234567890123456789012345678901234567890123456789012345678901234567890".utf8)), "57edf4a22be3c955ac49da2e2107b67a")
        for length in 54...66 { XCTAssertEqual(MD5.hex(Data(repeating: 97, count: length)).count, 32) }
        XCTAssertEqual(MD5.hex(Data(repeating: 97, count: 56)), "3b0c8ac703f828b04c6c197006d17218")
        XCTAssertEqual(MD5.hex(Data(repeating: 97, count: 64)), "014842d480b571495a4a0363793f7367")
    }

    func testASignatureHasTheFieldsByNameAndThenTheSecret() {
        XCTAssertEqual(LastFm.signature(["method": "auth.getSession", "api_key": "xxxxxxxx", "token": "yyyyyy"], secret: "ilovecher"),
                       MD5.hex(Data("api_keyxxxxxxxxmethodauth.getSessiontokenyyyyyyilovecher".utf8)))
    }

    func testConnecting() async throws {
        let lastFm = LastFm(LastFmKeys(key: "key", secret: "secret", server: "https://server.invalid", version: "1")!, path: nil, send: net.send)
        net.answer("auth.getToken", #"{"token":"t0k"}"#)
        net.answer("auth.getSession", #"{"error":14,"message":"Unauthorized Token"}"#, 403)
        let token = try await lastFm.token()
        XCTAssertEqual(lastFm.approval(of: token).absoluteString, "https://www.last.fm/api/auth/?api_key=key&token=t0k")
        do { _ = try await lastFm.session(for: token); XCTFail("not approved yet") } catch { XCTAssertEqual(error as? LastFmProblem, .said(14)) }
        net.answer("auth.getSession", #"{"session":{"subscriber":0,"name":"listener","key":"k1"}}"#)
        let session = try await lastFm.session(for: token)
        XCTAssertEqual(session, self.session)
        XCTAssertTrue(net.all.allSatisfy { $0.url.host == "ws.audioscrobbler.com" }, "a listener's own account is never Stash's server's business")
    }

    // MARK: Plays on Last.fm

    func testPlaysGoOldestFirstAndOnce() async throws {
        try play("Second", album: "Album & more", at: 500)
        try play("First", by: "Low, Someone Else", at: 0)
        let scrobbler = try scrobbler(), end = await scrobbler.toLastFm(session, firstArtistOnly: true)
        XCTAssertEqual(end, .sent(2))
        let asked = net.asked("track.scrobble")
        XCTAssertEqual(asked.map { net.field("track", of: $0) }, ["First", "Second"])
        XCTAssertEqual(asked.map { net.field("artist", of: $0) }, ["Low", "Low"])
        XCTAssertEqual(asked.map { net.field("timestamp", of: $0) }, ["1800000000", "1800000500"])
        XCTAssertEqual(asked.map { net.field("album", of: $0) }, [nil, "Album & more"])
        XCTAssertTrue(asked.allSatisfy { net.field("sk", of: $0) == "k1" && net.field("api_sig", of: $0)?.count == 32 && !$0.contains("secret") })
        let again = await scrobbler.toLastFm(session, firstArtistOnly: true), waiting = await scrobbler.waiting(since: nil)
        XCTAssertEqual(again, .sent(0))
        XCTAssertEqual(waiting.lastFm, 0)
    }

    func testTwoPassesAtOnceDontSendAPlayTwice() async throws {
        for n in 0..<5 { try play("Song \(n)", at: Double(n) * 300) }
        let scrobbler = try scrobbler(), session = session
        async let one = scrobbler.toLastFm(session, firstArtistOnly: false)
        async let two = scrobbler.toLastFm(session, firstArtistOnly: false, byHand: true)
        let ends = await [one, two]
        XCTAssertEqual(Set(ends.map { "\($0)" }), ["sent(5)", "sent(0)"])
        XCTAssertEqual(net.asked("track.scrobble").count, 5)
    }

    func testAfterAFailureItWaitsUnlessTheListenerAsks() async throws {
        try play("One"); try play("Two", at: 300)
        net.isOffline = true
        let scrobbler = try scrobbler()
        var end = await scrobbler.toLastFm(session, firstArtistOnly: false)
        XCTAssertEqual(end, .held(0))
        XCTAssertEqual(net.asked("track.scrobble").count, 1, "the second would have failed as well")
        net.isOffline = false
        end = await scrobbler.toLastFm(session, firstArtistOnly: false)
        XCTAssertEqual(end, .held(0), "not within the minute")
        clock.now += 61
        end = await scrobbler.toLastFm(session, firstArtistOnly: false)
        XCTAssertEqual(end, .sent(2))

        try play("Three", at: 900)
        net.isOffline = true
        _ = await scrobbler.toLastFm(session, firstArtistOnly: false)
        net.isOffline = false
        end = await scrobbler.toLastFm(session, firstArtistOnly: false, byHand: true)
        XCTAssertEqual(end, .sent(1))
    }

    func testAPlayThatLastFmWontHaveDoesNotHoldUpTheRest() async throws {
        try play("Bad"); try play("Good", at: 300)
        net.answer("track=Bad", #"{"error":6,"message":"Invalid parameters"}"#, 400)
        let scrobbler = try scrobbler(), end = await scrobbler.toLastFm(session, firstArtistOnly: false), waiting = await scrobbler.waiting(since: nil)
        XCTAssertEqual(end, .sent(1))
        XCTAssertEqual(waiting.lastFm, 0)
    }

    func testAnAccountThatWasTakenBackKeepsItsPlays() async throws {
        try play("One")
        net.answer("track.scrobble", #"{"error":9,"message":"Invalid session key"}"#, 403)
        let scrobbler = try scrobbler(), end = await scrobbler.toLastFm(session, firstArtistOnly: false), waiting = await scrobbler.waiting(since: nil)
        XCTAssertEqual(end, .signedOut)
        XCTAssertEqual(waiting.lastFm, 1)
    }

    func testNowPlaying() async throws {
        let track = Track(title: "Song", artist: "Earth, Wind & Fire, Chicago", album: "", durationMs: 200_000, fileName: "")
        try await scrobbler().started(track, durationMs: 200_000, lastFm: session, firstArtistOnly: true, listenBrainz: .init(token: "tok", since: clock.now))
        let last = try XCTUnwrap(net.asked("track.updateNowPlaying").first), listen = try XCTUnwrap(net.asked("playing_now").first)
        XCTAssertEqual(net.field("artist", of: last), "Earth, Wind & Fire")
        XCTAssertNil(net.field("timestamp", of: last))
        XCTAssertFalse(listen.contains("listened_at"))
        XCTAssertTrue(listen.contains(#""artist_name":"Earth, Wind & Fire, Chicago""#))
        XCTAssertEqual("Tyler, The Creator".firstArtist, "Tyler, The Creator")
        XCTAssertEqual("Mumford & Sons".firstArtist, "Mumford & Sons")
        XCTAssertEqual("A , B".firstArtist, "A")
    }

    // MARK: ListenBrainz

    func testListenBrainzGetsWhatWasPlayedSinceItWasConnected() async throws {
        try play("Before", at: -10)
        let one = try play("After", album: "Album", at: 10)
        let scrobbler = try scrobbler(), account = ListenBrainz.Account(token: "tok", since: clock.now)
        let waiting = await scrobbler.waiting(since: account.since)
        XCTAssertEqual(waiting.listenBrainz, 1)
        XCTAssertEqual(waiting.lastFm, 2)
        var end = await scrobbler.toListenBrainz(account)
        XCTAssertEqual(end, .sent(1))
        XCTAssertEqual(net.asked("listen_type"), [#"{"listen_type":"single","payload":[{"listened_at":1800000010,"track_metadata":{"additional_info":{"duration_ms":200000,"media_player":"Stash","submission_client":"Stash"},"artist_name":"Low","release_name":"Album","track_name":"After"}}]}"#])
        XCTAssertEqual(net.all.last?.headers["Authorization"], "Token tok")
        XCTAssertEqual(net.all.last?.url.absoluteString, "https://api.listenbrainz.org/1/submit-listens")
        try store.setSentToLastFm(one)

        try play("More", at: 20); try play("Songs", at: 30)
        end = await scrobbler.toListenBrainz(account)
        XCTAssertEqual(end, .sent(2))
        XCTAssertTrue(net.asked("listen_type").last!.contains(#""listen_type":"import""#))
    }

    func testOneBadPlayPaysForItselfOnly() async throws {
        try play("Good", at: 1); try play("Bad", at: 2); try play("Fine", at: 3)
        net.answer("Bad", "{}", 400)
        let scrobbler = try scrobbler(), account = ListenBrainz.Account(token: "tok", since: clock.now)
        var end = await scrobbler.toListenBrainz(account)
        XCTAssertEqual(end, .sent(2))
        for _ in 0..<3 { end = await scrobbler.toListenBrainz(account) }
        var waiting = await scrobbler.waiting(since: account.since).listenBrainz
        XCTAssertEqual(waiting, 1)
        end = await scrobbler.toListenBrainz(account)
        waiting = await scrobbler.waiting(since: account.since).listenBrainz
        XCTAssertEqual(waiting, 0, "after five times it is given up")
    }

    func testAServiceThatIsAwayCostsNoPlay() async throws {
        try play("One", at: 1)
        let scrobbler = try scrobbler(), account = ListenBrainz.Account(token: "tok", since: clock.now)
        for status in [401, 408, 429, 500, 503, 401] {
            net.answer("listen_type", "{}", status)
            let end = await scrobbler.toListenBrainz(account)
            XCTAssertEqual(end, .held(0), "\(status)")
        }
        net.answer("listen_type", "{}")
        let end = await scrobbler.toListenBrainz(account)
        XCTAssertEqual(end, .sent(1))
    }

    func testATokenIsSomebodysOnlyWhenListenBrainzSaysSo() async throws {
        let listenBrainz = ListenBrainz(send: net.send)
        net.answer("validate-token", #"{"code":200,"message":"Token invalid.","valid":false}"#)
        var isValid = try await listenBrainz.isValid("x")
        XCTAssertFalse(isValid, "it says so with a good status")
        net.answer("validate-token", #"{"code":200,"message":"Token valid.","valid":true,"user_name":"listener"}"#)
        isValid = try await listenBrainz.isValid("x")
        XCTAssertTrue(isValid)
        net.isOffline = true
        do { _ = try await listenBrainz.isValid("x"); XCTFail("nobody could say") } catch {}
    }

    // MARK: Hearts

    private let song = Track(title: "Words", artist: "Low, Friend", durationMs: 1, fileName: "")

    func testAHeartGoesToLastFmAndOnlyStashsOwnIsTakenBack() async throws {
        let scrobbler = try scrobbler()
        net.answer("track.getInfo", #"{"track":{"name":"Words","userloved":"0"}}"#)
        await scrobbler.want(true, song)
        var loves = await scrobbler.loves()
        XCTAssertEqual(loves, .init(.waiting, waiting: 1))
        _ = await scrobbler.sendLoves(session, firstArtistOnly: true)
        XCTAssertEqual(net.asked("track.love").map { net.field("artist", of: $0) }, ["Low"])
        loves = await scrobbler.loves()
        XCTAssertEqual(loves, .init())
        await scrobbler.want(false, song)
        _ = await scrobbler.sendLoves(session, firstArtistOnly: true)
        XCTAssertEqual(net.asked("track.unlove").count, 1)

        // One that the listener has loved there themselves stays, whatever becomes of the heart here.
        net.answer("track.getInfo", #"{"track":{"name":"Words","userloved":"1"}}"#)
        await scrobbler.want(true, song)
        _ = await scrobbler.sendLoves(session, firstArtistOnly: true)
        await scrobbler.want(false, song)
        _ = await scrobbler.sendLoves(session, firstArtistOnly: true)
        XCTAssertEqual(net.asked("track.love").count, 1)
        XCTAssertEqual(net.asked("track.unlove").count, 1)
    }

    func testAHeartThatWasTakenBackBeforeItWentNeverGoes() async throws {
        let scrobbler = try scrobbler()
        await scrobbler.want(true, song)
        await scrobbler.want(false, song)
        _ = await scrobbler.sendLoves(session, firstArtistOnly: false)
        XCTAssertEqual(net.all.count, 0)
        let loves = await scrobbler.loves()
        XCTAssertEqual(loves, .init())
    }

    func testHeartsWaitForTheNetworkAndAreTriedAgain() async throws {
        let scrobbler = try scrobbler()
        await scrobbler.want(true, song)
        net.isOffline = true
        var end = await scrobbler.sendLoves(session, firstArtistOnly: false), loves = await scrobbler.loves()
        XCTAssertEqual(end, .held(0))
        XCTAssertEqual(loves, .init(.offline, waiting: 1))
        net.isOffline = false
        net.answer("track.love", "{}", 500)
        for n in 1...5 {
            end = await scrobbler.sendLoves(session, firstArtistOnly: false)
            loves = await scrobbler.loves()
            XCTAssertEqual(loves.state, n < 5 ? .retrying : .needsYou)
        }
        end = await scrobbler.sendLoves(session, firstArtistOnly: false)
        XCTAssertEqual(end, .sent(0), "given up until the listener asks")
        net.answer("track.love", "{}")
        end = await scrobbler.sendLoves(session, firstArtistOnly: false, byHand: true)
        XCTAssertEqual(end, .sent(1))
        await scrobbler.want(true, Track(title: "Other", artist: "Low", durationMs: 1, fileName: ""))
        await scrobbler.forgetLoves()
        loves = await scrobbler.loves()
        XCTAssertEqual(loves, .init())
    }
}
