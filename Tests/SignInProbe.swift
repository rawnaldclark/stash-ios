import WebKit
import XCTest
@testable import Stash

/// Test branch only: what a sign-in page hears and holds. Prints names and places, never values.
@MainActor
final class SignInProbe: XCTestCase {
    private final class Ear: NSObject, WKHTTPCookieStoreObserver, WKNavigationDelegate {
        var heard = 0, pages: [String] = [], takesAll = false
        func cookiesDidChange(in store: WKHTTPCookieStore) { heard += 1 }
        func webView(_ web: WKWebView, didFinish: WKNavigation!) { pages.append(web.url?.host() ?? "-") }
        func webView(_ web: WKWebView, didFail: WKNavigation!, withError error: Error) { print("TESTPROBE failed: \(error)") }
        func webView(_ web: WKWebView, didFailProvisionalNavigation: WKNavigation!, withError error: Error) { print("TESTPROBE failed early: \(error as NSError)") }
        @objc(webView:didReceiveAuthenticationChallenge:completionHandler:)
        func webView(_ web: WKWebView, didReceive challenge: URLAuthenticationChallenge, completionHandler: @escaping @MainActor (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
            if takesAll { print("TESTPROBE asked for \(challenge.protectionSpace.authenticationMethod) by \(challenge.protectionSpace.host)") }
            if let trust = challenge.protectionSpace.serverTrust, takesAll { return completionHandler(.useCredential, URLCredential(trust: trust)) }
            completionHandler(.performDefaultHandling, nil)
        }
    }

    /// As the app made it before the fix: nothing keeps the configuration.
    private func old(_ ear: Ear, _ address: String, _ session: WKWebsiteDataStore? = nil) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = session ?? .nonPersistent()
        config.applicationNameForUserAgent = "Version/18.6 Mobile/15E148 Safari/604.1"
        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = ear
        config.websiteDataStore.httpCookieStore.add(ear)
        web.load(URLRequest(url: URL(string: address)!))
        return web
    }

    private func look(_ label: String, _ web: WKWebView, _ ear: Ear, _ script: String, asks: Bool = true) async throws {
        var asked = 0, answered = 0, last: [HTTPCookie] = []
        for second in 0..<12 {
            try await Task.sleep(for: .seconds(1))
            if second == 6 { web.evaluateJavaScript(script) { _, error in print("TESTPROBE \(label) script: \(error.map { "\($0 as NSError)" } ?? "ran")") } }
            if asks || second == 11 {
                asked += 1
                web.configuration.websiteDataStore.httpCookieStore.getAllCookies { answered += 1; last = $0 }
                try await Task.sleep(for: .milliseconds(200))
            }
            if [2, 5, 8, 11].contains(second) {
                print("TESTPROBE \(label) \(second)s heard \(ear.heard), asked \(asked) answered \(answered), pages \(ear.pages), cookies: " + last.map { "\($0.name)@\($0.domain)\($0.path)\($0.isHTTPOnly ? " H" : "")\($0.isSecure ? " S" : "")" }.sorted().joined(separator: ", "))
            }
        }
    }

    private let more = "document.cookie = 'late=1; domain=.spotify.com; path=/; secure; max-age=9999'; 1"

    func testANothingKept() async throws {
        let ear = Ear()
        try await look("nothing kept", old(ear, "https://accounts.spotify.com/login"), ear, more)
    }

    func testBNothingKeptNorAsked() async throws {
        let ear = Ear()
        try await look("nothing kept nor asked", old(ear, "https://accounts.spotify.com/login"), ear, more, asks: false)
    }

    func testCStoreKept() async throws {
        let ear = Ear(), session = WKWebsiteDataStore.nonPersistent()
        try await look("store kept", old(ear, "https://accounts.spotify.com/login", session), ear, more)
        withExtendedLifetime(session) {}
    }

    func testDPretend() async throws {
        let sites = try PretendWeb { asked in
            print("TESTPROBE site asked: \(asked)")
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
        let ear = Ear()
        ear.takesAll = true
        try await look("pretend", old(ear, "https://accounts.spotify.com/login", sites.session()), ear, "document.getElementById('in').click()")
    }
}
