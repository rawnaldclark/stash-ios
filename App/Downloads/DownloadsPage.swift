import StashKit
import SwiftUI

/// What is being downloaded, what comes next, and how the last ones went (Android's DownloadManagementScreen).
struct DownloadsPage: View {
    @Environment(Downloads.self) private var downloads
    @Environment(Library.self) private var library
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album
    @Environment(\.dismiss) private var dismiss
    @State private var showsHistory = UserDefaults.standard.string(forKey: "list") == "history"
    @State private var clearing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            IconButton("chevron.left", "Back", size: 19) { dismiss() }.padding(.horizontal, 4).padding(.vertical, 8)
            VStack(alignment: .leading, spacing: 4) {
                Text("Downloads").stashFont(.headline).accessibilityAddTraits(.isHeader)
                Text(downloads.status).stashFont(.body).foregroundStyle(Color(palette.textSecondary))
                action.padding(.top, 8)
                HStack(spacing: 8) {
                    tab("Queue (\(downloads.waitingCount.formatted()))", history: false)
                    tab("History (\(downloads.ended.count))", history: true)
                }
                .padding(.top, 4)
            }
            .padding(.horizontal, 16)
            List { if showsHistory { history } else { queue } }
                .stashList()
                .overlay { if isEmpty { nothing } }
        }
        .background(Color(palette.background).ignoresSafeArea())
        .stashPage()
        .onAppear { downloads.refresh() }
        .alert("Clear queue?", isPresented: $clearing) {
            Button("Keep", role: .cancel) {}
            Button("Clear queue", role: .destructive) { downloads.cancelAll() }
        } message: {
            Text("Every waiting download is cancelled and the ones running now stop. To download them after all, turn their playlist off and on again, or tap them again in Search.")
        }
    }

    private var isEmpty: Bool { showsHistory ? downloads.ended.isEmpty : downloads.active.isEmpty && downloads.waiting.isEmpty }

    @ViewBuilder private var action: some View {
        if downloads.waitingCount > 0 {
            switch downloads.hold {
            case nil: if downloads.isRunning { wide("Pause", "pause.fill") { downloads.pause() } } else { wide("Resume downloads", "play.fill") { downloads.resume() } }
            case .paused, .full: wide("Resume downloads", "play.fill") { downloads.resume() }
            case .wifi, .busy, .youtube: wide("Download now", "arrow.down") { downloads.resume() }
            case .spent: if downloads.mayUseYouTube { wide("Use YouTube until then", "arrow.down") { downloads.useYouTube() } }
            case .connection: EmptyView()
            }
        }
    }

    @ViewBuilder private var queue: some View {
        if !downloads.active.isEmpty || !downloads.waiting.isEmpty {
            clear("Clear queue") { clearing = true }
            if !downloads.active.isEmpty {
                label("Downloading")
                ForEach(downloads.active) { a in row(a.item, Self.line(a.step), bar: a.step == .downloading ? a.progress : nil, isBusy: true) }
            }
            if !downloads.waiting.isEmpty {
                label("Up next")
                ForEach(Array(downloads.waiting.enumerated()), id: \.element.id) { n, d in row(d, "#\(n + 1) · Queued") }
                let more = downloads.queued - downloads.waiting.count
                if more > 0 { label("And \(more.formatted()) more") }
            }
        }
    }

    @ViewBuilder private var history: some View {
        if !downloads.ended.isEmpty {
            if downloads.failedCount > 0 { wide("Retry all failed (\(downloads.failedCount.formatted()))", "arrow.clockwise") { downloads.retry() }.item() }
            label("Recent")
            ForEach(downloads.ended) { d in
                if case .failed(let why) = d.state { row(d, why) } else { row(d, "Downloaded") }
            }
        }
    }

    private static func line(_ step: Downloads.Step) -> String {
        switch step {
        case .matching: "Finding a match"
        case .downloading: "Downloading"
        case .saving: "Adding metadata"
        }
    }

    // MARK: Parts

    private func row(_ d: Download, _ line: String, bar: Double? = nil, isBusy: Bool = false) -> some View {
        let song = d.song.song
        var failed = false, isDone = false
        switch d.state { case .failed: failed = true; case .done: isDone = true; case .waiting: break }
        return HStack(spacing: 12) {
            RemoteCover(url: song.artURL, size: 48).frame(width: 48, height: 48)
            VStack(alignment: .leading, spacing: 2) {
                Text(song.title).stashFont(.body).lineLimit(1)
                Text([song.artists.joined(separator: ", "), d.playlist ?? ""].filter { !$0.isEmpty }.joined(separator: " · "))
                    .stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary)).lineLimit(1)
                Text(line).stashFont(.label).foregroundStyle(failed ? Color(Palette.error) : album.ink).lineLimit(failed ? 3 : 1)
                if let bar { ProgressView(value: min(bar, 1)).tint(album.accent).padding(.top, 3).accessibilityLabel("Progress") }
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
            if failed {
                IconButton("arrow.clockwise", "Retry \(song.title)", size: 16) { downloads.retry(d.id) }
                IconButton("nosign", "Block \(song.title)", size: 16) { library.block([Track(streaming: d.song)]) }.foregroundStyle(Color(palette.textSecondary))
            } else if !isDone {
                IconButton("xmark", "Cancel \(song.title)", size: 15) { downloads.cancel(d.id) }
            }
        }
        .padding(.leading, 16)
        .padding(.trailing, isDone ? 16 : 6)
        .padding(.vertical, 10)
        .glassCard()
        .item()
    }

    private func tab(_ title: String, history: Bool) -> some View {
        let lit = showsHistory == history
        return Button { showsHistory = history } label: {
            Text(title)
                .stashFont(.bodyStrong)
                .foregroundStyle(Color(lit ? palette.background : palette.text))
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(Color(lit ? palette.text : palette.glassBorderBright), in: Capsule())
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(lit ? .isSelected : [])
    }

    private func wide(_ title: String, _ icon: String, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            Label(title, systemImage: icon)
                .stashFont(.bodyStrong)
                .frame(maxWidth: .infinity, minHeight: 44)
                .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Color(palette.glassBorderBright)) }
                .contentShape(Rectangle())
        }
        .buttonStyle(Pressed())
    }

    private func clear(_ title: String, _ act: @escaping () -> Void) -> some View {
        Button(action: act) { Text(title).stashFont(.bodyStrong).foregroundStyle(album.ink).frame(minHeight: 44).contentShape(Rectangle()) }
            .buttonStyle(Pressed())
            .frame(maxWidth: .infinity, alignment: .trailing)
            .item()
    }

    private func label(_ text: String) -> some View {
        Text(text).stashFont(.titleSmall).foregroundStyle(Color(palette.textSecondary)).accessibilityAddTraits(.isHeader).item()
    }

    private var nothing: some View {
        VStack(spacing: 4) {
            Image(systemName: "checkmark.circle.fill").font(.system(size: 56)).foregroundStyle(album.accent.opacity(0.4)).padding(.bottom, 12).accessibilityHidden(true)
            Text(showsHistory ? "No download history yet" : "No downloads in progress").stashFont(.titleSmall)
            Text(showsHistory ? "Completed and failed downloads will appear here." : "New downloads will appear here.")
                .stashFont(.body).foregroundStyle(Color(palette.textSecondary)).multilineTextAlignment(.center)
        }
        .padding(32)
    }
}

private extension View {
    func item() -> some View {
        listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16)).listRowBackground(Color.clear).listRowSeparator(.hidden)
    }
}
