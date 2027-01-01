import StashKit
import SwiftUI

/// Android's StashNavigationBar: 64 high, the label on the selected tab only, a pill that grows from its centre.
struct TabBar: View {
    static let height: CGFloat = 64
    @Binding var selection: StashTab
    @Environment(\.album) private var album
    @Environment(\.palette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 8) {
            ForEach(StashTab.allCases) { tab in
                Button {
                    if MoodTry.has("=later") { Task { try? await Task.sleep(for: .milliseconds(300)); selection = tab } } else { withAnimation(reduceMotion ? nil : .timingCurve(0.2, 0, 0, 1, duration: 0.18)) { selection = tab } }
                } label: {
                    item(tab, selected: tab == selection)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(tab.title))
                .accessibilityAddTraits(tab == selection ? .isSelected : [])
            }
        }
        .animation(MoodTry.has("scoped") ? .timingCurve(0.2, 0, 0, 1, duration: 0.18) : nil, value: MoodTry.has("scoped") ? selection : .home)
        .frame(height: Self.height)
        .background {
            Rectangle().fill(.ultraThinMaterial)
                .overlay(Color(palette.surface).opacity(0.84))
                .ignoresSafeArea(edges: .bottom)
        }
        .overlay(alignment: .top) { Color(palette.glassBorder).frame(height: 1) }
    }

    private func item(_ tab: StashTab, selected: Bool) -> some View {
        // The song's colour while it plays, as Android's selectedTab.
        let lit = album.isPlaying ? album.ink : Color(palette.accent)
        let ink = selected ? lit : Color(palette.textTertiary)
        return ZStack(alignment: .top) {
            Capsule()
                .fill(lit.opacity(0.16))
                .frame(width: 64, height: 32)
                .scaleEffect(x: selected ? 1 : 0.4)
                .opacity(selected ? 1 : 0)
                .offset(y: selected ? 6 : 16)
            Image(tab.icon).resizable().frame(width: 24, height: 24)
                .offset(y: selected ? 10 : 20)
            Text(tab.title)
                .font(.custom("Inter-Medium", fixedSize: 12))
                .lineLimit(1).fixedSize()
                .offset(y: 38)
                .opacity(selected ? 1 : 0)
        }
        .foregroundStyle(ink)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .contentShape(Rectangle())
    }
}
