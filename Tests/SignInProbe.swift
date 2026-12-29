import WebKit
import XCTest
@testable import Stash

/// Test branch only: what Google's bot check thinks of the sign-in page's web view, set up in several ways, on Google's own demo page, and what Spotify's page leaves in each.
/// Prints scores, names and places, never values.
@MainActor
final class SignInProbe: XCTestCase {
    private func open(_ address: String, _ session: WKWebsiteDataStore, sized: Bool = true) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = session
        let version = UIDevice.current.systemVersion.split(separator: ".").prefix(2).joined(separator: ".")
        config.applicationNameForUserAgent = "Version/\(version) Mobile/15E148 Safari/604.1"
        let window = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
        let web = WKWebView(frame: sized ? window?.bounds ?? .zero : .zero, configuration: config)
        web.load(URLRequest(url: URL(string: address)!))
        window?.addSubview(web)
        web.frame = window?.bounds ?? .zero
        return web
    }

    private func ask(_ web: WKWebView, _ script: String) async -> String {
        await withCheckedContinuation { done in web.evaluateJavaScript(script) { answer, error in done.resume(returning: answer.map { "\($0)" } ?? "error \((error as NSError?)?.code ?? 0)") } }
    }

    private func visit(_ label: String, _ session: WKWebsiteDataStore, sized: Bool = true) async throws {
        let demo = open("https://recaptcha-demo.appspot.com/recaptcha-v3-request-scores.php", session, sized: sized)
        var score = "none"
        for _ in 0..<20 {
            try await Task.sleep(for: .milliseconds(700))
            score = await ask(demo, "((document.body.innerText.match(/\"score\":\\s*[0-9.]+/) || document.body.innerText.match(/error-codes[^\\]]*/) || ['none'])[0])")
            if score.contains("score") || score.contains("error-codes") { break }
        }
        demo.removeFromSuperview()
        let spotify = open("https://accounts.spotify.com/login", session, sized: sized)
        try await Task.sleep(for: .seconds(6))
        let page = await ask(spotify, "[typeof grecaptcha, innerWidth + 'x' + innerHeight, document.visibilityState, Array.from(document.scripts).map(s => s.src).filter(s => /captcha/.test(s)).map(s => new URL(s).host + new URL(s).pathname).join(' '), Array.from(document.querySelectorAll('iframe')).map(f => { try { return new URL(f.src).host + new URL(f.src).pathname } catch (e) { return '-' } }).join(' '), Object.keys(localStorage).join(' ')].join(' | ')")
        let cookies = await session.httpCookieStore.allCookies()
        print("TESTPROBE \(label): \(score)")
        print("TESTPROBE \(label): Spotify's page \(page)")
        print("TESTPROBE \(label): cookies " + cookies.map { "\($0.name)@\($0.domain)" }.sorted().joined(separator: ", "))
        spotify.removeFromSuperview()
    }

    private func kept(_ id: UInt8) async -> WKWebsiteDataStore {
        let store = WKWebsiteDataStore(forIdentifier: UUID(uuid: (1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, id)))
        await store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
        return store
    }

    private func letIn(_ store: WKWebsiteDataStore) {
        let setter = Selector(("_setResourceLoadStatisticsEnabled:"))
        print("TESTPROBE can switch it: \(store.responds(to: setter)), was \(store.value(forKey: "resourceLoadStatisticsEnabled") ?? "?")")
        store.setValue(false, forKey: "resourceLoadStatisticsEnabled")
        print("TESTPROBE now \(store.value(forKey: "resourceLoadStatisticsEnabled") ?? "?")")
    }

    func testAToday() async throws {
        try await visit("A today", .nonPersistent(), sized: false)
        try await visit("B in memory, sized", .nonPersistent())
    }

    func testBKept() async throws {
        let store = await kept(1)
        try await visit("C kept, first", store)
        try await visit("C kept, second", store)
    }

    func testCThirdParties() async throws {
        let store = await kept(2)
        letIn(store)
        try await visit("D kept, third parties, first", store)
        try await visit("D kept, third parties, second", store)
        let policy = await kept(3)
        letIn(policy)
        await policy.httpCookieStore.setCookiePolicy(.allow)
        try await visit("E kept, all cookies, first", policy)
        try await visit("E kept, all cookies, second", policy)
    }
}
