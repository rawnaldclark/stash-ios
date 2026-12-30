@testable import Stash
import StashKit
import XCTest

@MainActor
final class BackupsTests: XCTestCase {
    private var folder: URL!
    private var name = ""
    private var defaults: UserDefaults!

    override func setUp() async throws {
        folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        name = UUID().uuidString
        defaults = try XCTUnwrap(UserDefaults(suiteName: name))
    }
    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
        defaults.removePersistentDomain(forName: name)
    }

    private func tagged(_ names: String...) throws -> [URL] { try names.map { try XCTUnwrap(Bundle(for: Self.self).url(forResource: $0, withExtension: nil), $0) } }

    func testTheLibraryAndTheSettingsComeBack() async throws {
        let library = Library(folder: folder), backups = Backups(library: library, defaults: defaults)
        await library.add(try tagged("tagged.flac", "tagged.mp3"))
        let first = try XCTUnwrap(library.tracks.first)
        library.toggleLike(first)
        defaults.set("light", forKey: "theme")
        defaults.set(["lyrics", "share"], forKey: "playerPins")
        defaults.set(true, forKey: "downloadsPaused")
        let made = await backups.make(.everything, at: Date(timeIntervalSince1970: 1_798_000_000))
        let file = try XCTUnwrap(made)
        XCTAssertEqual(file.lastPathComponent, "Stash backup 2026-12-23.stashbackup")
        XCTAssertNil(backups.step)

        // Since then the heart has gone, and the choices are others.
        library.toggleLike(library.current(first))
        defaults.set("dark", forKey: "theme")
        defaults.set(true, forKey: "crossfade")
        defaults.set(false, forKey: "downloadsPaused")
        await backups.open(file)
        let opened = try XCTUnwrap(backups.opened?.backup)
        XCTAssertEqual(opened.about.songs, 2)
        var told: [Bool] = [], isEmptied = false
        backups.onReplace = { isEmptied = true }
        backups.onRestore = { told = [$0, $1]; if $0 { library.readAgain() } }
        await backups.restore(opened, .merge)
        XCTAssertEqual(told, [true, false])
        XCTAssertFalse(isEmptied)
        XCTAssertEqual(defaults.string(forKey: "theme"), "dark", "a merge leaves the settings alone")
        XCTAssertEqual(library.tracks.filter(\.isLiked).map(\.id), [first.id])
        XCTAssertEqual(backups.outcome, .init(isGood: true, text: "Added 1 like."))

        await backups.restore(opened, .everything)
        XCTAssertEqual(told, [true, true])
        XCTAssertTrue(isEmptied)
        XCTAssertEqual(defaults.string(forKey: "theme"), "light")
        XCTAssertEqual(PlayerButtons(defaults: defaults).pins, [.lyrics, .share])
        XCTAssertNil(defaults.object(forKey: "crossfade"), "it was at its first value then")
        XCTAssertFalse(defaults.bool(forKey: "downloadsPaused"), "that isn't a setting")
        XCTAssertEqual(library.tracks.count, 2)
        for track in library.tracks { XCTAssertTrue(FileManager.default.fileExists(atPath: library.fileURL(track).path)) }
    }

    func testAnotherFileIsRefusedAndASyncIsWaitedFor() async throws {
        let library = Library(folder: folder), backups = Backups(library: library, defaults: defaults)
        await backups.open(try tagged("tagged.mp3")[0])
        XCTAssertNil(backups.opened)
        XCTAssertEqual(backups.outcome, .init(isGood: false, text: "That file isn't a Stash backup from an iPhone."))

        let made = await backups.make(.library)
        await backups.open(try XCTUnwrap(made))
        backups.isBusy = { true }
        backups.onRestore = { _, _ in XCTFail("nothing may change now") }
        await backups.restore(try XCTUnwrap(backups.opened).backup, .merge)
        XCTAssertEqual(backups.outcome?.isGood, false)
    }

    func testItsWords() {
        var new = Backup.Brought()
        XCTAssertEqual(Backups.told(new), "Everything in this backup is in your library already.")
        (new.songs, new.playlists, new.plays) = (1_200, 1, 2)
        XCTAssertEqual(Backups.told(new), "Added 1,200 songs, 1 playlist, and 2 plays.")
    }
}
