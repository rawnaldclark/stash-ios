import StashKit
import SwiftUI

/// Cover, title with the lossless badge, artist.
struct SongText: View {
    let track: Track
    let isCurrent: Bool
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album

    var body: some View {
        HStack(spacing: 12) {
            SongCover(track: track, side: 48)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(track.title).stashFont(.body).foregroundStyle(isCurrent ? album.ink : Color(palette.text))
                    if track.isLossless { LosslessBadge(format: track.format) }
                }
                Text(track.artist).stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary))
            }
            .lineLimit(1)
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
    }
}

/// A song that can't play now: it isn't on this phone, and Stash is Offline.
struct WaitingRow: View {
    let title, artist: String
    let art: String?
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(spacing: 12) {
            RemoteCover(url: art, size: 48).frame(width: 48, height: 48)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).stashFont(.body)
                Text(artist).stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary))
            }
            .lineLimit(1)
            Spacer(minLength: 0)
        }
        .opacity(0.55)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Not on this phone yet")
    }
}

/// Android's FlacBadge, in its own rose that never follows the album.
private struct LosslessBadge: View {
    let format: String
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let dark = scheme == .dark
        Text(format)
            .font(.custom("Inter-Medium", size: 11, relativeTo: .caption2))
            .foregroundStyle(Color(ARGB(dark ? 0xFFFFD8E4 : 0xFF31111D)))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Color(ARGB(dark ? 0xFF633B48 : 0xFFFFD8E4)), in: RoundedRectangle(cornerRadius: 4))
            .fixedSize()
    }
}

/// A song in a list: tap plays, the dots (or holding) open what else can be done.
struct SongRow: View {
    let track: Track
    /// Takes it out of the listener's own playlist whose page this is.
    var take: (() -> Void)?
    /// When it was heard, in place of how long it is; and what takes that play out of History.
    var time: String?
    var forget: (() -> Void)?
    let play: () -> Void
    @Environment(Player.self) private var player
    @Environment(Library.self) private var library
    @Environment(Downloads.self) private var downloads
    @Environment(SyncModel.self) private var sync
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album
    @State private var deleting = false

    var body: some View {
        let isCurrent = player.current?.id == track.id
        HStack(spacing: 8) {
            Button(action: play) {
                HStack(spacing: 8) {
                    SongText(track: track, isCurrent: isCurrent)
                    if isCurrent {
                        Image(systemName: "waveform").foregroundStyle(album.ink).accessibilityLabel("Playing")
                    } else {
                        Text(time ?? clock(Double(track.durationMs) / 1000)).stashFont(.bodySmall).foregroundStyle(Color(palette.textTertiary))
                    }
                }
            }
            .buttonStyle(.plain)
            Menu { actions } label: {
                Image(systemName: "ellipsis")
                    .rotationEffect(.degrees(90))
                    .font(.system(size: 15))
                    .foregroundStyle(Color(palette.textTertiary))
                    .frame(width: 32, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("More options")
        }
        .songRow(tint: isCurrent ? album.ink.opacity(0.06) : .clear)
        .contextMenu { actions }
        .confirmationDialog("Delete \(track.title)?", isPresented: $deleting, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                player.forget(track)
                library.delete(track)
            }
        } message: {
            Text("The file is removed from this iPhone.")
        }
    }

    @ViewBuilder private var actions: some View {
        Button("Play next", systemImage: "text.line.first.and.arrowtriangle.forward") { player.playNext(track) }
        Button("Add to queue", systemImage: "text.append") { player.addToQueue(track) }
        Button(track.isLiked ? "Remove from Liked Songs" : "Add to Liked Songs", systemImage: track.isLiked ? "checkmark.circle.fill" : "plus.circle") {
            library.toggleLike(track)
        }
        StartRadioButton { .song(track) }
        SaveButton { sync.saving = track }
        if let song = track.stream?.id { Button("Download", systemImage: "arrow.down.circle") { downloads.want(song) } }
        PageButtons(song: PageSong(track.title, by: track.artist, album: track.album)) { track }
        if let take { TakeButton(action: take) }
        if let forget { ForgetButton(action: forget) }
        if track.isHere { Button("Delete", systemImage: "trash", role: .destructive) { deleting = true } }
    }
}

/// Rows of a song's menu.
struct SaveButton: View {
    let action: () -> Void
    var body: some View { Button("Save to Playlist", systemImage: "text.badge.plus", action: action) }
}

struct TakeButton: View {
    let action: () -> Void
    var body: some View { Button("Remove from this playlist", systemImage: "minus.circle", action: action) }
}

extension View {
    /// Android's row: 20 in from the sides, 10 above and below, no lines between.
    func songRow(tint: Color = .clear) -> some View {
        listRowInsets(EdgeInsets(top: 10, leading: 20, bottom: 10, trailing: 12))
            .listRowBackground(tint)
            .listRowSeparator(.hidden)
            .buttonStyle(.plain)
    }
}
