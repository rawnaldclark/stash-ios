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
    private func wait(for what: String, _ met: () async throws -> Bool) async throws {
        let end = Date().addingTimeInterval(90)
        while !(try await met()) {
            guard Date() < end else { return XCTFail("Waited 90 s for: \(what)") }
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
}
