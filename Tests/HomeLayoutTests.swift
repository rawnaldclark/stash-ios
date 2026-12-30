import StashKit
import XCTest
@testable import Stash

/// Edit Home: what the listener arranges is there again after a restart.
@MainActor
final class HomeLayoutTests: XCTestCase {
    private var defaults: UserDefaults!
    private let suite = "home-layout-tests"

    override func setUp() async throws {
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
    }
    override func tearDown() async throws { defaults.removePersistentDomain(forName: suite) }

    func testItOpensAsOnAndroid() {
        let layout = HomeLayout(defaults: defaults)
        XCTAssertEqual(layout.shown, HomeSection.allCases.filter { $0 != .community }, "Community is off until it is turned on")
        XCTAssertEqual(layout.summary, "8 of 9 sections shown")
        XCTAssertTrue(layout.showsLiked)
        XCTAssertEqual(layout.rotation, .daily)
        XCTAssertFalse(layout.unplayedFirst)
        XCTAssertEqual(layout.firstTab, .home)
    }

    func testAnArrangementStays() {
        let layout = HomeLayout(defaults: defaults)
        layout.move(IndexSet(integer: 6), to: 0)
        XCTAssertEqual(layout.order.first, .radios)
        layout.move(.radios, up: true)
        XCTAssertEqual(layout.order.first, .radios, "it is at the top already")
        layout.move(.radios, up: false)
        XCTAssertEqual(Array(layout.order.prefix(3)), [.discover, .radios, .yourListening])
        layout.move(.community, up: false)
        XCTAssertEqual(layout.order.last, .community)
        layout.setShown(.discover, false)
        layout.showsLiked = false
        layout.rotation = .off
        layout.unplayedFirst = true
        layout.firstTab = .search
        layout.setCards([3, 1])

        let again = HomeLayout(defaults: defaults)
        XCTAssertEqual(again.order, layout.order)
        XCTAssertEqual(again.shown.first, .radios)
        XCTAssertEqual(again.summary, "7 of 9 sections shown")
        XCTAssertFalse(again.showsLiked)
        XCTAssertEqual(again.rotation, .off)
        XCTAssertTrue(again.unplayedFirst)
        XCTAssertEqual(again.firstTab, .search)
        XCTAssertEqual(again.cards, [3, 1])
        again.setShown(.discover, true)
        XCTAssertEqual(again.shown.first, .discover, "it kept its place")
        layout.read()
        XCTAssertEqual(layout.shown, again.shown)
    }

    func testCommunityIsTurnedOn() {
        let layout = HomeLayout(defaults: defaults)
        var told: [Bool] = []
        layout.onCommunity = { told.append($0) }
        XCTAssertTrue(layout.isCommunityUnasked)
        layout.setShown(.community, true)
        XCTAssertEqual(Array(layout.shown.prefix(3)), [.discover, .community, .yourListening])
        layout.move(.community, up: false)
        layout.setShown(.community, false)
        XCTAssertFalse(layout.shown.contains(.community))
        XCTAssertFalse(layout.isCommunityUnasked)
        // Its place is only given to it once.
        let again = HomeLayout(defaults: defaults)
        XCTAssertFalse(again.hasCommunity)
        again.setShown(.community, true)
        XCTAssertEqual(Array(again.shown.prefix(3)), [.discover, .yourListening, .community])
        XCTAssertEqual(told, [true, false])
    }

    func testNotNowIsAnAnswer() {
        let layout = HomeLayout(defaults: defaults)
        layout.leaveCommunity()
        XCTAssertFalse(HomeLayout(defaults: defaults).isCommunityUnasked)
        XCTAssertFalse(layout.hasCommunity)
    }

    func testATabItCannotOpenOnIsHome() {
        defaults.set("settings", forKey: "firstTab")
        defaults.set(5, forKey: "mixRotation")
        let layout = HomeLayout(defaults: defaults)
        XCTAssertEqual(layout.firstTab, .home)
        XCTAssertEqual(layout.rotation, .daily)
    }
}
