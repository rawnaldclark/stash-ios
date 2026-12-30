import StashKit
import SwiftUI

/// Last.fm on Accounts & Sync (Android's LastFmAccountCard). Signing in is a trip to Last.fm's own page and back.
struct LastFmCard: View {
    @Environment(Scrobbling.self) private var scrobbling
    @Environment(Library.self) private var library
    @Environment(\.palette) private var palette
    @Environment(\.openURL) private var openURL
    @State private var isConnecting = false

    var body: some View {
        @Bindable var scrobbling = scrobbling
        ScrobbleCard(name: "Last.fm", logo: "BrandLastFm", brand: Palette.lastFm, status: status) {
            switch scrobbling.lastFm {
            case .connected: DisconnectButton(service: "Last.fm") { scrobbling.disconnectLastFm() }
            case .approving:
                VStack(alignment: .trailing, spacing: 0) {
                    ConnectButton(title: "Finish", service: "Last.fm", brand: Palette.lastFm) { Task { if let said = await scrobbling.finish() { library.message = said } } }
                    Button("Cancel") { scrobbling.cancelLastFm() }.font(StashFont.bodyStrong.font).foregroundStyle(Color(palette.textSecondary)).frame(minHeight: 44).buttonStyle(Pressed())
                }
            case .signedOut, .failed:
                if isConnecting { ProgressView().tint(Color(Palette.lastFm)) } else { ConnectButton(title: "Connect", service: "Last.fm", brand: Palette.lastFm, action: connect) }
            }
        } more: {
            if case .connected = scrobbling.lastFm {
                VStack(alignment: .leading, spacing: 0) {
                    SettingsToggleRow("Love on Last.fm too", "Songs you heart in Stash from now on", $scrobbling.lovesToo)
                    if scrobbling.lovesToo { LovesLine() }
                    SettingsToggleRow("Only scrobble the first artist", "Collabs count toward the main artist.", $scrobbling.firstArtistOnly)
                    UnsentRow(count: scrobbling.waitingForLastFm, isSending: scrobbling.isSendingToLastFm, said: scrobbling.said) { await scrobbling.sendNow() }
                }
            }
        }
    }

    private var status: (String, Color) {
        switch scrobbling.lastFm {
        case .signedOut: ("Not connected", Color(palette.textSecondary))
        case .approving: ("Approve Stash on last.fm, then tap Finish.", Color(palette.textSecondary))
        case .connected(let name): ("Connected as \(name)", Color(Palette.success))
        case .failed(let why): (why, Color(Palette.error))
        }
    }

    private func connect() {
        isConnecting = true
        Task {
            if let page = await scrobbling.connectLastFm() { openURL(page) }
            isConnecting = false
        }
    }
}

/// How the hearts on their way to Last.fm are doing. Quiet while it works; a tap tries again once the listener is needed.
private struct LovesLine: View {
    @Environment(Scrobbling.self) private var scrobbling
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album

    var body: some View {
        let n = scrobbling.loves.waiting
        let (text, colour): (String, Color) = switch scrobbling.loves.state {
        case .upToDate: ("Up to date", album.ink)
        case .waiting: ("\(n) waiting", Color(palette.textSecondary))
        case .offline: ("\(n) waiting for a connection", Color(palette.textSecondary))
        case .retrying: ("\(n) waiting · retrying", Color(palette.textSecondary))
        case .needsYou: ("Last error: not accepted · tap to retry", Color(Palette.error))
        }
        Button { Task { await scrobbling.tryLovesAgain() } } label: {
            Text(text).stashFont(.bodySmall).foregroundStyle(colour).padding(.horizontal, 15).padding(.bottom, 12).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(scrobbling.loves.state != .needsYou)
    }
}

/// ListenBrainz on Accounts & Sync (Android's ListenBrainzAccountCard). A listener copies a token from their own page there.
struct ListenBrainzCard: View {
    @Environment(Scrobbling.self) private var scrobbling
    @Environment(\.palette) private var palette
    // `-sheet listenbrainz`: for the screenshots.
    @State private var asksForToken = UserDefaults.standard.string(forKey: "sheet") == "listenbrainz"
    @State private var opened: MusicLink?

    var body: some View {
        @Bindable var scrobbling = scrobbling
        let isConnected = scrobbling.listenBrainz == .connected
        ScrobbleCard(name: "ListenBrainz", logo: "BrandListenBrainz", brand: Palette.listenBrainz, status: isConnected ? ("Connected", Color(Palette.success)) : ("Not connected", Color(palette.textSecondary))) {
            if isConnected { DisconnectButton(service: "ListenBrainz") { scrobbling.disconnectListenBrainz() } } else {
                ConnectButton(title: "Connect", service: "ListenBrainz", brand: Palette.listenBrainz) { asksForToken = true }
            }
        } more: {
            if isConnected {
                VStack(alignment: .leading, spacing: 0) {
                    SettingsToggleRow("Show what you're playing now", "", $scrobbling.showsNow)
                    UnsentRow(count: scrobbling.waitingForListenBrainz, isSending: scrobbling.isSendingToListenBrainz, said: nil) { await scrobbling.sendToListenBrainzNow() }
                    WeeklyRows { opened = $0 }
                }
                .task { await scrobbling.readWeekly() }
            }
        }
        .navigationDestination(item: $opened) { LinkPage(source: .link($0)) }
        .sheet(isPresented: $asksForToken, onDismiss: { scrobbling.cancelListenBrainz() }) { TokenSheet().stashTheme() }
    }
}

/// This week's playlists, each with Open, which adds it as a pasted one is (Android's ListenBrainzWeeklyRows). Next week's is a playlist of its own.
private struct WeeklyRows: View {
    let open: (MusicLink) -> Void
    @Environment(Scrobbling.self) private var scrobbling
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album

    var body: some View {
        switch scrobbling.weekly {
        case .unread, .reading: row("Looking for your weekly playlists…") { ProgressView().controlSize(.small).frame(width: 44, height: 44) }
        case .unavailable: row("Couldn't load your weekly playlists.", isQuiet: true) { button("Try again") { Task { await scrobbling.readWeekly() } } }
        case .some([]): row("ListenBrainz makes Weekly Jams and Weekly Exploration once it has about a week of your listens.", isQuiet: true) {}.padding(.bottom, 8)
        case .some(let lists): ForEach(lists) { list in row(LocalizedStringKey(list.kind.title)) { button("Open") { open(list.link) }.accessibilityLabel("Open \(list.kind.title)") } }
        }
    }

    private func row(_ text: LocalizedStringKey, isQuiet: Bool = false, @ViewBuilder _ end: () -> some View) -> some View {
        HStack(spacing: 8) {
            Text(text).stashFont(.body).foregroundStyle(Color(isQuiet ? palette.textSecondary : palette.text))
            Spacer(minLength: 0)
            end()
        }
        .padding(.leading, 15).padding(.trailing, 8).frame(minHeight: 48)
    }
    private func button(_ title: LocalizedStringKey, _ action: @escaping () -> Void) -> some View {
        Button(title, action: action).stashFont(.label).foregroundStyle(album.ink).buttonStyle(Pressed()).frame(minWidth: 44, minHeight: 44)
    }
}

private struct TokenSheet: View {
    @Environment(Scrobbling.self) private var scrobbling
    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss
    @State private var token = ""
    @FocusState private var isTyping: Bool

    var body: some View {
        let isChecking = scrobbling.listenBrainz == .checking
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Connect ListenBrainz").stashFont(.title).accessibilityAddTraits(.isHeader)
                Spacer()
                Button("Cancel") { dismiss() }.font(StashFont.bodyStrong.font).foregroundStyle(Color(palette.textSecondary)).frame(minHeight: 44).buttonStyle(Pressed())
            }
            Text("Paste your user token from listenbrainz.org/profile. Plays are sent from now on.").stashFont(.body).foregroundStyle(Color(palette.textSecondary))
            TextField("User token", text: $token)
                .textInputAutocapitalization(.never).autocorrectionDisabled().submitLabel(.done).focused($isTyping).onSubmit(connect).disabled(isChecking)
                .padding(14).background(Color(palette.elevated), in: RoundedRectangle(cornerRadius: 12))
                .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Color(problem == nil ? palette.glassBorder : Palette.error)) }
            if let problem { Text(problem).stashFont(.bodySmall).foregroundStyle(Color(Palette.error)) }
            Button(action: connect) {
                Text(isChecking ? "Checking your token…" : "Connect").stashFont(.bodyStrong).foregroundStyle(.white).frame(maxWidth: .infinity, minHeight: 48)
                    .background(Color(Palette.listenBrainz).opacity(token.isEmpty || isChecking ? 0.5 : 1), in: Capsule())
            }
            .buttonStyle(Pressed())
            .disabled(token.isEmpty || isChecking)
            Spacer(minLength: 0)
        }
        .padding(24)
        .background(Color(palette.background).ignoresSafeArea())
        .presentationDetents([.height(340), .large])
        .onAppear { isTyping = UserDefaults.standard.string(forKey: "sheet") == nil }
        .onChange(of: scrobbling.listenBrainz) { _, now in if now == .connected { dismiss() } }
    }

    private var problem: String? { if case .failed(let why) = scrobbling.listenBrainz { why } else { nil } }
    private func connect() { Task { await scrobbling.connectListenBrainz(token) } }
}

// MARK: The parts of both

private struct ScrobbleCard<Action: View, More: View>: View {
    let name, logo: String
    let brand: ARGB
    let status: (String, Color)
    @ViewBuilder let action: Action
    @ViewBuilder let more: More

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(logo).resizable().frame(width: 27, height: 27).frame(width: 32, height: 32).foregroundStyle(Color(brand)).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(name).stashFont(.titleSmall)
                    Text(status.0).stashFont(.bodySmall).foregroundStyle(status.1).lineLimit(3)
                }
                .accessibilityElement(children: .combine)
                Spacer(minLength: 0)
                action
            }
            .padding(16)
            more
        }
        .glassCard()
    }
}

private struct ConnectButton: View {
    let title, service: String
    let brand: ARGB
    let action: () -> Void
    var body: some View {
        Button(action: action) { Text(title).stashFont(.bodyStrong).foregroundStyle(.white).padding(.horizontal, 20).frame(minHeight: 44).background(Color(brand), in: Capsule()) }
            .buttonStyle(Pressed()).accessibilityLabel("\(title) \(service)")
    }
}

private struct DisconnectButton: View {
    let service: String
    let action: () -> Void
    var body: some View {
        Button(action: action) { Text("Disconnect").stashFont(.bodyStrong).foregroundStyle(Color(Palette.error)).frame(minHeight: 44).contentShape(Rectangle()) }
            .buttonStyle(Pressed()).accessibilityLabel("Disconnect \(service)")
    }
}

/// What waits to be sent, with "Send now". Nothing waiting is how it should be, and needs no row.
private struct UnsentRow: View {
    let count: Int
    let isSending: Bool
    let said: String?
    let send: () async -> Void
    @Environment(\.album) private var album

    var body: some View {
        if count > 0 || isSending || said != nil {
            HStack(spacing: 12) {
                Text(said ?? "\(count) \(count == 1 ? "play" : "plays") waiting to send").stashFont(said == nil ? .body : .bodyStrong)
                Spacer(minLength: 0)
                if isSending { ProgressView() } else if count > 0 {
                    Button("Send now") { Task { await send() } }.font(StashFont.bodyStrong.font).foregroundStyle(album.ink).frame(minHeight: 44).buttonStyle(Pressed())
                }
            }
            .padding(.horizontal, 15)
            .padding(.vertical, 4)
            .frame(minHeight: 48)
        }
    }
}
