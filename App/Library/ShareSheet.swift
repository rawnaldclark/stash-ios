import StashKit
import SwiftUI
import UIKit

/// Share: a link to the song that friends can open, or just its name (Android's ShareTrackSheet).
struct ShareSheet: View {
    let track: Track
    @Environment(Library.self) private var library
    @Environment(Pages.self) private var pages
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album
    @Environment(\.dismiss) private var dismiss
    @State private var linking: Task<Void, Never>?
    @State private var sent: Words?

    private struct Words: Identifiable { let text: String; var id: String { text } }

    var body: some View {
        let known = library.ids(of: track), song = SharedSong(track, ids: known.ids, cover: track.stream?.artURL ?? known.cover)
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Share “\(track.title)”").stashFont(.titleSmall).accessibilityAddTraits(.isHeader)
                Text(track.artist).stashFont(.body).foregroundStyle(Color(palette.textSecondary))
            }
            .lineLimit(1)
            .padding(.horizontal, 20)
            .padding(.top, 28)
            .padding(.bottom, 12)
            Divider().overlay(Color(palette.glassBorder))
            row("Stash link", "music.note", album.ink, isBusy: linking != nil) { link(song) }
            if let link = song.spotifyLink { row("Spotify link", "music.note", Color(Palette.spotify)) { send(song.words(with: link)) } }
            if let link = song.youTubeLink { row("YouTube Music link", "music.note", Color(Palette.youtube)) { send(song.words(with: link)) } }
            row("Song info only", "square.and.arrow.up", Color(palette.textSecondary)) { send(song.words) }
            Spacer(minLength: 0)
        }
        .foregroundStyle(Color(palette.text))
        .background(Color(palette.surface).ignoresSafeArea())
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
        .sheet(item: $sent) { words in
            SystemShare(text: words.text) { dismiss() }.ignoresSafeArea().presentationDetents([.medium, .large])
        }
        // Closed while the link is made: nothing is shared.
        .onDisappear { linking?.cancel() }
    }

    private func send(_ text: String) { sent = Words(text: text) }

    private func link(_ song: SharedSong) {
        guard linking == nil else { return }
        linking = Task {
            let link = await pages.links.link(for: song)
            linking = nil
            if !Task.isCancelled { send(song.words(with: link)) }
        }
    }

    private func row(_ title: LocalizedStringKey, _ icon: String, _ tint: Color, isBusy: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 16) {
                Image(systemName: icon).font(.system(size: 18)).foregroundStyle(tint).frame(width: 22)
                Text(title).stashFont(.body)
                Spacer(minLength: 0)
                if isBusy { ProgressView().tint(tint).accessibilityLabel("Making the link") }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isBusy)
    }
}

/// iOS's own share sheet.
private struct SystemShare: UIViewControllerRepresentable {
    let text: String
    let done: () -> Void

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let sheet = UIActivityViewController(activityItems: [text], applicationActivities: nil)
        // Only once it was sent: after a change of mind the choice of links is still there.
        sheet.completionWithItemsHandler = { _, isSent, _, _ in if isSent { done() } }
        return sheet
    }
    func updateUIViewController(_ sheet: UIActivityViewController, context: Context) {}
}
