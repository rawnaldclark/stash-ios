import StashKit
import SwiftUI

/// Whether a song that was removed from a playlist on its service goes here too, for each service (the "Your playlists" cards of Android's
/// SyncHistoryScreen).
struct LeavingCards: View {
    @Environment(SyncModel.self) private var sync
    @Environment(\.palette) private var palette
    /// The service that is to be mirrored, once the listener has read what that means. `-ask refresh`: for the screenshots.
    @State private var asking: Service? = UserDefaults.standard.string(forKey: "ask") == "refresh" ? .spotify : nil

    var body: some View {
        let services = sync.counting
        if !services.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                SettingsLabel("Your playlists")
                ForEach(services) { card($0) }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .alert("Switch to Refresh?", isPresented: Binding { asking != nil } set: { if !$0 { asking = nil } }, presenting: asking) { service in
                Button("Cancel", role: .cancel) {}
                Button("Switch to Refresh") { sync.setMode(.refresh, of: service) }
            } message: { _ in
                Text("Refresh mirrors your playlists and Liked Songs: a song removed on the service is removed here too. Its download is deleted once every account is set to Refresh; while any account keeps songs, nothing is deleted. Songs you added in Stash are kept. Mixes follow their own Stack setting.")
            }
        }
    }

    private func card(_ service: Service) -> some View {
        let mode = sync.mode(of: service)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Circle().fill(Color(service.brand)).frame(width: 8, height: 8).accessibilityHidden(true)
                Text(service.name).font(.custom("Inter-SemiBold", size: 16, relativeTo: .body))
            }
            Text("When a song leaves a playlist").stashFont(.label).foregroundStyle(Color(palette.textSecondary))
            ChipRow(choices: [(.refresh, "Refresh"), (.accumulate, "Accumulate")], picked: picked(service), sides: 0)
            Text(mode == .refresh ? "Removed here too, so your playlists match your account" : "Kept here, so nothing you synced disappears")
                .stashFont(.bodySmall)
                .foregroundStyle(Color(palette.textSecondary))
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard()
    }

    private func picked(_ service: Service) -> Binding<SyncMode> {
        Binding { sync.mode(of: service) } set: { mode in
            if mode == .refresh, sync.mode(of: service) != .refresh { asking = service } else { sync.setMode(mode, of: service) }
        }
    }
}
