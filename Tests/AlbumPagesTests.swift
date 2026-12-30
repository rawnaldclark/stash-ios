@testable import Stash
import StashKit
import XCTest

/// The pages of the album that plays. Where they are found is StashKit's.
@MainActor
final class AlbumPagesTests: XCTestCase {
    private let suite = "album-pages-tests"
    private var defaults: UserDefaults!
    /// How often each album was looked for, and which pictures were loaded.
    private var looked: [String] = [], loaded: [String] = []

    override func setUp() async throws {
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
    }
    override func tearDown() async throws { defaults.removePersistentDomain(forName: suite) }

    private func song(_ n: Int64, _ album: String) -> Track { Track(id: n, title: "Song \(n)", artist: "Marlow Vane", album: album, durationMs: 200_000, fileName: "") }
    private func pages(inside: Int = 2) -> AlbumPages {
        let picture = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).image { _ in }
        return AlbumPages(finder: .init(known: { _ in nil }, find: { [self] album, early in
            looked.append(album.key)
            if album.key.hasSuffix("bare") { return AlbumBack(back: nil, inside: []) }
            await early(AlbumBack(back: "back", inside: []))
            return AlbumBack(back: "back", inside: (0..<inside).map { "inside \($0)" })
        }), defaults: defaults) { [self] url in
            loaded.append(url)
            // One page of it doesn't come.
            return url == "inside 0" ? nil : picture
        }
    }
    private func until(_ what: String, _ isSo: () -> Bool) async throws {
        for _ in 0..<120 where !isSo() { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(isSo(), what)
    }

    func testFindingAndTurning() async throws {
        let pages = pages()
        XCTAssertTrue(pages.cycles, "on at first, as on Android")
        pages.follow(song(1, "Switchboard"), isOnScreen: false, next: { nil }, isSaving: { false })
        pages.turnOver()
        XCTAssertFalse(pages.isTurned, "there is nothing to turn to")
        pages.follow(song(1, "Switchboard"), isOnScreen: true, next: { [self] in song(3, "Bare") }, isSaving: { false })
        XCTAssertEqual(looked, [], "a skip through the queue looks nothing up")
        try await until("its pages") { pages.count == 4 && looked.count == 2 }
        XCTAssertEqual(looked.map { $0.components(separatedBy: "\u{1F}").last }, ["switchboard", "bare"], "and the next song's album")

        pages.turnOver()
        XCTAssertTrue(pages.isTurned)
        // Another song of the album keeps it as it is.
        pages.follow(song(2, "Switchboard"), isOnScreen: true, next: { nil }, isSaving: { false })
        XCTAssertTrue(pages.isTurned)
        pages.turnOver()
        XCTAssertFalse(pages.isTurned)
        XCTAssertEqual((0...3).map(pages.words), ["Album art", "Back cover", "Inside page 1 of 2", "Inside page 2 of 2"])
        pages.follow(song(3, "Bare"), isOnScreen: true, next: { nil }, isSaving: { false })
        XCTAssertEqual(pages.count, 1)
        XCTAssertNil(pages.back)
    }

    func testDataSaverWaits() async throws {
        let pages = pages()
        pages.follow(song(1, "Switchboard"), isOnScreen: true, next: { nil }, isSaving: { true })
        try await Task.sleep(for: .milliseconds(2300))
        XCTAssertEqual(looked, [])
    }

    func testFullArtsPages() async throws {
        let pages = pages(inside: 1)
        pages.follow(song(1, "Switchboard"), isOnScreen: true, next: { nil }, isSaving: { false })
        try await until("its pages") { pages.count == 3 }
        pages.come(to: 1)
        XCTAssertEqual(pages.page, 1)
        // A swipe back, and the song's own turns go on from there.
        pages.turn(-1, from: 1)
        XCTAssertEqual(pages.page, 0)
        pages.come(to: 2)
        XCTAssertEqual(pages.page, 1)
        pages.turn(-1, from: 2)
        pages.turn(-1, from: 2)
        XCTAssertEqual(pages.page, 2, "round to the last one")
        // From a page that shows by itself a tap turns to the front.
        pages.turnOver()
        XCTAssertEqual(pages.page, 0)
        XCTAssertEqual(pages.opensOn, 1)
        try await until("the front") { !pages.isTurned }

        pages.cycles = false
        XCTAssertFalse(AlbumPages(finder: nil, defaults: defaults).cycles)
    }
}
