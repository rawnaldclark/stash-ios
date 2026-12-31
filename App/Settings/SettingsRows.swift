import SwiftUI

/// The small rows that Android's settings pages are made of.
struct SettingsLabel: View {
    let title: String
    @Environment(\.album) private var album
    init(_ title: String) { self.title = title }

    var body: some View {
        Text(title)
            .textCase(.uppercase)
            .stashFont(.section)
            .kerning(1)
            .foregroundStyle(album.ink)
            .padding(.horizontal, 4)
            .padding(.top, 18)
            .padding(.bottom, 8)
            .accessibilityAddTraits(.isHeader)
    }
}

/// The hairline between two rows of a card.
struct SettingsLine: View {
    @Environment(\.palette) private var palette
    var body: some View { Rectangle().fill(Color(palette.glassBorder)).frame(height: 1) }
}

/// A row that says what is picked and opens the choices (Android's SettingsValueRow).
struct SettingsValueRow: View {
    let title, now: String
    var isOn = true
    var note = ""
    let open: () -> Void
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album

    var body: some View {
        Button(action: open) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).stashFont(.body).foregroundStyle(Color(palette.text))
                    if !note.isEmpty { Text(note).stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary)).multilineTextAlignment(.leading) }
                }
                Spacer(minLength: 0)
                Text(now).stashFont(.body).foregroundStyle(isOn ? album.ink : Color(palette.textSecondary)).lineLimit(1)
                Image(systemName: "chevron.right").font(.system(size: 13, weight: .medium)).foregroundStyle(Color(palette.textTertiary)).accessibilityHidden(true)
            }
            .padding(.horizontal, 15)
            .padding(.vertical, 14)
            .frame(minHeight: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isOn)
        .opacity(isOn ? 1 : 0.6)
    }
}

/// A row with a switch (Android's SettingsToggleRow).
struct SettingsToggleRow: View {
    let title, note: String
    @Binding var isOn: Bool
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album

    init(_ title: String, _ note: String, _ isOn: Binding<Bool>) { self.title = title; self.note = note; _isOn = isOn }

    var body: some View {
        Toggle(isOn: $isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).stashFont(.body).foregroundStyle(Color(palette.text))
                if !note.isEmpty { Text(note).stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary)) }
            }
        }
        .tint(album.accent)
        .padding(.horizontal, 15)
        .padding(.vertical, 14)
    }
}

/// Two choices side by side, the picked one lit (Android's SettingsSegmented).
struct SettingsSegments<Value: Hashable>: View {
    let choices: [(Value, String)]
    @Binding var picked: Value
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album

    var body: some View {
        HStack(spacing: 4) {
            ForEach(choices, id: \.0) { value, name in
                let lit = value == picked
                Button { picked = value } label: {
                    Text(name)
                        .stashFont(.bodyStrong)
                        .foregroundStyle(lit ? album.onAccent : Color(palette.textSecondary))
                        .frame(maxWidth: .infinity, minHeight: 40)
                        .background(lit ? album.accent : .clear, in: RoundedRectangle(cornerRadius: 10))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(lit ? .isSelected : [])
            }
        }
        .padding(4)
        .background(Color(palette.elevated), in: RoundedRectangle(cornerRadius: 14))
    }
}

extension View {
    /// The screenshots show the lower part of a long page too: `-at end`.
    func asPictured() -> some View { modifier(AsPictured()) }
}
private struct AsPictured: ViewModifier {
    @State private var isAtEnd = false
    func body(content: Content) -> some View {
        content.defaultScrollAnchor(isAtEnd ? .bottom : nil).id(isAtEnd).task {
            // Laid out anew once the tab bar's height is known: the end is behind it before.
            guard UserDefaults.standard.string(forKey: "at") == "end", (try? await Task.sleep(for: .seconds(1))) != nil else { return }
            isAtEnd = true
        }
    }
}
