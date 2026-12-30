import StashKit
import SwiftUI

/// The card that opens a recap (Android's RecapDoorCard), on Home and in Your listening: the most played song's cover, blurred behind it, and what it is about.
struct RecapDoor: View {
    let offer: RecapOffer
    let cover: Track?
    var above = "Recap"
    let open: () -> Void
    @State private var colours: CoverPalette?

    var body: some View {
        let roles = colours?.roles(on: .dark) ?? .idle(on: .dark)
        Button(action: open) {
            HStack(spacing: 14) {
                SongCover(track: cover, side: 56, corner: 10)
                VStack(alignment: .leading, spacing: 2) {
                    Text(above).stashFont(.label).foregroundStyle(Color(roles.ink))
                    Text(offer.title).stashFont(.titleSmall)
                    Text(offer.line).stashFont(.bodySmall).foregroundStyle(.white.opacity(0.72))
                }
                .lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: "play.fill").font(.system(size: 17)).foregroundStyle(Color(roles.onAccent)).frame(width: 40, height: 40).background(Color(roles.accent), in: Circle())
            }
            .padding(12)
            .foregroundStyle(.white)
            .background { CoverGround(cover: cover) }
            .clipShape(RoundedRectangle(cornerRadius: 16))
            .contentShape(Rectangle())
        }
        .buttonStyle(Pressed())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(offer.title), \(offer.line). Opens your recap.")
        .accessibilityAddTraits(.isButton)
        .animation(.easeInOut(duration: 0.6), value: roles)
        .task(id: cover?.art) {
            let read = await cover?.colours()
            if !Task.isCancelled { colours = read }
        }
    }
}

/// Every recap there has been, as small tiles: "October", "so far · 82 plays".
struct PastRecaps: View {
    let all: [Recaps.Past]
    let today: Day
    var source = RecapSource.stash
    let open: (RecapPeriod) -> Void
    @Environment(\.palette) private var palette

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 10) {
                ForEach(all) { one in
                    let name = one.period.tileName(today), line = one.line(today, from: source)
                    Button { open(one.period) } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(name).stashFont(.section)
                            Text(line).stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary))
                        }
                        .lineLimit(1)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .glassCard()
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(Pressed())
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(source == .stash ? "Your \(name) recap, \(line)" : "Your \(name) on Last.fm, \(line)")
                    .accessibilityAddTraits(.isButton)
                }
            }
            .padding(.horizontal, 20)
        }
    }
}

extension View {
    /// A recap covers the whole screen, the mini player and the tab bar too.
    func recaps(_ period: Binding<RecapPeriod?>, from source: RecapSource = .stash) -> some View { fullScreenCover(item: period) { RecapPage(period: $0, source: source) } }
}
