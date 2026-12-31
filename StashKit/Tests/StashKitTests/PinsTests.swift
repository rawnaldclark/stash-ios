import XCTest
@testable import StashKit

/// Favorite mixes, pinned playlists and what stands on Home: from Android's MixRailTest.
final class PinsTests: XCTestCase {
    private let day = Date(timeIntervalSince1970: 1_798_000_000)
    private func mix(_ id: Int64, first: TimeInterval? = nil, off: Bool = false, pinned: Bool = false) -> Playlist {
        Playlist(id: id, service: "spotify", ref: "\(id)", name: "Mix \(id)", kind: .mix, addedAt: day.addingTimeInterval(Double(id)), isPinned: pinned,
                 firstSince: first.map(day.addingTimeInterval), isOffHome: off)
    }

    func testAFavoriteLeadsItsRailWhoeversTurnItIs() {
        let mixes = (1...20).map { mix($0, first: $0 == 7 ? 20 : $0 == 15 ? 10 : nil, off: $0 == 3) }
        for rotation in MixRotation.allCases {
            for unplayed in [false, true] {
                let order = mixes.inTurn(.madeForYou, [1: MixFacts(newest: day, isBarelyPlayed: true)], rotation, unplayedFirst: unplayed, day: 100).map(\.id)
                XCTAssertEqual(order.prefix(2), [15, 7], "in the order that they were chosen")
                XCTAssertEqual(order.count, 19)
                XCTAssertFalse(order.contains(3), "that one was taken off Home")
                if unplayed { XCTAssertEqual(order[2], 1) }
            }
        }
        XCTAssertEqual(mixes.inTurn(.radios, [:], .daily, unplayedFirst: false, day: 1).first?.id, 15)
    }

    func testARowShowsEveryFavorite() {
        XCTAssertEqual((1...20).map { mix($0) }.cut(12).count, 12)
        XCTAssertEqual((1...20).map { mix($0, first: $0 < 15 ? 1 : nil) }.onHome().cut(12).count, 14)
        XCTAssertEqual([mix(1)].cut(12).count, 1)
        XCTAssertEqual([mix(1), mix(2, first: 5), mix(3, off: true), mix(4, first: 2)].onHome().map(\.id), [4, 2, 1])
    }

    func testPinnedPlaylistsLeadTheLibrary() {
        let lists = [mix(1), mix(2, pinned: true), mix(3), mix(4, pinned: true)]
        XCTAssertEqual(lists.sorted(by: .title).map(\.id), [2, 4, 1, 3])
        XCTAssertEqual(lists.sorted(by: .recentlyAdded).map(\.id), [4, 2, 3, 1])
    }

    func testTheChoiceStaysThroughASync() throws {
        let store = try LibraryStore(path: ":memory:")
        let listed = Remote([RemotePlaylist(id: "a", name: "Daily Mix 1", count: 4), RemotePlaylist(id: "b", name: "Daily Mix 2", count: 4)], isComplete: true)
        _ = try store.list(listed, kind: .mix, of: "spotify", at: day)
        func now(_ ref: String) throws -> Playlist { try XCTUnwrap(try store.playlists().first { $0.ref == ref }) }
        let id = try now("a").id
        try store.place(id, .first, at: day)
        try store.setPinned(id, true)
        try store.place(try now("b").id, .off, at: day)
        _ = try store.list(listed, kind: .mix, of: "spotify", at: day.addingTimeInterval(90))
        XCTAssertEqual(try now("a").firstSince, day)
        XCTAssertTrue(try now("a").isPinned)
        XCTAssertTrue(try now("b").isOffHome)
        XCTAssertNil(try now("b").firstSince)

        try store.place(id, .off, at: day)
        XCTAssertNil(try now("a").firstSince, "off Home it is no favorite either")
        try store.place(id, .itsOwn, at: day)
        XCTAssertFalse(try now("a").isOffHome)
        XCTAssertTrue(try now("a").isPinned)
    }
}
