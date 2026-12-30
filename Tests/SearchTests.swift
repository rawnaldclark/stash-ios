import StashKit
import XCTest
@testable import Stash

/// A catalogue that answers as the test says, and remembers what it was asked.
private actor PretendCatalog {
    private(set) var asked: [String] = []
    var answer: Result<Found, any Error> = .success(Found())
    func set(_ answer: Result<Found, any Error>) { self.answer = answer }
    func search(_ words: String) throws -> Found {
        asked.append(words)
        return try answer.get()
    }
}

@MainActor
final class SearchTests: XCTestCase {
    private var defaults: UserDefaults!
    private var pretend: PretendCatalog!

    override func setUp() async throws {
        defaults = UserDefaults(suiteName: "search-tests")
        defaults.removePersistentDomain(forName: "search-tests")
        pretend = PretendCatalog()
    }

    private func search() -> Search {
        let pretend = pretend!
        return Search(catalog: Catalog(search: { try await pretend.search($0) }, album: { _ in throw ServiceProblem.unreadable }, artist: { _ in throw ServiceProblem.unreadable }),
                      defaults: defaults, rest: 0.05)
    }

    private func song(_ id: String, _ title: String) -> RemoteTrack { RemoteTrack(id: id, title: title, artists: ["Ann"], album: "Record", durationMs: 12_000) }

    func testTypingSearchesOnceItRestsAndAnEmptiedFieldStartsOver() async throws {
        let found = Found(songs: [song("aaaaaaaaaa1", "One")])
        await pretend.set(.success(found))
        let search = search()
        XCTAssertEqual(search.status, .idle)
        search.typed("gl")
        search.typed("glass")
        XCTAssertEqual(search.status, .loading)
        search.typed("glass animals ")
        await search.settle()
        let asked = await pretend.asked
        XCTAssertEqual(asked, ["glass animals"], "one search, for what was typed last")
        XCTAssertEqual(search.status, .results(found))
        XCTAssertEqual(search.recents, [], "typing alone isn't remembered")

        search.typed("")
        XCTAssertEqual(search.status, .idle)
        await search.settle()
        XCTAssertEqual(search.status, .idle)
    }

    func testNothingFoundAndNoAnswerEachSaySo() async throws {
        let search = search()
        search.typed("zzzz")
        await search.settle()
        XCTAssertEqual(search.status, .empty)

        await pretend.set(.failure(URLError(.notConnectedToInternet)))
        search.submit()
        await search.settle()
        XCTAssertEqual(search.status, .failed("No internet connection, or YouTube Music can't be reached."))
        await pretend.set(.failure(URLError(.timedOut)))
        search.submit()
        await search.settle()
        XCTAssertEqual(search.status, .failed("YouTube Music took too long to answer. Try again."))
        await pretend.set(.failure(SoundProblem.busy))
        search.submit()
        await search.settle()
        XCTAssertEqual(search.status, .failed("YouTube Music is busy right now. Try again in a minute."))
    }

    func testSearchesAreRememberedNewestFirstEachOnce() async throws {
        var search = search()
        for words in ["one", "two", "three", "One "] {
            search.typed(words)
            search.submit()
            await search.settle()
        }
        XCTAssertEqual(search.recents, ["One", "three", "two"])
        search = self.search()
        XCTAssertEqual(search.recents, ["One", "three", "two"], "kept for the next time the app opens")
        search.forget("three")
        XCTAssertEqual(search.recents, ["One", "two"])
        search.again("two")
        await search.settle()
        XCTAssertEqual(search.query, "two")
        XCTAssertEqual(search.recents, ["two", "One"])
        search.forget(nil)
        let kept = self.search().recents
        XCTAssertEqual(kept, [])
    }

    /// A song picked in Search comes in through the same downloads as a playlist's, and its row can then play it.
    func testAPickedSongWaitsComesInAndIsThenOnThePhone() async throws {
        let library = Library(folder: .temporaryDirectory.appending(path: UUID().uuidString))
        let file = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "fragments.m4a", withExtension: nil))
        let downloads = Downloads(library: library, defaults: defaults, sound: { song, _ in
            if song.song.id == "aaaaaaaaaa2" { throw SoundProblem.noMatch }
            return SoundFile(url: URL(string: "https://stash.invalid/\(song.song.id)")!, length: nil)
        }, fetch: { _, _ in
            let copy = URL.temporaryDirectory.appending(path: UUID().uuidString + ".m4a")
            try FileManager.default.copyItem(at: file, to: copy)
            return copy
        }, watchesNetwork: false)
        var standing = await downloads.standing(of: ["aaaaaaaaaa1"])
        XCTAssertEqual(standing, [:])

        let before = downloads.changes
        downloads.pick([song("aaaaaaaaaa1", "One"), song("aaaaaaaaaa2", "Two")])
        let end = Date().addingTimeInterval(8)
        while library.tracks.isEmpty || downloads.failedCount == 0 {
            guard Date() < end else { return XCTFail("Waited 8 s for the songs: \(downloads.ended.map(\.state)), \(library.message ?? "")") }
            try await Task.sleep(for: .milliseconds(20))
        }
        await downloads.finish()
        XCTAssertGreaterThan(downloads.changes, before, "the pages that show where songs stand are told to look again")
        standing = await downloads.standing(of: ["aaaaaaaaaa1", "aaaaaaaaaa2", "aaaaaaaaaa3"])
        let track = try XCTUnwrap(library.tracks.first)
        XCTAssertEqual(track.title, "One")
        XCTAssertEqual(track.artist, "Ann")
        XCTAssertEqual(track.album, "Record")
        XCTAssertEqual(standing["aaaaaaaaaa1"], .here(track.id))
        guard case .failed = standing["aaaaaaaaaa2"] else { return XCTFail("\(String(describing: standing["aaaaaaaaaa2"]))") }
        XCTAssertNil(standing["aaaaaaaaaa3"])
    }
}
