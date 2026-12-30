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
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album
    @AppStorage("library.sort") private var sort = SongSort.recentlyAdded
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
    @FocusState private var typing: Bool

    /// Worked out when the songs, the search or the order change, not each time the page is drawn.
    private struct Lists: Sendable {
        var songs: [Track] = [], liked: [Track] = [], recent: [Track] = []
        var artists: [SongGroup] = [], albums: [SongGroup] = []

        init(_ want: Wanted) {
            let found = want.tracks.matching(want.query)
            songs = found.sorted(by: want.sort)
            liked = found.liked(and: want.serviceLikes)
            recent = want.query.isEmpty ? Array(want.tracks.sorted(by: .recentlyAdded).prefix(12)) : []
            artists = found.byArtist()
            albums = found.byAlbum()
        }
    }

    private struct Wanted: Equatable, Sendable { let tracks: [Track]; let serviceLikes: [Int64]; let query: String; let sort: SongSort }

    var body: some View {
        VStack(spacing: 0) {
            actions
            if let importing = library.importing { progress(importing.done, of: importing.total) }
            if searching { searchBar }
            chips
            if let lists { list(lists) } else { Spacer() }
        }
        .task(id: Wanted(tracks: library.songs, serviceLikes: sync.serviceLikes, query: query, sort: sort)) {
            // Off the main thread: a library of tens of thousands takes long enough to make typing stutter.
            let want = Wanted(tracks: library.songs, serviceLikes: sync.serviceLikes, query: query, sort: sort)
            let made = await Task.detached(priority: .userInitiated) { Lists(want) }.value
            guard !Task.isCancelled else { return }
            lists = made
            #if DEBUG
            if let name = UserDefaults.standard.string(forKey: "group"), opened == nil {
                opened = (made.artists + made.albums).first { $0.name == name }
            }
            // `-select 3`: so many songs are picked, for the screenshots.
            if !selection.isOn { for song in made.songs.prefix(UserDefaults.standard.integer(forKey: "select")) { selection.toggle(song) } }
            #endif
        }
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
        .navigationDestination(item: $source) { LinkPage(source: $0) }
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
            Menu {
                Picker("Sort", selection: $sort) {
                    Text("Recently added").tag(SongSort.recentlyAdded)
                    Text("Title").tag(SongSort.title)
                    Text("Artist").tag(SongSort.artist)
                    Text("Album").tag(SongSort.album)
                    Text("Most played").tag(SongSort.mostPlayed)
                    Text("Duration").tag(SongSort.duration)
                }
            } label: {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 19, weight: .medium))
                    .frame(width: 48, height: 48)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Sort")
        }
        .foregroundStyle(Color(palette.text))
        .padding(.trailing, 8)
        .padding(.top, 8)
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
            if lists.songs.isEmpty { empty } else {
                List {
                    if !lists.recent.isEmpty { recentRail(lists.recent) }
                    songRows(lists.songs)
                }
                .stashList()
            }
        case .liked:
            if lists.liked.isEmpty, !query.isEmpty { empty } else if lists.liked.isEmpty {
                let isComing = sync.shown.contains { $0.kind == .liked }
                nothing("No liked songs yet", !isComing ? "Songs you like show up here." : streams.isOnline ? "Your liked songs show up here once they've been read."
                        : "Your liked songs show up here once they're downloaded.")
            } else {
                List { songRows(lists.liked, as: .liked) }.stashList()
            }
        case .playlists: playlists
        case .artists: groups(lists.artists, none: "No artists yet")
        case .albums: groups(lists.albums, none: "No albums yet")
        }
    }

    /// Stash's own mixes, the listener's own playlists, then those kept on this phone, and all of them while Online. The others are on the Sync tab.
    @ViewBuilder private var playlists: some View {
        let shown = sync.shown.filter { query.isEmpty || $0.name.localizedStandardContains(query) }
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

    @ViewBuilder private func groups(_ groups: [SongGroup], none: LocalizedStringKey) -> some View {
        if groups.isEmpty, !query.isEmpty { empty } else if groups.isEmpty { nothing(none, "They come from the songs in your library.") } else {
            List(groups) { group in Button { opened = group } label: { GroupRow(group: group) }.songRow() }.stashList()
        }
    }

    private func songRows(_ songs: [Track], as list: PlayedFrom = .alone) -> some View {
        ForEach(songs) { track in
            SongRow(track: track) {
                if let i = songs.firstIndex(where: { $0.id == track.id }) { player.play(songs, from: i, as: list) }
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
                    ForEach(recent) { track in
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

extension View {
    func stashList() -> some View {
        listStyle(.plain).scrollContentBackground(.hidden).environment(\.defaultMinListRowHeight, 0).clearsChrome()
    }
}
