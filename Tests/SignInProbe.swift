import WebKit
import XCTest
@testable import Stash

/// Test branch only: whether iOS says that cookies changed, and what it then holds. Prints names and places, never values.
@MainActor
final class SignInProbe: XCTestCase {
    private final class Ear: NSObject, WKHTTPCookieStoreObserver, WKNavigationDelegate {
        var heard = 0, pages: [String] = []
        func cookiesDidChange(in store: WKHTTPCookieStore) { heard += 1 }
        func webView(_ web: WKWebView, didFinish: WKNavigation!) { pages.append(web.url?.host() ?? "-") }
        @objc(webView:didReceiveAuthenticationChallenge:completionHandler:)
        func webView(_ web: WKWebView, didReceive challenge: URLAuthenticationChallenge, completionHandler: @escaping @MainActor (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
            if challenge.protectionSpace.serverTrust != nil, takesAll { return completionHandler(.useCredential, URLCredential(trust: challenge.protectionSpace.serverTrust!)) }
            completionHandler(.performDefaultHandling, nil)
        }
        var takesAll = false
    }

    private func look(_ label: String, _ session: WKWebsiteDataStore, _ address: String, takesAll: Bool, press: Bool) async throws {
        let ear = Ear()
        ear.takesAll = takesAll
        let config = WKWebViewConfiguration()
        config.websiteDataStore = session
        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = ear
        config.websiteDataStore.httpCookieStore.add(ear)
        web.load(URLRequest(url: URL(string: address)!))
        var asked = 0, answered = 0, last: [HTTPCookie] = []
        for second in 0..<14 {
            try await Task.sleep(for: .seconds(1))
            if press, second == 6 { web.evaluateJavaScript("document.getElementById('in').click()") { _, error in print("TESTPROBE pressed \(error == nil)") } }
            asked += 1
            web.configuration.websiteDataStore.httpCookieStore.getAllCookies { answered += 1; last = $0 }
            if second % 3 == 0 || second == 13 {
                print("TESTPROBE \(label) \(second)s heard \(ear.heard), asked \(asked) answered \(answered), pages \(ear.pages), at \(web.url?.host() ?? "-") loading \(web.isLoading), cookies: " + last.map { "\($0.name)@\($0.domain)\($0.path)\($0.isHTTPOnly ? " H" : "")\($0.isSecure ? " S" : "")" }.sorted().joined(separator: ", "))
            }
        }
        config.websiteDataStore.httpCookieStore.remove(ear)
    }

    func testPretend() async throws {
        let sites = try PretendWeb { asked in
            switch asked {
            case "GET accounts.spotify.com/login":
                return .page("<button id=in onclick=\"fetch('/login/password', { method: 'POST' }).then(() => location = '/status')\">Log in</button>", [("Set-Cookie", "sp_t=t; Domain=spotify.com; Path=/; Secure; SameSite=None")])
            case "POST accounts.spotify.com/login/password": return .page("", [("Set-Cookie", "sp_dc=abc; Domain=spotify.com; Path=/; Max-Age=31536000; Secure; HttpOnly; SameSite=None")])
            case "GET accounts.spotify.com/status": return .to("https://open.spotify.com/", [("Set-Cookie", "late=1; Domain=spotify.com; Path=/; Secure; HttpOnly")])
            case "GET open.spotify.com/": return .page("Player")
            default: return nil
            }
        }
        defer { sites.stop() }
        try await look("pretend", sites.session(), "https://accounts.spotify.com/login", takesAll: true, press: true)
    }

    func testRealPages() async throws {
        try await look("spotify", .nonPersistent(), "https://accounts.spotify.com/login", takesAll: false, press: false)
        try await look("youtube", .nonPersistent(), "https://m.youtube.com/", takesAll: false, press: false)
        try await look("spotify, kept", .default(), "https://accounts.spotify.com/login", takesAll: false, press: false)
    }
}
