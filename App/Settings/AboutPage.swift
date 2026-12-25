import StashKit
import SwiftUI

/// Settings › About & Help (Android's SettingsAboutScreen).
struct AboutPage: View {
    @Environment(Updates.self) private var updates
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album
    @State private var diagnosticsOpen = UserDefaults.standard.string(forKey: "page") == "diagnostics"
    @State private var noticesOpen = UserDefaults.standard.string(forKey: "sheet") == "notices"
    @State private var crash: URL?

    var body: some View {
        VStack(spacing: 0) {
            PageHeader(title: "About & Help")
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    label("About")
                    VStack(spacing: 0) {
                        info("Version", "\(Diagnostics.version) (\(Diagnostics.build))")
                        line
                        Button { Task { await updates.lookNow() } } label: { row("Check for updates", updateLine, opens: false) }.disabled(updates.isChecking)
                        line
                        info("License", "GPL-3.0")
                        line
                        Link(destination: URL(string: "https://github.com/rawnaldclark/Stash")!) { row("Star Stash on GitHub", "github.com/rawnaldclark/Stash") }
                        line
                        Button { noticesOpen = true } label: { row("Open-source notices", "The Inter and Space Grotesk fonts, and the Iconsax icons") }
                    }
                    .glassCard()
                    label("Help")
                    VStack(spacing: 0) {
                        Button { diagnosticsOpen = true } label: { row("Share diagnostics", "Logs and connection status, no passwords") }
                        line
                        if let crash {
                            ShareLink(item: crash, subject: Text("Stash crash report")) { row("Share latest crash report", "Attach the last crash to a bug report") }
                        } else { row("Share latest crash report", "No recent crashes.", opens: false) }
                    }
                    .glassCard()
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 16)
            }
            .clearsChrome()
        }
        .background(Color(palette.background).ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .navigationDestination(isPresented: $diagnosticsOpen) { DiagnosticsPage() }
        .sheet(isPresented: $noticesOpen) { NoticesSheet().stashTheme() }
        .onAppear { crash = Crashes.shared.files.first }
    }

    private var updateLine: String {
        if updates.isChecking { return "Checking…" }
        return switch updates.answer {
        case nil: "Once a day Stash looks by itself"
        case .latest?: "You're on the latest version (\(Diagnostics.version))"
        case .found(let update)?: "Update available: \(update.version)"
        case .failed?: "Couldn't check for updates. Try again later."
        }
    }

    private var line: some View { Rectangle().fill(Color(palette.glassBorder)).frame(height: 1) }

    private func label(_ title: String) -> some View {
        Text(title)
            .textCase(.uppercase)
            .stashFont(.section)
            .kerning(1)
            .foregroundStyle(album.ink)
            .padding(.horizontal, 4)
            .padding(.top, 18)
            .padding(.bottom, 8)
            .accessibilityAddTraits(.isHeader)
    }

    /// A row that only says something (Android's SettingsInfoRow).
    private func info(_ title: String, _ value: String) -> some View {
        HStack(spacing: 12) {
            Text(title).stashFont(.body).foregroundStyle(Color(palette.text))
            Spacer(minLength: 0)
            Text(value).stashFont(.body).foregroundStyle(Color(palette.textSecondary))
        }
        .padding(.horizontal, 15)
        .padding(.vertical, 14)
        .frame(minHeight: 48)
        .accessibilityElement(children: .combine)
    }

    /// A row that opens something (Android's SettingsNavRow).
    private func row(_ title: String, _ note: String, opens: Bool = true) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).stashFont(.body).foregroundStyle(Color(palette.text))
                Text(note).stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary))
            }
            Spacer(minLength: 0)
            if opens { Image(systemName: "chevron.right").font(.system(size: 13, weight: .medium)).foregroundStyle(Color(palette.textTertiary)).accessibilityHidden(true) }
        }
        .multilineTextAlignment(.leading)
        .padding(.horizontal, 15)
        .padding(.vertical, 14)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// The licences of what others made and Stash ships inside it.
private struct NoticesSheet: View {
    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss
    private let text = Bundle.main.url(forResource: "Notices", withExtension: "txt").flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Open-source notices").stashFont(.title).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                IconButton("xmark", "Close", size: 16) { dismiss() }
            }
            .padding(.leading, 20)
            .padding(.trailing, 8)
            .padding(.top, 12)
            ScrollView { Text(text).stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary)).frame(maxWidth: .infinity, alignment: .leading).padding(20) }
        }
        .presentationDragIndicator(.visible)
        .presentationBackground(Color(palette.elevated))
    }
}

/// Settings › About & Help › Diagnostics (Android's DiagnosticsPreviewScreen): the report, to read before it is shared.
struct DiagnosticsPage: View {
    @Environment(Library.self) private var library
    @Environment(Accounts.self) private var accounts
    @Environment(SyncModel.self) private var sync
    @Environment(Downloads.self) private var downloads
    @Environment(DownloadSettings.self) private var settings
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album
    @State private var shown: String?
    /// The report with the whole log, as the file that is shared.
    @State private var file: URL?
    @State private var copied = 0

    var body: some View {
        VStack(spacing: 0) {
            PageHeader(title: "Diagnostics")
            VStack(spacing: 12) {
                Text("Review what will be shared. No passwords or tokens are included. Share sends this report with the whole recent log as a text file; attach it to your GitHub issue.")
                    .stashFont(.bodySmall)
                    .foregroundStyle(Color(palette.textSecondary))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 4)
                ScrollView {
                    if let shown {
                        Text(shown)
                            .font(.system(size: 11, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12)
                    } else { ProgressView().padding(32).frame(maxWidth: .infinity) }
                }
                .glassCard()
                .clipShape(RoundedRectangle(cornerRadius: 16))
                HStack(spacing: 12) {
                    if let file {
                        ShareLink(item: file, subject: Text("Stash diagnostics")) { button("Share", filled: true) }
                    } else { button("Share", filled: true).opacity(0.5) }
                    Button {
                        UIPasteboard.general.string = shown
                        copied += 1
                    } label: { button(copied > 0 ? "Copied" : "Copy", filled: false) }
                    .disabled(shown == nil)
                }
                .buttonStyle(Pressed())
                Link(destination: URL(string: "https://github.com/rawnaldclark/Stash/issues/new?title=%5BiPhone%5D%20")!) {
                    Text("Open a GitHub issue").stashFont(.bodyStrong).foregroundStyle(album.ink).frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
                }
            }
            .padding(.horizontal, 16)
        }
        .clearsChrome()
        .background(Color(palette.background).ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .task {
            let report = await Diagnostics(library: library, accounts: accounts, sync: sync, downloads: downloads, settings: settings).report()
            shown = report.shown
            let place = URL.temporaryDirectory.appending(path: "stash-diagnostics.txt")
            if (try? Data(report.shared.utf8).write(to: place, options: .atomic)) != nil { file = place }
        }
        .task(id: copied) {
            guard copied > 0 else { return }
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { copied = 0 }
        }
    }

    private func button(_ title: String, filled: Bool) -> some View {
        Text(title)
            .stashFont(.bodyStrong)
            .foregroundStyle(filled ? album.onAccent : album.ink)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(filled ? album.accent : .clear, in: Capsule())
            .overlay { if !filled { Capsule().strokeBorder(Color(palette.glassBorderBright)) } }
            .contentShape(Capsule())
    }
}
