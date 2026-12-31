import StashKit
import SwiftUI

/// A mix in the Library's list of playlists.
struct MixRow: View {
    let mix: Mix
    @Environment(Mixes.self) private var mixes
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(spacing: 14) {
            SongCover(track: mixes.cover(of: mix), side: 56)
            VStack(alignment: .leading, spacing: 2) {
                Text(mix.name).font(.custom("Inter-SemiBold", size: 16, relativeTo: .body))
                Text("Stash Mix · \(mix.line)").stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary))
            }
            .lineLimit(1)
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
    }
}

private extension Mix {
    var line: String { state == .building ? "building…" : songs.count == 1 ? "1 song" : "\(songs.count) songs" }
}

/// A mix's songs.
struct MixPage: View {
    let mix: Mix
    @Environment(Mixes.self) private var mixes
    @Environment(Player.self) private var player
    @Environment(Streams.self) private var streams
    @Environment(Sharing.self) private var sharing
    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss
    @State private var isEditing = false
    @State private var text: TextFile?
    @State private var selection = Picking()

    var body: some View {
        let now = mixes.all.first { $0.id == mix.id } ?? mix, tracks = mixes.tracks(of: now), isOnline = streams.isOnline
        let here = tracks.filter { isOnline || $0.stream == nil }
        VStack(spacing: 0) {
            HStack {
                IconButton("chevron.left", "Back", size: 19) { dismiss() }
                Spacer()
                Menu {
                    MixActions(mix: now, edit: { isEditing = true }, deleted: { dismiss() })
                    if Included.shareMix, !tracks.isEmpty { Button("Share mix", systemImage: "square.and.arrow.up") { sharing.opening = .init(now) } }
                    if !tracks.isEmpty { SaveAsText(text: $text) { tracks } }
                } label: {
                    Image(systemName: "ellipsis").font(.system(size: 19, weight: .medium)).frame(width: 48, height: 48).contentShape(Rectangle())
                }
                .accessibilityLabel("More options")
            }
            .foregroundStyle(Color(palette.text))
            .padding(.horizontal, 8)
            List {
                header(now, here).songRow()
                if tracks.isEmpty {
                    Text(now.state == .building ? "Its songs show up here as they're found." : "Nothing fits yet. Edit the mix to ask for something else.")
                        .stashFont(.body).foregroundStyle(Color(palette.textSecondary)).multilineTextAlignment(.center).padding(.top, 12).frame(maxWidth: .infinity).songRow()
                }
                ForEach(tracks) { track in
                    if isOnline || track.stream == nil {
                        SongRow(track: track) { player.play(here, from: here.firstIndex { $0.id == track.id } ?? 0, as: .mix(now)) }
                    } else { WaitingRow(title: track.title, artist: track.artist, art: track.stream?.artURL).songRow() }
                }
            }
            .stashList()
        }
        .background(Color(palette.background).ignoresSafeArea())
        .picks(here, with: selection, canDelete: false)
        .stashPage()
        .fullScreenCover(isPresented: $isEditing) { MixBuilder(mix: now).stashTheme() }
        .savesText($text, as: now.name)
    }

    private func header(_ now: Mix, _ here: [Track]) -> some View {
        VStack(spacing: 6) {
            SongCover(track: mixes.cover(of: now), side: 200, corner: 12)
            Text(now.name).stashFont(.headline).multilineTextAlignment(.center).padding(.top, 10).accessibilityAddTraits(.isHeader)
            Text(now.isDaily && !streams.isOnline ? "Go Online for today's finds" : now.isDaily ? "Updated daily · \(now.line)" : now.line).stashFont(.body).foregroundStyle(Color(palette.textSecondary))
            if !here.isEmpty { PlayButtons(tracks: here, list: .mix(now)) }
        }
        .frame(maxWidth: .infinity)
    }
}
