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

    /// What the page hands over while a page of [service]'s leaves [cookies], one after another. Only the last completes the sign-in.
    private func signIn(to service: Service, leaving cookies: [String]) async throws -> [String] {
        var handed: [String] = []
        let page = SignInWeb(service: service, loading: .constant(false), done: { handed.append($0) }), coordinator = page.makeCoordinator(), web = page.web(for: coordinator)
        defer { SignInWeb.dismantleUIView(web, coordinator: coordinator) }
        web.loadHTMLString("<p id=p>Sign in", baseURL: service.signInURL)
        try await wait(for: "the page") { try await web.evaluateJavaScript("!!document.getElementById('p')") as? Bool == true }
        for cookie in cookies {
            try await Task.sleep(for: .seconds(2))
            XCTAssertEqual(handed, [], "Nobody is signed in yet")
            _ = try await web.evaluateJavaScript("document.cookie = '\(cookie); path=/; max-age=9999; secure'")
        }
        try await wait(30, for: "the sign-in to be noticed") { !handed.isEmpty }
        // Once, although the session is still there.
        try await Task.sleep(for: .seconds(3))
        return handed
    }

    func testSpotifysSignInIsNoticed() async throws {
        let handed = try await signIn(to: .spotify, leaving: ["sp_t=t; domain=.spotify.com", "sp_dc=abc; domain=.spotify.com"])
        XCTAssertEqual(handed, ["abc"])
    }

    func testYouTubesSignInIsNoticed() async throws {
        let handed = try await signIn(to: .youtubeMusic, leaving: ["PREF=p; domain=.youtube.com", "SAPISID=s; domain=.youtube.com", "LOGIN_INFO=l; domain=.youtube.com"])
        XCTAssertEqual(handed.map { Set($0.components(separatedBy: "; ")) }, [["PREF=p", "SAPISID=s", "LOGIN_INFO=l"]])
    }
}
