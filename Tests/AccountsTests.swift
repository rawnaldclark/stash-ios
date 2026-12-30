import StashKit
import SwiftUI
import XCTest
@testable import Stash

final class MemoryStore: SignInStore {
    var saved: [String: Data] = [:]
    var broken = false
    func read(_ name: String) throws -> Data? { if broken { throw Keychain.Failure(status: errSecInteractionNotAllowed) }; return saved[name] }
    func save(_ data: Data, as name: String) throws { if broken { throw Keychain.Failure(status: -1) }; saved[name] = data }
    func remove(_ name: String) throws { if broken { throw Keychain.Failure(status: -1) }; saved[name] = nil }
}

/// A service that takes any secret and calls the account after it; "dead" and "offline" fail. "shy ..." is taken, but whose it is can
/// only be said from the second time on. "Lost" is only found by the network from the second time on.
private actor PretendAccount: MusicService {
    let secret: String
    private var asked = 0
    init(_ secret: String) { self.secret = secret }

    var isSignedIn: Bool { secret.hasPrefix("shy ") }
    func profile() throws -> AccountProfile {
        if secret == "dead" { throw ServiceProblem.signedOut }
        if secret == "offline" { throw URLError(.notConnectedToInternet) }
        asked += 1
        if secret == "Lost", asked == 1 { throw URLError(.cannotFindHost) }
        if isSignedIn, asked == 1 { throw ServiceProblem.refused(400) }
        let name = isSignedIn ? String(secret.dropFirst(4)) : secret
        return AccountProfile(id: name.lowercased(), name: name)
    }
    func playlists() -> Remote<RemotePlaylist> { Remote([RemotePlaylist(id: secret, name: secret)], isComplete: true) }
    func mixes() -> Remote<RemotePlaylist> { Remote([], isComplete: true) }
    func likedSongs() -> Remote<RemoteTrack> { Remote([], isComplete: true) }
    func tracks(of playlist: String) -> Remote<RemoteTrack> { Remote([], isComplete: true) }
    func profiles() -> [ServiceProfile] { [ServiceProfile(name: secret), ServiceProfile(name: "Brand", identity: ProfileIdentity(page: "1234567890123456"))] }
    /// Another profile has another library, and the account's own is still there to go back to.
    nonisolated func acting(as identity: ProfileIdentity?) -> any MusicService {
        let own = secret.components(separatedBy: " as ")[0]
        let wanted = identity.map { "\(own) as \($0.page)" } ?? own
        return wanted == secret ? self : PretendAccount(wanted)
    }
}

/// Spotify itself as far as a sign-in goes, counting what it is asked.
private final class PretendSpotify: @unchecked Sendable {
    private let lock = NSLock()
    private var asked: [String] = []
    private var isDead = false
    func die() { lock.withLock { isDead = true } }
    func count(_ path: String) -> Int { lock.withLock { asked.filter { $0 == path }.count } }

    func answer(_ request: URLRequest) -> (Data, HTTPURLResponse) {
        let path = request.url!.path, isDead = lock.withLock { asked.append(path); return self.isDead }
        let until = (Date().timeIntervalSince1970 + 3600) * 1000
        let (status, body): (Int, String) = switch path {
        case "/api/token": (isDead ? 401 : 200, #"{"accessToken":"t","accessTokenExpirationTimestampMs":\#(Int(until)),"isAnonymous":false,"clientId":"c"}"#)
        case "/v1/clienttoken": (200, #"{"granted_token":{"token":"ct"}}"#)
        case "/pathfinder/v1/query": (isDead ? 401 : 200, #"{"data":{"me":{"profile":{"username":"rawn","name":"Rawn"}}}}"#)
        default: (200, #""clientVersion":"9.9.9""#)
        }
        return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }
}

@MainActor
final class AccountsTests: XCTestCase {
    private let store = MemoryStore()

    private func profile(_ name: String) -> AccountProfile { AccountProfile(id: name.lowercased(), name: name) }

    private func accounts(isFresh: Bool = false) -> Accounts { Accounts(store: store, isFresh: isFresh) { PretendAccount($1) } }

    func testAConnectedAccountIsThereAfterARestart() async {
        let a = accounts()
        XCTAssertEqual(a.state(.spotify), .signedOut)
        await a.connect(.spotify, with: " Rawn\n")
        XCTAssertEqual(a.state(.spotify), .connected(profile("Rawn")))
        XCTAssertEqual(a.state(.youtubeMusic), .signedOut)
        XCTAssertEqual(accounts().state(.spotify), .connected(profile("Rawn")))
        a.disconnect(.spotify)
        XCTAssertEqual(a.state(.spotify), .signedOut)
        XCTAssertTrue(store.saved.isEmpty)
    }

    func testAnExpiredSignInStillCountsAsConnected() async {
        let a = accounts()
        XCTAssertEqual(a.connected, [])
        await a.connect(.youtubeMusic, with: "dead")
        XCTAssertEqual(a.connected, [])
        store.saved["spotify"] = Data(#"{"secret":"dead","profile":{"id":"rawn","name":"Rawn"},"expired":true}"#.utf8)
        let b = accounts()
        XCTAssertEqual(b.connected, [.spotify])
        await b.connect(.youtubeMusic, with: "Rawn")
        XCTAssertEqual(b.connected, [.spotify, .youtubeMusic])
    }

    func testAFailedSignInSavesNothingAndSaysWhy() async {
        let a = accounts()
        for secret in ["dead", "offline"] {
            a.problem = nil
            await a.connect(.youtubeMusic, with: secret)
            XCTAssertNotNil(a.problem, secret)
            XCTAssertEqual(a.state(.youtubeMusic), .signedOut)
        }
        a.problem = nil
        store.broken = true
        await a.connect(.youtubeMusic, with: "Rawn")
        XCTAssertNotNil(a.problem)
        XCTAssertEqual(a.state(.youtubeMusic), .signedOut)
        XCTAssertTrue(store.saved.isEmpty)
    }

    func testASignInOutlastsAMomentWithoutTheNetwork() async {
        let a = accounts()
        await a.connect(.spotify, with: "Lost")
        XCTAssertNil(a.problem)
        XCTAssertEqual(a.state(.spotify), .connected(profile("Lost")))
    }

    func testAnotherAccountNeverReplacesTheConnectedOne() async {
        let a = accounts()
        await a.connect(.spotify, with: "Rawn")
        await a.connect(.spotify, with: "Someone")
        XCTAssertEqual(a.state(.spotify), .connected(profile("Rawn")))
        XCTAssertTrue(a.problem?.message.contains("Someone") == true)
        XCTAssertEqual(accounts().state(.spotify), .connected(profile("Rawn")))
    }

    func testOnlyAClearNoExpiresASignIn() async throws {
        struct Saved: Codable { var secret: String, profile: AccountProfile, expired: Bool }
        for (service, secret) in [(Service.spotify, "dead"), (.youtubeMusic, "offline")] {
            store.saved[service.rawValue] = try JSONEncoder().encode(Saved(secret: secret, profile: profile("Rawn"), expired: false))
        }
        let a = accounts()
        await a.check()
        XCTAssertEqual(a.state(.spotify), .expired(profile("Rawn")))
        XCTAssertEqual(a.state(.youtubeMusic), .connected(profile("Rawn")))
        XCTAssertNil(a.problem)
        XCTAssertEqual(accounts().state(.spotify), .expired(profile("Rawn")))
        await a.connect(.spotify, with: "Rawn")
        XCTAssertEqual(a.state(.spotify), .connected(profile("Rawn")))
    }

    /// Connecting, looking at the accounts and syncing all go through one client, so Spotify gives out one token.
    func testOneSignInAsksSpotifyForOneToken() async throws {
        let spotify = PretendSpotify()
        let a = Accounts(store: store, isFresh: false) { _, secret in SpotifyClient(cookie: secret, send: { spotify.answer($0) }) }
        await a.connect(.spotify, with: "cookie")
        XCTAssertEqual(a.state(.spotify), .connected(profile("Rawn")))
        await a.check()
        for _ in 0..<2 { _ = try await a.client(.spotify)?.profile() }
        XCTAssertEqual(spotify.count("/api/token"), 1)
        XCTAssertEqual(spotify.count("/v1/clienttoken"), 1)
        XCTAssertEqual(spotify.count("/pathfinder/v1/query"), 4)

        // Once Spotify says it is over, nothing of it is used again.
        spotify.die()
        await a.check()
        XCTAssertEqual(a.state(.spotify), .expired(profile("Rawn")))
        XCTAssertNil(a.client(.spotify))
    }

    func testANewSignInGetsAClientOfItsOwn() async throws {
        func used(_ a: Accounts) -> String? { (a.client(.spotify) as? PretendAccount)?.secret }
        let a = accounts()
        await a.connect(.spotify, with: "Rawn")
        await a.connect(.spotify, with: "Someone")
        XCTAssertEqual(used(a), "Rawn", "the one that was turned away isn't used")
        await a.connect(.spotify, with: "rawn")
        XCTAssertEqual(used(a), "rawn")
        a.disconnect(.spotify)
        XCTAssertNil(a.client(.spotify))
        await a.connect(.spotify, with: "Someone")
        XCTAssertEqual(used(a), "Someone")
    }

    func testAGoodSignInIsKeptWhenItsNameCantBeRead() async {
        let a = accounts(), nameless = AccountProfile(id: "", name: "")
        await a.connect(.spotify, with: "shy Rawn")
        XCTAssertNil(a.problem)
        XCTAssertEqual(a.state(.spotify), .connected(nameless))
        XCTAssertEqual(accounts().state(.spotify), .connected(nameless))
        await a.check()
        XCTAssertEqual(a.state(.spotify), .connected(profile("Rawn")))
        XCTAssertEqual(accounts().state(.spotify), .connected(profile("Rawn")))
        // Known again, it isn't replaced by another account.
        await a.connect(.spotify, with: "Someone")
        XCTAssertEqual(a.state(.spotify), .connected(profile("Rawn")))
        XCTAssertNotNil(a.problem)
    }

    /// Whose the new sign-in is can only be asked later: the account that was here isn't replaced for that.
    func testAnotherAccountIsFoundOutOnceItsNameIsRead() async throws {
        let a = accounts(), defaults = try XCTUnwrap(UserDefaults(suiteName: "accounts-tests")), folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defaults.removePersistentDomain(forName: "accounts-tests")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let sync = SyncModel(folder: folder, accounts: a, defaults: defaults)
        await a.connect(.spotify, with: "Rawn")
        sync.start()
        await sync.finish()
        XCTAssertEqual(sync.playlists.map(\.ref), ["liked", "Rawn"])

        await a.connect(.spotify, with: "shy Someone")
        XCTAssertEqual(a.state(.spotify), .connected(AccountProfile(id: "", name: "")))
        XCTAssertNil(a.problem)
        // A sync finds it out before it asks for anything.
        sync.start()
        await sync.finish()
        XCTAssertEqual(sync.playlists.map(\.ref), ["liked", "Rawn"])
        XCTAssertEqual(a.state(.spotify), .expired(profile("Rawn")))
        XCTAssertTrue(a.problem?.message.contains("Someone") == true)
        XCTAssertNil(a.client(.spotify))
        XCTAssertFalse(String(decoding: try XCTUnwrap(store.saved["spotify"]), as: UTF8.self).contains("Someone"), "nothing of theirs is kept")

        // Also after a restart, and also when it is the same account after all.
        a.problem = nil
        await a.connect(.spotify, with: "shy Someone")
        let b = accounts()
        await b.check()
        await b.check()
        XCTAssertEqual(b.state(.spotify), .expired(profile("Rawn")))
        await b.connect(.spotify, with: "shy Rawn")
        await b.check()
        XCTAssertEqual(b.state(.spotify), .connected(profile("Rawn")))
    }

    private func sync(_ a: Accounts) throws -> SyncModel {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "accounts-tests")), folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defaults.removePersistentDomain(forName: "accounts-tests")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return SyncModel(folder: folder, accounts: a, defaults: defaults)
    }

    /// A Google account's music can be on another of its profiles: that one's library is synced from then on.
    func testAnotherProfileOfTheAccountIsUsedAndStays() async throws {
        let a = accounts(), sync = try sync(a)
        await a.connect(.youtubeMusic, with: "Rawn")
        XCTAssertEqual(a.account(.youtubeMusic), "rawn")
        sync.start()
        await sync.finish()
        XCTAssertEqual(sync.playlists.map(\.ref), ["liked", "Rawn"])
        await sync.pick(sync.playlists.map(\.id), true)
        await sync.finish()

        let found = await a.profiles(of: .youtubeMusic), brand = try XCTUnwrap(found?.last)
        a.use(brand.identity, named: brand.name, of: .youtubeMusic)
        sync.startAfterChoosing()
        await sync.finish()
        XCTAssertEqual(sync.playlists.map(\.ref), ["liked", "Rawn as 1234567890123456"])
        XCTAssertEqual(sync.picked, [], "what was picked from the account's own profile isn't kept from this one")
        XCTAssertEqual(a.state(.youtubeMusic), .connected(AccountProfile(id: "1234567890123456", name: "Brand")))
        XCTAssertEqual(a.account(.youtubeMusic), "1234567890123456")
        // After a restart, and after signing in again.
        let b = accounts()
        XCTAssertEqual(b.name(.youtubeMusic), "Brand")
        XCTAssertEqual((b.client(.youtubeMusic) as? PretendAccount)?.secret, "Rawn as 1234567890123456")
        await b.connect(.youtubeMusic, with: "rawn")
        XCTAssertEqual((b.client(.youtubeMusic) as? PretendAccount)?.secret, "rawn as 1234567890123456")
        XCTAssertEqual(b.identity(.youtubeMusic), brand.identity)

        a.use(nil, named: nil, of: .youtubeMusic)
        sync.startAfterChoosing()
        await sync.finish()
        XCTAssertEqual(sync.playlists.map(\.ref), ["liked", "Rawn"])
        XCTAssertEqual(sync.picked.count, 2, "as it was left")
    }

    func testWhatIsHereBelongsToTheAccountThatIsConnected() async throws {
        let a = accounts(), sync = try sync(a)
        await a.connect(.spotify, with: "Rawn")
        sync.start()
        await sync.finish()
        a.disconnect(.spotify)
        XCTAssertNil(a.account(.spotify))
        await a.connect(.spotify, with: "Someone")
        sync.start()
        await sync.finish()
        XCTAssertEqual(sync.playlists.map(\.ref), ["liked", "Someone"])
    }

    /// A sync can find out what is wrong with a sign-in: that is said when the page that shows the accounts is opened.
    func testWhatWentWrongBeforeIsSaidOnThePage() async throws {
        let a = accounts(), scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let sync = SyncModel(folder: .temporaryDirectory.appending(path: UUID().uuidString), accounts: a)
        await a.connect(.spotify, with: "dead")
        let title = try XCTUnwrap(a.problem?.title), window = UIWindow(windowScene: scene)
        let scrobbling = Scrobbling(.init(keys: nil, send: { _ in throw URLError(.notConnectedToInternet) }, path: URL.temporaryDirectory.appending(path: "\(UUID().uuidString).db").path(percentEncoded: false)),
                                    store: store, isFresh: false)
        let library = Library(folder: .temporaryDirectory.appending(path: UUID().uuidString))
        let pages = Pages(library: library, catalog: .youTube { _ in throw URLError(.notConnectedToInternet) }, links: StashLinks { _ in throw URLError(.notConnectedToInternet) }) { false }
        let hearts = HeartsElsewhere(path: library.folder.appending(path: "library.db").path(percentEncoded: false), defaults: try XCTUnwrap(UserDefaults(suiteName: "accounts-tests")), taker: { _ in nil })
        window.rootViewController = UIHostingController(rootView: AccountsPage().stashTheme().environment(a).environment(sync).environment(scrobbling).environment(pages).environment(hearts))
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        func said() -> String? { (window.rootViewController?.presentedViewController as? UIAlertController)?.title }
        for _ in 0..<200 where said() == nil { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(said(), title)
    }

    func testAFreshInstallStartsSignedOut() async {
        await accounts().connect(.spotify, with: "Rawn")
        let a = accounts(isFresh: true)
        XCTAssertEqual(a.state(.spotify), .signedOut)
        XCTAssertTrue(store.saved.isEmpty)
        // That is over once it has been done.
        await a.connect(.spotify, with: "Rawn")
        a.open()
        XCTAssertEqual(a.state(.spotify), .connected(profile("Rawn")))
        XCTAssertFalse(store.saved.isEmpty)
    }

    func testSignInsThatCantBeReadYetAreReadLater() async {
        await accounts().connect(.spotify, with: "Rawn")
        store.broken = true
        let a = accounts()
        XCTAssertEqual(a.state(.spotify), .signedOut)
        a.open()
        XCTAssertEqual(a.state(.spotify), .signedOut)
        store.broken = false
        a.open()
        XCTAssertEqual(a.state(.spotify), .connected(profile("Rawn")))
        XCTAssertEqual(a.state(.youtubeMusic), .signedOut)
    }

    func testTheRealKeychain() throws {
        let keychain = Keychain(service: "app.stashfm.ios.tests")
        defer { try? keychain.remove("a") }
        try keychain.save(Data("one".utf8), as: "a")
        try keychain.save(Data("two".utf8), as: "a")
        XCTAssertEqual(try keychain.read("a"), Data("two".utf8))
        XCTAssertNil(try keychain.read("b"))
        try keychain.remove("a")
        try keychain.remove("a")
        XCTAssertNil(try keychain.read("a"))
    }

    func testOnlyASignedInSessionsCookiesAreTaken() throws {
        func cookie(_ name: String, _ value: String, _ domain: String) throws -> HTTPCookie {
            try XCTUnwrap(HTTPCookie(properties: [.name: name, .value: value, .domain: domain, .path: "/"]))
        }
        let spotify = try cookie("sp_dc", "abc", ".spotify.com")
        XCTAssertEqual(Service.spotify.secret(in: [spotify]), "abc")
        XCTAssertEqual(Service.spotify.secret(in: [try cookie("sp_dc", "abc", "spotify.com")]), "abc")
        XCTAssertNil(Service.spotify.secret(in: [try cookie("sp_dc", "abc", ".notspotify.com")]))
        XCTAssertNil(Service.spotify.secret(in: [try cookie("sp_dc", "abc", "notspotify.com")]))
        XCTAssertNil(Service.spotify.secret(in: [try cookie("sp_t", "abc", ".spotify.com")]))

        let id = try cookie("SAPISID", "s", ".youtube.com"), login = try cookie("LOGIN_INFO", "l", ".youtube.com")
        XCTAssertNil(Service.youtubeMusic.secret(in: [id]))
        let all = [id, login, try cookie("SAPISID", "google", ".google.com"), spotify]
        XCTAssertEqual(Service.youtubeMusic.secret(in: all), "SAPISID=s; LOGIN_INFO=l")
    }
}
