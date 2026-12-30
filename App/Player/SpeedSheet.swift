import StashKit
import SwiftUI

/// Android's SpeedSheet: the usual speeds, or one of one's own, which holds until Stash is closed, for every song. Below them Tuning, which stays.
struct SpeedSheet: View {
    @Environment(Player.self) private var player
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album
    @Environment(\.dynamicTypeSize) private var size
    @Environment(\.dismiss) private var dismiss
    @State private var isAsking = false
    @State private var typed = ""

    var body: some View {
        ScrollView {
            VStack(spacing: 4) {
                Text("Playback speed").stashFont(.titleSmall).accessibilityAddTraits(.isHeader)
                Text(verbatim: PlaybackSpeed.label(player.speed)).stashFont(.body).foregroundStyle(album.ink).padding(.bottom, 12)
                // Two to a row when the letters are large.
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: size.isAccessibilitySize ? 2 : 4), spacing: 8) {
                    ForEach(PlaybackSpeed.presets, id: \.self) { preset($0) }
                }
                Button {
                    typed = player.speed == 1 ? "" : String(PlaybackSpeed.words(player.speed).dropLast())
                    isAsking = true
                } label: {
                    HStack(spacing: 16) {
                        Image(systemName: "pencil").font(.system(size: 18)).frame(width: 26).accessibilityHidden(true)
                        Text("Custom").stashFont(.body)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 16)
                    .frame(minHeight: 48)
                    .background(Color(palette.glass), in: RoundedRectangle(cornerRadius: 12))
                    .contentShape(Rectangle())
                }
                .buttonStyle(Pressed())
                .padding(.top, 8)
                TuningChoices { dismiss() }.padding(.top, 20)
            }
            .padding(24)
        }
        .scrollBounceBehavior(.basedOnSize)
        .foregroundStyle(Color(palette.text))
        // Fully open: with Tuning's lines about the song, half the height cuts it off.
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Color(palette.elevated))
        .alert("Custom speed", isPresented: $isAsking) {
            TextField("Speed (0.1 – 4.0)", text: Binding { typed } set: { if let kept = PlaybackSpeed.typed($0) { typed = kept } }).keyboardType(.decimalPad)
            Button("Cancel", role: .cancel) {}
            Button("Set") { if let speed = PlaybackSpeed.parse(typed) { set(speed) } }
        } message: { Text("From 0.1 to 4.0 times the normal speed.") }
    }

    private func preset(_ speed: Double) -> some View {
        let isLit = player.speed == speed
        return Button { set(speed) } label: {
            Text(verbatim: PlaybackSpeed.label(speed))
                .stashFont(.label)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .foregroundStyle(isLit ? album.onAccent : Color(palette.text))
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(isLit ? album.accent : Color(palette.glass), in: RoundedRectangle(cornerRadius: 10))
                .contentShape(Rectangle())
        }
        .buttonStyle(Pressed())
        .accessibilityAddTraits(isLit ? .isSelected : [])
    }

    private func set(_ speed: Double) {
        player.setSpeed(speed)
        dismiss()
    }
}
