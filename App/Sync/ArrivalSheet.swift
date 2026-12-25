import StashKit
import SwiftUI

/// "How should your music arrive?": asked once, before the first sync (Android's ArrivalSheet). Without an answer nothing runs, and it is asked again the next time.
struct ArrivalSheet: View {
    let services: [Service]
    /// Told true for "Stream everything".
    let choose: (Bool) -> Void
    @State private var streams = true
    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 14) {
                        ForEach(services) { service in
                            HStack(spacing: 6) {
                                Circle().fill(Color(service == .spotify ? Palette.spotify : Palette.youtube)).frame(width: 8, height: 8)
                                Text(service.name).stashFont(.label).foregroundStyle(Color(palette.textSecondary))
                            }
                        }
                    }
                    Text("How should your music arrive?").font(.custom("SpaceGrotesk-Medium", size: 24, relativeTo: .title)).accessibilityAddTraits(.isHeader)
                }
                option(true, "Stream everything", "Surface your library for streaming.", badge: "Recommended") { SleeveFan() }
                option(false, "Save to this phone", "Pick the playlists you want to download.") { PhoneArt() }
                Button {
                    dismiss()
                    choose(streams)
                } label: {
                    Text("Sync now").font(.custom("Inter-SemiBold", size: 16, relativeTo: .body)).foregroundStyle(Color(palette.background))
                        .frame(maxWidth: .infinity, minHeight: 56).background(Color(palette.text), in: Capsule())
                }
                .buttonStyle(Pressed())
                Text("Change it any time from the top of Sync.").stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary)).frame(maxWidth: .infinity)
            }
            .padding(.horizontal, 20)
            .padding(.top, 30)
            .padding(.bottom, 16)
        }
        .scrollBounceBehavior(.basedOnSize)
        .presentationDetents([.height(480), .large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Color(palette.elevated))
    }

    private func option(_ value: Bool, _ title: String, _ about: String, badge: String? = nil, @ViewBuilder art: () -> some View) -> some View {
        let isPicked = streams == value, shape = RoundedRectangle(cornerRadius: 22), accent = Color(palette.accent)
        return Button { streams = value } label: {
            HStack(spacing: 16) {
                art().frame(width: 64, height: 64)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(title).font(.custom("Inter-SemiBold", size: 16, relativeTo: .body))
                        if let badge {
                            Text(badge).font(.custom("Inter-SemiBold", size: 11, relativeTo: .caption2)).foregroundStyle(Color(palette.background))
                                .padding(.horizontal, 8).padding(.vertical, 3).background(accent, in: RoundedRectangle(cornerRadius: 10))
                        }
                    }
                    Text(about).stashFont(.body).foregroundStyle(Color(palette.textSecondary)).multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
            }
            .padding(16)
            .background(isPicked ? accent.opacity(0.16) : Color(palette.glass), in: shape)
            .overlay { if isPicked { shape.strokeBorder(accent, lineWidth: 2) } }
            .contentShape(shape)
        }
        .buttonStyle(Pressed())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isPicked ? [.isButton, .isSelected] : .isButton)
    }
}

/// Three sleeves, fanned out: everything shows up. Drawn, because someone new has no covers yet.
private struct SleeveFan: View {
    private static let sleeves: [(from: UInt32, to: UInt32, turn: Double, x: CGFloat, y: CGFloat)] = [
        (0xFFF2D06B, 0xFFB8862A, -10, 0, 10), (0xFFE2564B, 0xFF6B1B2A, -2, 12, 6), (0xFF6EC3D9, 0xFF1D3E66, 7, 24, 2),
    ]

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(0..<3, id: \.self) { n in
                let sleeve = Self.sleeves[n], side = CGFloat(40 + n * 2)
                RoundedRectangle(cornerRadius: 7)
                    .fill(LinearGradient(colors: [Color(ARGB(sleeve.from)), Color(ARGB(sleeve.to))], startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: side, height: side)
                    .shadow(color: .black.opacity(0.3), radius: 4, y: 2)
                    .rotationEffect(.degrees(sleeve.turn))
                    .offset(x: sleeve.x, y: sleeve.y)
            }
        }
        .frame(width: 64, height: 64, alignment: .topLeading)
        .accessibilityHidden(true)
    }
}

/// A phone with an arrow into it: kept here.
private struct PhoneArt: View {
    @Environment(\.palette) private var palette
    var body: some View {
        RoundedRectangle(cornerRadius: 9).strokeBorder(Color(palette.textSecondary).opacity(0.6), lineWidth: 2).frame(width: 36, height: 58)
            .overlay { Image(systemName: "arrow.down").font(.system(size: 16, weight: .semibold)).foregroundStyle(Color(palette.accent)) }
            .accessibilityHidden(true)
    }
}
