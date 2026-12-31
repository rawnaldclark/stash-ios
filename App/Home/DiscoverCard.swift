import StashKit
import SwiftUI

/// The top of Home: Daily Discover and the listener's own mixes, a page each, with dots under them (Android's Discover pager).
struct DiscoverPager: View {
    let mixes: [Mix]
    let open: (Mix) -> Void
    let edit: (Mix?) -> Void
    @State private var page: Int64?
    @State private var isReordering = false
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album

    var body: some View {
        VStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 10) {
                    ForEach(mixes) { mix in
                        Group {
                            if mix.isDaily, mix.state != .ready { BuildingCard() } else { DiscoverCard(mix: mix, open: { open(mix) }, edit: edit, reorder: mixes.count > 1 ? { isReordering = true } : nil) }
                        }
                        .containerRelativeFrame(.horizontal)
                    }
                }
                .scrollTargetLayout()
            }
            .contentMargins(.horizontal, 16, for: .scrollContent)
            .scrollTargetBehavior(.viewAligned)
            .scrollPosition(id: $page)
            .frame(height: DiscoverFrame<EmptyView>.height)
            if mixes.count > 1 {
                let now = mixes.contains { $0.id == page } ? page : mixes.first?.id
                HStack(spacing: 6) {
                    ForEach(mixes) { mix in Circle().fill(mix.id == now ? album.ink : Color(palette.textSecondary).opacity(0.35)).frame(width: 6, height: 6) }
                }
                .accessibilityHidden(true)
            }
        }
        .padding(.top, 6)
        .sheet(isPresented: $isReordering) { ReorderCardsSheet(cards: mixes).stashTheme() }
    }
}

/// The card's ground: its cover blurred and darkened from the left, or the album's colour without one (Android's DiscoverHeroFrame). Dark in both looks, so what is on
/// it is light.
private struct DiscoverFrame<Content: View>: View {
    static var height: CGFloat { 104 }
    let cover: Track?
    @ViewBuilder let content: Content

    var body: some View {
        HStack(spacing: 0) { content }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: Self.height)
            .foregroundStyle(.white)
            .background { CoverGround(cover: cover) }
            .clipShape(RoundedRectangle(cornerRadius: 16))
            .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 16))
            // The card has the height of its cover: words much larger than this would be cut off.
            .dynamicTypeSize(...DynamicTypeSize.xLarge)
    }
}

/// A cover blurred and darkened from the left, or the album's colour without one (Android's BlurredCoverBackdrop).
struct CoverGround: View {
    let cover: Track?
    @Environment(\.album) private var album

    var body: some View {
        ZStack {
            if let cover { Color.clear.overlay { SongCover(track: cover, side: 400, corner: 0).blur(radius: 24) } } else {
                LinearGradient(colors: [album.accent, Color(Palette.dark.background)], startPoint: .topLeading, endPoint: .bottomTrailing)
            }
            LinearGradient(colors: [.black.opacity(0.6), .black.opacity(0.25)], startPoint: .leading, endPoint: .trailing)
        }
    }
}

/// What the card says: a line in the cover's own colour, the name on up to two lines, and one more.
private struct DiscoverText: View {
    let above, title, below: String
    let ink: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(above).stashFont(.label).foregroundStyle(ink).lineLimit(1)
            Text(title).font(.custom("SpaceGrotesk-Medium", size: 18, relativeTo: .title3)).lineLimit(2)
            if !below.isEmpty { Text(below).stashFont(.bodySmall).foregroundStyle(.white.opacity(0.72)).lineLimit(1) }
        }
        .multilineTextAlignment(.leading)
    }
}

/// A mix on Home (Android's DiscoverHeroCard): a tap opens it, the disc plays it, and holding it shows what else can be done.
private struct DiscoverCard: View {
    let mix: Mix
    let open: () -> Void
    let edit: (Mix?) -> Void
    /// Nil when there is no other card.
    let reorder: (() -> Void)?
    @Environment(Mixes.self) private var mixes
    @Environment(Player.self) private var player
    @Environment(Library.self) private var library
    @Environment(Streams.self) private var streams
    @State private var colours: CoverPalette?

    private var below: String {
        if mix.isDaily, !streams.isOnline { return "Go Online for today's finds" }
        return switch mix.state {
        case .building: "building…"
        case .empty: "empty — edit to fill"
        case .ready: mix.songs.count == 1 ? "1 track" : "\(mix.songs.count) tracks"
        }
    }

    var body: some View {
        let cover = mixes.cover(of: mix), roles = colours?.roles(on: .dark) ?? .idle(on: .dark)
        ZStack(alignment: .trailing) {
            Button(action: open) {
                DiscoverFrame(cover: cover) {
                    SongCover(track: cover, side: 80, corner: 10)
                    DiscoverText(above: mix.isDaily ? "Updated daily" : "Your mix", title: mix.name, below: below, ink: Color(roles.ink)).padding(.leading, 14).padding(.trailing, 56)
                    Spacer(minLength: 0)
                }
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            VStack(spacing: 0) {
                Button(action: play) {
                    Image(systemName: "play.fill").font(.system(size: 19)).foregroundStyle(Color(roles.onAccent)).frame(width: 44, height: 44).background(Color(roles.accent), in: Circle())
                }
                .accessibilityLabel("Play \(mix.name)")
                if mix.isDaily {
                    // The ring is small, and its touch goes on to the end of the cover.
                    Button { edit(nil) } label: {
                        Image(systemName: "plus").font(.system(size: 13, weight: .medium)).foregroundStyle(.white.opacity(0.85))
                            .frame(width: 28, height: 28)
                            .overlay { Circle().strokeBorder(.white.opacity(0.85)) }
                            .frame(width: 44, height: 36)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("Create a mix")
                }
            }
            .buttonStyle(Pressed())
            .padding(.trailing, 12)
        }
        .contextMenu { MixActions(mix: mix, edit: { edit(mix) }, open: open, reorder: reorder) }
        .animation(.easeInOut(duration: 0.6), value: roles)
        .task(id: cover?.art) {
            let read = await cover?.colours()
            if !Task.isCancelled { colours = read }
        }
    }

    private func play() {
        let here = mixes.tracks(of: mix).filter { streams.isOnline || $0.stream == nil }
        if here.isEmpty { library.message = mix.songs.isEmpty ? "This mix has no songs yet." : Streams.Refusal.offline.words } else { player.play(here, as: .mix(mix)) }
    }
}

/// What can be done with a mix, in Android's words and order.
struct MixActions: View {
    let mix: Mix
    let edit: () -> Void
    /// Nil on the mix's own page.
    var open: (() -> Void)?
    var reorder: (() -> Void)?
    var deleted: () -> Void = {}
    @Environment(Mixes.self) private var mixes
    @Environment(Sharing.self) private var sharing

    var body: some View {
        Button(mix.isDaily ? "Refresh" : "Refresh this mix", systemImage: "arrow.clockwise") { Task { await mixes.refresh(mix) } }
        if mix.isDaily {
            if open != nil { Button("Minimize for now", systemImage: "eye.slash") { mixes.isMinimized = true } }
        } else {
            Button("Edit mix", systemImage: "pencil", action: edit)
            Button("Delete mix", systemImage: "trash", role: .destructive) {
                deleted()
                Task { await mixes.delete(mix) }
            }
            Button(mix.isHidden ? "Show on Home" : "Hide from Home", systemImage: mix.isHidden ? "plus.circle" : "minus.circle") { Task { await mixes.setHidden(mix, !mix.isHidden) } }
            if let open { Button("Open", systemImage: "play", action: open) }
        }
        if Included.shareMix, open != nil, !mix.songs.isEmpty { Button("Share mix", systemImage: "square.and.arrow.up") { sharing.opening = .init(mix) } }
        if let reorder { Button("Reorder cards", systemImage: "arrow.up.arrow.down", action: reorder) }
    }
}

/// Daily Discover's place while it is being made (Android's DailyDiscoverBuildingCard).
private struct BuildingCard: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isLit = false

    var body: some View {
        DiscoverFrame(cover: nil) {
            RoundedRectangle(cornerRadius: 10).fill(Color(Palette.dark.elevated)).frame(width: 80, height: 80)
                .overlay { RoundedRectangle(cornerRadius: 10).fill(.white.opacity(isLit ? 0.14 : 0.04)) }
            DiscoverText(above: "Updated daily", title: "Building your Daily Discover…", below: "Fresh finds from what you listen to.", ink: Color(AlbumRoles.idle(on: .dark).ink))
                .padding(.leading, 14)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 0.9).repeatForever()) { isLit = true }
        }
    }
}
