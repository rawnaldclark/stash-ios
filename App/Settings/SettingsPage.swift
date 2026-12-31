import StashKit
import SwiftUI

/// The Settings tab: a row for each page that exists so far (Android's SettingsHubScreen).
struct SettingsPage: View {
    @Environment(Accounts.self) private var accounts
    @Environment(DownloadSettings.self) private var downloads
    @Environment(Streams.self) private var streams
    @Environment(Mixes.self) private var mixes
    @Environment(Scrobbling.self) private var scrobbling
    @Environment(ThemeChoice.self) private var theme
    @Environment(Stations.self) private var stations
    @Environment(\.palette) private var palette
    @State private var query = UserDefaults.standard.string(forKey: "settingsQuery") ?? ""
    @FocusState private var isTyping: Bool
    @State private var accountsOpen = UserDefaults.standard.string(forKey: "page") == "accounts"
    @State private var audioOpen = UserDefaults.standard.string(forKey: "page") == "audio"
    @State private var playbackOpen = UserDefaults.standard.string(forKey: "page") == "playback"
    @State private var storageOpen = UserDefaults.standard.string(forKey: "page") == "storage"
    @State private var appearanceOpen = UserDefaults.standard.string(forKey: "page") == "appearance"
    @State private var aboutOpen = ["about", "diagnostics"].contains(UserDefaults.standard.string(forKey: "page"))

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                FilterField(query: $query, isTyping: $isTyping, words: "Search settings")
                if query.contains(where: { !$0.isWhitespace }) { found } else { pages }
            }
            .padding(16)
        }
        .scrollDismissesKeyboard(.interactively)
        .clearsChrome()
        .navigationDestination(isPresented: $accountsOpen) { AccountsPage() }
        .navigationDestination(isPresented: $audioOpen) { AudioQualityPage() }
        .navigationDestination(isPresented: $playbackOpen) { PlaybackPage() }
        .navigationDestination(isPresented: $storageOpen) { StoragePage() }
        .navigationDestination(isPresented: $appearanceOpen) { AppearancePage() }
        .navigationDestination(isPresented: $aboutOpen) { AboutPage() }
    }

    @ViewBuilder private var pages: some View {
        row("play.fill", "Playback", streams.isOnline ? "Online" : "Offline") { playbackOpen = true }
        // Only where there is something to choose: a build without Stash's Tidal downloads from YouTube alone.
        if downloads.source != nil { row("waveform", "Audio & Quality", downloads.summary) { audioOpen = true } }
        row("person.fill", "Accounts & Sync", summary) { accountsOpen = true }
        row("folder.fill", "Library & Storage", mixes.isPossible ? "Stash Mixes, song cache" : "Song cache") { storageOpen = true }
        row("paintpalette.fill", "Appearance", theme.summary) { appearanceOpen = true }
        row("info.circle.fill", "About & Help", "v\(Diagnostics.version)") { aboutOpen = true }
    }

    /// The settings that the words fit, each on its page. A page that this build doesn't have has none.
    @ViewBuilder private var found: some View {
        let hidden = Set((stations.isPossible ? [] : ["Autoplay radio", "Start radio right away", "Radio reach"]) + (mixes.isPossible ? [] : ["Stash Mixes"]) + (scrobbling.hasLastFm ? [] : ["Last.fm"])
                         + (Included.likesElsewhere ? [] : ["Like on Spotify too", "Like on YouTube Music too"]))
        let pages = Set(FoundSetting.Page.allCases.filter { $0 != .audio || downloads.source != nil }), all = FoundSetting.search(query, on: pages).filter { !hidden.contains($0.title) }
        if all.isEmpty {
            Text(verbatim: "No settings found for \"\(query)\"").stashFont(.body).foregroundStyle(Color(palette.textSecondary)).frame(maxWidth: .infinity).padding(.vertical, 24)
        } else {
            VStack(spacing: 0) {
                ForEach(all) { setting in
                    if setting != all.first { SettingsLine() }
                    Button { open(setting.page) } label: {
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: setting.title).stashFont(.body)
                                Text(verbatim: setting.page.name).stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary))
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
                }
            }
            .glassCard()
        }
    }

    private func open(_ page: FoundSetting.Page) {
        isTyping = false
        query = ""
        switch page {
        case .playback: playbackOpen = true
        case .audio: audioOpen = true
        case .accounts: accountsOpen = true
        case .storage: storageOpen = true
        case .appearance: appearanceOpen = true
        case .about: aboutOpen = true
        }
    }

    private func row(_ icon: String, _ title: String, _ summary: String, _ open: @escaping () -> Void) -> some View {
        Button(action: open) {
            HStack(spacing: 12) {
                Image(systemName: icon).font(.system(size: 16)).foregroundStyle(Color(palette.textSecondary)).frame(width: 18)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).stashFont(.body)
                    Text(summary).stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary))
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.system(size: 13, weight: .medium)).foregroundStyle(Color(palette.textTertiary))
            }
            .multilineTextAlignment(.leading)
            .padding(16)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .glassCard()
    }

    private var summary: String {
        var names = Service.allCases.filter { ![.signedOut, .connecting].contains(accounts.state($0)) }.map(\.name)
        if case .connected = scrobbling.lastFm { names.append("Last.fm") }
        if scrobbling.listenBrainz == .connected { names.append("ListenBrainz") }
        return names.isEmpty ? "Not connected" : names.joined(separator: ", ")
    }
}

/// The top of a page that opens from another: the way back, and its name.
struct PageHeader: View {
    let title: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        HStack(spacing: 0) {
            IconButton("chevron.left", "Back", size: 19) { dismiss() }
            Text(title).stashFont(.title).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 8)
    }
}

extension View {
    /// Android's settings card: the glass ground with a hairline round it.
    func glassCard() -> some View { modifier(GlassCard()) }
}

private struct GlassCard: ViewModifier {
    @Environment(\.palette) private var palette
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 16)
        content.background(Color(palette.glass), in: shape).overlay { shape.strokeBorder(Color(palette.glassBorder)) }
    }
}

/// Settings › Accounts & Sync (Android's SettingsAccountsScreen).
struct AccountsPage: View {
    @Environment(Accounts.self) private var accounts
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album
    @Environment(\.dismiss) private var dismiss
    @State private var signingIn = UserDefaults.standard.string(forKey: "signin").flatMap(Service.init)
    @State private var disconnecting: Service?
    @State private var choosesProfile = UserDefaults.standard.string(forKey: "sheet") == "profile"
    @Environment(SyncModel.self) private var sync
    @Environment(Scrobbling.self) private var scrobbling

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                IconButton("chevron.left", "Back", size: 19) { dismiss() }
                Text("Accounts & Sync").stashFont(.title).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 8)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Connections")
                        .textCase(.uppercase)
                        .stashFont(.section)
                        .kerning(1)
                        .foregroundStyle(album.ink)
                        .padding(.horizontal, 4)
                        .padding(.top, 18)
                        .accessibilityAddTraits(.isHeader)
                    ForEach(Service.allCases) { card($0) }
                    if scrobbling.hasLastFm { LastFmCard() }
                    ListenBrainzCard()
                }
                .padding(.horizontal, 16)
            }
            .clearsChrome()
        }
        .background(Color(palette.background).ignoresSafeArea())
        .stashPage()
        .task { await accounts.check() }
        .task { await scrobbling.count() }
        .fullScreenCover(item: $signingIn) { service in
            SignInPage(service: service, done: { secret in
                signingIn = nil
                Task {
                    await accounts.connect(service, with: secret)
                    // Asked right away, where there is something to choose.
                    if service == .youtubeMusic, case .connected = accounts.state(service), accounts.identity(service) == nil,
                       await accounts.profiles(of: service)?.count ?? 0 > 1 { choosesProfile = true }
                }
            }, cancel: { signingIn = nil })
            .stashTheme()
        }
        .alert("Disconnect \(disconnecting?.name ?? "")?", isPresented: Binding { disconnecting != nil } set: { if !$0 { disconnecting = nil } }, presenting: disconnecting) { service in
            Button("Cancel", role: .cancel) {}
            Button("Disconnect", role: .destructive) { accounts.disconnect(service) }
        } message: { service in
            Text("Stash signs out of \(service.name) on this phone and stops syncing it. Songs from \(service.name) still waiting to download are dropped from the queue.\n\nSongs you've already downloaded stay in your library, and you can reconnect any time.")
        }
        .modifier(AsksAboutHearts())
        .sheet(isPresented: $choosesProfile) {
            ProfileSheet { profile, name in
                accounts.use(profile, named: name, of: .youtubeMusic)
                sync.startAfterChoosing()
            }
            .stashTheme()
        }
        .alert(accounts.problem?.title ?? "", isPresented: Binding { accounts.problem != nil } set: { if !$0 { accounts.problem = nil } }, presenting: accounts.problem) { _ in
            Button("OK") {}
        } message: { Text($0.message) }
    }

    private func card(_ service: Service) -> some View {
        let brand = Color(service == .spotify ? Palette.spotify : Palette.youtube)
        let (status, color) = self.status(service)
        return VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(service == .spotify ? "BrandSpotify" : "BrandYouTubeMusic").resizable().frame(width: 27, height: 27).frame(width: 32, height: 32)
                    .foregroundStyle(brand)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(service.name).stashFont(.titleSmall)
                    Text(status).stashFont(.bodySmall).foregroundStyle(color).lineLimit(3)
                }
                .accessibilityElement(children: .combine)
                Spacer(minLength: 0)
                switch accounts.state(service) {
                case .connecting: ProgressView().tint(brand)
                case .signedOut: connect("Connect", service, brand)
                case .connected: disconnect(service)
                case .expired:
                    VStack(alignment: .trailing, spacing: 0) {
                        connect("Reconnect", service, brand)
                        disconnect(service)
                    }
                }
            }
            .padding(16)
            if service == .youtubeMusic, case .connected = accounts.state(service) { profileRow }
            if Included.likesElsewhere, case .connected = accounts.state(service) { HeartsRow(service: service) }
        }
        .glassCard()
    }

    /// Which of the Google account's profiles is synced.
    private var profileRow: some View {
        Button { choosesProfile = true } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Profile").stashFont(.body)
                    Text("The profile Stash syncs your library from").stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary))
                }
                Spacer(minLength: 0)
                Text(accounts.identity(.youtubeMusic) == nil ? "Your account" : accounts.name(.youtubeMusic)).stashFont(.body).foregroundStyle(Color(palette.textSecondary)).lineLimit(1)
                Image(systemName: "chevron.right").font(.system(size: 13, weight: .medium)).foregroundStyle(Color(palette.textTertiary)).accessibilityHidden(true)
            }
            .multilineTextAlignment(.leading)
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .top) { Color(palette.glassBorder).frame(height: 1) }
    }

    private func status(_ service: Service) -> (String, Color) {
        switch accounts.state(service) {
        case .signedOut: ("Not connected", Color(palette.textSecondary))
        case .connecting: ("Connecting...", Color(palette.textSecondary))
        // Without a name while Spotify hasn't said whose it is.
        case .connected(let who): (who.name.isEmpty ? "Connected" : "Connected as \(who.name)", Color(Palette.success))
        case .expired(let who): ("Session expired\(who.name.isEmpty ? "" : " for \(who.name)"). Reconnect to keep syncing.", Color(Palette.warning))
        }
    }

    private func connect(_ title: String, _ service: Service, _ brand: Color) -> some View {
        Button { signingIn = service } label: {
            Text(title).stashFont(.bodyStrong).foregroundStyle(.white).padding(.horizontal, 20).frame(minHeight: 44).background(brand, in: Capsule())
        }
        .buttonStyle(Pressed())
        .accessibilityLabel("\(title) \(service.name)")
    }

    private func disconnect(_ service: Service) -> some View {
        Button { disconnecting = service } label: {
            Text("Disconnect").stashFont(.bodyStrong).foregroundStyle(Color(Palette.error)).frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(Pressed())
        .accessibilityLabel("Disconnect \(service.name)")
    }
}
