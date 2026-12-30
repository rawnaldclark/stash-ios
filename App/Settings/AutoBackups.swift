import StashKit
import SwiftUI

/// Backups that make themselves, into a folder the listener picked (Android's automatic backups). Off until they are turned on. iOS gives Stash no time of its own for it, so one is
/// made when Stash is opened, or while it syncs by itself.
@MainActor @Observable
final class AutoBackups {
    private(set) var state = AutoBackup() { didSet { if state != oldValue { defaults.set(try? JSONEncoder().encode(state), forKey: Self.key) } } }
    /// Not one of `Backups.settings`: iOS lets this copy of Stash alone write to the folder.
    static let key = "autoBackup"

    @ObservationIgnored private let library: Library
    @ObservationIgnored private let backups: Backups
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var isSaving = false

    init(library: Library, backups: Backups, defaults: UserDefaults = .standard) {
        (self.library, self.backups, self.defaults) = (library, backups, defaults)
        read()
    }

    func read() { if let data = defaults.data(forKey: Self.key), let kept = try? JSONDecoder().decode(AutoBackup.self, from: data) { state = kept } }

    /// Nil turns them off, and what was saved stays. False when a folder has to be picked first.
    func turn(_ every: AutoBackup.Every?) -> Bool {
        guard state.turn(every) else { return false }
        Task { await saveIfDue() }
        return true
    }

    /// They go to [folder] from now on. The first one is saved there right away.
    func use(_ folder: URL, every: AutoBackup.Every) async {
        let isOutside = folder.startAccessingSecurityScopedResource()
        defer { if isOutside { folder.stopAccessingSecurityScopedResource() } }
        guard let mark = try? folder.bookmarkData() else { return backups.outcome = .init(isGood: false, text: "Stash can't save to that folder. Pick another one.") }
        let name = (try? folder.resourceValues(forKeys: [.localizedNameKey]))?.localizedName ?? folder.lastPathComponent
        let before = state.folder.flatMap { Self.place($0)?.folder }
        state.use(mark, name: name, isSame: before?.standardizedFileURL.path == folder.standardizedFileURL.path, every: every)
        await saveIfDue()
    }

    func saveIfDue(at now: Date = Date()) async {
        // Before the first unlock there is no library to be saved yet.
        guard !isSaving, library.isOpen, backups.step == nil, state.isDue(at: now), let mark = state.folder else { return }
        isSaving = true
        defer { isSaving = false }
        // A listener who has just looked in and left doesn't cut it off.
        var time = UIBackgroundTaskIdentifier.invalid
        func giveBack() {
            guard time != .invalid else { return }
            UIApplication.shared.endBackgroundTask(time)
            time = .invalid
        }
        time = UIApplication.shared.beginBackgroundTask { giveBack() }
        defer { giveBack() }

        let path = backups.path, settings = backups.kept
        do {
            let new = try await Task.detached(priority: .utility) { try Self.save(path, settings, to: mark, at: now) }.value
            // They may have picked another folder meanwhile.
            guard state.folder == mark else { return }
            // The new one is on record before an old one goes.
            let old = state.saved(new.name, at: now)
            if let fresh = new.mark { state.remember(fresh) }
            let folder = state.folder ?? mark
            if !old.isEmpty { await Task.detached(priority: .utility) { Self.remove(old, from: folder) }.value }
            Journal.shared.note("backup", "one made itself")
        } catch {
            guard state.folder == mark else { return }
            let isFolder = error is NoFolder || [.fileWriteNoPermission, .fileNoSuchFile].contains((error as? CocoaError)?.code)
            state.failed(isFolder ? .folder : .notSaved, at: now)
            Journal.shared.note("backup", "one didn't make itself: \(isFolder ? "the folder is gone" : Journal.words(error))")
        }
    }

    // MARK: In the folder

    private struct NoFolder: Error {}

    private nonisolated static func place(_ mark: Data) -> (folder: URL, isStale: Bool)? {
        var isStale = false
        return (try? URL(resolvingBookmarkData: mark, bookmarkDataIsStale: &isStale)).map { ($0, isStale) }
    }

    private nonisolated static func save(_ library: String, _ settings: Data?, to mark: Data, at now: Date) throws -> (name: String, mark: Data?) {
        guard let (folder, isStale) = place(mark) else { throw NoFolder() }
        let isOutside = folder.startAccessingSecurityScopedResource()
        defer { if isOutside { folder.stopAccessingSecurityScopedResource() } }
        guard (try? folder.checkResourceIsReachable()) == true else { throw NoFolder() }
        let made = URL.temporaryDirectory.appending(path: "auto-\(UUID().uuidString).stashbackup")
        defer { try? FileManager.default.removeItem(at: made) }
        try Backup.write(.everything, of: library, settings: settings, to: made, at: now)
        let name = AutoBackup.name(at: now) { (try? folder.appending(path: $0).checkResourceIsReachable()) == true }
        try write(to: folder.appending(path: name)) { file in
            do { try FileManager.default.copyItem(at: made, to: file) } catch {
                // Never half a backup: it would look like one to come back to.
                try? FileManager.default.removeItem(at: file)
                throw error
            }
        }
        return (name, isStale ? try? folder.bookmarkData() : nil)
    }

    private nonisolated static func remove(_ names: [String], from mark: Data) {
        guard let (folder, _) = place(mark) else { return }
        let isOutside = folder.startAccessingSecurityScopedResource()
        defer { if isOutside { folder.stopAccessingSecurityScopedResource() } }
        for name in names { try? write(to: folder.appending(path: name), .forDeleting) { try FileManager.default.removeItem(at: $0) } }
    }

    /// iCloud Drive and the like are told what happens in their folders.
    private nonisolated static func write(to file: URL, _ options: NSFileCoordinator.WritingOptions = [], _ act: (URL) throws -> Void) throws {
        var refused: NSError?, done: Result<Void, Error>?
        NSFileCoordinator().coordinate(writingItemAt: file, options: options, error: &refused) { url in done = Result { try act(url) } }
        if let refused { throw refused }
        try done?.get()
    }
}

/// The rows in the card of backups: how often, and while they are on, the folder. Choosing a rhythm with no folder yet opens iOS's own picker; closing that without a pick leaves
/// everything as it was.
struct AutoBackupRows: View {
    @Environment(AutoBackups.self) private var auto
    // `-sheet autobackup`, `-sheet folder`: for the screenshots and the tests.
    @State private var isChoosing = UserDefaults.standard.string(forKey: "sheet") == "autobackup"
    @State private var isPicking = UserDefaults.standard.string(forKey: "sheet") == "folder"
    /// What to turn on once a folder is picked.
    @State private var wanted: AutoBackup.Every?

    var body: some View {
        let state = auto.state
        SettingsValueRow(title: "Automatic backups", now: Self.name(state.every), note: Self.line(state)) {
            wanted = nil
            isChoosing = true
        }
            .sheet(isPresented: $isChoosing, onDismiss: { isPicking = wanted != nil }) {
                ChoiceSheet(title: "Automatic backups", choices: Self.all.map { .init($0, Self.name($0), "") }, selected: state.every,
                            footer: "Each backup holds your library and settings, not your downloaded songs or your sign-ins. The newest \(AutoBackup.kept) stay in the folder. iOS lets Stash save one when you open it, or while it syncs by itself.") {
                    wanted = auto.turn($0) ? nil : $0
                }
                .stashTheme()
            }
            .fileImporter(isPresented: $isPicking, allowedContentTypes: [.folder]) { result in
                guard case .success(let folder) = result, let every = wanted ?? state.every else { return }
                wanted = nil
                Task { await auto.use(folder, every: every) }
            }
        if state.every != nil {
            SettingsLine()
            SettingsValueRow(title: "Backup folder", now: state.folderName ?? "Pick a folder") {
                wanted = nil
                isPicking = true
            }
        }
    }

    private static let all: [AutoBackup.Every?] = [nil, .day, .week]

    static func name(_ every: AutoBackup.Every?) -> String {
        switch every {
        case nil: "Off"
        case .day: "Every day"
        case .week: "Every week"
        }
    }

    static func line(_ state: AutoBackup, at now: Date = Date()) -> String {
        if state.every == nil { return "Save one on a schedule, to a folder you pick" }
        switch state.problem {
        case .folder: return "Stash can't open the folder. Pick it again below."
        case .notSaved: return "The last one didn't save. Check that there's space in the folder."
        case nil: break
        }
        guard let last = state.savedAt else { return "The first one is on its way" }
        if (0..<60).contains(now.timeIntervalSince(last)) { return "Last saved just now" }
        let words = RelativeDateTimeFormatter()
        words.locale = Locale(identifier: "en_US")
        let isOld = now.timeIntervalSince(last) > 7 * 86_400
        let day = isOld ? last.formatted(.dateTime.month(.abbreviated).day().year().locale(Locale(identifier: "en_US"))) : words.localizedString(for: last, relativeTo: now)
        return "Last saved: \(day), \(last.formatted(date: .omitted, time: .shortened))"
    }
}
