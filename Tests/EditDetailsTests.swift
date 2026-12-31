import StashKit
import SwiftUI
import XCTest
@testable import Stash

/// "Edit details", with a real file, the real player and the sheet itself. Which names go where is tested in StashKit.
@MainActor
final class EditDetailsTests: XCTestCase {
    private var folder: URL!
    private var library: Library!
    private var player: Player!

    override func setUp() async throws {
        folder = .temporaryDirectory.appending(path: UUID().uuidString)
        library = Library(folder: folder)
        await library.add([try XCTUnwrap(Bundle(for: Self.self).url(forResource: "tagged.flac", withExtension: nil))])
        player = Player(library: library, rule: PlaybackTests.rule)
    }
    override func tearDown() async throws {
        player.pause()
        try? FileManager.default.removeItem(at: folder)
    }

    private func covers() throws -> Set<String> { Set(try FileManager.default.contentsOfDirectory(atPath: folder.appending(path: "Covers").path(percentEncoded: false))) }
    private func names(_ track: Track?) -> [String?] { [track?.title, track?.artist, track?.album] }
    private func photo(_ colour: UIColor) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: 1200, height: 900), format: format).pngData { page in
            colour.setFill()
            page.fill(CGRect(x: 0, y: 0, width: 1200, height: 900))
        }
    }

    func testTheSongGoesByItsNewNamesAndCover() async throws {
        let song = try XCTUnwrap(library.tracks.first), first = try XCTUnwrap(song.artName)
        player.play([song])
        var problem = await library.save(SongEdit(title: "Late Drives", artist: "Marlow Vane", album: ""), of: song, cover: .photo(photo(.red)))
        XCTAssertNil(problem)
        let now = try XCTUnwrap(library.tracks.first), mine = try XCTUnwrap(now.artName)
        XCTAssertEqual(names(now), ["Late Drives", "Marlow Vane", ""])
        XCTAssertEqual(names(player.current), ["Late Drives", "Marlow Vane", ""], "what plays has them too")
        XCTAssertEqual(player.current?.artName, mine)
        XCTAssertEqual(try covers(), [first, mine], "the first cover waits")
        XCTAssertEqual(UIImage(contentsOfFile: library.musicFiles.cover(mine).path(percentEncoded: false))?.size, CGSize(width: 1000, height: 1000))

        // One of YouTube Music's instead: the photo isn't needed any more.
        problem = await library.save(SongEdit(now), of: now, cover: .found("https://covers.invalid/1")) { [found = photo(.blue)] url in url == "https://covers.invalid/1" ? found : nil }
        XCTAssertNil(problem)
        let other = try XCTUnwrap(library.tracks.first?.artName)
        XCTAssertNotEqual(other, mine)
        XCTAssertEqual(try covers(), [first, other])

        // After a restart it is all still so.
        let again = Library(folder: folder), kept = try XCTUnwrap(again.tracks.first)
        XCTAssertEqual(names(kept), ["Late Drives", "Marlow Vane", ""])
        XCTAssertEqual(kept.artName, other)
        XCTAssertTrue(kept.isEdited)

        XCTAssertTrue(library.edit(try XCTUnwrap(library.tracks.first), nil))
        XCTAssertEqual(names(library.tracks.first), ["Flac Song", "Test Artist", "Test Album"])
        XCTAssertEqual(names(player.current), ["Flac Song", "Test Artist", "Test Album"])
        XCTAssertEqual(library.tracks.first?.artName, first)
        XCTAssertEqual(try covers(), [first])
        XCTAssertEqual(Library(folder: folder).tracks.first?.isEdited, false)
    }

    /// A followed mix comes without covers. A song that was put on before its own was found gets it where it plays.
    func testACoverThatIsFoundLaterReachesTheQueue() throws {
        let song = try XCTUnwrap(library.tracks.first)
        func streamed(_ art: String?) -> Track {
            Track(streaming: SyncedSong(id: 7, service: "spotify", song: RemoteTrack(id: "x", title: "Words", artists: ["Low"], artURL: art, durationMs: 193_000), trackID: nil))
        }
        library.show(streams: [streamed(nil)])
        player.play([song, streamed(nil)])
        XCTAssertNil(player.queue.upNext.first?.track.art)
        library.show(streams: [streamed("https://covers.invalid/7")])
        XCTAssertEqual(player.queue.upNext.first?.track.art, "https://covers.invalid/7")
        XCTAssertEqual(player.current?.id, song.id, "what plays goes on")
        // Offline, and Online again: nothing is lost.
        library.show(streams: [])
        library.show(streams: [streamed(nil)])
        XCTAssertEqual(player.queue.upNext.first?.track.art, "https://covers.invalid/7")
    }

    func testACoverThatCantBeHadChangesNothing() async throws {
        let song = try XCTUnwrap(library.tracks.first), before = try covers(), edit = SongEdit(title: "Late Drives", artist: "Marlow Vane", album: "")
        for cover in [NewCover.found("https://covers.invalid/2"), .photo(Data("no picture".utf8))] {
            let problem = await library.save(edit, of: song, cover: cover) { _ in nil }
            XCTAssertEqual(problem, "Couldn't get that cover, so nothing was changed. Try again or choose another.")
        }
        XCTAssertEqual(library.tracks, [song])
        XCTAssertEqual(try covers(), before)
    }

    func testDeletedItTakesBothCoversWithIt() async throws {
        let song = try XCTUnwrap(library.tracks.first)
        let problem = await library.save(SongEdit(song), of: song, cover: .photo(photo(.red)))
        XCTAssertNil(problem)
        XCTAssertEqual(try covers().count, 2)
        library.delete(try XCTUnwrap(library.tracks.first))
        XCTAssertEqual(try covers(), [])
    }

    private struct Opens: View {
        let library: Library
        @State private var track: Track?
        var body: some View {
            Color.clear.sheet(item: $track) { EditSongSheet(track: $0).stashTheme() }
                .task {
                    try? await Task.sleep(for: .milliseconds(200))
                    track = library.tracks.first
                }
        }
    }

    /// The sheet starts from the names the song has, and once one is changed a swipe doesn't put it away.
    func testTheSheet() async throws {
        let window = UIWindow(windowScene: try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first))
        let search = Search(catalog: .youTube { _ in throw URLError(.notConnectedToInternet) }), page = UIHostingController(rootView: Opens(library: library).environment(library).environment(search))
        window.rootViewController = page
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        func fields(_ view: UIView?) -> [UITextField] {
            guard let view else { return [] }
            if let field = view as? UITextField { return [field] }
            return view.subviews.flatMap { fields($0) }
        }
        func shown() -> [UITextField] { fields(page.presentedViewController?.view) }
        for _ in 0..<200 where shown().count < 3 { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(shown().map(\.text), ["Flac Song", "Test Artist", "Test Album"])
        func stays() -> Bool {
            guard let sheet = page.presentedViewController else { return false }
            return sheet.isModalInPresentation || sheet.presentationController.flatMap { $0.delegate?.presentationControllerShouldDismiss?($0) } == false
        }
        XCTAssertFalse(stays())
        let title = try XCTUnwrap(shown().first)
        title.becomeFirstResponder()
        title.insertText("s")
        for _ in 0..<100 where !stays() { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(shown().first?.text, "Flac Songs")
        XCTAssertTrue(stays())
        XCTAssertEqual(library.tracks.first?.title, "Flac Song", "nothing is saved before Save")
        page.presentedViewController?.dismiss(animated: false)
    }
}
