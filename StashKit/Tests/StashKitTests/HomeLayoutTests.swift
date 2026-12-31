import XCTest
@testable import StashKit

/// Edit Home: from Android's HomeSectionsPreferenceTest, MixRailTest and HomeCardOrderTest.
final class HomeLayoutTests: XCTestCase {
    private let day = Date(timeIntervalSince1970: 1_798_000_000)
    private func mix(_ id: Int64, _ name: String) -> Playlist { Playlist(id: id, service: "spotify", ref: "\(id)", name: name, kind: .mix) }

    func testAKeptOrderNeverHidesAPartThatIsNew() {
        XCTAssertEqual(HomeSection.order(kept: []), HomeSection.allCases)
        XCTAssertEqual(HomeSection.order(kept: ["radios", "discover"]), [.radios, .moodDecades, .community, .discover, .yourListening, .yourPlaylists, .becauseYouLike, .newFromArtists, .madeForYou])
        // One that Stash no longer has, and one that is in it twice.
        let kept = ["moodDecades", "gone", "yourPlaylists", "moodDecades", "discover", "yourListening", "becauseYouLike", "madeForYou", "radios"]
        XCTAssertEqual(HomeSection.order(kept: kept), [.moodDecades, .community, .yourPlaylists, .discover, .yourListening, .becauseYouLike, .newFromArtists, .madeForYou, .radios])
        for section in HomeSection.allCases { XCTAssertEqual(Set(HomeSection.order(kept: [section.rawValue])), Set(HomeSection.allCases)) }
        // Community's place when it is turned on.
        XCTAssertEqual(HomeSection.withCommunityFirst(HomeSection.allCases).prefix(3), [.discover, .community, .yourListening])
        XCTAssertEqual(HomeSection.withCommunityFirst([.radios, .community, .discover]), [.community, .radios, .discover])
    }

    func testMixesTakeTurnsAtTheFront() {
        let mixes = (1...20).map { mix(Int64($0), "Mix \($0)") }
        func order(_ day: Int, _ mixes: [Playlist], _ rotation: MixRotation = .daily, _ rail: MixRail = .madeForYou) -> [Int64] { mixes.inTurn(rail, [:], rotation, unplayedFirst: false, day: day).map(\.id) }
        let today = order(100, mixes)
        XCTAssertEqual(today, order(100, mixes.reversed()), "however they come, the day has one order")
        XCTAssertEqual(Set(today), Set(mixes.map(\.id)))
        XCTAssertNotEqual(today, order(101, mixes))
        XCTAssertNotEqual(today, order(100, mixes, .daily, .moodDecades), "two rails don't move in step")
        XCTAssertEqual(order(99, mixes, .everyThreeDays), order(101, mixes, .everyThreeDays))
        XCTAssertNotEqual(order(101, mixes, .everyThreeDays), order(102, mixes, .everyThreeDays))
        XCTAssertEqual(order(98, mixes, .weekly), order(104, mixes, .weekly))
    }

    func testOffAndTheRadiosGoByTheNewest() {
        let mixes = [mix(1, "B"), mix(2, "a"), mix(3, "C"), mix(4, "D")]
        let facts: [Int64: MixFacts] = [3: MixFacts(newest: day, isBarelyPlayed: false), 1: MixFacts(newest: day.addingTimeInterval(-9), isBarelyPlayed: true), 4: MixFacts(newest: nil, isBarelyPlayed: true)]
        XCTAssertEqual(mixes.inTurn(.madeForYou, facts, .off, unplayedFirst: false, day: 1).map(\.id), [3, 1, 2, 4])
        XCTAssertEqual(mixes.inTurn(.radios, facts, .daily, unplayedFirst: true, day: 1).map(\.id), [3, 1, 2, 4])
        XCTAssertEqual(mixes.inTurn(.madeForYou, facts, .off, unplayedFirst: true, day: 1).map(\.id), [1, 4, 3, 2])
        XCTAssertEqual(Set(mixes.inTurn(.moodDecades, facts, .daily, unplayedFirst: true, day: 1).prefix(2).map(\.id)), [1, 4])
    }

    func testCardsKeepTheListenersOrder() throws {
        let store = try LibraryStore(path: ":memory:")
        for n in 0..<4 { _ = try store.addMix(MixForm(), isDaily: n == 0, at: day) }
        let mixes = try store.mixes(), ids = mixes.map(\.id)
        XCTAssertEqual(HomeCards.order(mixes, kept: []).map(\.id), ids)
        XCTAssertEqual(HomeCards.order(mixes, kept: [ids[2], 999, ids[0]]).map(\.id), [ids[2], ids[0], ids[1], ids[3]])

        XCTAssertEqual(HomeCards.keep([3, 1, 2], over: []), [3, 1, 2])
        // 9 isn't on Home now: it stays second.
        XCTAssertEqual(HomeCards.keep([3, 1, 2], over: [1, 9, 2]), [3, 9, 1, 2])
        XCTAssertEqual(HomeCards.keep([], over: [1, 2]), [1, 2])
    }

    func testWhatIsKnownOfAMix() throws {
        let store = try LibraryStore(path: ":memory:")
        _ = try store.list(Remote([RemotePlaylist(id: "m", name: "Daily Mix 1", count: 4), RemotePlaylist(id: "e", name: "Empty", count: 0)], isComplete: true), kind: .mix, of: "spotify", at: day)
        let mix = try XCTUnwrap(try store.playlists().first { $0.ref == "m" })
        let songs = (1...4).map { RemoteTrack(id: "\($0)", title: "Song \($0)", artists: ["A"], durationMs: 200_000) }
        try store.fill(mix, with: Remote(Array(songs.prefix(3)), isComplete: true), at: day)
        try store.fill(mix, with: Remote(songs, isComplete: true), at: day.addingTimeInterval(3600))
        XCTAssertEqual(try store.mixFacts(), [mix.id: MixFacts(newest: day.addingTimeInterval(3600), isBarelyPlayed: true)])
        var listen = Listen(Track(streaming: try store.songs(in: mix.id)[0]), length: 200, at: day)
        XCTAssertTrue(listen.sounded(150))
        _ = try store.add(listen)
        XCTAssertEqual(try store.mixFacts()[mix.id]?.isBarelyPlayed, false, "a quarter of its songs were played")
    }
}
