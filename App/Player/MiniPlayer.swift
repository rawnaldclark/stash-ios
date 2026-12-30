import StashKit
import SwiftUI

/// Android's MiniPlayer: a 60-high glass card over the tab bar. Swiping the song sideways skips.
struct MiniPlayer: View {
    static let height: CGFloat = 60
    static let margin: CGFloat = 8

    let open: () -> Void
    let openQueue: () -> Void
    @Environment(Player.self) private var player
    @Environment(Sessions.self) private var sessions
    @Environment(\.palette) private var palette
    @State private var drag: CGFloat = 0

    var body: some View {
        let room = sessions.now, isGuest = room.map { !$0.isHost } ?? false
        if let track = player.current {
            card {
                HStack(spacing: 10) {
                    SongCover(track: track, side: 44, corner: 6)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(track.title).stashFont(.bodyStrong)
                        Text(track.artist).stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary))
                    }
                    .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .offset(x: drag)
                .clipped()
                .contentShape(Rectangle())
                // Skipping is the host's.
                .gesture(swipe, including: isGuest ? .subviews : .all)
                .onTapGesture(perform: open)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isButton)
                .accessibilityHint("Opens the player")
                .accessibilityAction(named: "Previous song") { player.songBefore() }

                Group {
                    if let room { MiniFaces(room: room) }
                    IconButton("music.note.list", "Up next", size: 18, action: openQueue)
                        .foregroundStyle(Color(palette.textSecondary))
                    PlayButton(side: 40, glyph: 17).frame(width: 48, height: 48)
                    if !isGuest {
                        IconButton("forward.end.fill", "Next", size: 16) { player.next() }
                            .foregroundStyle(Color(palette.textSecondary))
                    }
                }
            }
        } else if let room {
            // It has no song yet.
            card {
                Button(action: open) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: room.title).stashFont(.bodyStrong)
                        Text(verbatim: room.words(.nothingPlays)).stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary))
                    }
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 8)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("Opens the player")
                MiniFaces(room: room).padding(.trailing, 8)
            }
        }
    }

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: 0, content: content)
            .foregroundStyle(Color(palette.text))
            .padding(.leading, 8)
            .padding(.trailing, 4)
            .frame(height: Self.height)
            .background {
                Rectangle().fill(.ultraThinMaterial).overlay(Color(palette.surface).opacity(0.7))
            }
            .overlay(alignment: .topLeading) { ProgressLine() }
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Color(palette.glassBorderBright)) }
            .shadow(color: .black.opacity(0.35), radius: 12, y: 8)
            .padding([.horizontal, .bottom], Self.margin)
    }

    private var swipe: some Gesture {
        DragGesture(minimumDistance: 12)
            .onChanged { drag = $0.translation.width * 0.6 }
            .onEnded { end in
                let reach = end.predictedEndTranslation.width
                if reach < -100 { player.next() } else if reach > 100 { player.songBefore() }
                withAnimation(.spring(duration: 0.25)) { drag = 0 }
            }
    }
}

/// Reads the position alone, so a tick redraws the line and not the card.
private struct ProgressLine: View {
    @Environment(Player.self) private var player
    @Environment(\.album) private var album
    var body: some View {
        GeometryReader { g in
            album.accent.frame(width: player.duration > 0 ? g.size.width * player.position / player.duration : 0, height: 2)
        }
        .frame(height: 2)
        .accessibilityHidden(true)
    }
}

struct PlayButton: View {
    let side: CGFloat
    let glyph: CGFloat
    @Environment(Player.self) private var player
    @Environment(\.album) private var album

    var body: some View {
        Button { player.toggle() } label: {
            ZStack {
                if player.isBuffering { ProgressView().tint(album.onAccent) } else {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill").font(.system(size: glyph)).foregroundStyle(album.onAccent)
                }
            }
            .frame(width: side, height: side)
            .background(album.accent, in: Circle())
        }
        .buttonStyle(Pressed())
        .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
        .accessibilityValue(player.isBuffering ? "Loading" : "")
    }
}

/// Android's pressScale.
struct Pressed: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// An icon in a 48-point target.
struct IconButton: View {
    let icon: String
    let name: LocalizedStringKey
    let size: CGFloat
    let action: () -> Void

    init(_ icon: String, _ name: LocalizedStringKey, size: CGFloat, action: @escaping () -> Void) {
        self.icon = icon
        self.name = name
        self.size = size
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: size, weight: .medium)).frame(width: 48, height: 48).contentShape(Rectangle())
        }
        .buttonStyle(Pressed())
        .accessibilityLabel(name)
    }
}
