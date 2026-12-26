import StashKit
import XCTest
@testable import Stash

/// Stash's own mixes as the screens see them, with a made-up Last.fm.
@MainActor
final class MixesTests: XCTestCase {
    private var folder: URL!
    private var library: Library!
    private var defaults: UserDefaults!
    private let online = Online()

    /// Whether songs stream, and whether Last.fm answers.
    private final class Online: @unchecked Sendable { var isOn = true, answers = true, asked = 0 }

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defaults = UserDefaults(suiteName: "mixes-tests")
        defaults.removePersistentDomain(forName: "mixes-tests")
        library = Library(folder: folder)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    /// "Low" is like one artist, who has three songs.
    private func model() -> Mixes {
        let online = online
        return Mixes(library: library, defaults: defaults) { path, changed in
            try MixMaker(path: path, keys: LastFmKeys(key: "test", secret: "", server: "", version: "0")!, send: { request in
                online.asked += 1
                guard online.answers else { throw URLError(.notConnectedToInternet) }
                let method = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "method" }?.value
                let answer = switch method {
                case "artist.getSimilar": #"{"similarartists":{"artist":[{"name":"Codeine"}]}}"#
                case "artist.getTopTracks", "tag.getTopTracks":
                    #"{"toptracks":{"track":[{"name":"D","artist":{"name":"Codeine"}},{"name":"Pea","artist":{"name":"Codeine"}},{"name":"Cigarette Machine","artist":{"name":"Codeine"}}]}}"#
                case "track.getInfo": ##"{"track":{"duration":"200000","album":{"image":[{"size":"large","#text":"https://stash.invalid/cover.jpg"}]}}}"##
                default: #"{"error":6,"message":"no such page"}"#
                }
                return (Data(answer.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }, isOnline: { online.isOn }, changed: changed)
        }
    }

    /// A quarter of a second of silence, as a song of Low's.
    private func addSong() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "Low - Words.wav")
        var wav = Data("RIFF".utf8)
        func number(_ n: UInt32, _ bytes: Int = 4) { withUnsafeBytes(of: n.littleEndian) { wav.append(contentsOf: $0.prefix(bytes)) } }
        number(36 + 22_050); wav.append(Data("WAVEfmt ".utf8)); number(16); number(1, 2); number(1, 2); number(44_100); number(88_200); number(2, 2); number(16, 2)
        wav.append(Data("data".utf8)); number(22_050); wav.append(Data(count: 22_050))
        try wav.write(to: file)
        await library.add([file])
        XCTAssertEqual(library.tracks.count, 1)
    }

    func testDailyDiscoverComesOntoHomeOnceThereIsSomethingToGoBy() async throws {
        let mixes = model()
        await mixes.catchUp()
        XCTAssertEqual(mixes.onHome, [], "an empty library says nothing about anybody")
        XCTAssertEqual(mixes.listed, [])

        try await addSong()
        await mixes.catchUp()
        let daily = try XCTUnwrap(mixes.onHome.first)
        XCTAssertEqual(daily.name, "Daily Discover")
        XCTAssertEqual(daily.state, .ready)
        let tracks = mixes.tracks(of: daily)
        XCTAssertEqual(Set(tracks.map(\.title)), ["D", "Pea", "Cigarette Machine"])
        XCTAssertTrue(tracks.allSatisfy { $0.stream != nil && $0.durationMs == 200_000 })
        XCTAssertNotNil(mixes.cover(of: daily))
        XCTAssertEqual(library.songs.count, 1, "what was found isn't the listener's until they like it")

        // Liked on the mix's page, the row shows it.
        library.toggleLike(tracks[0])
        XCTAssertTrue(mixes.tracks(of: daily)[0].isLiked)
        XCTAssertEqual(library.streams.map(\.title), [tracks[0].title])

        mixes.isMinimized = true
        XCTAssertEqual(mixes.onHome, [])
        XCTAssertEqual(mixes.listed.count, 1, "it is in the Library still")
    }

    func testAMixIsMadeChangedHiddenAndDeleted() async throws {
        try await addSong()
        let mixes = model()
        var form = MixForm()
        form.seeds = [.init(artist: "Low", title: "Words")]
        form.new = 0.25
        await mixes.save(form, as: nil)
        let made = try await until { mixes.all.first { !$0.isDaily && $0.state == .ready } }
        XCTAssertEqual(made.name, "Like Words")
        XCTAssertTrue(mixes.tracks(of: made).contains { $0.artist == library.tracks[0].artist || $0.stream != nil })

        form.name = "Slow ones"
        await mixes.save(form, as: made)
        XCTAssertEqual(mixes.all.last?.name, "Slow ones")
        await mixes.setHidden(made, true)
        XCTAssertFalse(mixes.onHome.contains { $0.id == made.id })
        XCTAssertTrue(mixes.listed.contains { $0.id == made.id })
        await mixes.delete(made)
        XCTAssertEqual(mixes.all.filter { !$0.isDaily }, [])
        XCTAssertEqual(library.message, "Deleted “Like Words”")
    }

    func testARefreshSaysHowItWent() async throws {
        try await addSong()
        let mixes = model()
        await mixes.catchUp()
        await mixes.refresh(mixes.all[0])
        XCTAssertEqual(library.message, "Refreshed Daily Discover")
        // The answers of the last week are kept, so nothing needs the network. A new day's first songs do.
        online.answers = false
        let kept = mixes.all[0].songs
        await mixes.refresh(mixes.all[0])
        XCTAssertEqual(Set(mixes.all[0].songs), Set(kept))
    }

    func testTurnedOffNothingIsAskedAndNothingShows() async throws {
        try await addSong()
        defaults.set(false, forKey: "stashMixes")
        let mixes = model()
        await mixes.catchUp()
        XCTAssertEqual(online.asked, 0)
        XCTAssertEqual(mixes.onHome, [])
        mixes.isOn = true
        _ = try await until { mixes.onHome.first { $0.state == .ready } }
        XCTAssertTrue(defaults.bool(forKey: "stashMixes"))
    }

    func testABuildWithoutKeysHasNone() async {
        XCTAssertNil(LastFmKeys.built(info: ["LastFmKey": "", "LastFmServer": ""]))
        XCTAssertNotNil(LastFmKeys.built(info: ["LastFmServer": "https://stash.invalid/lastfm"]))
        let mixes = Mixes(library: library, defaults: defaults, make: nil)
        await mixes.catchUp()
        XCTAssertFalse(mixes.isPossible)
        XCTAssertEqual(mixes.onHome, [])
    }

    private func until<T>(_ found: () -> T?) async throws -> T {
        for _ in 0..<200 {
            if let value = found() { return value }
            try await Task.sleep(for: .milliseconds(25))
        }
        return try XCTUnwrap(found())
    }
}
