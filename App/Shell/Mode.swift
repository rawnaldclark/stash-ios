import SwiftUI

/// Android's StreamingModeChip: a quiet globe while Online; Offline, the mode that hides songs, says so. A tap opens the choice.
struct ModeChip: View {
    @Environment(Streams.self) private var streams
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isOpen = false
    @State private var explains = false
    @AppStorage("onlineExplained") private var isExplained = false

    var body: some View {
        let isOnline = streams.isOnline
        Button { isOpen = true } label: {
            HStack(spacing: 8) {
                Image(systemName: isOnline ? "globe" : "arrow.down.circle.fill")
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(Color(isOnline ? palette.textSecondary : palette.text))
                if !isOnline {
                    Text("Offline").font(.custom("Inter-SemiBold", size: 14, relativeTo: .body)).foregroundStyle(Color(palette.text)).padding(.trailing, 6)
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 36)
            .background(isOnline ? Color.clear : album.accent.opacity(0.16), in: Capsule())
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(Pressed())
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: isOnline)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(isOnline ? "Online. Songs that aren't downloaded stream" : "Offline. Only downloaded songs play")
        .accessibilityHint("Change mode")
        .accessibilityAddTraits(.isButton)
        .sheet(isPresented: $isOpen, onDismiss: explain) { ModeSheet().stashTheme() }
        .alert("Online", isPresented: $explains) { Button("Got it") {} } message: {
            Text("Everything in your library plays, and songs that aren't on this phone stream. Playlists you save still download.\n\nSwitch to Offline any time: it plays only your downloads.")
        }
        // `-sheet mode`: for the screenshots.
        .onAppear { if UserDefaults.standard.string(forKey: "sheet") == "mode" { isOpen = true } }
    }

    /// Once, the first time the listener goes Online (Android's StreamingDisclosureDialog).
    private func explain() {
        guard streams.isOnline, !isExplained else { return }
        isExplained = true
        explains = true
    }
}

/// Android's StreamingModeSheet: two tiles, each with what it does under its word. Picking one closes the sheet.
private struct ModeSheet: View {
    @Environment(Streams.self) private var streams
    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 16) {
            Text("Online or offline").stashFont(.titleSmall).accessibilityAddTraits(.isHeader)
            HStack(spacing: 8) {
                tile("globe", "Online", "Streams and plays downloads", true)
                tile("arrow.down.circle", "Offline", "Downloads only", false)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 20)
        .padding(.top, 30)
        .padding(.bottom, 16)
        .frame(maxHeight: .infinity, alignment: .top)
        .presentationDetents([.height(250)])
        .presentationDragIndicator(.visible)
        .presentationBackground(Color(palette.elevated))
    }

    private func tile(_ icon: String, _ name: String, _ caption: String, _ isOnline: Bool) -> some View {
        let lit = streams.isOnline == isOnline, ink = Color(palette.text)
        return Button {
            streams.isOnline = isOnline
            dismiss()
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Image(systemName: icon).font(.system(size: 24)).foregroundStyle(ink.opacity(lit ? 1 : 0.6)).padding(.bottom, 10)
                Text(name).font(.custom("Inter-SemiBold", size: 16, relativeTo: .body)).foregroundStyle(ink.opacity(lit ? 1 : 0.8))
                Text(caption).stashFont(.body).foregroundStyle(Color(palette.textSecondary)).multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
            .padding(14)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(ink.opacity(lit ? 0.08 : 0.04), in: RoundedRectangle(cornerRadius: 16))
            .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(ink.opacity(lit ? 1 : 0.07), lineWidth: lit ? 1.5 : 1) }
            .overlay(alignment: .topTrailing) {
                if lit { Image(systemName: "checkmark.circle.fill").font(.system(size: 20)).foregroundStyle(ink).padding(12) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(Pressed())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(lit ? [.isButton, .isSelected] : .isButton)
    }
}
