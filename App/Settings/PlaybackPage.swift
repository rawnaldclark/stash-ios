import SwiftUI

/// Settings › Playback: how songs that aren't on this phone play (Android's SettingsPlaybackScreen, the part an iPhone has so far).
struct PlaybackPage: View {
    @Environment(Streams.self) private var streams
    @Environment(\.palette) private var palette

    var body: some View {
        @Bindable var streams = streams
        VStack(spacing: 0) {
            PageHeader(title: "Playback")
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    SettingsLabel("Streaming")
                    VStack(spacing: 0) {
                        VStack(spacing: 8) {
                            SettingsSegments(choices: [(true, "Online"), (false, "Offline")], picked: $streams.isOnline)
                            Text(streams.isOnline ? "Streams and plays downloads" : "Downloads only").stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary))
                        }
                        .padding(10)
                        SettingsLine()
                        SettingsToggleRow("Stream on cellular", "Uses mobile data", $streams.onCellular)
                    }
                    .glassCard()
                }
                .padding(.horizontal, 16)
            }
            .clearsChrome()
        }
        .background(Color(palette.background).ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
    }
}
