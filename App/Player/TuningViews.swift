import StashKit
import SwiftUI

/// Tuning in the sheet with the speeds (Android's speed sheet): 440, 432, 444 or a value of one's own, and what it did to the song that is on.
struct TuningChoices: View {
    let done: () -> Void
    @Environment(Tuner.self) private var tuner
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album
    @State private var isAsking = false
    @State private var typed = ""

    var body: some View {
        let isOwn = !Tuning.quick.contains(tuner.hz)
        VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: "Tuning · \(Tuning.name(tuner.hz))").stashFont(.bodyStrong).accessibilityAddTraits(.isHeader)
            HStack(spacing: 8) {
                ForEach(Tuning.quick, id: \.self) { hz in
                    TuningChip(name: Tuning.number(hz), isLit: tuner.hz == hz) {
                        tuner.hz = hz
                        done()
                    }
                }
                TuningChip(name: isOwn ? Tuning.number(tuner.hz) : "Custom", isLit: isOwn) {
                    typed = isOwn ? Tuning.number(tuner.hz) : ""
                    isAsking = true
                }
            }
            if let line = tuner.line {
                Text(line).stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary)).fixedSize(horizontal: false, vertical: true)
                if let output = tuner.output {
                    Text(output.line()).stashFont(.bodySmall).foregroundStyle(output.isRight ? album.ink : Color(palette.textSecondary))
                }
                if tuner.canMeasure {
                    Button { tuner.measureAgain() } label: {
                        Text(tuner.isMeasuring ? "Measuring…" : "Measure again").stashFont(.bodyStrong).foregroundStyle(album.ink).frame(minHeight: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(Pressed())
                    .disabled(tuner.isMeasuring)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear { tuner.look(true) }
        .onDisappear { tuner.look(false) }
        .alert("Custom tuning", isPresented: $isAsking) {
            TextField("Exact Hz", text: Binding { typed } set: { if let kept = Tuning.typed($0) { typed = kept } }).keyboardType(.decimalPad)
            Button("Cancel", role: .cancel) {}
            Button("Set") {
                guard let hz = Tuning.parse(typed).sets else { return }
                tuner.hz = hz
                done()
            }
        } message: { Text(Tuning.anyValue()) }
    }
}

private struct TuningChip: View {
    let name: String
    let isLit: Bool
    let tap: () -> Void
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album

    var body: some View {
        Button(action: tap) {
            Text(verbatim: name)
                .stashFont(.label)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .foregroundStyle(isLit ? album.onAccent : Color(palette.text))
                .padding(.horizontal, 6)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(isLit ? album.accent : Color(palette.glass), in: RoundedRectangle(cornerRadius: 10))
                .contentShape(Rectangle())
        }
        .buttonStyle(Pressed())
        .accessibilityAddTraits(isLit ? .isSelected : [])
    }
}

/// Settings › Audio & Quality › Tuning (Android's TuningSection): the usual pitches, any other on a slider, and an exact number.
struct TuningRow: View {
    let open: () -> Void
    @Environment(Tuner.self) private var tuner

    var body: some View {
        SettingsValueRow(title: "Tuning", now: Tuning.name(tuner.hz),
                         note: !Tuning.isRetuned(tuner.hz) ? "" : "A little \(tuner.hz < Tuning.standard ? "lower" : "higher") in pitch. Same speed.", open: open)
    }
}

struct TuningSheet: View {
    @Environment(Tuner.self) private var tuner
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album
    /// Where the slider is while a finger is on it: the music follows once it is let go.
    @State private var dragged: Double?
    @State private var isDragging = false
    @State private var typed = ""
    @FocusState private var isTyping: Bool

    var body: some View {
        let hz = dragged ?? tuner.hz, entry = Tuning.parse(typed)
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("Tuning").stashFont(.titleSmall).accessibilityAddTraits(.isHeader)
                Text(verbatim: Tuning.name(hz)).font(.custom("SpaceGrotesk-Medium", size: 26, relativeTo: .title)).foregroundStyle(album.ink).padding(.top, 4)
                Text(verbatim: Tuning.offset(hz)).stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary)).padding(.bottom, 14)
                Flow {
                    ForEach(Tuning.presets, id: \.self) { preset in
                        TuningChip(name: Tuning.label(preset), isLit: hz == preset) { set(preset) }.fixedSize()
                    }
                }
                Slider(value: Binding { hz } set: { show(Tuning.sane($0)) }, in: Tuning.range) {
                    isDragging = $0
                    if !$0 { set(dragged ?? tuner.hz) }
                }
                    .tint(album.accent)
                    .accessibilityLabel("Tuning reference")
                    .accessibilityValue(Tuning.name(hz))
                    .padding(.vertical, 12)
                HStack(spacing: 12) {
                    HStack(spacing: 6) {
                        TextField("Exact Hz", text: Binding { typed } set: { if let kept = Tuning.typed($0) { typed = kept } })
                            .keyboardType(.decimalPad)
                            .focused($isTyping)
                            .onSubmit { submit(entry.sets) }
                        Text("Hz").foregroundStyle(Color(palette.textSecondary)).accessibilityHidden(true)
                    }
                    .stashFont(.body)
                    .padding(.horizontal, 14)
                    .frame(minHeight: 48)
                    .background(Color(palette.glass), in: RoundedRectangle(cornerRadius: 12))
                    Button { submit(entry.sets) } label: { Text("Set").stashFont(.bodyStrong).foregroundStyle(album.ink).frame(minWidth: 48, minHeight: 48).contentShape(Rectangle()) }
                        .buttonStyle(Pressed())
                        .disabled(entry.sets == nil)
                        .opacity(entry.sets == nil ? 0.5 : 1)
                }
                // What stands above the slider already needn't be said twice.
                Text(verbatim: entry.sets == hz ? Tuning.anyValue() : entry.note).stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary)).padding(.top, 6)
                Button { set(Tuning.standard) } label: {
                    Text(verbatim: "Back to \(Tuning.number(Tuning.standard))").stashFont(.bodyStrong).foregroundStyle(album.ink).frame(minHeight: 44).contentShape(Rectangle())
                }
                .buttonStyle(Pressed())
                .disabled(!Tuning.isRetuned(hz))
                .opacity(Tuning.isRetuned(hz) ? 1 : 0.5)
                .frame(maxWidth: .infinity, alignment: .trailing)
                Text("Applies to everything you play, streamed or downloaded. Speed and lyrics don't change.").stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary))
            }
            .padding(24)
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollDismissesKeyboard(.interactively)
        .foregroundStyle(Color(palette.text))
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Color(palette.elevated))
        .onAppear { typed = Tuning.number(tuner.hz) }
    }

    private func show(_ hz: Double) {
        // VoiceOver moves it without a finger.
        guard isDragging else { return set(hz) }
        dragged = hz
        typed = Tuning.number(hz)
    }

    private func set(_ hz: Double) {
        tuner.hz = hz
        dragged = nil
        typed = Tuning.number(tuner.hz)
    }

    private func submit(_ hz: Double?) {
        guard let hz else { return }
        set(hz)
        isTyping = false
    }
}
