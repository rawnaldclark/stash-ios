import StashKit
import SwiftUI

/// The Sync tab (Android's SyncScreen), one face at a time: connect an account, a first sync, a sync under way, what's kept here.
struct SyncPage: View {
    @Environment(SyncModel.self) private var sync
    @Environment(Accounts.self) private var accounts
    @Environment(\.palette) private var palette
    @State private var accountsOpen = false
    @State private var choosing: Service? = UserDefaults.standard.string(forKey: "choose").flatMap(Service.init)
    @State private var opened: Playlist?
    @State private var historyOpen = ["history", "blocked"].contains(UserDefaults.standard.string(forKey: "page") ?? "")
    @State private var reviewOpen = UserDefaults.standard.string(forKey: "page") == "review"
    @State private var downloadsOpen = UserDefaults.standard.string(forKey: "page") == "downloads"
    @Environment(Library.self) private var library
    @Environment(Downloads.self) private var downloads
    @Environment(Streams.self) private var streams
    @State private var scheduleOpen = UserDefaults.standard.string(forKey: "sheet") == "schedule"
    @State private var arrivalOpen = UserDefaults.standard.string(forKey: "sheet") == "arrival"
    /// The listener has said how their music is to arrive.
    @AppStorage("arrivalChosen") private var isArrivalChosen = false

    private var expired: [Service] { accounts.connected.filter { if case .expired = accounts.state($0) { true } else { false } } }

    var body: some View {
        let connected = accounts.connected, arts = covers
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if !expired.isEmpty { expiredBanner.padding(.top, 12) }
                header
                if connected.isEmpty { firstRun } else if sync.isSyncing { syncing(connected) } else {
                    if sync.lastSync == nil { ready } else { onThisPhone(connected) }
                    cards(connected).padding(.top, 26)
                    if let trouble = sync.trouble { troubleRow(trouble).padding(.top, 14) }
                    VStack(spacing: 0) {
                        downloadsRow
                        reviewRow
                        linkRow("Auto-sync", sync.schedule.summary) { scheduleOpen = true }
                        linkRow("History, blocked songs, undo", nil) { historyOpen = true }
                    }
                    .padding(.top, 14)
                }
                // Songs picked in Search wait or fail without an account too, and while a sync runs.
                if connected.isEmpty || sync.isSyncing, downloads.hasAny {
                    VStack(spacing: 0) { downloadsRow; reviewRow }.padding(.top, 26)
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .clearsChrome()
        .background(alignment: .top) { if !connected.isEmpty { AmbientBackdrop(arts: arts) } }
        .task { await sync.load() }
        .navigationDestination(isPresented: $accountsOpen) { AccountsPage() }
        .navigationDestination(isPresented: $historyOpen) { SyncHistoryPage() }
        .navigationDestination(isPresented: $downloadsOpen) { DownloadsPage() }
        .navigationDestination(isPresented: $reviewOpen) { ReviewPage() }
        .sheet(isPresented: $scheduleOpen) { ScheduleSheet().stashTheme() }
        .navigationDestination(item: $choosing) { ChoosePage(service: $0) }
        .navigationDestination(item: $opened) { PlaylistPage(playlist: $0) }
    }

    /// The listener's own playlists lead the art; mixes fill in when there are few.
    private var covers: [String] {
        let pool = sync.picked.isEmpty ? sync.playlists : sync.picked
        let ordered = pool.filter { $0.kind == .playlist } + pool.filter { $0.kind != .playlist }
        var known = Set<String>()
        return ordered.compactMap(\.artURL).filter { known.insert($0).inserted }
    }

    private var header: some View {
        HStack {
            Text("Sync").font(.custom("SpaceGrotesk-Medium", size: 30, relativeTo: .largeTitle)).accessibilityAddTraits(.isHeader)
            Spacer()
            if sync.isSyncing {
                Button("Stop") { sync.stop() }.stashFont(.bodyStrong).frame(minWidth: 44, minHeight: 44)
            } else { ModeChip().padding(.trailing, -8) }
        }
        .frame(minHeight: 44)
        .padding(.top, 12)
    }

    private func title(_ text: LocalizedStringKey, size: CGFloat = 28) -> some View {
        Text(text).font(.custom("SpaceGrotesk-Medium", size: size, relativeTo: .title)).tracking(-0.5).accessibilityAddTraits(.isHeader)
    }

    private func note(_ text: String) -> some View { Text(text).stashFont(.body).foregroundStyle(Color(palette.textSecondary)) }

    // MARK: The faces

    private var firstRun: some View {
        VStack(alignment: .leading, spacing: 12) {
            title("Bring your music in", size: 38)
            note("Connect an account and sync, then choose the playlists, mixes and liked songs to keep on this phone.").padding(.bottom, 24)
            ForEach(Service.allCases) { service in
                Button { accountsOpen = true } label: { connectLabel(service) }.buttonStyle(Pressed())
            }
        }
        .padding(.top, 56)
    }

    private func connectLabel(_ service: Service) -> some View {
        HStack(spacing: 14) {
            BrandMark(service: service, side: 34)
            Text("Connect \(service.name)").stashFont(.titleSmall)
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.system(size: 14, weight: .medium)).foregroundStyle(Color(palette.textSecondary))
        }
        .padding(.leading, 16)
        .padding(.trailing, 20)
        .frame(minHeight: 64)
        .background(Color(palette.glass), in: Capsule())
        .overlay { Capsule().strokeBorder(Color(palette.glassBorder)) }
        .contentShape(Capsule())
    }

    private var ready: some View {
        VStack(alignment: .leading, spacing: 10) {
            title("Bring your music in", size: 34)
            note("Tap Sync, then choose the playlists, mixes and liked songs to keep on this phone.").padding(.bottom, 12)
            Pill(title: "Sync now") { if isArrivalChosen { sync.start() } else { arrivalOpen = true } }
        }
        .padding(.top, 40)
        .sheet(isPresented: $arrivalOpen) { ArrivalSheet(services: accounts.connected) { arrive(streaming: $0) }.stashTheme() }
    }

    /// The first sync begins either way. Without streaming nothing would show for it, so the playlists to save are opened meanwhile.
    private func arrive(streaming: Bool) {
        isArrivalChosen = true
        streams.isOnline = streaming
        sync.start()
        if !streaming { choosing = accounts.connected.first }
    }

    private func onThisPhone(_ connected: [Service]) -> some View {
        let picked = sync.picked
        return VStack(alignment: .leading, spacing: 0) {
            title("On this phone").padding(.bottom, 6)
            // Read again each minute, so it doesn't stay as it was first drawn.
            TimelineView(.everyMinute) { _ in note(summary(picked)) }.padding(.bottom, 16)
            if picked.isEmpty { note(streams.isOnline ? "Nothing saved yet. Your music streams, and what you save here plays without a connection too." : "Nothing saved yet.") }
            ForEach(picked.prefix(5)) { playlist in
                Button { opened = playlist } label: { savedRow(playlist) }.buttonStyle(Pressed())
            }
            HStack(spacing: 10) {
                Pill(title: "Choose what to save") { choosing = connected.first }
                Button { sync.start() } label: {
                    Label("Sync", systemImage: "arrow.triangle.2.circlepath")
                        .stashFont(.bodyStrong)
                        .padding(.horizontal, 18)
                        .frame(minHeight: 50)
                        .background(Color(palette.glassBorderBright), in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(Pressed())
            }
            .padding(.top, 14)
        }
        .padding(.top, 30)
    }

    private func summary(_ picked: [Playlist]) -> String {
        let songs = counted(picked.reduce(0) { $0 + $1.onPhone }, "song", "songs")
        guard let last = sync.lastSync else { return songs }
        let ago = Date().timeIntervalSince(last) < 60 ? "just now" : last.formatted(.relative(presentation: .named))
        return "\(songs) · synced \(ago)"
    }

    private func savedRow(_ playlist: Playlist) -> some View {
        HStack(spacing: 14) {
            RemoteCover(url: playlist.artURL, size: 52).frame(width: 52, height: 52)
            VStack(alignment: .leading, spacing: 2) {
                Text(playlist.name).font(.custom("Inter-SemiBold", size: 16, relativeTo: .body))
                Text(playlist.keptLine).stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary))
            }
            .lineLimit(1)
            Spacer(minLength: 0)
            if playlist.count > 0, playlist.onPhone == playlist.count {
                Image(systemName: "checkmark").font(.system(size: 15, weight: .semibold)).foregroundStyle(Color(Palette.success)).accessibilityLabel("Saved")
            }
        }
        .padding(.vertical, 8)
        .contentShape(Rectangle())
    }

    private func syncing(_ connected: [Service]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            title("Bringing in your music").padding(.bottom, 6)
            note("Keep Stash open. You can look around meanwhile.").padding(.bottom, 20)
            HStack(spacing: 12) {
                Text(phaseText).stashFont(.body).lineLimit(1)
                Spacer(minLength: 0)
                ForEach(connected) { BrandDot(service: $0) }
            }
            .padding(.bottom, 10)
            ProgressView(value: min(sync.progress, 1)).tint(Color(palette.text)).padding(.bottom, 26).accessibilityLabel("Sync progress")
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .top), count: 3), spacing: 14) {
                ForEach(landed) { playlist in
                    Button { opened = playlist } label: { landedTile(playlist) }.buttonStyle(Pressed())
                }
                ForEach(0..<3, id: \.self) { _ in pendingTile }
            }
        }
        .padding(.top, 30)
    }

    /// The newest first, those with a picture before those without.
    private var landed: [Playlist] {
        let newest = sync.playlists.sorted { $0.id > $1.id }
        return Array((newest.filter { $0.artURL != nil } + newest.filter { $0.artURL == nil }).prefix(12))
    }

    private var phaseText: String {
        switch sync.phase {
        case .reading(let name, let done, let total): "Reading \(name) (\(done + 1)/\(total))…"
        default: "Fetching playlists…"
        }
    }

    private func landedTile(_ playlist: Playlist) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            RemoteCover(url: playlist.artURL, corner: 10).shadow(color: .black.opacity(0.3), radius: 8, y: 4)
            Text(playlist.name).stashFont(.label).lineLimit(1)
        }
    }

    private var pendingTile: some View {
        VStack(alignment: .leading, spacing: 7) {
            Color(palette.glass).aspectRatio(1, contentMode: .fit).clipShape(RoundedRectangle(cornerRadius: 10))
            Color(palette.glass).frame(width: 60, height: 10).clipShape(Capsule())
        }
        .accessibilityHidden(true)
    }

    // MARK: Under it

    private func cards(_ connected: [Service]) -> some View {
        HStack(alignment: .top, spacing: 12) {
            ForEach(connected) { service in
                Button { choosing = service } label: { card(service) }.buttonStyle(Pressed())
            }
            if connected.count == 1, let missing = Service.allCases.first(where: { !connected.contains($0) }) {
                Button { accountsOpen = true } label: { addCard(missing) }.buttonStyle(Pressed())
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func addCard(_ missing: Service) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            BrandMark(service: missing, side: 40).frame(width: 72, height: 72)
            Text("Connect \(missing.name)").stashFont(.titleSmall).multilineTextAlignment(.leading)
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .overlay { RoundedRectangle(cornerRadius: 18).strokeBorder(Color(palette.glassBorder)) }
        .contentShape(Rectangle())
    }

    private func card(_ service: Service) -> some View {
        let mine = sync.playlists(of: service)
        let own = mine.filter { $0.kind == .playlist }, mixes = mine.filter { $0.kind == .mix }
        let albums = mine.count { $0.kind == .album }
        let line = counted(own.count, "playlist", "playlists") + " · " + counted(mixes.count, "mix", "mixes") + (albums > 0 ? " · " + counted(albums, "album", "albums") : "")
        return VStack(alignment: .leading, spacing: 10) {
            mosaic((own + mixes).compactMap(\.artURL))
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Circle().fill(Color(service.brand)).frame(width: 8, height: 8)
                    Text(service.name).stashFont(.titleSmall)
                }
                Text(line).stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary))
            }
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(Color(palette.glass), in: RoundedRectangle(cornerRadius: 18))
        .contentShape(Rectangle())
    }

    private func mosaic(_ arts: [String]) -> some View {
        VStack(spacing: 0) {
            ForEach([0, 2], id: \.self) { row in
                HStack(spacing: 0) {
                    ForEach([row, row + 1], id: \.self) { n in
                        RemoteCover(url: n < arts.count ? arts[n] : nil, corner: 0, size: 36).frame(width: 36, height: 36)
                    }
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private func troubleRow(_ text: String) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Not everything came in").font(.custom("Inter-SemiBold", size: 16, relativeTo: .body))
                Text(text).stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary))
            }
            Spacer(minLength: 0)
            Circle().fill(Color(Palette.warning)).frame(width: 8, height: 8)
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 10)
        .accessibilityElement(children: .combine)
    }

    private var downloadsRow: some View {
        let isBad = downloads.hold == .full || (downloads.failedCount > 0 && downloads.active.isEmpty)
        return linkRow("Downloads", downloads.summary, color: isBad ? Palette.error : palette.textSecondary, arrow: true) { downloadsOpen = true }
            .overlay(alignment: .bottom) {
                if let part = downloads.progress { ProgressView(value: part).tint(Color(palette.text)).padding(.horizontal, 4).accessibilityHidden(true) }
            }
    }

    /// Only while there is something to review.
    @ViewBuilder private var reviewRow: some View {
        let (unmatched, flagged) = (library.unmatched.count, library.flagged.count)
        if unmatched + flagged > 0 {
            let words = flagged == 0 ? "\(counted(unmatched, "song", "songs")) couldn't be matched" : unmatched == 0 ? "\(counted(flagged, "song", "songs")) flagged as wrong match"
                : unmatched + flagged == 1 ? "1 song needs review" : "\(unmatched + flagged) songs need review"
            linkRow(LocalizedStringKey(words), nil) { reviewOpen = true }
        }
    }

    /// A plain row under a hairline (Android's SyncLinkRow).
    private func linkRow(_ title: LocalizedStringKey, _ value: String?, color: ARGB? = nil, arrow: Bool = false, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(title).font(.custom("Inter-Regular", size: 16, relativeTo: .body))
                Spacer(minLength: 8)
                if let value { Text(value).stashFont(.bodySmall).foregroundStyle(Color(color ?? palette.textSecondary)).multilineTextAlignment(.trailing) }
                if value == nil || arrow {
                    Image(systemName: "chevron.right").font(.system(size: 13, weight: .medium)).foregroundStyle(Color(palette.textSecondary))
                }
            }
            .padding(.horizontal, 4)
            .frame(minHeight: 52)
            .contentShape(Rectangle())
        }
        .buttonStyle(Pressed())
        .overlay(alignment: .top) { Color(palette.glassBorder).frame(height: 1) }
    }

    private var expiredBanner: some View {
        let amber = Color(ARGB(0xFFFFAA00)), both = expired.count > 1, name = expired.first?.name ?? ""
        return VStack(alignment: .leading, spacing: 4) {
            Text(both ? "Sign-ins expired" : "\(name) session expired").stashFont(.titleSmall)
            Text(both ? "Both Spotify and YouTube Music need fresh sign-ins to resume sync." : "Reconnect to include your \(name) library in sync.")
                .stashFont(.bodySmall)
                .foregroundStyle(Color(palette.textSecondary))
            Button { accountsOpen = true } label: {
                Text("Reconnect").stashFont(.bodyStrong).foregroundStyle(.black).padding(.horizontal, 20).frame(minHeight: 44).background(amber, in: RoundedRectangle(cornerRadius: 8))
            }
            .buttonStyle(Pressed())
            .padding(.top, 6)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(amber.opacity(0.18), in: RoundedRectangle(cornerRadius: 12))
        .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(amber.opacity(0.5)) }
    }
}

extension Accounts {
    /// The services to show: an expired sign-in still has its playlists.
    var connected: [Service] { Service.allCases.filter { ![.signedOut, .connecting].contains(state($0)) } }
}

extension Service {
    var brand: ARGB { self == .spotify ? Palette.spotify : Palette.youtube }
}

struct BrandMark: View {
    let service: Service
    let side: CGFloat
    var body: some View {
        Image(service == .spotify ? "BrandSpotify" : "BrandYouTubeMusic").resizable().frame(width: side, height: side)
            .foregroundStyle(Color(service.brand))
            .accessibilityHidden(true)
    }
}

private struct BrandDot: View {
    let service: Service
    @Environment(\.palette) private var palette
    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(Color(service.brand)).frame(width: 8, height: 8)
            Text(service == .spotify ? "Spotify" : "YouTube").stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary))
        }
        .fixedSize()
    }
}

/// The one thing to tap: light on the dark ground (Android's PrimaryPill).
private struct Pill: View {
    let title: LocalizedStringKey
    let action: () -> Void
    @Environment(\.palette) private var palette
    var body: some View {
        Button(action: action) {
            Text(title).stashFont(.bodyStrong).foregroundStyle(Color(palette.background)).frame(maxWidth: .infinity, minHeight: 50).background(Color(palette.text), in: Capsule())
        }
        .buttonStyle(Pressed())
    }
}
