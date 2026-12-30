import StashKit
import SwiftUI
import UniformTypeIdentifiers

/// Android's LibraryScreen: the actions, the five chips, then the list.
struct LibraryPage: View {
    enum Chip: String, CaseIterable, Identifiable {
        case songs, liked, playlists, artists, albums
        var id: Self { self }
        var title: LocalizedStringKey {
            switch self {
            case .songs: "Songs"
            case .liked: "Liked"
            case .playlists: "Playlists"
            case .artists: "Artists"
            case .albums: "Albums"
            }
        }
    }

    let openTab: (StashTab) -> Void
    @Environment(Library.self) private var library
    @Environment(Player.self) private var player
    @Environment(SyncModel.self) private var sync
    @Environment(Mixes.self) private var mixes
    @Environment(Accounts.self) private var accounts
    @Environment(Streams.self) private var streams
    @Environment(Listening.self) private var listening
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album
    @AppStorage(LibraryList.songs.key) private var songSort = LibraryList.songs.standard
    @AppStorage(LibraryList.liked.key) private var likedSort = LibraryList.liked.standard
    @AppStorage(LibraryList.playlists.key) private var playlistSort = LibraryList.playlists.standard
    @AppStorage(LibraryList.artists.key) private var artistSort = LibraryList.artists.standard
    @AppStorage(LibraryList.albums.key) private var albumSort = LibraryList.albums.standard
    /// Which songs the Songs list has. "Downloaded" and "Not downloaded" count only while Online.
    @AppStorage("library.filter") private var pickedFilter = SongFilter.all
    @AppStorage("library.flacRate") private var rate: Int?
    // `-sheet sort`: for the screenshots.
    @State private var isSorting = UserDefaults.standard.string(forKey: "sheet") == "sort"
    /// The sample rates that were read of files so far.
    @State private var knownRates: [String: Int] = [:]
    @State private var showsSingles = false
    @State private var chip = UserDefaults.standard.string(forKey: "chip").flatMap(Chip.init) ?? .songs
    @State private var searching = false
    @State private var query = UserDefaults.standard.string(forKey: "query") ?? ""
    @State private var picking = false
    /// The songs that are picked to do one thing with.
    @State private var selection = Picking()
    @State private var isNaming = false
    // `-sheet link` and `-link <address>`: for the screenshots.
    @State private var isPasting = UserDefaults.standard.string(forKey: "sheet") == "link"
    @State private var source = UserDefaults.standard.string(forKey: "link").flatMap(MusicLink.init).map(LinkSource.link)
    @State private var isPickingList = false
    /// Nil until they've been worked out the first time.
    @State private var lists: Lists?
    @State private var opened: SongGroup?
    @State private var openedPlaylist: Playlist?
    @State private var openedMix: Mix?
    @State private var removing: SavedAlbum?
    /// Which likes the Liked list has.
    @State private var pickedLikes = LikedFrom.all
    /// An artist whose songs are all to go.
    @State private var leaving: [Track] = []
    @State private var asksToDelete = false
    @Environment(Pages.self) private var pages
    @FocusState private var typing: Bool

    private var likedPlaces: [LikedFrom] { LikedFrom.offered(hasOwn: lists?.hasOwnLikes ?? false, services: Set(sync.likes.filter { !$0.value.isEmpty }.keys)) }
    private var likedFrom: LikedFrom { likedPlaces.contains(pickedLikes) ? pickedLikes : .all }
    private var filter: SongFilter { SongFilter.offered(isOnline: streams.isOnline).contains(pickedFilter) ? pickedFilter : .all }

    /// Worked out when the songs, the search or an order change, not each time the page is drawn.
    private struct Lists: Sendable {
        var songs: [Track] = [], liked: [Track] = [], recent: [Track] = []
        /// Some are liked in Stash.
        var hasOwnLikes = false
        /// The same songs by genre, when that is their order.
        var genres: [GenreSection] = []
        var artists: [SongGroup] = [], albums: [SongGroup] = []
        /// The artists with one song, who are folded away.
        var singles: [SongGroup] = []
        /// The sample rates to pick from under FLAC.
        var rates: [Int] = []

        init(_ want: Wanted, _ facts: SongFacts) {
            let found = want.tracks.matching(want.query)
            // The newest first, which also settles what an order by a number leaves open.
            songs = found.only(want.filter, facts, rate: want.rate).sorted(by: .recentlyAdded)
            if want.sorts.songs == .genre {
                genres = GenreSection.of(songs, facts)
                songs = genres.flatMap(\.tracks)
            } else if want.sorts.songs != .recentlyAdded { songs = songs.sorted(by: want.sorts.songs, facts) }
            liked = found.liked(and: want.likes, from: want.likedFrom)
            hasOwnLikes = want.tracks.contains(where: \.isLiked)
            if want.sorts.liked != .recentlyAdded { liked = liked.sorted(by: want.sorts.liked, facts) }
            recent = want.query.isEmpty && want.filter == .all ? Array(want.tracks.sorted(by: .recentlyAdded).prefix(12)) : []
            let everyone = found.byArtist().sorted(by: want.sorts.artists, facts)
            artists = everyone.filter { $0.tracks.count > 1 }
            singles = everyone.filter { $0.tracks.count == 1 }
            // Only what is saved whole (Android's SavedAlbums): songs that name the same album are none.
            let byID = Dictionary(want.tracks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            albums = SavedAlbum.cards(want.albums, isOnline: want.isOnline).filter { $0.matches(want.query) }.map { SongGroup($0, songs: byID) }.sorted(by: want.sorts.albums, facts)
            if want.filter == .flac { rates = want.tracks.rates(facts) }
        }
    }

    private struct Sorts: Equatable, Sendable {
        let songs, liked, artists, albums: SongSort
        func has(_ sort: SongSort) -> Bool { [songs, liked, artists, albums].contains(sort) }
    }
    private struct Wanted: Equatable, Sendable {
        let tracks: [Track], likes: [String: [Int64]], likedFrom: LikedFrom, query: String, sorts: Sorts, filter: SongFilter, rate: Int?, albums: [SavedAlbum], isOnline: Bool
        /// Counts the plays and the genres that came in, while an order goes by them.
        let changes: Int
    }
    private var wanted: Wanted {
        let sorts = Sorts(songs: songSort, liked: likedSort, artists: artistSort, albums: albumSort)
        return Wanted(tracks: library.songs, likes: sync.likes, likedFrom: likedFrom, query: query, sorts: sorts, filter: filter, rate: rate, albums: sync.albums, isOnline: streams.isOnline,
                      changes: sorts.has(.recentlyPlayed) || songSort == .genre ? listening.changes : 0)
    }

    private func facts(for want: Wanted) async -> SongFacts {
        let byPlays = want.sorts.has(.recentlyPlayed), byService = want.filter == .spotify || want.filter == .youTube, byGenre = want.sorts.songs == .genre
        var facts = byPlays || byService || byGenre ? await listening.facts(plays: byPlays, services: byService, genres: byGenre) : SongFacts()
        if want.sorts.has(.fileSize) { facts.sizes = await library.musicFiles.sizes() }
        if want.filter == .flac {
            facts.rates = await library.musicFiles.rates(of: want.tracks.filter { $0.isHere && $0.isLossless }.map(\.fileName), known: knownRates)
            knownRates = facts.rates
        }
        return facts
    }

    var body: some View {
        VStack(spacing: 0) {
            actions
            if let importing = library.importing { progress(importing.done, of: importing.total) }
            if searching { searchBar }
            if chip == .songs, let said = filter.said(rate: rate) { narrowed(said) }
            chips
            if chip == .liked, !likedPlaces.isEmpty { ChipRow(choices: likedPlaces.map { ($0, $0.name) }, picked: Binding { likedFrom } set: { pickedLikes = $0 }).padding(.vertical, 4) }
            if let lists { list(lists) } else { Spacer() }
        }
        .task(id: wanted) {
            // Off the main thread: a library of tens of thousands takes long enough to make typing stutter.
            let want = wanted, facts = await facts(for: want)
            let made = await Task.detached(priority: .userInitiated) { Lists(want, facts) }.value
            guard !Task.isCancelled else { return }
            lists = made
            #if DEBUG
            if let name = UserDefaults.standard.string(forKey: "group"), opened == nil {
                opened = (made.artists + made.singles + made.albums).first { $0.name == name }
            }
            // `-select 3`: so many songs are picked, for the screenshots.
            if !selection.isOn { for song in made.songs.prefix(UserDefaults.standard.integer(forKey: "select")) { selection.toggle(song) } }
            #endif
        }
        // The genres of artists that Last.fm hasn't been asked about come in while the listener reads on.
        .task(id: songSort == .genre && chip == .songs) { if songSort == .genre, chip == .songs { await listening.findGenres(library: true) } }
        .picks((chip == .songs ? lists?.songs : chip == .liked ? lists?.liked : nil) ?? [], with: selection)
        .fileImporter(isPresented: $picking, allowedContentTypes: [.audio], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls): Task { await library.add(urls) }
            case .failure(let error): library.message = error.localizedDescription
            }
        }
        .background {
            // Not on the same view as the one above: only one of them would open. Any file may be picked, since iOS has no name for most kinds of playlist.
            Color.clear.fileImporter(isPresented: $isPickingList, allowedContentTypes: [.data]) { result in if case .success(let file) = result { source = .file(file) } }
        }
        .asksForName("Create Playlist", "Create", isPresented: $isNaming) { name in
            // It opens, and says there how songs get into it.
            Task { if let made = await sync.make(name) { openedPlaylist = made } else { library.message = "That couldn't be saved." } }
        }
        .navigationDestination(item: $opened) { GroupPage(group: $0) }
        .navigationDestination(item: $openedPlaylist) { PlaylistPage(playlist: $0) }
        .navigationDestination(item: $openedMix) { MixPage(mix: $0) }
        .confirmationDialog("Remove this album?", isPresented: Binding { removing != nil } set: { if !$0 { removing = nil } }, titleVisibility: .visible, presenting: removing) { album in
            Button("Remove Album", role: .destructive) {
                Task { library.message = await sync.forget(album) ? "\(album.playlist.name) was removed from your albums" : "That couldn't be saved." }
            }
        } message: { album in Text("\(album.playlist.name) leaves your library here. Its downloads stay, and nothing changes on Spotify or YouTube Music.") }
        .background { Color.clear.asksToDelete(leaving, isPresented: $asksToDelete) { gone in library.message = "Deleted \(counted(gone, "song", "songs"))." } }
        .navigationDestination(item: $source) { LinkPage(source: $0) }
        .sheet(isPresented: $isSorting) { sortSheet }
        .sheet(isPresented: $isPasting) { PasteLinkSheet { source = .link($0) }.stashTheme() }
        .onChange(of: library.show, initial: true) { _, wanted in
            if let wanted { chip = wanted; library.show = nil }
        }
        .task {
            await sync.load()
            #if DEBUG
            // `-list songs`, `links` or `none`: a playlist file with that in it.
            if let what = UserDefaults.standard.string(forKey: "list"), source == nil { source = .file(PretendLinks.file(what)) }
            if let name = UserDefaults.standard.string(forKey: "playlist") { openedPlaylist = sync.shown.first { $0.name == name } }
            #endif
        }
    }

    private var actions: some View {
        HStack(spacing: 0) {
            Spacer()
            IconButton("shuffle", "Shuffle", size: 19) { player.shuffle((chip == .liked ? lists?.liked : lists?.songs) ?? [], as: chip == .liked ? .liked : .alone) }
                .foregroundStyle(album.accent)
                .disabled(library.songs.isEmpty)
            Menu {
                Button("New playlist", systemImage: "music.note.list") { isNaming = true }
                Button("Add from a link", systemImage: "link") { isPasting = true }
                Button("Import audio files", systemImage: "square.and.arrow.down") { picking = true }.disabled(library.importing != nil)
                Button("Import a playlist file", systemImage: "doc.text") { isPickingList = true }
            } label: {
                Image(systemName: "plus").font(.system(size: 21, weight: .medium)).frame(width: 48, height: 48).contentShape(Rectangle())
            }
            .accessibilityLabel("Add to library")
            IconButton("magnifyingglass", "Search library", size: 19) {
                // Closing the search clears it, so the list is never narrowed by something out of sight.
                if searching { query = "" }
                searching.toggle()
                typing = searching
            }
            IconButton("slider.horizontal.3", "Sort and filter", size: 19) { isSorting = true }
        }
        .foregroundStyle(Color(palette.text))
        .padding(.trailing, 8)
        .padding(.top, 8)
    }

    /// Each list has its own sorts; only Songs has the filters.
    private var sortSheet: some View {
        let list: LibraryList = switch chip {
        case .songs: .songs
        case .liked: .liked
        case .playlists: .playlists
        case .artists: .artists
        case .albums: .albums
        }
        let sort = switch chip {
        case .songs: $songSort
        case .liked: $likedSort
        case .playlists: $playlistSort
        case .artists: $artistSort
        case .albums: $albumSort
        }
        let filters = chip == .songs ? SortSheet.Filters(filter: Binding { filter } set: { (pickedFilter, rate) = ($0, nil) }, rate: $rate, rates: lists?.rates ?? [], isOnline: streams.isOnline) : nil
        return SortSheet(list: list, sort: sort, filters: filters).stashTheme()
    }

    /// The filter is kept, so the page says that it is on: a tap takes it off (Android's ActiveFilterChip).
    private func narrowed(_ said: String) -> some View {
        Button { (pickedFilter, rate) = (.all, nil) } label: {
            HStack(spacing: 8) {
                Text(said).stashFont(.bodyStrong).lineLimit(1)
                Image(systemName: "xmark").font(.system(size: 12, weight: .semibold))
            }
            .foregroundStyle(album.ink)
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(album.accent.opacity(0.16), in: RoundedRectangle(cornerRadius: 8))
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(Pressed())
        .accessibilityLabel(said)
        .accessibilityHint("Clears the filter")
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20)
    }

    private func progress(_ done: Int, of total: Int) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Importing \(done + 1) of \(total)").stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary))
            ProgressView(value: Double(done), total: Double(total)).tint(album.accent)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
    }

    private var searchBar: some View {
        HStack(spacing: 12) {
            Image(systemName: "magnifyingglass").foregroundStyle(Color(palette.textTertiary)).accessibilityHidden(true)
            TextField("", text: $query, prompt: Text("Search library...").foregroundStyle(Color(palette.textTertiary)))
                .stashFont(.body)
                .focused($typing)
                .autocorrectionDisabled()
                .submitLabel(.done)
                .accessibilityLabel("Search library")
            if !query.isEmpty {
                Button { query = "" } label: { Image(systemName: "xmark").frame(width: 32, height: 32) }
                    .foregroundStyle(Color(palette.textTertiary))
                    .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 52)
        .background(Color(palette.glass), in: RoundedRectangle(cornerRadius: 16))
        .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(Color(palette.glassBorder)) }
        .padding(.horizontal, 20)
        .padding(.vertical, 4)
    }

    private var chips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 7) {
                ForEach(Chip.allCases) { c in
                    Button { chip = c } label: { chipLabel(c, lit: c == chip) }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(c == chip ? .isSelected : [])
                }
            }
            .padding(.horizontal, 20)
        }
    }

    private func chipLabel(_ c: Chip, lit: Bool) -> some View {
        Text(c.title)
            .font(.custom("Inter-SemiBold", size: 12.65, relativeTo: .caption))
            .foregroundStyle(lit ? album.onAccent : Color(palette.textSecondary))
            .padding(.horizontal, 15)
            .padding(.vertical, 8)
            .background(lit ? album.accent : Color(palette.elevated), in: Capsule())
            .frame(minHeight: 44)
            .contentShape(Rectangle())
    }

    @ViewBuilder private func list(_ lists: Lists) -> some View {
        switch chip {
        case .songs:
            if lists.songs.isEmpty { if let nothing = filter.nothing(rate: rate, matching: query) { noneOfThem(nothing) } else { empty } } else {
                List {
                    if !lists.recent.isEmpty { recentRail(lists.recent) }
                    if lists.genres.isEmpty { songRows(lists.songs) } else { byGenre(lists) }
                }
                .stashList()
                .jumpsToPlaying(lists.songs, isOn: !selection.isOn)
            }
        case .liked:
            if lists.liked.isEmpty, !query.isEmpty { empty } else if lists.liked.isEmpty {
                let isComing = sync.shown.contains { $0.kind == .liked }
                nothing("No liked songs yet", !isComing ? "Songs you like show up here." : streams.isOnline ? "Your liked songs show up here once they've been read."
                        : "Your liked songs show up here once they're downloaded.")
            } else {
                List { songRows(lists.liked, as: .liked) }.stashList().jumpsToPlaying(lists.liked, isOn: !selection.isOn)
            }
        case .playlists: playlists
        case .artists: groups(lists.artists, none: "No artists yet", singles: lists.singles)
        case .albums: albums(lists.albums)
        }
    }

    /// Stash's own mixes, the listener's own playlists, then those kept on this phone, and all of them while Online. The others are on the Sync tab.
    @ViewBuilder private var playlists: some View {
        let shown = sync.shown.filter { query.isEmpty || $0.name.localizedStandardContains(query) }.sorted(by: playlistSort)
        let own = mixes.listed.filter { query.isEmpty || $0.name.localizedStandardContains(query) }
        if shown.isEmpty, own.isEmpty {
            if query.isEmpty {
                nothing("No playlists yet", streams.isOnline ? "Connect Spotify or YouTube Music in the Sync tab and sync, and your playlists show up here."
                        : accounts.connected.isEmpty ? "Connect Spotify or YouTube Music in the Sync tab, then choose the playlists to keep on this phone."
                        : "Playlists you save from the Sync tab show up here.")
            } else { empty }
        } else {
            List {
                ForEach(own) { mix in Button { openedMix = mix } label: { MixRow(mix: mix) }.songRow() }
                ForEach(shown) { playlist in PlaylistRow(playlist: playlist) { openedPlaylist = playlist } }
            }
            .stashList()
        }
    }

    /// A saved album opens as the playlist it is kept as.
    @ViewBuilder private func albums(_ groups: [SongGroup]) -> some View {
        if groups.isEmpty {
            if !query.isEmpty { empty } else {
                nothing("No albums yet", streams.isOnline ? "Tap Save on an album's page, or save it on Spotify or YouTube Music and sync." : "Saved albums show up here once all of their songs are on this phone.")
            }
        } else {
            List {
                ForEach(groups) { group in
                    if let album = sync.albums.first(where: { String($0.id) == group.id }) {
                        Button { openedPlaylist = album.playlist } label: { GroupRow(group: group) }
                            .contextMenu {
                                if let first = group.tracks.first {
                                    Button("Play Album", systemImage: "play") { play(group) }
                                    Button("Add to Queue", systemImage: "text.append") { player.addToQueue(group.tracks) }
                                    Button("View Artist", systemImage: "person") { pages.view(.artist, of: first) }
                                }
                                Button("Remove Album", systemImage: "trash", role: .destructive) { removing = album }
                            }
                            .songRow()
                    }
                }
            }
            .stashList()
        }
    }

    @ViewBuilder private func groups(_ groups: [SongGroup], none: LocalizedStringKey, singles: [SongGroup] = []) -> some View {
        if groups.isEmpty, singles.isEmpty { if query.isEmpty { nothing(none, "They come from the songs in your library.") } else { empty } } else {
            // With nobody else to show, they aren't folded away.
            let isOpen = showsSingles || groups.isEmpty
            List {
                rows(groups)
                if !singles.isEmpty {
                    if !groups.isEmpty { singlesRow(singles.count, isOpen: isOpen).songRow() }
                    if isOpen { rows(singles) }
                }
            }
            .stashList()
        }
    }

    private func rows(_ groups: [SongGroup]) -> some View {
        ForEach(groups) { group in
            Button { opened = group } label: { GroupRow(group: group) }
                .contextMenu {
                    Button("Play All by Artist", systemImage: "play") { play(group) }
                    Button("Add to Queue", systemImage: "text.append") { player.addToQueue(group.tracks) }
                    Button("Delete All by Artist", systemImage: "trash", role: .destructive) { (leaving, asksToDelete) = (group.tracks, true) }
                }
                .songRow()
        }
    }

    /// In the order of its page.
    private func play(_ group: SongGroup) {
        player.setShuffled(false)
        player.play(group.tracks, as: group.artist.map { .album(group.name, $0) } ?? .artist(group.name))
    }

    /// Artists with one song stand behind a row of their own: playlists bring many of them.
    private func singlesRow(_ count: Int, isOpen: Bool) -> some View {
        Button { withAnimation(.easeOut(duration: 0.2)) { showsSingles.toggle() } } label: {
            HStack {
                Text(isOpen ? "Hide single-track artists" : "\(counted(count, "artist", "artists")) with 1 track").stashFont(.body).foregroundStyle(Color(palette.textSecondary))
                Spacer(minLength: 8)
                Image(systemName: isOpen ? "chevron.up" : "chevron.down").font(.system(size: 13, weight: .medium)).foregroundStyle(Color(palette.textSecondary)).accessibilityHidden(true)
            }
            .padding(16)
            .contentShape(Rectangle())
        }
        .buttonStyle(Pressed())
        .glassCard()
    }

    /// Android's genre sections: the name stays at the top while its songs go by.
    private func byGenre(_ lists: Lists) -> some View {
        ForEach(lists.genres) { section in
            Section {
                ForEach(section.notes, id: \.self) { Text($0).stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary)).padding(.vertical, 2).songRow() }
                songRows(section.tracks, among: lists.songs)
            } header: {
                HStack(spacing: 8) {
                    Text(section.name).stashFont(.titleSmall).foregroundStyle(Color(palette.text))
                    Text(section.tracks.count.formatted()).stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary))
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 8)
                .background(Color(palette.background))
                .listRowInsets(EdgeInsets())
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(section.name), \(counted(section.tracks.count, "song", "songs"))")
                .accessibilityAddTraits(.isHeader)
            }
        }
    }

    /// [among]: what plays on after one of them, when that is more than these.
    private func songRows(_ songs: [Track], among all: [Track]? = nil, as list: PlayedFrom = .alone) -> some View {
        ForEach(songs) { track in
            SongRow(track: track) {
                let all = all ?? songs
                if let i = all.firstIndex(where: { $0.id == track.id }) { player.play(all, from: i, as: list) }
            }
        }
    }

    private func recentRail(_ recent: [Track]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("RECENTLY ADDED")
                .font(.custom("Inter-Medium", size: 11, relativeTo: .caption2))
                .tracking(0.8)
                .foregroundStyle(album.ink)
                .padding(.horizontal, 20)
                .accessibilityAddTraits(.isHeader)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(recent, id: \.recentID) { track in
                        Button { player.play(recent, from: recent.firstIndex(of: track) ?? 0) } label: { recentCard(track) }
                            .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 20)
            }
        }
        .padding(.vertical, 8)
        .listRowInsets(EdgeInsets())
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
    }

    private func recentCard(_ track: Track) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            SongCover(track: track, side: 144, corner: 12).padding(.bottom, 4)
            Text(track.title).stashFont(.body)
            Text(track.artist).stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary))
        }
        .lineLimit(1)
        .frame(width: 144, alignment: .leading)
    }

    @ViewBuilder private var empty: some View {
        if !query.isEmpty {
            nothing("No matches", "Nothing in your library matches “\(query)”.")
        } else {
            let isConnected = !accounts.connected.isEmpty
            ScrollView {
                VStack(spacing: 12) {
                    Text("No songs yet").stashFont(.title)
                    Text(isConnected ? "Songs from \(streams.isOnline ? "your playlists" : "the playlists you save in the Sync tab") show up here. You can also find songs in Search, or import audio files from this phone."
                         : "Connect Spotify or YouTube Music and your playlists' songs show up here. You can also find songs in Search, or import audio files from this phone.")
                        .stashFont(.body)
                        .foregroundStyle(Color(palette.textSecondary))
                        .multilineTextAlignment(.center)
                        .padding(.bottom, 8)
                    Button { openTab(.sync) } label: {
                        Text(!isConnected ? "Connect a music service" : streams.isOnline ? "Open Sync" : "Choose playlists")
                            .stashFont(.bodyStrong)
                            .foregroundStyle(album.onAccent)
                            .padding(.horizontal, 24)
                            .frame(minHeight: 44)
                            .background(album.accent, in: Capsule())
                    }
                    .buttonStyle(Pressed())
                    Button("Find songs in Search") { openTab(.search) }.stashFont(.bodyStrong).frame(minHeight: 44)
                    Button("Import from this phone") { picking = true }.stashFont(.bodyStrong).frame(minHeight: 44)
                }
                .tint(album.ink)
                .padding(.horizontal, 32)
                .padding(.top, 72)
                .frame(maxWidth: .infinity)
            }
            .clearsChrome()
        }
    }

    /// The filter has none: it can be taken off right here.
    private func noneOfThem(_ said: String) -> some View {
        VStack(spacing: 8) {
            Text(said).stashFont(.title).multilineTextAlignment(.center)
            Button("Show all songs") { (pickedFilter, rate, query) = (.all, nil, "") }.stashFont(.bodyStrong).foregroundStyle(album.ink).buttonStyle(Pressed()).frame(minHeight: 44)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clearsChrome()
    }

    private func nothing(_ title: LocalizedStringKey, _ detail: LocalizedStringKey) -> some View {
        VStack(spacing: 8) {
            Text(title).stashFont(.title)
            Text(detail).stashFont(.body).foregroundStyle(Color(palette.textSecondary)).multilineTextAlignment(.center)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clearsChrome()
    }
}

private extension Track {
    /// Not the song's own number: that is its row's in the list below, which is scrolled to.
    var recentID: String { "recent \(id)" }
}

extension View {
    func stashList() -> some View {
        listStyle(.plain).scrollContentBackground(.hidden).environment(\.defaultMinListRowHeight, 0).clearsChrome()
    }
}
