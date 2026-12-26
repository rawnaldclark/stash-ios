import StashKit
import XCTest
@testable import Stash

/// Last.fm and ListenBrainz as the screens see them, with made-up services.
@MainActor
final class ScrobblingTests: XCTestCase {
    private var folder: URL!
    private var library: Library!
    private var defaults: UserDefaults!
    private let net = Net(), kept = Kept()

    private final class Kept: SignInStore {
        var saved: [String: Data] = [:], isLocked = false
        struct Locked: Error {}
        func read(_ name: String) throws -> Data? { if isLocked { throw Locked() }; return saved[name] }
        func save(_ data: Data, as name: String) throws { if isLocked { throw Locked() }; saved[name] = data }
        func remove(_ name: String) throws { if isLocked { throw Locked() }; saved[name] = nil }
    }

    /// Both services. Whether the listener has approved, which token is somebody's, and what was sent.
    private final class Net: @unchecked Sendable {
        private let lock = NSLock()
        private var asked: [String] = []
        var isApproved = false, isOffline = false, isTakenBack = false

        func count(_ part: String) -> Int { lock.withLock { asked.filter { $0.contains(part) }.count } }
        func answer(_ request: URLRequest) throws -> (Data, HTTPURLResponse) {
            let what = request.httpBody.map { String(decoding: $0, as: UTF8.self) } ?? request.url!.query() ?? request.url!.path()
            lock.withLock { asked.append(what) }
            if isOffline { throw URLError(.notConnectedToInternet) }
            let isMine = request.value(forHTTPHeaderField: "Authorization") == "Token good"
            let text = if what.contains("auth.getToken") { #"{"token":"t0k"}"# } else if what.contains("auth.getSession") {
                isApproved ? #"{"session":{"name":"listener","key":"k"}}"# : #"{"error":14,"message":"not yet"}"#
            } else if what.contains("validate-token") { #"{"valid":\#(isMine)}"# } else if isTakenBack, what.contains("track.") { #"{"error":9,"message":"Invalid session key"}"# } else { "{}" }
            return (Data(text.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
    }

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defaults = UserDefaults(suiteName: "scrobbling-tests")
        defaults.removePersistentDomain(forName: "scrobbling-tests")
        library = Library(folder: folder)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    private func model(hasKeys: Bool = true, isFresh: Bool = false) -> Scrobbling {
        let net = net
        return Scrobbling(.init(keys: hasKeys ? LastFmKeys(key: "key", secret: "secret", server: "", version: "0") : nil, send: { try net.answer($0) },
                                path: folder.appending(path: "library.db").path(percentEncoded: false)), store: kept, isFresh: isFresh, defaults: defaults)
    }

    /// A song that has been heard to its end just now.
    private func play(_ title: String) throws {
        let store = try LibraryStore(path: folder.appending(path: "library.db").path(percentEncoded: false))
        let track = try store.add(Track(title: title, artist: "Low", durationMs: 200_000, fileName: title))
        var listen = Listen(track, length: 200, at: Date())
        _ = listen.sounded(150)
        _ = try store.add(listen)
    }

    private func wait(_ seconds: Double = 5, for what: String, _ met: () -> Bool) async throws {
        let end = Date().addingTimeInterval(seconds)
        while !met() {
            guard Date() < end else { return XCTFail("Waited \(seconds) s for: \(what)") }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    func testConnectingLastFmSendsWhatHasWaited() async throws {
        try play("Before")
        let scrobbling = model(), page = await scrobbling.connectLastFm()
        XCTAssertEqual(page?.absoluteString, "https://www.last.fm/api/auth/?api_key=key&token=t0k")
        XCTAssertEqual(scrobbling.lastFm, .approving(token: "t0k"))
        let said = await scrobbling.finish()
        XCTAssertEqual(said, "Last.fm says you haven't approved Stash yet.")
        XCTAssertEqual(scrobbling.lastFm, .approving(token: "t0k"), "they can go back and do it")
        // Back from the page, it finds out by itself.
        net.isApproved = true
        await scrobbling.comeBack()
        XCTAssertEqual(scrobbling.lastFm, .connected("listener"))
        XCTAssertEqual(scrobbling.user, "listener")
        try await wait(for: "the play to be sent") { self.net.count("track.scrobble") == 1 && scrobbling.waitingForLastFm == 0 }
        XCTAssertEqual(model().lastFm, .connected("listener"), "still there after a restart")

        await scrobbling.sendNow()
        XCTAssertEqual(scrobbling.said, "No new scrobbles to send.")
        try play("After")
        net.isOffline = true
        await scrobbling.sendNow()
        XCTAssertEqual(scrobbling.said, "Couldn't reach Last.fm. Your plays stay queued and will be sent later.")
        XCTAssertEqual(scrobbling.waitingForLastFm, 1)
        net.isOffline = false
        await scrobbling.sendNow()
        XCTAssertEqual(scrobbling.said, "Sent 1 scrobble to Last.fm.")

        scrobbling.disconnectLastFm()
        XCTAssertEqual(scrobbling.lastFm, .signedOut)
        XCTAssertNil(kept.saved["lastFm"])
    }

    func testASignInThatWasTakenBackIsSaid() async throws {
        kept.saved["lastFm"] = Data(#"{"name":"listener","key":"old"}"#.utf8)
        try play("One")
        net.isTakenBack = true
        let scrobbling = model()
        await scrobbling.send()
        guard case .failed(let why) = scrobbling.lastFm else { return XCTFail("\(scrobbling.lastFm)") }
        XCTAssertTrue(why.contains("Connect again"))
        XCTAssertNil(kept.saved["lastFm"])
        XCTAssertEqual(scrobbling.waitingForLastFm, 1)
    }

    func testListenBrainzTakesOnlyATokenThatIsSomebodys() async throws {
        try play("Before")
        let scrobbling = model()
        await scrobbling.connectListenBrainz("bad")
        XCTAssertEqual(scrobbling.listenBrainz, .failed("That token didn't work. Copy it again from listenbrainz.org/profile."))
        scrobbling.cancelListenBrainz()
        XCTAssertEqual(scrobbling.listenBrainz, .signedOut)
        await scrobbling.connectListenBrainz(" good\n")
        XCTAssertEqual(scrobbling.listenBrainz, .connected)
        XCTAssertEqual(scrobbling.waitingForListenBrainz, 0, "what was played before stays here")
        try play("After")
        await scrobbling.send()
        XCTAssertEqual(net.count("listen_type"), 1)
        // What plays now is told, unless the listener has turned that off.
        let track = Track(title: "Now", artist: "Low", durationMs: 1000, fileName: "")
        scrobbling.started(track, seconds: 100)
        try await wait(for: "what plays now") { self.net.count("playing_now") == 1 }
        scrobbling.showsNow = false
        scrobbling.started(track, seconds: 100)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(net.count("playing_now"), 1)
    }

    func testHeartsGoToLastFmOnlyWhenTheyAreWanted() async throws {
        kept.saved["lastFm"] = Data(#"{"name":"listener","key":"k"}"#.utf8)
        let scrobbling = model(), track = Track(title: "Words", artist: "Low", durationMs: 1000, fileName: "")
        library.onHeart = { scrobbling.hearted($0, $1) }
        scrobbling.hearted(track, true)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(net.count("track.love"), 0, "off until it is turned on")
        scrobbling.lovesToo = true
        scrobbling.hearted(track, true)
        try await wait(for: "the love") { self.net.count("track.love") == 1 && scrobbling.loves == .init() }
    }

    func testABuildWithoutKeysHasNoLastFm() async throws {
        kept.saved["lastFm"] = Data(#"{"name":"listener","key":"k"}"#.utf8)
        try play("One")
        let scrobbling = model(hasKeys: false)
        XCTAssertFalse(scrobbling.hasLastFm)
        XCTAssertEqual(scrobbling.lastFm, .signedOut)
        await scrobbling.send()
        XCTAssertEqual(net.count("track."), 0)
    }

    func testSignInsThatCantBeReadYetAreReadLaterAndAFreshInstallHasNone() async throws {
        kept.saved = ["lastFm": Data(#"{"name":"listener","key":"k"}"#.utf8), "listenBrainz": Data(#"{"token":"good","since":0}"#.utf8)]
        kept.isLocked = true
        let scrobbling = model()
        XCTAssertEqual(scrobbling.lastFm, .signedOut)
        kept.isLocked = false
        scrobbling.open()
        XCTAssertEqual(scrobbling.lastFm, .connected("listener"))
        XCTAssertEqual(scrobbling.listenBrainz, .connected)

        let fresh = model(isFresh: true)
        XCTAssertEqual(fresh.lastFm, .signedOut)
        XCTAssertTrue(kept.saved.isEmpty)
        // Connected now, it stays that way when Stash comes back on the screen.
        await fresh.connectListenBrainz("good")
        fresh.open()
        XCTAssertEqual(fresh.listenBrainz, .connected)
        XCTAssertNotNil(kept.saved["listenBrainz"])
    }
}
