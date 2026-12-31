import XCTest
@testable import StashKit

final class SettingsSearchTests: XCTestCase {
    private func names(_ query: String) -> [String] { FoundSetting.search(query).map(\.title) }

    func testSettingsAreFoundByTheirNamesAndByOtherWords() {
        XCTAssertEqual(names("eq"), ["Equalizer"])
        XCTAssertEqual(names("dark mode"), ["Theme"])
        XCTAssertEqual(names("louder"), ["Volume boost"])
        XCTAssertEqual(names("earbuds"), ["Resume when headphones reconnect"])
        XCTAssertEqual(names("replaygain"), ["Loudness normalization", "Even out streamed songs"])
        XCTAssertEqual(names("wifi"), ["Streaming on Wi-Fi"])
        XCTAssertEqual(names("lastfm"), ["Last.fm"])
        XCTAssertEqual(names("Last.fm"), ["Last.fm"])
        XCTAssertEqual(names("  "), [])
        XCTAssertEqual(names("zzz"), [])
        XCTAssertEqual(names("flac").prefix(2), ["FLAC quality", "Tidal AAC when no FLAC"], "a name before other words")
        XCTAssertTrue(names("flac").contains("Lossless"))
        XCTAssertEqual(names("about").count, 5, "a page's name finds what is on it")
        XCTAssertEqual(FoundSetting.search("quality", on: [.playback]), [], "a page that isn't there has nothing")
    }

    func testEverySettingHasAPlaceOfItsOwn() { XCTAssertEqual(Set(FoundSetting.all.map(\.id)).count, FoundSetting.all.count) }

    func testUndoInTheQueue() throws {
        func song(_ id: Int64) -> Track { Track(id: id, title: "\(id)", artist: "A", durationMs: 1, fileName: "") }
        var queue = PlayQueue(), rng = SystemRandomNumberGenerator()
        queue.play((1...4).map(song), from: 0, as: .liked, using: &rng)
        XCTAssertEqual(queue.current?.from.source, "Liked Songs")
        let second = try XCTUnwrap(queue.upNext.first { $0.track.id == 3 }), place = try XCTUnwrap(queue.place(of: second.id))
        XCTAssertEqual(place, 1)
        queue.remove(second.id)
        XCTAssertEqual(queue.upNext.map(\.track.id), [2, 4])
        queue.putBack(second, at: place)
        XCTAssertEqual(queue.upNext.map(\.track.id), [2, 3, 4])
        queue.putBack(second, at: 0)
        XCTAssertEqual(queue.entries.count, 4, "once")
        // The song before it was skipped meanwhile, and only one is left.
        queue.remove(second.id)
        _ = queue.advance(skipping: true)
        _ = queue.advance(skipping: true)
        queue.putBack(second, at: place)
        XCTAssertEqual(queue.upNext.map(\.track.id), [3])
        XCTAssertNil(PlayedFrom.alone.source)
        XCTAssertEqual(PlayedFrom.artist("Marlow Vane").source, "Marlow Vane")
    }
}
