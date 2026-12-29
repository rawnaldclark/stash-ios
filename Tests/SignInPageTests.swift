import Network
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

    /// Puts [web] on the screen until the test ends. WebKit puts its processes to sleep while no page can be seen, and has then left a question about
    /// cookies unanswered for more than a minute.
    private func show(_ web: WKWebView) throws {
        let window = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.windows.first }.first)
        web.frame = window.bounds
        window.addSubview(web)
        addTeardownBlock { @MainActor in web.removeFromSuperview() }
    }

    /// What the page hands over while a page of [service]'s leaves [cookies], one after another. Only the last completes the sign-in.
    private func signIn(to service: Service, leaving cookies: [String]) async throws -> [String] {
        var handed: [String] = []
        let page = SignInWeb(service: service, loading: .constant(false), done: { handed.append($0) }), coordinator = page.makeCoordinator(), web = page.web(for: coordinator)
        try show(web)
        defer { SignInWeb.dismantleUIView(web, coordinator: coordinator) }
        let began = Date.now
        func note(_ what: String) { print("TESTPROBE \(service.name) \(String(format: "%.1f", Date.now.timeIntervalSince(began))) s: \(what)") }
        coordinator.start(web) { note("last session gone"); web.loadHTMLString("<p id=p>Sign in", baseURL: service.signInURL) }
        try await wait(for: "the page") { try await web.evaluateJavaScript("!!document.getElementById('p')") as? Bool == true }
        note("page there")
        for cookie in cookies {
            try await Task.sleep(for: .seconds(2))
            XCTAssertEqual(handed, [], "Nobody is signed in yet")
            _ = try await web.evaluateJavaScript("document.cookie = '\(cookie); path=/; max-age=9999; secure'")
        }
        try await wait(30, for: "the sign-in to be noticed") { !handed.isEmpty }
        note("noticed")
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

    // MARK: What Spotify's page keeps

    private func cookie(_ name: String, _ value: String = "v", at domain: String, path: String = "/") -> HTTPCookie {
        HTTPCookie(properties: [.name: name, .value: value, .domain: domain, .path: path, .secure: "TRUE", .expires: Date.now.addingTimeInterval(9999)])!
    }

    private func names(in store: WKWebsiteDataStore) async -> Set<String> { Set(await store.httpCookieStore.allCookies().map(\.name)) }

    /// The last session is gone before the page opens, or its cookie would pass for a new sign-in; this one is gone as soon as Stash has it.
    func testSpotifysSessionIsForgottenBeforeAndAfterASignIn() async throws {
        let jar = SpotifyBrowser.store.httpCookieStore
        for c in [cookie("sp_dc", "last time's", at: ".spotify.com"), cookie("SID", at: ".google.com"), cookie("_GRECAPTCHA", at: "www.google.com", path: "/recaptcha")] { await jar.setCookie(c); print("TESTPROBE set \(c.name)") }
        let handed = try await signIn(to: .spotify, leaving: ["sp_key=k; domain=.spotify.com", "sp_dc=abc; domain=.spotify.com"])
        XCTAssertEqual(handed, ["abc"])
        let left = await names(in: SpotifyBrowser.store)
        XCTAssertEqual(left, ["_GRECAPTCHA"])
    }

    /// Closing the page without signing in leaves no more behind than signing in does.
    func testSpotifysSessionIsForgottenWhenThePageCloses() async throws {
        let page = SignInWeb(service: .spotify, loading: .constant(false), done: { _ in }), coordinator = page.makeCoordinator(), web = page.web(for: coordinator)
        try show(web)
        coordinator.start(web) { web.loadHTMLString("<p id=p>Sign in", baseURL: page.service.signInURL) }
        try await wait(for: "the page") { try await web.evaluateJavaScript("!!document.getElementById('p')") as? Bool == true }
        _ = try await web.evaluateJavaScript("document.cookie = 'sp_t=t; domain=.spotify.com; path=/; max-age=9999; secure'")
        try await wait(for: "the cookie") { await self.names(in: SpotifyBrowser.store).contains("sp_t") }
        SignInWeb.dismantleUIView(web, coordinator: coordinator)
        try await wait(for: "the session to go") { await !self.names(in: SpotifyBrowser.store).contains("sp_t") }
    }

    /// Two sites on this Mac: a sign-in page, and in it a frame of the other's that leaves a cookie, as Google's bot check has on Spotify's.
    private func signInPageWithACheck() async throws -> (address: URL, close: () -> Void) {
        let listener = try NWListener(using: .tcp, on: .any)
        listener.newConnectionHandler = { [weak listener] line in
            line.start(queue: .main)
            line.receive(minimumIncompleteLength: 1, maximumLength: 9999) { asked, _, _, _ in
                let check = String(decoding: asked ?? Data(), as: UTF8.self).hasPrefix("GET /check")
                let page = check ? "<p>Checking" : "<p id=p>Sign in<iframe src='http://localhost:\(listener?.port?.rawValue ?? 0)/check' onload='document.title = 1'></iframe>"
                let head = ["HTTP/1.1 200 OK", "Content-Type: text/html", "Content-Length: \(page.utf8.count)", "Connection: close"] + (check ? ["Set-Cookie: _GRECAPTCHA=mark; Path=/; Max-Age=9999"] : [])
                line.send(content: Data((head.joined(separator: "\r\n") + "\r\n\r\n" + page).utf8), completion: .contentProcessed { _ in line.cancel() })
            }
        }
        listener.start(queue: .main)
        try await wait(for: "the server") { (listener.port?.rawValue ?? 0) != 0 }
        return (URL(string: "http://127.0.0.1:\(listener.port!.rawValue)/")!, { listener.cancel() })
    }

    /// The names of the cookies there once [service]'s page has shown such a check.
    private func cookies(afterACheckOn service: Service) async throws -> Set<String> {
        let site = try await signInPageWithACheck()
        defer { site.close() }
        let page = SignInWeb(service: service, loading: .constant(false), done: { _ in }), coordinator = page.makeCoordinator(), web = page.web(for: coordinator)
        // The web view asks its coordinator about every page, without keeping it: no page opens once that's gone.
        defer { withExtendedLifetime(coordinator) {} }
        try show(web)
        web.load(URLRequest(url: site.address))
        try await wait(for: "the check") { try await web.evaluateJavaScript("document.title") as? String == "1" }
        return await names(in: web.configuration.websiteDataStore)
    }

    func testSpotifysPageLetsTheBotCheckLeaveItsMark() async throws {
        for c in await SpotifyBrowser.store.httpCookieStore.allCookies() { await SpotifyBrowser.store.httpCookieStore.deleteCookie(c) }
        let there = try await cookies(afterACheckOn: .spotify)
        XCTAssertEqual(there, ["_GRECAPTCHA"])
        await SpotifyBrowser.forgetSession()
        let left = await names(in: SpotifyBrowser.store)
        XCTAssertEqual(left, ["_GRECAPTCHA"])
    }

    /// Test branch only: how long each kind of tidying up takes, with the page open and after it closed.
    func testHowLongTidyingTakes() async throws {
        func time(_ what: String, _ work: () async -> Void) async {
            let began = Date.now
            await work()
            print("TESTPROBE took \(String(format: "%.2f", Date.now.timeIntervalSince(began))) s: \(what)")
        }
        for open in [true, false] {
            let site = try await signInPageWithACheck(), store = WKWebsiteDataStore(forIdentifier: UUID())
            let config = WKWebViewConfiguration()
            config.websiteDataStore = store
            var web: WKWebView? = WKWebView(frame: .zero, configuration: config)
            web?.load(URLRequest(url: site.address))
            try await wait(for: "the check") { try await web?.evaluateJavaScript("document.title") as? String == "1" }
            if !open { web = nil }
            let how = open ? "open" : "closed"
            await time("\(how): cookies") { _ = await self.names(in: store) }
            await time("\(how): local storage's sites") { _ = await store.dataRecords(ofTypes: [WKWebsiteDataTypeLocalStorage]) }
            for kind in [WKWebsiteDataTypeSessionStorage, WKWebsiteDataTypeIndexedDBDatabases, WKWebsiteDataTypeServiceWorkerRegistrations, WKWebsiteDataTypeFileSystem, WKWebsiteDataTypeFetchCache, WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache, WKWebsiteDataTypeLocalStorage] {
                await time("\(how): \(kind)") { await store.removeData(ofTypes: [kind], modifiedSince: .distantPast) }
            }
            await time("\(how): cookies again") { _ = await self.names(in: store) }
            site.close()
            withExtendedLifetime(web) {}
        }
    }

    /// Test branch only: which of the switches does it.
    func testWhichSwitchLetsItIn() async throws {
        for (tracking, accept) in [(false, false), (true, false), (false, true), (true, true)] {
            let site = try await signInPageWithACheck(), store = WKWebsiteDataStore(forIdentifier: UUID()), jar = store.httpCookieStore
            if tracking { store.setValue(false, forKey: "resourceLoadStatisticsEnabled") }
            if accept {
                let setter = NSSelectorFromString("_setCookieAcceptPolicy:completionHandler:"), code = class_getMethodImplementation(type(of: jar), setter)!
                typealias Accept = @convention(c) (AnyObject, Selector, UInt, @escaping @convention(block) () -> Void) -> Void
                unsafeBitCast(code, to: Accept.self)(jar, setter, HTTPCookie.AcceptPolicy.always.rawValue) {}
            }
            let config = WKWebViewConfiguration()
            config.websiteDataStore = store
            let web = WKWebView(frame: .zero, configuration: config)
            web.load(URLRequest(url: site.address))
            for _ in 0..<150 {
                if try await web.evaluateJavaScript("document.title") as? String == "1" { break }
                try await Task.sleep(for: .milliseconds(100))
            }
            let there = await names(in: store), title = try await web.evaluateJavaScript("document.title + ' ' + location.href.length") as? String ?? "?"
            print("TESTPROBE tracking protection off \(tracking), every cookie \(accept): \(there.sorted()), page \(title)")
            site.close()
        }
    }

    /// Only Spotify's page needs that: elsewhere iOS goes on keeping other sites' cookies out.
    func testYouTubesPageKeepsOtherSitesOut() async throws {
        let there = try await cookies(afterACheckOn: .youtubeMusic)
        XCTAssertEqual(there, [])
    }

    func testOnlyTheBotChecksOwnMarksAreKept() async throws {
        let store = WKWebsiteDataStore(forIdentifier: UUID())
        for c in [cookie("_GRECAPTCHA", at: "www.google.com", path: "/recaptcha"), cookie("__Host-device_id", at: "accounts.spotify.com"), cookie("sp_dc", at: ".spotify.com"), cookie("sp_t", at: ".spotify.com"), cookie("SID", at: ".google.com"), cookie("c_user", at: ".facebook.com")] {
            await store.httpCookieStore.setCookie(c)
        }
        let config = WKWebViewConfiguration()
        config.websiteDataStore = store
        let web = WKWebView(frame: .zero, configuration: config)
        /// What [site]'s own storage holds, after [script].
        func at(_ site: String, _ script: String = "0") async throws -> String {
            web.loadHTMLString("<p id=\(site)>Page", baseURL: URL(string: "https://www.\(site).com/"))
            try await wait(for: site) { try await web.evaluateJavaScript("!!document.getElementById('\(site)')") as? Bool == true }
            return try await web.evaluateJavaScript("\(script); localStorage.getItem('mark') || 'nothing'") as? String ?? ""
        }
        for site in ["spotify", "facebook"] {
            let written = try await at(site, "localStorage.setItem('mark', 'here')")
            XCTAssertEqual(written, "here")
        }
        await SpotifyBrowser.forgetSession(in: store)
        await SpotifyBrowser.tidy(store)
        let left = await names(in: store), spotify = try await at("spotify"), facebook = try await at("facebook")
        XCTAssertEqual(left, ["_GRECAPTCHA", "__Host-device_id"])
        XCTAssertEqual(spotify, "here")
        XCTAssertEqual(facebook, "nothing")
    }

    /// Nothing of YouTube's is kept, not even in the jar that Spotify's page has.
    func testYouTubesPageStartsWithNothing() async throws {
        let page = SignInWeb(service: .youtubeMusic, loading: .constant(false), done: { _ in }), web = page.web(for: page.makeCoordinator())
        XCTAssertFalse(web.configuration.websiteDataStore.isPersistent)
        let there = await names(in: web.configuration.websiteDataStore)
        XCTAssertEqual(there, [])
    }
}
