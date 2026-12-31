import StashKit
import SwiftUI

/// Settings › Playback: how songs that aren't on this phone play (Android's SettingsPlaybackScreen, the part an iPhone has so far).
struct PlaybackPage: View {
    @Environment(Streams.self) private var streams
    @Environment(Stations.self) private var stations
    @Environment(\.palette) private var palette

    var body: some View {
        @Bindable var streams = streams
        @Bindable var stations = stations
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
                    SettingsLabel("Playing")
                    VStack(spacing: 0) {
                        if stations.isPossible {
                            SettingsToggleRow("Autoplay radio", "A radio keeps playing when the queue ends", $stations.followsQueue)
                            SettingsLine()
                            SettingsToggleRow("Start radio right away", "Skip the radio sheet and use your saved reach. Radio options in Now Playing still opens it.", $stations.startsAtOnce)
                            SettingsLine()
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Radio reach").stashFont(.body).foregroundStyle(Color(palette.text))
                                Text("How far a station goes from what it starts from").stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary))
                                SettingsSegments(choices: RadioReach.allCases.map { ($0, $0.name) }, picked: $stations.reach).padding(.top, 10)
                            }
                            .padding(.horizontal, 15)
                            .padding(.vertical, 14)
                            SettingsLine()
                        }
                        CrossfadeRows()
                    }
                    .glassCard()
                    SettingsLabel("Headphones")
                    VStack(spacing: 0) { HeadphoneRows() }.glassCard()
                }
                .padding(.horizontal, 16)
            }
            .clearsChrome()
            .asPictured()
        }
        .background(Color(palette.background).ignoresSafeArea())
        .stashPage()
    }
}
