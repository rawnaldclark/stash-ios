import StashKit
import SwiftUI
import WebKit

/// A service's own sign-in page. Once it has signed the user in, hands the session's cookies over, once.
struct SignInPage: View {
    let service: Service
    let done: (String) -> Void
    let cancel: () -> Void
    @Environment(\.palette) private var palette
    @State private var loading = true
    @State private var pasting = false
    @State private var pasted = ""

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Text("Sign in to \(service.name)").stashFont(.titleSmall).lineLimit(1).padding(.horizontal, 72)
                HStack {
                    Button("Cancel", action: cancel)
                    Spacer()
                }
                .stashFont(.body)
                .padding(.horizontal, 16)
            }
            .frame(minHeight: 52)
            .background(Color(palette.surface))
            SignInWeb(service: service, loading: $loading, done: done)
                .overlay(alignment: .top) { if loading { ProgressView().padding(24) } }
            // Spotify's bot check stops some phones: the way round it is always in sight. YouTube's page hides its sign-in.
            HStack {
                Text(service == .spotify ? "Sign-in blocked or not working?" : "Tap You, then Sign in.")
                    .stashFont(.bodySmall)
                    .foregroundStyle(Color(palette.textSecondary))
                Spacer()
                Button("Paste cookie instead") { pasting = true }.stashFont(.body).frame(minHeight: 44)
            }
            .padding(.horizontal, 16)
            .background(Color(palette.surface))
        }
        .background(Color(palette.surface).ignoresSafeArea())
        .alert("Connect \(service.name)", isPresented: $pasting) {
            SecureField(service == .spotify ? "sp_dc cookie" : "Cookie", text: $pasted)
            Button("Cancel", role: .cancel) { pasted = "" }
            Button("Connect") { if !pasted.isEmpty { done(pasted) } }
        } message: {
            Text(service == .spotify
                ? "Log into Spotify in a real browser and paste your sp_dc cookie. This works even when in-app sign-in is blocked by Spotify's bot check."
                : "Paste your YouTube Music cookies to connect.")
        }
    }
}

extension Service {
    var signInURL: URL {
        // YouTube's own page: its Sign in button gets through where Google's sign-in address is often refused.
        URL(string: self == .spotify ? "https://accounts.spotify.com/login" : "https://m.youtube.com/")!
    }

    /// What Stash keeps from a browser session, or nil while nobody is signed in.
    func secret(in cookies: [HTTPCookie]) -> String? {
        let host = self == .spotify ? "open.spotify.com" : "music.youtube.com"
        let sent = cookies.filter { c in
            // A domain comes with a dot before it or without.
            let domain = c.domain.hasPrefix(".") ? String(c.domain.dropFirst()) : c.domain
            return !c.value.isEmpty && c.path == "/" && (host == domain || host.hasSuffix("." + domain))
        }
        func has(_ name: String) -> Bool { sent.contains { $0.name == name } }
        switch self {
        case .spotify: return sent.first { $0.name == "sp_dc" }?.value
        case .youtubeMusic:
            guard has("SAPISID") || has("__Secure-3PAPISID"), has("LOGIN_INFO") else { return nil }
            return sent.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
        }
    }
}

/// What Spotify's sign-in page keeps on this phone between sign-ins. Never anybody's session: only what tells Spotify's bot check that a browser
/// was here before. That check runs unseen beside the page and marks a browser that comes with nothing at all down as a bot, again and again. Android
/// keeps the same, in the jar that all its web pages share. This one is the Spotify page's own.
@MainActor
enum SpotifyBrowser {
    static let store = {
        let store = WKWebsiteDataStore(forIdentifier: UUID(uuidString: "5B0A2C1E-7D43-4E0F-9C55-53706F746966")!)
        letTheCheckIn(to: store)
        return store
    }()

    /// Lets Google's bot check leave its cookie, as Android's page does. iOS keeps the cookies of other sites out of a page, and has no official way
    /// for an app to say otherwise: these two switches are WebKit's own. A later iOS may drop them, and the page then works as it would without.
    static func letTheCheckIn(to store: WKWebsiteDataStore) {
        if store.responds(to: NSSelectorFromString("_setResourceLoadStatisticsEnabled:")) { store.setValue(false, forKey: "resourceLoadStatisticsEnabled") }
        let jar = store.httpCookieStore, accept = NSSelectorFromString("_setCookieAcceptPolicy:completionHandler:")
        guard jar.responds(to: accept), let code = class_getMethodImplementation(type(of: jar), accept) else { return }
        typealias Accept = @convention(c) (AnyObject, Selector, UInt, @escaping @convention(block) () -> Void) -> Void
        unsafeBitCast(code, to: Accept.self)(jar, accept, HTTPCookie.AcceptPolicy.always.rawValue) {
            // One iOS answered this with a jar that took nothing at all, and nobody could have signed in.
            jar.getCookiePolicy { if $0 == .disallow { jar.setCookiePolicy(.allow) } }
        }
    }

    /// Google's mark for its bot check, and Spotify's own for this device. Every other cookie goes, so a Google, Facebook or Apple sign-in made
    /// on the way to Spotify goes too.
    static func keeps(_ cookie: HTTPCookie) -> Bool {
        cookie.name.hasPrefix("_GRECAPTCHA") || cookie.name == "__Host-device_id"
    }

    /// Whether what the pages of [site] wrote in their own local storage stays: the bot check does that at each of these.
    static func keeps(site: String) -> Bool {
        ["spotify.com", "google.com", "recaptcha.net"].contains(site)
    }

    /// Ends the session: nobody is signed in on Spotify's page any more, nor at the services it can sign in with.
    static func forgetSession(in store: WKWebsiteDataStore = store) async {
        for cookie in await store.httpCookieStore.allCookies() where !keeps(cookie) { await store.httpCookieStore.deleteCookie(cookie) }
    }

    /// Removes what else the pages left. A sign-in doesn't wait for this: it takes a while, and nobody is signed in by it.
    static func tidy(_ store: WKWebsiteDataStore = store) async {
        // By name, not all there are: those include Screen Time's own history of pages, which isn't kept here and can take iOS minutes to look for.
        let rest: Set = [WKWebsiteDataTypeSessionStorage, WKWebsiteDataTypeIndexedDBDatabases, WKWebsiteDataTypeServiceWorkerRegistrations, WKWebsiteDataTypeFileSystem,
                         WKWebsiteDataTypeFetchCache, WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache]
        await store.removeData(ofTypes: rest, modifiedSince: .distantPast)
        let written: Set = [WKWebsiteDataTypeLocalStorage]
        await store.removeData(ofTypes: written, for: store.dataRecords(ofTypes: written).filter { !keeps(site: $0.displayName) })
    }
}

/// The web view. YouTube's session lives in memory only. Spotify's is forgotten before a sign-in and right after it (see SpotifyBrowser).
/// So every sign-in starts signed out, and no session is left behind on the phone.
struct SignInWeb: UIViewRepresentable {
    let service: Service
    @Binding var loading: Bool
    let done: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> WKWebView {
        let web = web(for: context.coordinator)
        context.coordinator.start(web) { web.load(URLRequest(url: service.signInURL)) }
        return web
    }

    func web(for coordinator: Coordinator) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = service == .spotify ? SpotifyBrowser.store : .nonPersistent()
        // As Safari on this phone names itself: both services turn away what looks like an app's web view.
        let version = UIDevice.current.systemVersion.split(separator: ".").prefix(2).joined(separator: ".")
        config.applicationNameForUserAgent = "Version/\(version) Mobile/15E148 Safari/604.1"
        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = coordinator
        web.uiDelegate = coordinator
        web.allowsBackForwardNavigationGestures = true
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {}

    static func dismantleUIView(_ web: WKWebView, coordinator: Coordinator) {
        coordinator.finish()
        web.stopLoading()
        coordinator.forget()
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKHTTPCookieStoreObserver {
        /// Test build only: how often iOS said that cookies changed, which is all the page went by before.
        private var told = 0
        func cookiesDidChange(in store: WKHTTPCookieStore) { told += 1 }
        private let page: SignInWeb
        private var watching: Task<Void, Never>?
        private var finished = false
        /// What the log was told last.
        private var noted = ""
        init(_ page: SignInWeb) { self.page = page }

        /// Shows the page with [load] and watches it. Not before the last session is gone, or it would pass for a new one.
        func start(_ web: WKWebView, load: @escaping () -> Void) {
            Task {
                if page.service == .spotify { await SpotifyBrowser.forgetSession() }
                guard !finished else { return }
                watch(web)
                load()
            }
        }

        /// Looks every second whether the user is signed in, until the page closes. iOS also says when cookies change, but keeps quiet about many that come
        /// after the first page's own: going by its word alone, the page stayed open for people whom both services had signed in.
        private func watch(_ web: WKWebView) {
            let cookies = web.configuration.websiteDataStore.httpCookieStore
            cookies.add(self)
            watching = Task { [weak self, weak web] in
                while !Task.isCancelled {
                    cookies.getAllCookies { self?.look(in: $0, at: web?.url?.host() ?? "no page") }
                    try? await Task.sleep(for: .seconds(1))
                }
            }
        }

        private func look(in cookies: [HTTPCookie], at host: String) {
            guard !finished else { return }
            // Which of the wanted ones are there and for which pages, never what they say.
            let wanted = cookies.filter { ["sp_dc", "SAPISID", "__Secure-3PAPISID", "LOGIN_INFO"].contains($0.name) }.map { ", \($0.name) for \($0.domain)\($0.path)" }.sorted().joined()
            note("\(host), \(cookies.count) cookies, told \(told) times\(wanted)")
            guard let secret = page.service.secret(in: cookies) else { return }
            note("signed in")
            finish()
            forget()
            page.done(secret)
        }

        private func note(_ what: String) {
            if what != noted { Journal.shared.note("accounts", "\(page.service.name)'s sign-in page: \(what)") }
            noted = what
        }

        func finish() {
            finished = true
            watching?.cancel()
        }

        /// Stash has what it needs by now, or the user gave up: the page's own copy of the session goes.
        func forget() {
            guard page.service == .spotify else { return }
            Task {
                await SpotifyBrowser.forgetSession()
                await SpotifyBrowser.tidy()
            }
        }

        /// Keeps the sign-in on this page. An address the YouTube app has claimed would open in that app otherwise, as the ones YouTube goes
        /// on to after its cookie question and after Google's password do.
        func webView(_ web: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            decisionHandler(Self.policy(for: action.request.url))
        }

        static func policy(for address: URL?) -> WKNavigationActionPolicy {
            // Any other kind opens an app, not a page.
            guard ["http", "https", "about", "blob", "data"].contains(address?.scheme?.lowercased() ?? "") else { return .cancel }
            // WebKit's "allow without trying app link": the SDK has no name for it.
            return WKNavigationActionPolicy(rawValue: WKNavigationActionPolicy.allow.rawValue + 2) ?? .allow
        }

        func webView(_ web: WKWebView, didStartProvisionalNavigation: WKNavigation!) { page.loading = true }
        func webView(_ web: WKWebView, didFinish: WKNavigation!) { page.loading = false }
        func webView(_ web: WKWebView, didFail: WKNavigation!, withError: Error) { page.loading = false }
        func webView(_ web: WKWebView, didFailProvisionalNavigation: WKNavigation!, withError error: Error) {
            page.loading = false
            // A page replaced by the next one isn't a failure.
            guard let code = (error as? URLError)?.code, code != .cancelled, !finished else { return }
            web.loadHTMLString("<meta name=viewport content='width=device-width'><p style='font:17px -apple-system;text-align:center;margin:30vh 24px'>This page couldn't be loaded. Check your connection and try again.</p>", baseURL: nil)
        }

        /// "Continue with Google" opens a window of its own: shown here instead.
        func webView(_ web: WKWebView, createWebViewWith: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            web.load(action.request)
            return nil
        }
    }
}
