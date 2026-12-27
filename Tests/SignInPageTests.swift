import WebKit
import XCTest
@testable import Stash

/// The sign-in page's web view, in the simulator. Whether iOS then leaves the YouTube app shut can only be seen on a phone that has it.
@MainActor
final class SignInPageTests: XCTestCase {
    /// The page's own answers, passed on and written down.
    private final class Answers: NSObject, WKNavigationDelegate, WKUIDelegate {
        let page: SignInWeb.Coordinator
        var given: [String: [Int]] = [:]
        init(_ page: SignInWeb.Coordinator) { self.page = page }

        func webView(_ web: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            let asked: (any WKNavigationDelegate) = page, address = action.request.url?.absoluteString ?? ""
            let answers: Void? = asked.webView?(web, decidePolicyFor: action) { answer in
                self.given[address, default: []].append(answer.rawValue)
                decisionHandler(answer)
            }
            if answers == nil { XCTFail("the page doesn't answer"); decisionHandler(.allow) }
        }

        func webView(_ web: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            page.webView(web, createWebViewWith: configuration, for: action, windowFeatures: windowFeatures)
        }
    }

    private let page = SignInWeb(service: .youtubeMusic, loading: .constant(false), done: { _ in }).makeCoordinator()

    /// The first page of all waits until the simulator has started WebKit's own processes, which has taken a busy Mac more than twenty seconds.
    private func wait(_ seconds: Double = 90, for what: String, _ met: () async throws -> Bool) async throws {
        let end = Date().addingTimeInterval(seconds)
        while !(try await met()) {
            guard Date() < end else { return XCTFail("Waited \(Int(seconds)) s for: \(what)") }
            try await Task.sleep(for: .milliseconds(100))
        }
    }

    /// Without the number, iOS may give a page's next address to an app that has claimed it, and the page stays where it was.
    func testNoPageIsOfferedToAnApp() async throws {
        let config = WKWebViewConfiguration()
        config.preferences.javaScriptCanOpenWindowsAutomatically = true
        let web = WKWebView(frame: .zero, configuration: config), answers = Answers(page)
        web.navigationDelegate = answers
        web.uiDelegate = answers
        web.loadHTMLString("<a id=here href='https://here.invalid/'>1</a><a id=window target=_blank href='https://window.invalid/'>2</a><p id=p>Before you continue", baseURL: nil)
        try await wait(for: "the page") { try await web.evaluateJavaScript("!!document.getElementById('p')") as? Bool == true }
        _ = try await web.evaluateJavaScript("document.getElementById('window').click()")
        try await wait(for: "the window's page") { (answers.given["https://window.invalid/"] ?? []).count == 2 }
        web.loadHTMLString("<a id=here href='https://here.invalid/'>1</a>", baseURL: nil)
        try await wait(for: "the page again") { try await web.evaluateJavaScript("!!document.getElementById('here')") as? Bool == true }
        _ = try await web.evaluateJavaScript("document.getElementById('here').click()")
        try await wait(for: "the next page") { answers.given["https://here.invalid/"] != nil }
        // WebKit's _WKNavigationActionPolicyAllowWithoutTryingAppLink.
        XCTAssertEqual(Set(answers.given.values.joined()), [3], "\(answers.given)")
    }

    func testAnAddressThatOpensAnAppLeavesThePageAlone() async throws {
        let web = WKWebView(frame: .zero), page = page
        web.navigationDelegate = page
        web.loadHTMLString("<p id=p>Before you continue", baseURL: nil)
        try await wait(for: "the page") { try await web.evaluateJavaScript("!!document.getElementById('p')") as? Bool == true }
        _ = try await web.evaluateJavaScript("location.href = 'youtube://m.youtube.com/'; 1")
        try await Task.sleep(for: .seconds(2))
        let text = try await web.evaluateJavaScript("document.body.innerText") as? String
        XCTAssertEqual(text, "Before you continue")
    }

    // MARK: Noticing that the user is signed in

    /// The page itself, but for taking the pretend sites' certificate.
    private final class Trusting: SignInWeb.Coordinator {
        @objc(webView:didReceiveAuthenticationChallenge:completionHandler:)
        func webView(_ web: WKWebView, didReceive challenge: URLAuthenticationChallenge, completionHandler: @escaping @MainActor (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
            completionHandler(.useCredential, challenge.protectionSpace.serverTrust.map { URLCredential(trust: $0) })
        }
    }

    /// Opens a service's sign-in page on pretend sites and presses their button. What the page hands over.
    private func signIn(to service: Service, on sites: PretendWeb) async throws -> [String] {
        var handed: [String] = []
        let page = SignInWeb(service: service, loading: .constant(false), done: { handed.append($0) }), coordinator = Trusting(page)
        let web = page.web(for: coordinator, in: sites.session())
        defer {
            SignInWeb.dismantleUIView(web, coordinator: coordinator)
            sites.stop()
        }
        try await wait(for: "the sign-in button") { try await web.evaluateJavaScript("!!document.getElementById('in')") as? Bool == true }
        try await Task.sleep(for: .seconds(2))
        XCTAssertEqual(handed, [], "Nobody is signed in yet")
        _ = try await web.evaluateJavaScript("document.getElementById('in').click()")
        try await wait(20, for: "the sign-in to be noticed") { !handed.isEmpty }
        // Once, although the session is still there on the pages that follow.
        try await Task.sleep(for: .seconds(3))
        return handed
    }

    /// As Spotify does it: the page sends the password by itself, the answer brings the cookie, and another page follows.
    func testSpotifysSignInIsNoticed() async throws {
        let sites = try PretendWeb { asked in
            switch asked {
            case "GET accounts.spotify.com/login":
                return .page("<button id=in onclick=\"fetch('/login/password', { method: 'POST' }).then(() => location = '/status')\">Log in</button>", [("Set-Cookie", "sp_t=t; Domain=spotify.com; Path=/; Secure; SameSite=None")])
            case "POST accounts.spotify.com/login/password":
                return .page("", [("Set-Cookie", "sp_dc=abc; Domain=spotify.com; Path=/; Max-Age=31536000; Secure; HttpOnly; SameSite=None")])
            case "GET accounts.spotify.com/status": return .page("Open web player")
            default: return nil
            }
        }
        let handed = try await signIn(to: .spotify, on: sites)
        XCTAssertEqual(handed, ["abc"])
    }

    /// As Google does it: one address after another, each leaving a cookie on its way back to YouTube.
    func testYouTubesSignInIsNoticed() async throws {
        let sites = try PretendWeb { asked in
            func cookie(_ name: String, _ domain: String) -> (String, String) { ("Set-Cookie", "\(name)=\(name.count); Domain=.\(domain); Path=/; Max-Age=31536000; Secure; HttpOnly; SameSite=None") }
            switch asked {
            case "GET m.youtube.com/": return .page("<button id=in onclick=\"location = 'https://accounts.google.com/signin'\">Sign in</button>", [("Set-Cookie", "PREF=p; Domain=.youtube.com; Path=/; Secure")])
            case "GET accounts.google.com/signin": return .to("https://accounts.youtube.com/accounts/SetSID", [cookie("SAPISID", "google.com"), cookie("SID", "google.com")])
            case "GET accounts.youtube.com/accounts/SetSID": return .to("https://m.youtube.com/signin", [cookie("SAPISID", "youtube.com"), cookie("SID", "youtube.com")])
            case "GET m.youtube.com/signin": return .to("https://m.youtube.com/", [cookie("LOGIN_INFO", "youtube.com")])
            default: return nil
            }
        }
        let handed = try await signIn(to: .youtubeMusic, on: sites)
        XCTAssertEqual(handed.map { Set($0.components(separatedBy: "; ")) }, [["PREF=p", "SAPISID=7", "SID=3", "LOGIN_INFO=10"]])
    }
}
