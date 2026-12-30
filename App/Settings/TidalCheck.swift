import StashKit
import SwiftUI
import WebKit

/// Android's TidalCheckCard: shown while this phone should pass the quick check of Stash's Tidal, with why the last try gave nothing.
struct TidalCheckCard: View {
    @Environment(DownloadSettings.self) private var settings
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album
    @State private var page: Page?

    private struct Page: Identifiable {
        let url: URL
        var id: URL { url }
    }

    var body: some View {
        if let url = settings.checkPage {
            VStack(alignment: .leading, spacing: 0) {
                Text("One quick check").stashFont(.titleSmall).accessibilityAddTraits(.isHeader)
                Text("Stash's Tidal will soon need each phone to pass a quick check. Do it now so Tidal keeps working. It takes a few seconds and is only asked once.")
                    .stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary)).padding(.top, 4)
                if let problem = settings.checkProblem { Text(problem).stashFont(.bodySmall).foregroundStyle(Color(Palette.error)).padding(.top, 8) }
                Button { page = Page(url: url) } label: {
                    Text(settings.isChecking ? "Checking…" : "Check")
                        .stashFont(.bodyStrong)
                        .foregroundStyle(settings.isChecking ? Color(palette.textSecondary) : album.ink)
                        .frame(minWidth: 44, minHeight: 44, alignment: .trailing)
                        .contentShape(Rectangle())
                }
                .buttonStyle(Pressed())
                .disabled(settings.isChecking)
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassCard()
            .padding(.top, 8)
            .fullScreenCover(item: $page) { shown in
                TidalCheckPage(page: shown.url, solved: { token in
                    page = nil
                    Task { await settings.pass(token) }
                }, cancel: { page = nil })
                .stashTheme()
            }
        }
    }
}

/// The check itself, on the page of Stash's own server (Android's TidalCheckScreen). The listener solves it; Stash only takes what the page hands back.
struct TidalCheckPage: View {
    let page: URL
    let solved: (String) -> Void
    let cancel: () -> Void
    @Environment(\.palette) private var palette
    @State private var isLoading = true
    @State private var hasFailed = false

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Text("Quick check").stashFont(.titleSmall).lineLimit(1).padding(.horizontal, 72).accessibilityAddTraits(.isHeader)
                HStack {
                    Button("Cancel", action: cancel).frame(minHeight: 44)
                    Spacer()
                }
                .stashFont(.body)
                .padding(.horizontal, 16)
            }
            .frame(minHeight: 52)
            if hasFailed {
                Text("The check couldn't be loaded. Check your connection and try again.")
                    .stashFont(.body).foregroundStyle(Color(Palette.error)).padding(.horizontal, 16).padding(.vertical, 12)
            }
            TidalCheckWeb(page: page, isLoading: $isLoading, hasFailed: $hasFailed, solved: solved)
                .overlay(alignment: .top) { if isLoading, !hasFailed { ProgressView().padding(24) } }
        }
        .background(Color(palette.surface).ignoresSafeArea())
    }
}

/// The page in a web view that forgets everything when it closes. It may lead nowhere but to its own hand-back, which is never loaded.
struct TidalCheckWeb: UIViewRepresentable {
    let page: URL
    @Binding var isLoading: Bool
    @Binding var hasFailed: Bool
    let solved: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = context.coordinator
        web.isOpaque = false
        web.backgroundColor = .clear
        web.load(URLRequest(url: page, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30))
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {}
    static func dismantleUIView(_ web: WKWebView, coordinator: Coordinator) { web.stopLoading() }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        private let web: TidalCheckWeb
        private var isSolved = false
        init(_ web: TidalCheckWeb) { self.web = web }

        /// Whether the page may go on to [address], in the page itself or in a frame of it. The hand-back is taken here, once.
        func allows(_ address: URL?, isWholePage: Bool) -> Bool {
            guard let address else { return false }
            if StashPass.isHandBack(address, from: web.page) {
                if !isSolved, let token = StashPass.solved(in: address, from: web.page) {
                    isSolved = true
                    web.solved(token)
                }
                return false
            }
            // The challenge's own frame loads what it needs.
            guard isWholePage else { return ["https", "about", "blob", "data"].contains(address.scheme?.lowercased() ?? "") }
            return address.absoluteString.prefix { $0 != "#" } == web.page.absoluteString[...]
        }

        func webView(_ view: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            decisionHandler(allows(action.request.url, isWholePage: action.targetFrame?.isMainFrame ?? true) ? .allow : .cancel)
        }

        /// An error of the page itself (a 503, once the check is off) is as dead as one that never loaded.
        func webView(_ view: WKWebView, decidePolicyFor answer: WKNavigationResponse, decisionHandler: @escaping @MainActor (WKNavigationResponsePolicy) -> Void) {
            let isDead = answer.isForMainFrame && (answer.response as? HTTPURLResponse).map { $0.statusCode >= 400 } == true
            if isDead { fail() }
            decisionHandler(isDead ? .cancel : .allow)
        }

        func webView(_ view: WKWebView, didStartProvisionalNavigation: WKNavigation!) { web.isLoading = true }
        func webView(_ view: WKWebView, didFinish: WKNavigation!) { web.isLoading = false }
        func webView(_ view: WKWebView, didFail: WKNavigation!, withError error: Error) { web.isLoading = false }
        func webView(_ view: WKWebView, didFailProvisionalNavigation: WKNavigation!, withError error: Error) {
            // Refused above, or replaced by the next page: not a failure.
            if error is URLError, (error as? URLError)?.code != .cancelled { fail() } else { web.isLoading = false }
        }

        private func fail() {
            web.isLoading = false
            if !isSolved { web.hasFailed = true }
        }
    }
}
