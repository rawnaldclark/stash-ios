import StashKit
import WebKit
import XCTest
@testable import Stash

/// The quick check of Stash's Tidal, on a made-up page in the app's own web view.
@MainActor
final class TidalCheckTests: XCTestCase {
    private let page = URL(string: "https://check.invalid/register")!

    private actor Source {
        var isPassed = false
        private(set) var tokens: [String] = []
        private var problem: StashPass.Problem?
        func fail(_ problem: StashPass.Problem?) { self.problem = problem }
        func register(_ token: String) throws {
            tokens.append(token)
            if let problem { throw problem }
            isPassed = true
        }
    }

    private func settings(_ source: Source) throws -> DownloadSettings {
        let page = page, defaults = try XCTUnwrap(UserDefaults(suiteName: "check-tests"))
        return DownloadSettings(source: Lossless(find: { _ in nil }, sound: { _, _ in throw TidalProblem.miss }, pieces: { _ in "" }, allowance: { _ in nil },
                                                 checkPage: { await source.isPassed ? nil : page }, register: { try await source.register($0) }), defaults: defaults)
    }

    func testTheCardStaysUntilTheCheckGaveAPass() async throws {
        let source = Source(), settings = try settings(source)
        XCTAssertNil(settings.checkPage)
        await settings.lookForCheck()
        XCTAssertEqual(settings.checkPage, page)
        await source.fail(.tooManyToday)
        await settings.pass("one")
        XCTAssertEqual(settings.checkProblem, "Too many phones were added from this network today. Try again tomorrow.")
        XCTAssertEqual(settings.checkPage, page)
        await source.fail(nil)
        await settings.pass("two")
        XCTAssertNil(settings.checkProblem)
        XCTAssertNil(settings.checkPage)
        XCTAssertFalse(settings.isChecking)
        await settings.lookForCheck()
        XCTAssertNil(settings.checkPage)
        let tokens = await source.tokens
        XCTAssertEqual(tokens, ["one", "two"])
    }

    func testTheSolvedCheckIsTakenOnceAndItsPageNeverLoads() async throws {
        var solved: [String] = []
        let coordinator = TidalCheckWeb(page: page, isLoading: .constant(false), hasFailed: .constant(false), solved: { solved.append($0) }).makeCoordinator()
        let web = WKWebView(frame: .zero)
        web.navigationDelegate = coordinator
        web.loadHTMLString("<p id=p>One moment", baseURL: page)
        try await wait(for: "the page") { try await web.evaluateJavaScript("!!document.getElementById('p')") as? Bool == true }
        // Another page isn't gone to.
        _ = try await web.evaluateJavaScript("location.href = 'https://elsewhere.invalid/'; 1")
        try await Task.sleep(for: .seconds(1))
        for _ in 0..<2 {
            _ = try await web.evaluateJavaScript("location.href = '/register/done#turnstile=0.AbC_d%2Be'; 1")
            try await wait(for: "the check") { !solved.isEmpty }
        }
        try await Task.sleep(for: .seconds(1))
        XCTAssertEqual(solved, ["0.AbC_d+e"])
        let text = try await web.evaluateJavaScript("document.body.innerText") as? String
        XCTAssertEqual(text, "One moment")
    }

    func testThePageLeadsNowhereElse() throws {
        let coordinator = TidalCheckWeb(page: page, isLoading: .constant(false), hasFailed: .constant(false), solved: { _ in XCTFail("nothing is solved") }).makeCoordinator()
        func allows(_ address: String, whole: Bool = true) -> Bool { coordinator.allows(URL(string: address), isWholePage: whole) }
        XCTAssertTrue(allows("https://check.invalid/register"))
        XCTAssertTrue(allows("https://check.invalid/register#again"))
        for address in ["https://check.invalid/", "https://check.invalid/register?x=1", "https://elsewhere.invalid/register", "about:blank", "youtube://x"] { XCTAssertFalse(allows(address), address) }
        // The challenge's own frame.
        XCTAssertTrue(allows("https://challenges.invalid/frame", whole: false))
        XCTAssertFalse(allows("youtube://x", whole: false))
        // A hand-back with nothing in it.
        XCTAssertFalse(allows("https://check.invalid/register/done"))
    }

    private func wait(_ seconds: Double = 90, for what: String, _ met: () async throws -> Bool) async throws {
        let end = Date().addingTimeInterval(seconds)
        while !(try await met()) {
            guard Date() < end else { return XCTFail("Waited \(Int(seconds)) s for: \(what)") }
            try await Task.sleep(for: .milliseconds(100))
        }
    }
}
