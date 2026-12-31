import StashKit
import SwiftUI

/// Makes backups, and brings them back (Android's backup & transfer). `Backup` does the work.
@MainActor @Observable
final class Backups {
    enum Step: Equatable { case writing, reading, bringing }
    private(set) var step: Step?
    /// What came of the last one, for a notice of its own.
    var outcome: Outcome?
    struct Outcome: Equatable { let isGood: Bool, text: String }
    /// A backup that was picked, while the listener chooses what of it comes back.
    var opened: Picked?
    struct Picked: Identifiable {
        let id = UUID()
        let backup: Backup.Opened
    }

    @ObservationIgnored private let library: Library
    @ObservationIgnored private let defaults: UserDefaults
    /// A sync is changing the library.
    @ObservationIgnored var isBusy: () -> Bool = { false }
    /// Told before the library that is here goes, and when something has come back.
    @ObservationIgnored var onReplace: () -> Void = {}
    @ObservationIgnored var onRestore: (_ library: Bool, _ settings: Bool) async -> Void = { _, _ in }

    init(library: Library, defaults: UserDefaults = .standard) { self.library = library; self.defaults = defaults }

    /// The settings that a backup has. What isn't named here stays on this phone: where a sync or a download was paused, what was searched, what a day has used, and anything that has to
    /// do with a sign-in, which is in the Keychain. Nor is the order of Home's cards in it: a mix has another number in another library. A new setting belongs here too.
    static let settings = [
        "theme", "pureBlack", "albumColours", "fullArt", "fullArtZoom", "fullArtPan", "fullArtBlend", "cycleAlbumArt", "playerPins", "playerTitleButton", "playerAmbient", "playerGlow", "playerCentered", "searchMoods", "recapMuted", "homeOrder", "homeHidden", "homeLiked", "community", "communityAsked", "mixRotation", "unplayedMixesFirst", "firstTab",
        "online", "streamOnCellular", "streamLossless", "streamWifiHiRes", "streamCellularHiRes", "streamSaveData", "streamPrefersAac", "songCacheLimit",
        "downloadQuality", "downloadHiRes", "downloadTidalAac", "downloadYouTubeFallback", "schedule", "syncMode.spotify", "syncMode.youtubeMusic", "stashMixes", "historyPaused",
        "crossfade", "crossfadeSeconds", "headphonesResume", "loudness", "loudnessStreams", "tuning", "equalizer", "volumeBoost", "lyricsOnCover", "lyricsOutputOffsets", "radioReach", "autoplayRadio", "radioAtOnce",
        "playlistSorts", "library.sort", "library.sort.liked", "library.sort.playlists", "library.sort.artists", "library.sort.albums", "library.sort.artistPage", "library.filter", "library.flacRate",
        "lastFmFirstArtist", "lastFmLoves", "listenBrainzNow",
    ]

    /// Those that are here now.
    var kept: Data? {
        var all: [String: Any] = [:]
        for key in Self.settings { all[key] = defaults.object(forKey: key) }
        return try? PropertyListSerialization.data(fromPropertyList: all, format: .xml, options: 0)
    }

    /// Everything named above is as it was then: one that had its first value then has it again.
    private func put(_ data: Data) -> Bool {
        guard let all = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any] else { return false }
        for key in Self.settings { if let value = all[key] { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) } }
        return true
    }

    var path: String { library.folder.appending(path: "library.db").path(percentEncoded: false) }

    /// Writes a backup and returns the file, to be put where the listener wants it. Nil when that didn't work.
    func make(_ part: Backup.Part, at date: Date = Date()) async -> URL? {
        guard step == nil else { return nil }
        step = .writing
        defer { step = nil }
        let name = "\(part.fileName) \(date.formatted(.iso8601.year().month().day())).stashbackup", folder = URL.temporaryDirectory.appending(path: "Backups"), file = folder.appending(path: name)
        let settings = part.hasSettings ? kept : nil, path = path
        do {
            try await Task.detached(priority: .userInitiated) {
                // The one before has been saved by now, or wasn't wanted.
                try? FileManager.default.removeItem(at: folder)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try Backup.write(part, of: path, settings: settings, to: file, at: date)
            }.value
            Journal.shared.note("backup", "made one: \(part.rawValue)")
            return file
        } catch {
            Journal.shared.note("backup", "couldn't make one: \(Journal.words(error))")
            outcome = Outcome(isGood: false, text: "The backup couldn't be made. Check that there's space on this phone.")
            return nil
        }
    }

    /// Looks into a file that was picked. Nothing changes yet.
    func open(_ file: URL) async {
        guard step == nil else { return }
        step = .reading
        defer { step = nil }
        do {
            opened = Picked(backup: try await Task.detached(priority: .userInitiated) { try file.lent { try Backup.Opened($0, in: .temporaryDirectory) } }.value)
        } catch { outcome = Outcome(isGood: false, text: (error as? Backup.Trouble ?? .isBroken).text) }
    }

    func restore(_ backup: Backup.Opened, _ way: Backup.Way) async {
        guard step == nil, backup.about.allows(way) else { return }
        guard !isBusy() else { return outcome = Outcome(isGood: false, text: "Your library is syncing. Try again when that's done.") }
        step = .bringing
        defer { step = nil }
        var words: [String] = []
        if way.needsLibrary {
            if way.replaces { onReplace() }
            let path = path
            do {
                let brought = try await Task.detached(priority: .userInitiated) { try backup.bring(into: path, replacing: way.replaces) }.value
                words = way.replaces ? ["Your library is as it was in the backup."] : [Self.told(brought)]
                if brought.ownFiles > 0 { words.append("\(counted(brought.ownFiles, "song is a file", "songs are files")) of your own that \(brought.ownFiles == 1 ? "isn't" : "aren't") on this phone: import \(brought.ownFiles == 1 ? "it" : "them") again.") }
            } catch {
                Journal.shared.note("backup", "couldn't bring one back: \(Journal.words(error))")
                return outcome = Outcome(isGood: false, text: "The backup couldn't be restored. Your library is as it was.")
            }
        }
        let hasSettings = way.needsSettings && backup.settings.map(put) == true
        if hasSettings { words.append(way == .settings ? "Your settings are as they were in the backup." : "So are your settings.") }
        Journal.shared.note("backup", "brought one back")
        await onRestore(way.needsLibrary, hasSettings)
        if way.replaces { words.append("Connect your accounts again if they aren't.") }
        outcome = Outcome(isGood: true, text: words.joined(separator: " "))
    }

    /// "Added 12 songs, 2 playlists and 40 plays."
    static func told(_ new: Backup.Brought) -> String {
        let parts = [(new.songs, "song", "songs"), (new.playlists, "playlist", "playlists"), (new.likes, "like", "likes"), (new.plays, "play", "plays"), (new.mixes, "mix", "mixes")].filter { $0.0 > 0 }.map { counted($0.0, $0.1, $0.2) }
        return parts.isEmpty ? "Everything in this backup is in your library already." : "Added \(parts.formatted(.list(type: .and).locale(Locale(identifier: "en_US"))))."
    }
}

extension Backup.Part: Identifiable {
    public var id: Self { self }
    /// In the order of Android's: the likes first, which is what most people want to carry.
    static let shown: [Self] = [.likes, .everything, .library, .settings]
    var fileName: String {
        switch self {
        case .likes: "Stash likes"
        case .everything: "Stash backup"
        case .library: "Stash library"
        case .settings: "Stash settings"
        }
    }
    var title: String {
        switch self {
        case .likes: "Liked songs only"
        case .everything: "Everything"
        case .library: "Library only"
        case .settings: "Settings only"
        }
    }
    var note: String {
        switch self {
        case .likes: "Everything you liked, and nothing else. Small file."
        case .everything: "Library and settings. Sign-ins can't be restored either way."
        case .library: "Songs, playlists and history. Settings are left out."
        case .settings: "Preferences with no library attached."
        }
    }
}

extension Backup.Way {
    var title: String {
        switch self {
        case .merge: "Merge into library"
        case .library: "Replace library only"
        case .settings: "Restore settings only"
        case .everything: "Replace everything"
        }
    }
    var note: String {
        switch self {
        case .merge: "Adds missing songs and playlists from the backup. Nothing is deleted or replaced; settings stay untouched."
        case .library: "Restores the backup's library. Your current settings are kept."
        case .settings: "Restores settings from the backup. Your current library is kept."
        case .everything: "Full restore as backed up. Replaces your entire library and all settings."
        }
    }
    var button: String {
        switch self {
        case .merge: "Merge"
        case .library: "Replace library"
        case .settings: "Restore settings"
        case .everything: "Overwrite all"
        }
    }
}

/// Settings › Library & Storage › Backup & transfer.
struct BackupCard: View {
    @Environment(Backups.self) private var backups
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album
    // `-sheet backup`, `restore`, `save` and `import`: for the screenshots and the tests.
    @State private var isChoosing = UserDefaults.standard.string(forKey: "sheet") == "backup"
    @State private var made: URL?
    @State private var isSaving = false
    @State private var isPicking = UserDefaults.standard.string(forKey: "sheet") == "import"

    var body: some View {
        @Bindable var backups = backups
        SettingsLabel("Backup & transfer")
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Backup").stashFont(.body)
                    Text("Settings and library in one file").stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary))
                }
                HStack(spacing: 10) {
                    button("Export backup", "square.and.arrow.up", isFilled: true) { isChoosing = true }
                    button("Import backup", "square.and.arrow.down", isFilled: false) { isPicking = true }
                }
                .disabled(backups.step != nil)
                if let step = backups.step {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text(step == .writing ? "Making the backup…" : step == .reading ? "Reading the backup…" : "Restoring…").stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary))
                    }
                }
            }
            .padding(15)
            .frame(maxWidth: .infinity, alignment: .leading)
            SettingsLine()
            AutoBackupRows()
        }
        .glassCard()
        .sheet(isPresented: $isChoosing) {
            BackupSheet(title: "Export backup", lead: "Choose what this backup should contain:", choices: Backup.Part.shown.map { .init(value: $0, title: $0.title, note: $0.note) }, first: .everything,
                        button: { _ in "Choose where to save it" }, isRisky: { _ in false }) { part in
                Task {
                    made = await backups.make(part)
                    isSaving = made != nil
                }
            }
            .stashTheme()
        }
        .fileMover(isPresented: $isSaving, file: made) { result in
            if case .success = result { backups.outcome = .init(isGood: true, text: "Your backup is saved. Keep it somewhere other than this phone.") }
        }
        .background {
            // Two of iOS's own file sheets on one view get in each other's way.
            Color.clear.fileImporter(isPresented: $isPicking, allowedContentTypes: [.data]) { result in
                if case .success(let file) = result { Task { await backups.open(file) } }
            }
        }
        .sheet(item: $backups.opened) { picked in
            let about = picked.backup.about, ways = Backup.Way.allCases.filter(about.allows)
            BackupSheet(title: "Import backup", lead: Self.words(about) + "\nChoose what this backup should restore:", choices: ways.map { .init(value: $0, title: $0.title, note: $0.note) }, first: ways.first ?? .merge,
                        button: { $0.button }, isRisky: { $0 != .merge }) { way in Task { await backups.restore(picked.backup, way) } }
                .stashTheme()
        }
        .alert(backups.outcome?.isGood == true ? "Done" : "That didn't work", isPresented: Binding { backups.outcome != nil } set: { if !$0 { backups.outcome = nil } }) { Button("OK") {} } message: { Text(backups.outcome?.text ?? "") }
        #if DEBUG
        .task {
            let sheet = UserDefaults.standard.string(forKey: "sheet")
            guard sheet == "restore" || sheet == "save", let file = await backups.make(.everything) else { return }
            if sheet == "save" { (made, isSaving) = (file, true) } else { await backups.open(file) }
        }
        #endif
    }

    /// "From December 30, 2026 · 120 songs · 4 playlists"
    static func words(_ about: Backup.About) -> String {
        let songs = about.part.hasLibrary ? [counted(about.songs, "song", "songs"), counted(about.playlists, "playlist", "playlists")] : []
        return (["From \(about.madeAt.formatted(.dateTime.month(.wide).day().year().locale(Locale(identifier: "en_US"))))"] + (about.part == .likes ? Array(songs.prefix(1)) : songs)).joined(separator: " · ")
    }

    private func button(_ title: LocalizedStringKey, _ icon: String, isFilled: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon).stashFont(.label).lineLimit(1).minimumScaleFactor(0.7).frame(maxWidth: .infinity, minHeight: 44)
                .foregroundStyle(isFilled ? album.onAccent : Color(palette.text)).background(isFilled ? album.accent : Color(palette.elevated), in: RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(Pressed())
    }
}

/// One of a few, with a button for it. What can't be undone says so.
private struct BackupSheet<Value: Hashable>: View {
    struct Choice { let value: Value, title, note: String }
    let title, lead: String
    let choices: [Choice]
    @State var first: Value
    let button: (Value) -> String
    let isRisky: (Value) -> Bool
    let go: (Value) -> Void
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text(title).stashFont(.titleSmall).accessibilityAddTraits(.isHeader)
                Text(lead).stashFont(.body).foregroundStyle(Color(palette.textSecondary)).padding(.top, 4).padding(.bottom, 8)
                ForEach(choices, id: \.value) { choice in
                    let isLit = choice.value == first
                    Button { first = choice.value } label: {
                        HStack(alignment: .top, spacing: 12) {
                            Circle().strokeBorder(isLit ? album.accent : Color(palette.textTertiary), lineWidth: 2).frame(width: 19, height: 19)
                                .overlay { if isLit { Circle().fill(album.accent).frame(width: 9, height: 9) } }.padding(.top, 2).accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(choice.title).stashFont(.body)
                                Text(choice.note).stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary))
                            }
                            Spacer(minLength: 0)
                        }
                        .multilineTextAlignment(.leading)
                        .padding(.vertical, 12)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isLit ? .isSelected : [])
                }
                if isRisky(first) { Text("This cannot be undone.").stashFont(.bodySmall).foregroundStyle(Color(Palette.error)).padding(.top, 4) }
                Button {
                    dismiss()
                    go(first)
                } label: {
                    Text(button(first)).stashFont(.bodyStrong).foregroundStyle(isRisky(first) ? .white : album.onAccent).frame(maxWidth: .infinity, minHeight: 48)
                        .background(isRisky(first) ? Color(Palette.error) : album.accent, in: Capsule())
                }
                .buttonStyle(Pressed())
                .padding(.top, 14)
                Button { dismiss() } label: { Text("Cancel").stashFont(.bodyStrong).foregroundStyle(Color(palette.textSecondary)).frame(maxWidth: .infinity, minHeight: 48) }.buttonStyle(Pressed())
            }
            .padding(.horizontal, 20)
            .padding(.top, 24)
            .padding(.bottom, 12)
        }
        .scrollBounceBehavior(.basedOnSize)
        .foregroundStyle(Color(palette.text))
        .presentationDetents([.height(560), .large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Color(palette.elevated))
    }
}
