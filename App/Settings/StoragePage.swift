import SwiftUI

/// Settings › Library & Storage: Stash's own mixes, and what the songs that streamed may take (Android's StreamCacheCard).
struct StoragePage: View {
    @Environment(Streams.self) private var streams
    @Environment(Mixes.self) private var mixes
    @Environment(Listening.self) private var listening
    @Environment(Player.self) private var player
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album
    /// Nil until it has been counted.
    @State private var used: Int?
    @State private var clearing = false
    @State private var history = UserDefaults.standard.string(forKey: "sheet") == "history"
    /// The slider while a finger is on it.
    @State private var dragged: Double?

    private static let stops = Streams.cacheLimits
    /// About how many songs fit, at 5 MB each as on Android: FLAC takes several times that.
    private static let room = [50, 100, 210, 420, 1000, 2100]

    var body: some View {
        @Bindable var mixes = mixes
        let saved = Self.stops.firstIndex(of: streams.cacheLimit) ?? 1, stop = dragged.map { Int($0.rounded()) } ?? saved
        VStack(spacing: 0) {
            PageHeader(title: "Library & Storage")
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if mixes.isPossible {
                        SettingsLabel("Discovery")
                        SettingsToggleRow("Stash Mixes (beta)", mixes.isOn ? "Daily Discover and your own mixes refresh on their own" : "Mixes hidden; no new songs are looked for", $mixes.isOn).glassCard()
                    }
                    SettingsLabel("Library")
                    Button { history = true } label: {
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Listening history").stashFont(.body)
                                note(listening.isPaused ? "Paused: new listens aren't saved" : "Pause or clear what this phone remembers")
                            }
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right").font(.system(size: 13, weight: .medium)).foregroundStyle(Color(palette.textTertiary)).accessibilityHidden(true)
                        }
                        .multilineTextAlignment(.leading)
                        .padding(15)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityElement(children: .combine)
                    .glassCard()
                    BackupCard()
                    SettingsLabel("Song cache")
                    VStack(spacing: 0) {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text("Song cache limit").stashFont(.body)
                                Spacer(minLength: 8)
                                Text(Self.size(Self.stops[stop] << 20)).stashFont(.body).foregroundStyle(album.ink)
                            }
                            note("The most Stash keeps of songs you streamed. Recent ones replay without data.")
                            Slider(value: Binding { dragged ?? Double(saved) } set: { dragged = $0 }, in: 0...Double(Self.stops.count - 1), step: 1) { isDragging in
                                guard !isDragging, let end = dragged else { return }
                                streams.cacheLimit = Self.stops[Int(end.rounded())]
                                dragged = nil
                                Task { await count() }
                            }
                            .tint(album.accent)
                            .padding(.top, 8)
                            .accessibilityLabel("Song cache limit")
                            .accessibilityValue(Self.size(Self.stops[stop] << 20))
                            let songs = Self.room[stop].formatted()
                            note((used ?? 0) > 0 ? "Using \(Self.size(used ?? 0)) of \(Self.size(Self.stops[stop] << 20)) · room for about \(songs) songs" : "Empty · room for about \(songs) songs")
                        }
                        .padding(15)
                        SettingsLine()
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Clear cache").stashFont(.body)
                                note((used ?? 0) > 0 ? "Frees \(Self.size(used ?? 0)). Downloads stay." : "Nothing to clear")
                            }
                            Spacer(minLength: 8)
                            Button { clearing = true } label: {
                                Text("Clear").stashFont(.bodyStrong).foregroundStyle(album.ink).padding(.horizontal, 18).frame(minHeight: 40)
                                    .overlay { Capsule().strokeBorder(Color(palette.glassBorderBright)) }
                                    .contentShape(Capsule())
                            }
                            .buttonStyle(Pressed())
                            .disabled((used ?? 0) == 0)
                            .opacity((used ?? 0) == 0 ? 0.5 : 1)
                        }
                        .padding(15)
                    }
                    .glassCard()
                }
                .padding(.horizontal, 16)
            }
            .clearsChrome()
        }
        .background(Color(palette.background).ignoresSafeArea())
        .stashPage()
        .task { await count() }
        .sheet(isPresented: $history) { HistorySheet().followsAlbum(of: player).stashTheme() }
        .alert("Clear cache?", isPresented: $clearing) {
            Button("Cancel", role: .cancel) {}
            Button("Clear", role: .destructive) {
                Task {
                    await streams.clearCache()
                    await count()
                }
            }
        } message: { Text("Songs you played lately will stream again next time. Downloads and your library stay as they are.") }
    }

    private func note(_ text: String) -> some View { Text(text).stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary)) }

    private func count() async { used = await streams.cacheSize() }

    /// "500 MB", "1.5 GB", as Android counts them.
    static func size(_ bytes: Int) -> String {
        let mb = bytes >> 20
        if mb < 1000 { return "\(mb) MB" }
        let gb = Double(bytes) / Double(1 << 30), tenths = (gb * 10).rounded()
        return gb >= 10 || tenths.truncatingRemainder(dividingBy: 10) == 0 ? "\(Int(gb.rounded())) GB" : String(format: "%.1f GB", tenths / 10)
    }
}
