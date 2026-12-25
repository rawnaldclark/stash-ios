import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import StashKit

/// A Google account's YouTube profiles, and acting as one (Android's YouTubeProfilesTest and InnerTubeClientBrandAccountTest).
final class ServiceProfileTests: XCTestCase {
    private static let brand = "112233445566778899001"

    private static let menu = """
    {"actions":[{"getMultiPageMenuAction":{"menu":{"multiPageMenuRenderer":{"sections":[{"accountSectionListRenderer":{"contents":[{"accountItemSectionRenderer":{"contents":[
      {"accountItem":{"accountName":{"runs":[{"text":"Sam Lee"}]},"channelHandle":{"runs":[{"text":"@samlee"}]},
        "accountPhoto":{"thumbnails":[{"url":"https://yt3/s48"},{"url":"https://yt3/s88"}]},"isSelected":true,
        "serviceEndpoint":{"selectActiveIdentityEndpoint":{"supportedTokens":[{"accountStateToken":{"hasChannel":true}},
          {"accountSigninToken":{"signinUrl":"https://accounts.google.com/ServiceLogin?authuser=0&continue=x"}}]}}}},
      {"accountItem":{"accountName":{"runs":[{"text":"Sam's Music"}]},"accountByline":{"simpleText":"412 subscribers"},"isSelected":false,
        "serviceEndpoint":{"selectActiveIdentityEndpoint":{"supportedTokens":[{"pageIdToken":{"pageId":"\(brand)"}},
          {"accountSigninToken":{"signinUrl":"https://accounts.google.com/ServiceLogin?passive=1&authuser=2&pageid=\(brand)"}}]}}}}
    ]}}]}}]}}}}]}
    """

    private func client(_ body: String) -> (YouTubeMusicClient, FakeWeb) {
        let web = FakeWeb { _, _ in (200, body, [:]) }
        return (YouTubeMusicClient(cookies: YouTubeCookies("SAPISID=a")!, send: web.send, retryAfter: []), web)
    }

    func testTheAccountsOwnProfileAndItsBrandAccount() async throws {
        let (youTube, _) = client(Self.menu)
        let found = try await youTube.profiles()
        XCTAssertEqual(found, [
            ServiceProfile(name: "Sam Lee", handle: "@samlee", photo: "https://yt3/s88", isSelected: true),
            ServiceProfile(name: "Sam's Music", handle: "412 subscribers", identity: ProfileIdentity(page: Self.brand, owner: 2)),
        ])
        let who = try await youTube.profile()
        XCTAssertEqual(who, AccountProfile(id: "@samlee", name: "Sam Lee"))
    }

    func testTheOtherShapeARepeatedProfileAndNothingAtAll() async throws {
        let item = """
        {"accountItemRenderer":{"accountName":{"simpleText":"Work"},"serviceEndpoint":{"selectActiveIdentityEndpoint":{"supportedTokens":[
          {"pageIdToken":{"pageId":"\(Self.brand)"}},{"accountSigninToken":{"signinUrl":"/signin?action_handle_signin=true&authuser=1"}}]}}}}
        """
        var found = try await client("{\"data\":[\(item),\(item),{\"accountItem\":{\"isSelected\":true}}]}").0.profiles()
        XCTAssertEqual(found, [ServiceProfile(name: "Work", identity: ProfileIdentity(page: Self.brand, owner: 1))])
        found = try await client("{\"responseContext\":{}}").0.profiles()
        XCTAssertEqual(found, [])
    }

    func testRequestsAreMadeAsThePickedProfile() async throws {
        let (own, web) = client("{}")
        let brand = own.acting(as: ProfileIdentity(page: Self.brand, owner: 2))
        for service in [own, brand] as [any MusicService] {
            _ = try? await service.playlists()
            _ = try? await service.profile()
        }
        let pages = web.requests.map { $0.value(forHTTPHeaderField: "X-Goog-PageId") }, owners = web.requests.map { $0.value(forHTTPHeaderField: "X-Goog-AuthUser") }
        XCTAssertEqual(pages, [nil, nil, Self.brand, nil], "who the profiles are is asked as the account itself")
        XCTAssertEqual(owners, ["0", "0", "2", "0"])
        let users = web.requests.map { JSON($0.httpBody!)?["context"]?["user"]?["onBehalfOfUser"]?.text }
        XCTAssertEqual(users, [nil, nil, Self.brand, nil])
    }

    func testATypedId() {
        XCTAssertEqual(ProfileIdentity(typed: " \(Self.brand)\n"), ProfileIdentity(page: Self.brand))
        for bad in ["", "123", "11223344556677889900a", String(repeating: "1", count: 26), "١١٢٢٣٣٤٤٥٥٦٦٧٧٨٨٩٩٠٠١"] { XCTAssertNil(ProfileIdentity(typed: bad), bad) }
    }
}

final class AppUpdateTests: XCTestCase {
    private func source(_ version: String, _ build: String, _ file: String = "https://github.com/rawnaldclark/stash-ios/releases/download/v0.2.0-beta.2/Stash.ipa") -> Data {
        Data("{\"apps\":[{\"versions\":[{\"version\":\"\(version)\",\"buildVersion\":\"\(build)\",\"localizedDescription\":\"Streams.\",\"downloadURL\":\"\(file)\",\"size\":3723419}]}]}".utf8)
    }

    func testTheNewestBuildAndItsPage() throws {
        let update = try XCTUnwrap(AppUpdate(source: source("0.2.0", "140")))
        XCTAssertEqual(update.page.absoluteString, "https://github.com/rawnaldclark/stash-ios/releases/tag/v0.2.0-beta.2")
        XCTAssertEqual(update.notes, "Streams.")
        XCTAssertEqual(update.size, 3_723_419)
        for (version, build, isNewer) in [("0.1.0", 130, true), ("0.2.0", 139, true), ("0.2.0", 140, false), ("0.10.0", 1, false), ("0.1.9", 999, true)] {
            XCTAssertEqual(update.isNewer(than: version, build: build), isNewer, version)
        }
    }

    func testAnythingElseIsNoUpdate() {
        XCTAssertNil(AppUpdate(source: Data("404: Not Found".utf8)))
        XCTAssertNil(AppUpdate(source: source("0.2.0", "x")))
        XCTAssertNil(AppUpdate(source: source("0.2.0", "140", "https://example.com/releases/download/v1/Stash.ipa")), "only Stash's own page is opened")
    }
}
