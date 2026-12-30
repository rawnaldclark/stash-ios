import StashKit
import XCTest
@testable import Stash

/// Home's "Because you like": only Online, and kept from one look to the next.
@MainActor
final class BecauseTests: XCTestCase {
    private var folder: URL!
    private var defaults: UserDefaults!
    private var library: Library!
    private var streams: Streams!

    private actor Asked { private(set) var videos: [String] = []; func add(_ video: String) { videos.append(video) } }
    private let asked = Asked()

    override func setUp() async throws {
        folder = .temporaryDirectory.appending(path: UUID().uuidString)
        defaults = UserDefaults(suiteName: "because-tests")
        defaults.removePersistentDomain(forName: "because-tests")
        library = Library(folder: folder)
        streams = Streams(source: nil, defaults: defaults, watchesNetwork: false)
        let store = try LibraryStore(path: folder.appending(path: "library.db").path(percentEncoded: false))
        let track = try store.add(Track(title: "Glass Hours", artist: "Marlow Vane", durationMs: 200_000, fileName: "a.m4a"))
        try store.setLiked(track.id, at: Date())
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    private func because() -> Because {
        let asked = asked, file = folder.appending(path: "because.json")
        return Because(library: library, streams: streams) { path in
            try BecauseMaker(path: path, file: file, find: { "video of \($0.title)" }, related: { video in
                await asked.add(video)
                return (0..<6).map { RemoteTrack(id: "\(video)\($0)", title: "Song \($0)", artists: ["Artist \($0)"], durationMs: 200_000) }
            })
        }
    }

    func testThereAreRowsOnlyOnline() async {
        let because = because()
        await because.look()
        XCTAssertTrue(because.rows.isEmpty)
        streams.isOnline = true
        await because.look()
        XCTAssertEqual(because.rows.map(\.seed.title), ["Glass Hours"])
        XCTAssertEqual(because.rows.first?.songs.count, 6)
        let videos = await asked.videos
        XCTAssertEqual(videos, ["video of Glass Hours"])
    }

    func testTheRowsThereWereShowAtOnceAndWithoutANetworkNothingIsAsked() async {
        streams.isOnline = true
        await because().look()
        streams.changed(to: .none)
        let again = because()
        await again.look()
        XCTAssertEqual(again.rows.count, 1)
        let videos = await asked.videos
        XCTAssertEqual(videos.count, 1)
    }
}
