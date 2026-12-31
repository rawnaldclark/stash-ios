import StashKit
import SwiftUI

/// Settings › Audio & Quality: what streams and downloads are (Android's SettingsAudioQualityScreen, the part an iPhone has so far).
struct AudioQualityPage: View {
    @Environment(DownloadSettings.self) private var settings
    @Environment(Streams.self) private var streams
    @Environment(Sound.self) private var sound
    @Environment(\.palette) private var palette
    @State private var sheet = UserDefaults.standard.string(forKey: "sheet").flatMap(Sheet.init)

    private enum Sheet: String, Identifiable {
        case quality, flac, wifi, cellular, sound, boost, tuning
        var id: Self { self }
    }

    var body: some View {
        @Bindable var settings = settings
        let choice = settings.choice
        VStack(spacing: 0) {
            PageHeader(title: "Audio & Quality")
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    TidalCheckCard()
                    SettingsLabel("Streaming")
                    streaming(choice)
                    SettingsLabel("Downloads")
                    VStack(spacing: 0) {
                        SettingsValueRow(title: "Download quality", now: Self.name(choice.quality)) { sheet = .quality }
                        if choice.quality == .lossless {
                            SettingsLine()
                            SettingsValueRow(title: "FLAC quality", now: choice.hiRes ? "Hi-Res" : "CD") { sheet = .flac }
                            SettingsLine()
                            SettingsToggleRow("Tidal AAC when no FLAC", "Tidal's 320 kbps AAC when there's no FLAC", $settings.choice.aacWhenNoFlac)
                        }
                        if choice.quality != .youtube {
                            SettingsLine()
                            SettingsToggleRow("Lossy fallback", choice.quality == .aac ? "YouTube, when Tidal has no AAC" : "YouTube, when there's no lossless match",
                                   $settings.choice.youtubeFallback)
                        }
                    }
                    .glassCard()
                    if choice.quality != .youtube, let today = settings.today() {
                        Text(today).stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary)).padding(.horizontal, 4).padding(.top, 10)
                    }
                    SettingsLabel("Output")
                    VStack(spacing: 0) {
                        EvennessRow()
                        SettingsLine()
                        TuningRow { sheet = .tuning }
                        SettingsLine()
                        SettingsValueRow(title: "Equalizer", now: sound.equalizer.on ? "On" : "Off") { sheet = .sound }
                        SettingsLine()
                        SettingsValueRow(title: "Volume boost", now: VolumeBoost.words(sound.boost)) { sheet = .boost }
                    }
                    .glassCard()
                }
                .padding(.horizontal, 16)
            }
            .clearsChrome()
            .asPictured()
        }
        .background(Color(palette.background).ignoresSafeArea())
        .stashPage()
        .task { await settings.askAllowance() }
        .task { await settings.lookForCheck() }
        .sheet(item: $sheet) { which in
            Group {
                switch which {
                case .quality:
                    ChoiceSheet(title: "Download quality", choices: [
                        .init(DownloadChoice.Quality.lossless, Self.name(.lossless), "Best quality, largest files."),
                        .init(.aac, Self.name(.aac), "Tidal's 320 kbps. Uses your daily allowance."),
                        .init(.youtube, Self.name(.youtube), "YouTube's AAC. Smallest files."),
                    ], selected: choice.quality) { settings.choice.quality = $0 }
                case .flac: flac("FLAC quality", choice.hiRes) { settings.choice.hiRes = $0 }
                case .wifi: flac("Streaming on Wi-Fi", streams.wifiHiRes) { streams.wifiHiRes = $0 }
                case .cellular: flac("Streaming on cellular", streams.cellularHiRes) { streams.cellularHiRes = $0 }
                case .sound: SoundSheet()
                case .boost: SoundSheet(atBoost: true)
                case .tuning: TuningSheet()
                }
            }
            .stashTheme()
        }
    }

    private func flac(_ title: String, _ hiRes: Bool, _ pick: @escaping (Bool) -> Void) -> some View {
        ChoiceSheet(title: title, choices: [
            .init(true, "Hi-Res (24-bit/96 kHz)", "~70 MB / 4 min"),
            .init(false, "CD (16-bit/44.1 kHz)", "~28 MB / 4 min"),
        ], selected: hiRes, pick: pick)
    }

    static func name(_ quality: DownloadChoice.Quality) -> String {
        switch quality {
        case .lossless: "Lossless (FLAC)"
        case .aac: "AAC 320"
        case .youtube: "From YouTube"
        }
    }

    /// How songs that aren't on this phone sound (Android's Streaming section).
    private func streaming(_ choice: DownloadChoice) -> some View {
        @Bindable var settings = settings
        @Bindable var streams = streams
        return VStack(spacing: 0) {
            SettingsToggleRow("Lossless", streams.isLossless ? "Streams in FLAC" : "Off: songs play from YouTube", $streams.isLossless)
            if streams.isLossless {
                SettingsLine()
                SettingsValueRow(title: "On Wi-Fi", now: streams.wifiHiRes ? "Hi-Res" : "CD") { sheet = .wifi }
                SettingsLine()
                // Data saver has the say on mobile data: there is no FLAC then.
                SettingsValueRow(title: "On cellular", now: streams.savesData ? "Data saver" : streams.cellularHiRes ? "Hi-Res" : "CD", isOn: !streams.savesData) { sheet = .cellular }
            }
            SettingsLine()
            SettingsToggleRow("Data saver", "On mobile data: lower quality streams. Downloads unaffected.", $streams.savesData)
            if streams.isLossless {
                SettingsLine()
                SettingsToggleRow("Prefer Tidal AAC while streaming", "Smaller streams when Tidal has the song", $streams.prefersAAC)
                // One switch for streams and downloads: with lossless downloads it is among theirs.
                if choice.quality != .lossless {
                    SettingsLine()
                    SettingsToggleRow("Tidal AAC when no FLAC", "Tidal's 320 kbps AAC when there's no FLAC", $settings.choice.aacWhenNoFlac)
                }
            }
        }
        .glassCard()
    }
}

/// The sheet behind a row with a value: the choices as radio rows, each with what it costs. Picking one closes it (Android's
/// SettingsChoiceSheet).
struct ChoiceSheet<Value: Hashable>: View {
    struct Choice {
        let value: Value
        let title, note: String
        init(_ value: Value, _ title: String, _ note: String) { self.value = value; self.title = title; self.note = note }
    }

    let title: String
    let choices: [Choice]
    let selected: Value
    var footer = ""
    let pick: (Value) -> Void
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text(title).stashFont(.titleSmall).padding(.horizontal, 20).padding(.bottom, 8).accessibilityAddTraits(.isHeader)
                ForEach(choices, id: \.value) { choice in
                    let lit = choice.value == selected
                    Button {
                        pick(choice.value)
                        dismiss()
                    } label: {
                        HStack(spacing: 12) {
                            Circle().strokeBorder(lit ? album.accent : Color(palette.textTertiary), lineWidth: 2).frame(width: 19, height: 19)
                                .overlay { if lit { Circle().fill(album.accent).frame(width: 9, height: 9) } }
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(choice.title).stashFont(.body).foregroundStyle(Color(palette.text))
                                if !choice.note.isEmpty { Text(choice.note).stashFont(.bodySmall).foregroundStyle(Color(palette.textTertiary)) }
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 20)
                        .padding(.vertical, 14)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(lit ? .isSelected : [])
                }
                if !footer.isEmpty { Text(footer).stashFont(.bodySmall).foregroundStyle(Color(palette.textTertiary)).padding(.horizontal, 20).padding(.top, 8) }
            }
            .padding(.top, 28)
            .padding(.bottom, 16)
        }
        .scrollBounceBehavior(.basedOnSize)
        .presentationDetents([.height(CGFloat(80 + 62 * choices.count + (footer.isEmpty ? 0 : 90)))])
        .presentationDragIndicator(.visible)
        .presentationBackground(Color(palette.elevated))
    }
}
