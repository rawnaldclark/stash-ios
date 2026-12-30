@testable import Stash
import StashKit
import SwiftUI
import XCTest

@MainActor
final class BackupsTests: XCTestCase {
    private var folder: URL!
    private var suite = ""
    private var defaults: UserDefaults!

    override func setUp() async throws {
        folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        suite = UUID().uuidString
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    }
    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
        defaults.removePersistentDomain(forName: suite)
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

    // MARK: The ones that make themselves

    func testOneMakesItselfAndTheOldestGoes() async throws {
        let library = Library(folder: folder), backups = Backups(library: library, defaults: defaults), auto = AutoBackups(library: library, backups: backups, defaults: defaults)
        await library.add(try tagged("tagged.mp3"))
        let place = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: place) }
        try Data("mine".utf8).write(to: place.appending(path: "stash-backup-2020-01-01-0000.stashbackup"))
        func saved() throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: place.path).sorted() }

        XCTAssertFalse(auto.turn(.day), "a folder comes first")
        await auto.use(place, every: .day)
        XCTAssertEqual(auto.state.folderName, place.lastPathComponent)
        XCTAssertNil(auto.state.problem)
        XCTAssertEqual(try saved().count, 2)
        let now = Date()
        await auto.saveIfDue(at: now)
        XCTAssertEqual(try saved().count, 2, "one a day")
        for day in 1...8 { await auto.saveIfDue(at: now.addingTimeInterval(Double(day) * 86_400)) }
        XCTAssertEqual(try saved().count, 8, "seven, and the one that isn't Stash's to throw away")
        XCTAssertEqual(try saved().first, "stash-backup-2020-01-01-0000.stashbackup")
        XCTAssertEqual(Array(try saved().dropFirst()), auto.state.files)
        XCTAssertNil(backups.outcome, "they say nothing")

        // What was saved comes back, and a new start knows all of it.
        await backups.open(place.appending(path: try XCTUnwrap(auto.state.files.last)))
        XCTAssertEqual(backups.opened?.backup.about.songs, 1)
        XCTAssertNotNil(backups.opened?.backup.settings)
        XCTAssertEqual(AutoBackups(library: library, backups: backups, defaults: defaults).state, auto.state)
        XCTAssertFalse(Backups.settings.contains(AutoBackups.key), "another phone can't write to this folder")
    }

    func testAFolderThatIsGoneIsSaid() async throws {
        let library = Library(folder: folder), auto = AutoBackups(library: library, backups: Backups(library: library, defaults: defaults), defaults: defaults)
        let place = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        await auto.use(place, every: .week)
        XCTAssertEqual(auto.state.files.count, 1)
        try FileManager.default.removeItem(at: place)
        await auto.saveIfDue(at: Date(timeIntervalSinceNow: 8 * 86_400))
        XCTAssertEqual(auto.state.problem, .folder)
        XCTAssertEqual(AutoBackupRows.line(auto.state), "Stash can't open the folder. Pick it again below.")
    }

    func testWhatTheRowSays() {
        var state = AutoBackup()
        XCTAssertEqual(AutoBackupRows.line(state), "Save one on a schedule, to a folder you pick")
        state.use(Data(), name: "x", isSame: false, every: .day)
        XCTAssertEqual(AutoBackupRows.line(state), "The first one is on its way")
        let then = Date(timeIntervalSince1970: 1_798_000_000)
        _ = state.saved("a", at: then)
        XCTAssertEqual(AutoBackupRows.line(state, at: then.addingTimeInterval(20)), "Last saved just now")
        XCTAssertTrue(AutoBackupRows.line(state, at: then.addingTimeInterval(3 * 3600 + 5)).hasPrefix("Last saved: 3 hours ago, "))
        XCTAssertTrue(AutoBackupRows.line(state, at: then.addingTimeInterval(20 * 86_400)).hasPrefix("Last saved: Dec 2"))
    }

    /// iOS's own file sheets are three on this card, and one could keep another from opening.
    func testEachOfTheFileSheetsOpens() async throws {
        let library = Library(folder: folder), backups = Backups(library: library, defaults: defaults), auto = AutoBackups(library: library, backups: backups, defaults: defaults)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        defer { UserDefaults.standard.removeObject(forKey: "sheet") }
        for sheet in ["import", "folder", "save"] {
            UserDefaults.standard.set(sheet, forKey: "sheet")
            let window = UIWindow(windowScene: scene), host = UIHostingController(rootView: BackupCard().stashTheme().environment(backups).environment(auto))
            window.rootViewController = host
            window.makeKeyAndVisible()
            for _ in 0..<100 where host.presentedViewController == nil { try await Task.sleep(for: .milliseconds(100)) }
            guard let shown = host.presentedViewController, shown is UIDocumentPickerViewController else { XCTFail("\(sheet): \(String(describing: host.presentedViewController))"); continue }
            // Another process of iOS's fills it. Put away while that one is still at it, it now and then took the app with it.
            for _ in 0..<100 where shown.isBeingPresented { try await Task.sleep(for: .milliseconds(50)) }
            try await Task.sleep(for: .seconds(1))
            await withCheckedContinuation { done in host.dismiss(animated: false) { done.resume() } }
            window.isHidden = true
        }
    }
}
