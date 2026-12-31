import StashKit
import SwiftUI

/// Home (Android's HomeScreen): the wordmark, Daily Discover with the listener's own mixes beside it, then rails of what there is to play: the
/// playlists, and the services' mixes on the rails Android puts them on. Offline those are what is kept on this phone.
struct HomePage: View {
    /// Its tab shows, and the player isn't over it. A tab stays alive behind the others, so it appears only once.
    let isInFront: Bool
    let openTab: (StashTab) -> Void
    @Environment(SyncModel.self) private var sync
    @Environment(Library.self) private var library
    @Environment(Accounts.self) private var accounts
    @Environment(Streams.self) private var streams
    @Environment(Mixes.self) private var mixes
    @Environment(Listening.self) private var listening
    @Environment(HomeLayout.self) private var layout
    @Environment(CommunityModel.self) private var posts
    @Environment(\.scenePhase) private var phase
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album
    @State private var opened: Playlist?
    @State private var isEditing = false
    @State private var openedMix: Mix?
    @State private var all: MixRail?
    @State private var building: Building?
    @State private var place = Listening.Place.asked
    @State private var recap: RecapPeriod?
    /// An album or an artist of YouTube Music.
    @State private var found: SearchPage.Place?
    /// A page of Community, and the song that Home's card about it opens with while the listener wasn't asked yet.
    @State private var community: CommunityPlace?
    @State private var invited: Track?
    /// The mix builder's screen, on a mix or on none.
    private struct Building: Identifiable { let mix: Mix?; var id: Int64 { mix?.id ?? 0 } }

    /// Android's HOME_RAIL_LIMIT.
    private static let railLimit = 12

    var body: some View {
        let picked = sync.shown
        let playlists = picked.filter { $0.kind == .playlist }.onHome()
        // One card for all liked songs, as on Android: it opens the Library's Liked list, which has the services' too.
        let likes = Set(sync.serviceLikes), liked = library.songs.filter { $0.isLiked || likes.contains($0.id) }.count
        let hasLiked = liked > 0 || picked.contains { $0.kind == .liked }, own = HomeCards.order(mixes.onHome, kept: layout.cards)
        // Nothing to play yet: a mix that is only being made doesn't change that.
        let isNew = picked.allSatisfy { $0.isOwn && $0.count == 0 } && liked == 0 && !own.contains { !$0.isDaily || $0.state == .ready }
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                HStack {
                    Image("Wordmark").resizable().scaledToFit().frame(height: 37)
                        .foregroundStyle(album.isPlaying ? album.ink : Color(palette.text))
                        .accessibilityLabel("Stash")
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    ModeChip()
                }
                .padding(.leading, 20)
                .padding(.trailing, 12)
                .padding(.vertical, 12)
                if isNew { personalize }
                // Where Community itself comes when it is turned on.
                let invite = layout.isCommunityUnasked ? invited : nil, isUnder = layout.shown.first == .discover
                if let invite, !isUnder { CommunityInvite(track: invite) }
                ForEach(layout.shown, id: \.self) { section in
                    switch section {
                    case .discover: if !isNew, !own.isEmpty { DiscoverPager(mixes: own, open: { openedMix = $0 }, edit: { building = Building(mix: $0) }) }
                    case .yourPlaylists:
                        if !playlists.isEmpty || (hasLiked && layout.showsLiked) {
                            HomeRail(title: "Your playlists") {
                                if hasLiked, layout.showsLiked { Button { library.show = .liked; openTab(.library) } label: { LikedCard(count: liked) } }
                                ForEach(playlists.cut(Self.railLimit)) { p in
                                    Button { opened = p } label: { HomeCard(playlist: p) }.contextMenu { PlaylistActions(playlist: p) { opened = p } }
                                }
                            }
                        }
                    case .yourListening: ListeningSection(place: $place, recap: $recap)
                    case .becauseYouLike: BecauseSection()
                    case .newFromArtists: ReleasesSection { found = $0 }
                    case .madeForYou: rail(.madeForYou, of: picked)
                    case .radios: rail(.radios, of: picked)
                    case .moodDecades: rail(.moodDecades, of: picked)
                    case .community: CommunitySection { community = $0 }
                    }
                    if let invite, isUnder, section == .discover { CommunityInvite(track: invite) }
                }
                if !isNew { EditHomeButton { isEditing = true } }
            }
            .padding(.bottom, 24)
        }
        .clearsChrome()
        .navigationDestination(item: $opened) { PlaylistPage(playlist: $0) }
        .navigationDestination(item: $all) { MixGridPage(rail: $0) }
        .navigationDestination(item: $openedMix) { MixPage(mix: $0) }
        .navigationDestination(isPresented: $isEditing) { HomeLayoutPage() }
        .navigationDestination(item: $found) { $0.page }
        .navigationDestination(item: $community) { $0.page }
        .listeningPlaces($place)
        // On a view of its own: one view shows one cover.
        .background { Color.clear.recaps($recap) }
        .fullScreenCover(item: $building) { MixBuilder(mix: $0.mix).stashTheme() }
        .onChange(of: isInFront, initial: true) { _, now in if now { invite() } }
        .onChange(of: posts.wanted, initial: true) { if let wanted = posts.wanted { (community, posts.wanted) = (wanted, nil) } }
        .onChange(of: phase) { _, now in if now == .active, isInFront { invite() } }
        .task {
            await sync.load()
            await mixes.load()
        }
        .task(id: sync.playlists) { await layout.look(sync) }
        // The ages and today's count move on while Home is open.
        .task {
            while !Task.isCancelled {
                await listening.load()
                try? await Task.sleep(for: .seconds(60))
            }
        }
        // `-sheet mixes`, `-sheet mix`, `-recap YES`: for the screenshots.
        #if DEBUG
        // `-invite YES`: a screenshot can't leave Home and come back.
        .onChange(of: posts.played) { if UserDefaults.standard.bool(forKey: "invite") { invite() } }
        // `-posts everything`, `yours` or a post's name: a page of Community.
        .task { if let name = UserDefaults.standard.string(forKey: "posts") { community = CommunityList(rawValue: name).map { .all($0) } ?? (name == "mine" ? .mine : name.hasPrefix("Station") ? .station(name) : .post(name)) } }
        // `-offer pick`, `song` or `mix`: what would be posted.
        .task(id: mixes.all.last?.state == .ready) {
            switch UserDefaults.standard.string(forKey: "offer") {
            case "pick": posts.offering = .pick
            case "song": posts.offering = library.songs.first.map { .song($0) }
            case "mix": posts.offering = mixes.all.first { !$0.songs.isEmpty }.map { .list(.mix($0.id), $0.name, isMix: true) }
            default: break
            }
        }
        .task(id: listening.glance?.recap?.period) { if UserDefaults.standard.bool(forKey: "recap") { recap = listening.glance?.recap?.period } }
        .task(id: mixes.all.last?.state == .ready) {
            switch UserDefaults.standard.string(forKey: "sheet") {
            case "mixes" where mixes.all.last?.state == .ready: building = Building(mix: nil)
            case "mix" where mixes.all.last?.state == .ready: openedMix = mixes.all.last
            default: break
            }
        }
        #endif
    }

    /// Looked at when Home comes to the front, never while somebody is on it: nothing pushes into it under a finger, and the song stays the same while the card is there.
    private func invite() {
        #if DEBUG
        // `-invite YES`: no other screenshot has the card.
        if UserDefaults.standard.string(forKey: "tab") != nil, !UserDefaults.standard.bool(forKey: "invite") { return }
        #endif
        if layout.isCommunityUnasked { invited = posts.played }
    }

    @ViewBuilder private func rail(_ rail: MixRail, of playlists: [Playlist]) -> some View {
        let mixes = layout.mixes(on: rail, of: playlists)
        if !mixes.isEmpty {
            HomeRail(title: rail.title, seeAll: mixes.count > Self.railLimit ? { all = rail } : nil) {
                ForEach(mixes.cut(Self.railLimit)) { p in
                    Button { opened = p } label: { HomeCard(playlist: p) }.contextMenu { PlaylistActions(playlist: p) { opened = p } }
                }
            }
        }
    }

    /// Android's PersonalizeCard: nothing is here yet. Offline a sync alone doesn't fill Home, so it says what is still to do.
    private var personalize: some View {
        let isConnected = !accounts.connected.isEmpty, isOnline = streams.isOnline
        return VStack(alignment: .leading, spacing: 10) {
            Text("Personalize your Home").stashFont(.titleSmall)
            Text(isOnline ? (isConnected ? "Sync once and your playlists show up here, ready to play." : "Connect Spotify or YouTube Music and your playlists show up here, ready to play.")
                 : isConnected ? "Choose playlists in Sync and they show up here." : "Connect Spotify or YouTube Music, then choose the playlists to keep on this phone.")
                .stashFont(.body).foregroundStyle(Color(palette.textSecondary))
            Button { openTab(.sync) } label: {
                Text(!isConnected ? "Get started" : isOnline ? "Open Sync" : "Choose playlists").stashFont(.bodyStrong).foregroundStyle(album.onAccent).padding(.horizontal, 20).frame(height: 40).background(album.accent, in: Capsule())
            }
            .buttonStyle(Pressed())
            .padding(.top, 2)
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard()
        .padding(.horizontal, 16)
        .padding(.top, 6)
    }
}

/// Android's CardRail: a title, then cards that scroll sideways.
struct HomeRail<Cards: View>: View {
    let title: String
    var seeAll: (() -> Void)?
    @ViewBuilder let cards: Cards
    @Environment(\.album) private var album

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(title).stashFont(.titleSmall).accessibilityAddTraits(.isHeader)
                Spacer()
                if let seeAll { Button("See all", action: seeAll).stashFont(.label).foregroundStyle(album.ink).buttonStyle(.plain) }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) { cards.buttonStyle(Pressed()) }.padding(.horizontal, 20)
            }
        }
        .padding(.top, 16)
    }
}

/// Android's MixRailCard: a square cover under a hairline ring, the service's dot, a heart on a favorite, the name on up to two lines.
struct HomeCard: View {
    let playlist: Playlist
    var side: CGFloat = 120
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            PlaylistCover(playlist: playlist, side: side, corner: 10)
                .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(Color(palette.glassBorder)) }
                .overlay(alignment: .topLeading) {
                    if let brand = Service(rawValue: playlist.service)?.brand { Circle().fill(Color(brand)).frame(width: 8, height: 8).padding(6) }
                }
                .overlay(alignment: .topTrailing) {
                    if playlist.kind == .mix, playlist.firstSince != nil {
                        Image(systemName: "heart.fill").font(.system(size: 11)).foregroundStyle(.white).frame(width: 22, height: 22)
                            .background(.black.opacity(0.45), in: Circle()).padding(6).accessibilityLabel("Favorite")
                    }
                }
            Text(playlist.name).stashFont(.label).lineLimit(2).multilineTextAlignment(.leading)
        }
        .frame(width: side, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}

/// Android's LikedHomeCard: a check on the album's colour, and how many songs.
private struct LikedCard: View {
    let count: Int
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            LinearGradient(colors: [album.accent, album.accent.opacity(0.55)], startPoint: .topLeading, endPoint: .bottomTrailing)
                .frame(width: 120, height: 120)
                .overlay { Image(systemName: "checkmark").font(.system(size: 38, weight: .semibold)).foregroundStyle(album.onAccent) }
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .padding(.bottom, 8)
                .accessibilityHidden(true)
            Text("Liked Songs").stashFont(.label)
            Text(count == 1 ? "1 song" : "\(count) songs").font(.custom("Inter-Regular", size: 11, relativeTo: .caption2)).foregroundStyle(Color(palette.textTertiary))
        }
        .frame(width: 120, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}

/// "See all": every mix of a rail, two to a row (Android's MixBrowseScreen).
private struct MixGridPage: View {
    let rail: MixRail
    @Environment(SyncModel.self) private var sync
    @Environment(HomeLayout.self) private var layout
    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss
    @State private var opened: Playlist?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                IconButton("chevron.left", "Back", size: 19) { dismiss() }
                Text(rail.title).stashFont(.title).accessibilityAddTraits(.isHeader)
                Spacer()
            }
            .padding(.horizontal, 8)
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 16, alignment: .top)], spacing: 20) {
                    ForEach(layout.mixes(on: rail, of: sync.shown)) { p in
                        Button { opened = p } label: { HomeCard(playlist: p, side: 140) }.buttonStyle(Pressed())
                            .contextMenu { PlaylistActions(playlist: p) { opened = p } }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
            }
            .clearsChrome()
        }
        .background(Color(palette.background).ignoresSafeArea())
        .stashPage()
        .navigationDestination(item: $opened) { PlaylistPage(playlist: $0) }
    }
}
