import Observation
import StashKit
import SwiftUI

/// Whether there is a newer Stash (Android's AppUpdates). iOS lets no app outside the App Store put itself up to date: Stash says so once for
/// each version, and AltStore or SideStore brings it, or the listener does.
@MainActor @Observable
final class Updates {
    enum Answer: Equatable { case latest, found(AppUpdate), failed }

    /// The one to tell the listener about, for the sheet.
    var offered: AppUpdate?
    private(set) var isChecking = false
    /// What the last look came to, for the row in Settings.
    private(set) var answer: Answer?

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let installed: (version: String, build: Int)
    @ObservationIgnored private let read: @Sendable () async throws -> Data
    private static let each = 86_400.0

    init(defaults: UserDefaults = .standard, installed: (version: String, build: Int) = (Diagnostics.version, Int(Diagnostics.build) ?? 0),
         read: @escaping @Sendable () async throws -> Data = { try await Updates.fetch() }) {
        self.defaults = defaults
        self.installed = installed
        self.read = read
    }

    /// Looks once a day. A version the listener has put away isn't offered again.
    func lookNowAndThen(at now: Date = Date()) async {
        if let last = defaults.object(forKey: "updateCheck") as? Date, abs(now.timeIntervalSince(last)) < Self.each { return }
        await look(at: now)
        guard case .found(let update) = answer, defaults.string(forKey: "updateSkipped") != update.id else { return }
        offered = update
    }

    /// Looks because the listener asks: what was put away counts too.
    func lookNow() async {
        await look(at: Date())
        if case .found(let update) = answer { offered = update }
    }

    func skip(_ update: AppUpdate) {
        defaults.set(update.id, forKey: "updateSkipped")
        offered = nil
    }

    private func look(at now: Date) async {
        guard !isChecking else { return }
        isChecking = true
        defer { isChecking = false }
        guard let data = try? await read(), let newest = AppUpdate(source: data) else { return answer = .failed }
        defaults.set(now, forKey: "updateCheck")
        answer = newest.isNewer(than: installed.version, build: installed.build) ? .found(newest) : .latest
        if case .found = answer { Journal.shared.note("app", "\(newest.id) is out") }
    }

    nonisolated static func fetch() async throws -> Data {
        // Asked of the server each time: GitHub keeps an answer for five minutes as it is.
        let request = URLRequest(url: AppUpdate.source, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return data
    }
}

/// A newer Stash: what is in it, and where it is (Android's UpdateSheet).
struct UpdateSheet: View {
    let update: AppUpdate
    @Environment(Updates.self) private var updates
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album
    @Environment(\.openURL) private var openURL
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Update available").stashFont(.bodyStrong).foregroundStyle(album.ink)
                        Text("Stash \(update.version)").stashFont(.headline).accessibilityAddTraits(.isHeader)
                        Text(facts).stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary))
                    }
                    if !update.notes.isEmpty { Text(update.notes).stashFont(.body) }
                    Text("AltStore and SideStore bring it to you: open yours and update Stash there. If you installed Stash another way, get the file from its page.")
                        .stashFont(.bodySmall)
                        .foregroundStyle(Color(palette.textSecondary))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(20)
                .padding(.top, 12)
            }
            .scrollBounceBehavior(.basedOnSize)
            VStack(spacing: 4) {
                Button { openURL(update.page) } label: {
                    Label("Open its page", systemImage: "arrow.up.right")
                        .stashFont(.bodyStrong)
                        .foregroundStyle(album.onAccent)
                        .frame(maxWidth: .infinity, minHeight: 50)
                        .background(album.accent, in: Capsule())
                        .contentShape(Capsule())
                }
                HStack(spacing: 8) {
                    quiet("Later") { dismiss() }
                    quiet("Skip this version") { updates.skip(update) }
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 12)
        }
        .buttonStyle(Pressed())
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Color(palette.elevated))
    }

    private var facts: String {
        let size = update.size > 0 ? " · \(update.size.formatted(.byteCount(style: .file)))" : ""
        return "You have \(Diagnostics.version)\(size)"
    }

    private func quiet(_ title: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).stashFont(.bodyStrong).foregroundStyle(Color(palette.textSecondary)).frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
        }
    }
}
