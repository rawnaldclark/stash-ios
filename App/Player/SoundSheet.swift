import StashKit
import SwiftUI

/// Android's Sound sheet: the equalizer, whose curve is what you drag, and under it the volume boost.
struct SoundSheet: View {
    /// Opened for the boost, which a small phone has to scroll to.
    var atBoost = false
    @Environment(Sound.self) private var sound
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album
    @Environment(\.dismiss) private var dismiss
    @State private var isNaming = false
    /// The look that gets another name; nil while a new one gets its first.
    @State private var renamed: String?
    @State private var name = ""
    @State private var isFull = false

    var body: some View {
        let eq = sound.equalizer
        ScrollViewReader { sheet in
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                header(eq)
                looks(eq)
                SoundCurve().padding(.horizontal, 16)
                compare(eq)
                VStack(spacing: 0) {
                    ToneRow(name: "Bass", db: eq.bass) { db in sound.edit { $0.setBass(db) } }
                    ToneRow(name: "Treble", db: eq.treble) { db in sound.edit { $0.setTreble(db) } }
                }
                .padding(.horizontal, 16)
                buttons(eq)
                BoostPart().padding(.horizontal, 16).id("boost")
            }
            .padding(.top, 20)
            .padding(.bottom, 16)
        }
        .task {
            // Laid out first: until then there is nothing to go to.
            guard atBoost, (try? await Task.sleep(for: .milliseconds(350))) != nil else { return }
            withAnimation(.easeInOut(duration: 0.35)) { sheet.scrollTo("boost", anchor: .bottom) }
        }
        }
        .scrollBounceBehavior(.basedOnSize)
        .foregroundStyle(Color(palette.text))
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Color(palette.surface))
        // A hold never outlives the sheet.
        .onDisappear { sound.compare(false) }
        .alert(renamed == nil ? "Save as look" : "Rename look", isPresented: $isNaming) {
            TextField("Name", text: Binding { name } set: { name = String($0.prefix(Equalizer.longestName)) })
            Button("Cancel", role: .cancel) {}
            Button(renamed == nil ? "Save" : "Rename") {
                if let renamed { sound.rename(renamed, name) } else if !name.trimmingCharacters(in: .whitespaces).isEmpty { sound.edit { $0.save(as: name) } }
            }
        }
        .alert("You have \(Equalizer.mostLooks) saved looks. Delete one (press and hold it) to save another.", isPresented: $isFull) { Button("OK", role: .cancel) {} }
    }

    private func ask(_ now: String, for look: String?) {
        (name, renamed) = (now, look)
        isNaming = true
    }

    private func header(_ eq: Equalizer) -> some View {
        HStack(spacing: 8) {
            Text("Sound").stashFont(.title).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            Text("Equalizer").stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary)).accessibilityHidden(true)
            Toggle("Equalizer", isOn: Binding { eq.on } set: { sound.setOn($0) }).labelsHidden().tint(album.accent)
            Button { dismiss() } label: {
                Image(systemName: "xmark").font(.system(size: 16, weight: .medium)).frame(width: 44, height: 44).background(Color(palette.glass), in: Circle())
            }
            .buttonStyle(Pressed())
            .accessibilityLabel("Close")
        }
        .padding(.leading, 16)
        .padding(.trailing, 8)
    }

    private func looks(_ eq: Equalizer) -> some View {
        ScrollViewReader { row in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(Equalizer.builtIn + eq.looks) { look in
                        let isMine = eq.looks.contains { $0.id == look.id }
                        chip(look, isPicked: eq.look == look.id)
                            // With nothing in it there is no menu.
                            .contextMenu {
                                if isMine {
                                    Button("Rename", systemImage: "pencil") { ask(look.name, for: look.id) }
                                    Button("Delete", systemImage: "trash", role: .destructive) { sound.delete(look.id) }
                                }
                            }
                            .id(look.id)
                    }
                }
                .padding(.horizontal, 16)
            }
            .onChange(of: eq.look, initial: true) { _, now in if let now { withAnimation { row.scrollTo(now) } } }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Looks")
    }

    private func chip(_ look: Equalizer.Look, isPicked: Bool) -> some View {
        Button { sound.edit { $0.pick(look.id) } } label: {
            Text(verbatim: look.name)
                .stashFont(.label)
                .lineLimit(1)
                .padding(.horizontal, 16)
                .frame(minHeight: 44)
                .background(isPicked ? album.accent.opacity(0.2) : Color(palette.text).opacity(0.04), in: Capsule())
                .overlay { Capsule().strokeBorder(isPicked ? album.accent.opacity(0.75) : Color(palette.text).opacity(0.1)) }
                .contentShape(Capsule())
        }
        .buttonStyle(Pressed())
        .accessibilityAddTraits(isPicked ? .isSelected : [])
    }

    private func compare(_ eq: Equalizer) -> some View {
        HStack(spacing: 12) {
            Text(sound.isComparing ? "Without the equalizer, at the same loudness" : eq.on ? "" : sound.boost > 0 ? "Equalizer off." : "Equalizer off. You hear the song as it was made.")
                .stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary)).frame(maxWidth: .infinity, alignment: .leading)
            Label("Hold to compare", systemImage: "circle.lefthalf.filled")
                .stashFont(.label)
                .lineLimit(1)
                .padding(.horizontal, 16)
                .frame(minHeight: 44)
                .background(sound.isComparing ? album.accent.opacity(0.24) : Color(palette.text).opacity(0.05), in: Capsule())
                .overlay { Capsule().strokeBorder(sound.isComparing ? album.accent : Color(palette.text).opacity(0.14)) }
                .contentShape(Capsule())
                .fixedSize()
                .onLongPressGesture(minimumDuration: .infinity, maximumDistance: 60, perform: {}, onPressingChanged: { sound.compare($0) })
                .opacity(eq.on ? 1 : 0.4)
                .allowsHitTesting(eq.on)
                .accessibilityAddTraits(.isButton)
                .accessibilityValue(sound.isComparing ? "Comparing" : "")
                // VoiceOver can't hold: a double tap starts it, and another ends it.
                .accessibilityAction { sound.compare(!sound.isComparing) }
        }
        .padding(.horizontal, 16)
    }

    private func buttons(_ eq: Equalizer) -> some View {
        let saved = eq.savedLook
        return HStack(spacing: 10) {
            Button { sound.edit { $0.reset() } } label: {
                Label("Reset", systemImage: "arrow.counterclockwise")
                    .stashFont(.label)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .background(Color(palette.text).opacity(0.04), in: RoundedRectangle(cornerRadius: 14))
                    .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(Color(palette.text).opacity(0.12)) }
                    .contentShape(Rectangle())
            }
            Button { if eq.canSave { ask("", for: nil) } else { isFull = true } } label: {
                Text(saved.map { "Saved as \($0.name)" } ?? "Save as look")
                    .stashFont(.label)
                    .lineLimit(1)
                    .padding(.horizontal, 12)
                    .foregroundStyle(saved == nil ? album.onAccent : Color(palette.text))
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .background(album.accent.opacity(saved == nil ? 1 : 0.35), in: RoundedRectangle(cornerRadius: 14))
                    .contentShape(Rectangle())
            }
            .disabled(saved != nil)
        }
        .buttonStyle(Pressed())
        .padding(.horizontal, 16)
    }
}

/// The volume boost, under a line of its own: it isn't the equalizer's, whose switch, Reset and looks leave it alone. Below the slider what it does, and a word of care once it is up.
private struct BoostPart: View {
    @Environment(Sound.self) private var sound
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album

    private static let care = "Loud music can harm your hearing and small speakers. Songs that are already loud change less."

    var body: some View {
        let db = sound.boost
        VStack(alignment: .leading, spacing: 0) {
            Rectangle().fill(Color(palette.text).opacity(0.08)).frame(height: 1).padding(.bottom, 12)
            HStack {
                Text("Volume boost").stashFont(.body)
                Spacer(minLength: 0)
                Text(verbatim: VolumeBoost.words(db)).stashFont(.body).monospacedDigit().foregroundStyle(Color(db == 0 ? palette.textSecondary : palette.text))
            }
            .accessibilityHidden(true)
            GeometryReader { g in
                let width: Double = g.size.width - 16, x = width * Double(db) / Double(VolumeBoost.most)
                ZStack(alignment: .leading) {
                    Capsule().fill(Color(palette.text).opacity(0.14)).frame(height: 4)
                    Capsule().fill(album.accent).frame(width: db == 0 ? 0 : x + 8, height: 4)
                    Circle().fill(Color(palette.text)).frame(width: 16, height: 16).offset(x: x)
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { finger in
                        let share: Double = (finger.location.x - 8) / max(1, width)
                        sound.setBoost(Int((min(1, max(0, share)) * Double(VolumeBoost.most)).rounded()), isHeld: true)
                    }
                    .onEnded { _ in sound.setBoost(sound.boost) })
            }
            .frame(height: 44)
            .accessibilityElement()
            .accessibilityLabel("Volume boost")
            .accessibilityValue(VolumeBoost.words(db))
            .accessibilityAdjustableAction { sound.setBoost(db + ($0 == .increment ? 1 : -1)) }
            // The word of care keeps its room, so nothing moves when it comes.
            ZStack(alignment: .topLeading) {
                Text(Self.care).opacity(0).accessibilityHidden(true)
                Text(db > 0 ? Self.care : "Plays music louder than your phone's highest volume.").id(db > 0).transition(.opacity)
            }
            .stashFont(.bodySmall)
            .foregroundStyle(Color(palette.textSecondary))
            .fixedSize(horizontal: false, vertical: true)
            .animation(.easeInOut(duration: 0.35), value: db > 0)
        }
        // A finger that was still on it as the sheet went.
        .onDisappear { sound.setBoost(sound.boost) }
    }
}

/// Bass or Treble: a slider with its middle at 0, filled from there.
private struct ToneRow: View {
    let name: String
    let db: Double
    let set: (Double) -> Void
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album
    @ScaledMetric(relativeTo: .body) private var nameWidth = 52
    @ScaledMetric(relativeTo: .body) private var valueWidth = 60

    var body: some View {
        HStack(spacing: 12) {
            Text(name).stashFont(.body).frame(width: nameWidth, alignment: .leading)
            GeometryReader { g in
                let width: Double = g.size.width - 16, x = width * (db + 6) / 12
                ZStack(alignment: .leading) {
                    Capsule().fill(Color(palette.text).opacity(0.14)).frame(height: 4)
                    Rectangle().fill(Color(palette.text).opacity(0.3)).frame(width: 2, height: 12).offset(x: g.size.width / 2 - 1)
                    Capsule().fill(album.accent).frame(width: abs(x - width / 2), height: 4).offset(x: min(x, width / 2) + 8)
                    Circle().fill(Color(palette.text)).frame(width: 16, height: 16).offset(x: x)
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { finger in
                    let x: Double = finger.location.x - 8
                    set(x / width * 12 - 6)
                })
            }
            Text(verbatim: "\(Equalizer.words(db)) dB").stashFont(.body).monospacedDigit().foregroundStyle(Color(db == 0 ? palette.textSecondary : palette.text)).frame(width: valueWidth, alignment: .trailing)
        }
        .frame(minHeight: 44)
        .accessibilityElement()
        .accessibilityLabel(name)
        .accessibilityValue("\(Equalizer.words(db)) dB")
        .accessibilityAdjustableAction { set(db + ($0 == .increment ? 0.5 : -0.5)) }
    }
}
