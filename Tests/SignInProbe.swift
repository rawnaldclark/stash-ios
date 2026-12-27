import WebKit
import XCTest
@testable import Stash

/// Test branch only: the page as it was before the fix, which went by iOS's word alone. This test is meant to fail on it.
@MainActor
final class SignInProbe: XCTestCase {
    private final class Old: NSObject, WKHTTPCookieStoreObserver {
        var heard = 0, handed: [String] = []
        func cookiesDidChange(in store: WKHTTPCookieStore) {
            heard += 1
            store.getAllCookies { if let secret = Service.spotify.secret(in: $0) { self.handed.append(secret) } }
        }
    }

    func testTheOldWay() async throws {
        let old = Old(), config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let web = WKWebView(frame: .zero, configuration: config)
        config.websiteDataStore.httpCookieStore.add(old)
        web.loadHTMLString("<p id=p>Sign in", baseURL: Service.spotify.signInURL)
        for cookie in ["sp_t=t", "sp_dc=abc"] {
            try await Task.sleep(for: .seconds(4))
            web.evaluateJavaScript("document.cookie = '\(cookie); domain=.spotify.com; path=/; max-age=9999; secure'") { _, error in print("TESTPROBE left \(cookie.prefix(5)): \(error == nil)") }
        }
        try await Task.sleep(for: .seconds(8))
        print("TESTPROBE the old way: iOS spoke \(old.heard) times, handed over \(old.handed.count) times")
        web.configuration.websiteDataStore.httpCookieStore.getAllCookies { print("TESTPROBE it holds \($0.map { "\($0.name)@\($0.domain)" })") }
        try await Task.sleep(for: .seconds(3))
    }
}
