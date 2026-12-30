import StashKit
import SwiftUI

/// The Search tab (Android's SearchScreen): a field, what was searched for before, and what YouTube Music found, in its order: the
/// result on top, songs, artists, albums.
struct SearchPage: View {
    @Environment(Search.self) private var search
    @Environment(Downloads.self) private var downloads
    @Environment(Streams.self) private var streams
    @Environment(Moods.self) private var moods
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album
    @FocusState private var typing: Bool
    @State private var opened: Place?

    /// A page under the search: an album's, an artist's, or a mood's.
    enum Place: Hashable {
        case album(FoundAlbum), artist(FoundArtist), mood(MoodTile)

        @ViewBuilder var page: some View {
            switch self {
            case .album(let a): AlbumView(album: a)
            case .artist(let a): ArtistView(artist: a)
            case .mood(let m): MoodView(tile: m)
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Search").stashFont(.headline).accessibilityAddTraits(.isHeader).padding(.horizontal, 20).padding(.top, 16).padding(.bottom, 12)
            field(Binding(get: { search.query }, set: { search.typed($0) }))
            switch search.status {
            case .idle:
                // Moods and genres, until the listener is about to type.
                if moods.isShown, !typing { MoodGrid { opened = .mood($0) } } else if search.recents.isEmpty { prompt } else { recents }
            case .loading: ProgressView().controlSize(.large).frame(maxWidth: .infinity, maxHeight: .infinity).clearsChrome().accessibilityLabel("Searching")
            case .empty: say("magnifyingglass", "No results found", "Try a different search term")
            case .failed(let why):
                // At the top, not in the middle: the search runs while the keyboard is up.
                VStack(spacing: 8) {
                    words("wifi.exclamationmark", "Search failed", why)
                    Button { search.submit() } label: { Text("Retry").frame(minWidth: 88, minHeight: 44).contentShape(Rectangle()) }
                        .stashFont(.bodyStrong).foregroundStyle(album.ink)
                    Spacer(minLength: 0)
                }
                .padding(32)
                .frame(maxWidth: .infinity)
                .clearsChrome()
            case .results(let found): results(found)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .navigationDestination(item: $opened) { $0.page }
        .task { open(Self.firstPlace) }
        .task(id: streams.isOnline && moods.isOn) { await moods.look() }
    }

    /// `-search 'words'` searches at once, `-album YES` and `-artist YES` open the first of each, `-pick YES` wants the first three songs and
    /// `-pick 8` the first eight, `-mood 'Rock'` opens that tile's page: the screenshots in CI use them.
    private static var firstPlace: String? { ["album", "artist"].first { UserDefaults.standard.bool(forKey: $0) } }

    private func open(_ kind: String?) {
        if let words = UserDefaults.standard.string(forKey: "search"), search.query.isEmpty { search.again(words) }
        let picks = UserDefaults.standard.string(forKey: "pick").map { Int($0) ?? 3 } ?? 0
        if let name = UserDefaults.standard.string(forKey: "mood") {
            Task {
                await moods.look()
                if let tile = (moods.grids.moods + moods.grids.genres).first(where: { $0.title == name }) { opened = .mood(tile) }
            }
        }
        guard kind != nil || picks > 0 else { return }
        Task {
            await search.settle()
            guard case .results(let found) = search.status else { return }
            downloads.pick(Array(found.songs.prefix(picks)))
            if kind == "album", let a = found.albums.first { opened = .album(a) } else if kind == "artist", let a = found.artists.first { opened = .artist(a) }
        }
    }

    private func field(_ text: Binding<String>) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").foregroundStyle(Color(palette.textSecondary)).accessibilityHidden(true)
            TextField("Songs, artists, albums…", text: text)
                .stashFont(.body)
                .focused($typing)
                .submitLabel(.search)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .onSubmit { search.submit() }
            if !search.query.isEmpty {
                Button { search.typed(""); typing = true } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(Color(palette.textTertiary)).frame(width: 32, height: 32).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear")
            } else if typing, moods.isShown {
                // An iPhone has no Back that puts the keyboard away.
                Button { typing = false } label: {
                    Image(systemName: "xmark").font(.system(size: 14, weight: .semibold)).foregroundStyle(Color(palette.textTertiary)).frame(width: 32, height: 32).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Back to moods and genres")
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, 6)
        .frame(height: 48)
        .background(Color(palette.elevated), in: RoundedRectangle(cornerRadius: 14))
        .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(Color(typing ? palette.glassBorderBright : palette.glassBorder)) }
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
    }

    private var prompt: some View { say("magnifyingglass", "Search YouTube Music", streams.isOnline ? "Find any song or artist and play it, or download it to your library" : "Find any song or artist and download it to your library") }

    private func say(_ icon: String, _ title: String, _ detail: String) -> some View {
        words(icon, title, detail).padding(32).frame(maxWidth: .infinity, maxHeight: .infinity).clearsChrome()
    }

    /// The text takes the lines it needs: it is never cut off.
    private func words(_ icon: String, _ title: String, _ detail: String) -> some View {
        VStack(spacing: 6) {
            Image(systemName: icon).font(.system(size: 44)).foregroundStyle(Color(palette.textTertiary)).padding(.bottom, 10).accessibilityHidden(true)
            Text(title).stashFont(.titleSmall)
            Text(detail).stashFont(.body).foregroundStyle(Color(palette.textSecondary)).multilineTextAlignment(.center)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var recents: some View {
        List {
            HStack {
                Text("RECENT").stashFont(.section).foregroundStyle(Color(palette.textSecondary)).accessibilityAddTraits(.isHeader)
                Spacer()
                Button("Clear") { search.forget(nil) }.stashFont(.bodyStrong).foregroundStyle(album.ink).buttonStyle(.plain)
            }
            .searchItem()
            ForEach(search.recents, id: \.self) { recent in
                HStack(spacing: 12) {
                    Button { typing = false; search.again(recent) } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "clock.arrow.circlepath").foregroundStyle(Color(palette.textSecondary)).frame(width: 24).accessibilityHidden(true)
                            Text(recent).stashFont(.body).lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    IconButton("xmark", "Remove \(recent)", size: 13) { search.forget(recent) }.foregroundStyle(Color(palette.textTertiary))
                }
                .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 8))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
        }
        .stashList()
        .scrollDismissesKeyboard(.immediately)
    }

    private func results(_ found: Found) -> some View {
        var videos = found.songs.map(\.id)
        if case .song(let song) = found.top { videos.append(song.id) }
        return Standings(videos: videos) { standing in
            List {
                switch found.top {
                case .artist(let a): Button { go(.artist(a)) } label: { TopCard(picture: a.picture, isRound: true, title: a.name, kind: "Artist", detail: a.audience) }.searchItem()
                case .album(let a): Button { go(.album(a)) } label: { TopCard(picture: a.cover, isRound: false, title: a.title, kind: a.kind ?? "Album", detail: a.artist) }.searchItem()
                case .song(let s): FoundSongRow(song: s, standing: standing[s.id])
                case nil: EmptyView()
                }
                if !found.songs.isEmpty {
                    SectionTitle("Songs")
                    ForEach(found.songs, id: \.id) { FoundSongRow(song: $0, standing: standing[$0.id]) }
                }
                if !found.artists.isEmpty {
                    SectionTitle("Artists")
                    Rail(items: found.artists) { a in Button { go(.artist(a)) } label: { ArtistCard(artist: a) } }
                }
                if !found.albums.isEmpty {
                    SectionTitle("Albums")
                    Rail(items: found.albums) { a in Button { go(.album(a)) } label: { AlbumCard(album: a) } }
                }
            }
            .stashList()
            .scrollDismissesKeyboard(.immediately)
        }
    }

    /// Opening a result is what makes a search worth keeping.
    private func go(_ place: Place) {
        search.remember(search.query)
        opened = place
    }
}

extension View {
    func searchItem() -> some View {
        listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16)).listRowBackground(Color.clear).listRowSeparator(.hidden).buttonStyle(.plain)
    }
}

/// Where a page's songs stand, looked up again whenever the downloads move.
struct Standings<Content: View>: View {
    let videos: [String]
    @ViewBuilder let content: ([String: Standing]) -> Content
    @Environment(Downloads.self) private var downloads
    @State private var standing: [String: Standing] = [:]

    private struct Key: Equatable { let videos: [String]; let changes: Int }

    var body: some View {
        content(standing).task(id: Key(videos: videos, changes: downloads.changes)) { standing = await downloads.standing(of: videos) }
    }
}

struct SectionTitle: View {
    let title: String
    @Environment(\.palette) private var palette
    init(_ title: String) { self.title = title }

    var body: some View {
        Text(title).stashFont(.title).accessibilityAddTraits(.isHeader)
            .listRowInsets(EdgeInsets(top: 18, leading: 16, bottom: 6, trailing: 16)).listRowBackground(Color.clear).listRowSeparator(.hidden)
    }
}

/// A row of cards that scrolls sideways, edge to edge.
struct Rail<Item: Identifiable, Card: View>: View {
    let items: [Item]
    @ViewBuilder let card: (Item) -> Card

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: 12) { ForEach(items) { card($0).buttonStyle(Pressed()) } }.padding(.horizontal, 16)
        }
        .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 8, trailing: 0))
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
    }
}

/// Android's ArtistAvatarCard.
struct ArtistCard: View {
    let artist: FoundArtist
    var body: some View {
        VStack(spacing: 8) {
            RemoteCover(url: artist.picture, corner: 48, size: 96).frame(width: 96, height: 96)
            Text(artist.name).stashFont(.body).lineLimit(2).multilineTextAlignment(.center)
        }
        .frame(width: 104)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}

/// Android's AlbumSquareCard.
struct AlbumCard: View {
    let album: FoundAlbum
    var side: CGFloat = 140
    @Environment(\.palette) private var palette
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            RemoteCover(url: album.cover, corner: 10, size: side).frame(width: side, height: side)
            Text(album.title).stashFont(.body).lineLimit(1)
            Text([album.artist, album.year ?? ""].filter { !$0.isEmpty }.joined(separator: " · "))
                .stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary)).lineLimit(1)
        }
        .frame(width: side, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}

/// The result YouTube puts on top, when it is an artist or an album (Android's TopResultCard).
private struct TopCard: View {
    let picture: String?
    let isRound: Bool
    let title, kind: String
    let detail: String?
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album

    var body: some View {
        HStack(spacing: 14) {
            RemoteCover(url: picture, corner: isRound ? 36 : 10, size: 72).frame(width: 72, height: 72)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).stashFont(.title).lineLimit(2)
                HStack(spacing: 6) {
                    Text(kind).stashFont(.label).foregroundStyle(album.ink).padding(.horizontal, 8).padding(.vertical, 3)
                        .background(album.ink.opacity(0.12), in: Capsule())
                    if let detail, !detail.isEmpty { Text(detail).stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary)).lineLimit(1) }
                }
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(Color(palette.textTertiary)).accessibilityHidden(true)
        }
        .padding(14)
        .background(Color(palette.glass), in: RoundedRectangle(cornerRadius: 16))
        .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(Color(palette.glassBorder)) }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}

/// A song YouTube Music lists. A tap plays it; Offline, one that isn't on this phone is downloaded instead. The button at its end says where
/// it stands.
struct FoundSongRow: View {
    let song: RemoteTrack
    let standing: Standing?
    /// Its place on an album, shown instead of a cover.
    var number: Int?
    /// The songs it is one of, which play on after it: an album's, or an artist's.
    var among: [RemoteTrack] = []
    /// What it is played from.
    var list = PlayedFrom.search
    @Environment(Downloads.self) private var downloads
    @Environment(Streams.self) private var streams
    @Environment(Library.self) private var library
    @Environment(Player.self) private var player
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album

    private var track: Track? {
        guard case .here(let id) = standing else { return nil }
        return library.tracks.first { $0.id == id }
    }

    var body: some View {
        let track = track, playing = player.current, isCurrent = playing != nil && (playing?.id == track?.id || playing?.stream?.ref == song.id)
        let isBusy = downloads.active.contains { $0.item.song.service == "youtubeMusic" && $0.item.song.song.id == song.id }
        HStack(spacing: 4) {
            Button(action: tapped) {
                HStack(spacing: 12) {
                    if let number {
                        Text("\(number)").stashFont(.body).foregroundStyle(Color(palette.textTertiary)).frame(width: 28)
                    } else {
                        RemoteCover(url: song.artURL, size: 48).frame(width: 48, height: 48)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 5) {
                            Text(song.title).stashFont(.body).foregroundStyle(isCurrent ? album.ink : Color(palette.text))
                            if song.explicit == true { ExplicitBadge() }
                        }
                        Text(line).stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary))
                    }
                    .lineLimit(1)
                    Spacer(minLength: 0)
                    if song.durationMs > 0 { Text(clock(Double(song.durationMs) / 1000)).stashFont(.bodySmall).foregroundStyle(Color(palette.textTertiary)) }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(track == nil && !streams.isOnline ? "Downloads it" : "Plays it")
            end(isBusy: isBusy)
        }
        .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 4))
        .listRowBackground(isCurrent ? album.ink.opacity(0.06) : Color.clear)
        .listRowSeparator(.hidden)
        .contextMenu { FoundSongMenu(song: song, plays: track != nil || streams.isOnline) }
    }

    /// On an album every row has the album's name: there the artists are enough.
    private var line: String {
        ([song.artists.joined(separator: ", ")] + (number == nil ? [song.album] : [])).filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func tapped() {
        if streams.isOnline {
            let songs = among.isEmpty ? [song] : among
            player.play(library.file(songs), from: songs.firstIndex { $0.id == song.id } ?? 0, as: list)
        } else if let track { player.play([track], as: list) } else if standing == nil || isFailed { downloads.pick([song]) }
    }

    private var isFailed: Bool { if case .failed = standing { true } else { false } }

    @ViewBuilder private func end(isBusy: Bool) -> some View {
        switch standing {
        case .here:
            Image(systemName: "checkmark.circle.fill").font(.system(size: 19)).foregroundStyle(album.ink).frame(width: 48, height: 48).accessibilityLabel("Downloaded")
        case .waiting:
            if isBusy { ProgressView().frame(width: 48, height: 48).accessibilityLabel("Downloading") } else {
                Image(systemName: "clock").font(.system(size: 17)).foregroundStyle(Color(palette.textTertiary)).frame(width: 48, height: 48).accessibilityLabel("Queued")
            }
        case .failed:
            IconButton("arrow.clockwise", "Retry \(song.title)", size: 16) { downloads.pick([song]) }.foregroundStyle(Color(Palette.error))
        case nil:
            IconButton("arrow.down.circle", "Download \(song.title)", size: 20) { downloads.pick([song]) }.foregroundStyle(Color(palette.textSecondary))
        }
    }
}

/// What can be done with a song that YouTube Music lists.
struct FoundSongMenu: View {
    let song: RemoteTrack
    let plays: Bool
    @Environment(SyncModel.self) private var sync
    @Environment(Library.self) private var library
    @Environment(Player.self) private var player

    var body: some View {
        if plays {
            Button("Play next", systemImage: "text.line.first.and.arrowtriangle.forward") { if let now = library.file([song]).first { player.playNext(now) } }
            Button("Add to queue", systemImage: "text.append") { if let now = library.file([song]).first { player.addToQueue(now) } }
        }
        StartRadioButton { .song(song) }
        SaveButton { sync.saving = Saving(library.file([song]).first) }
        PageButtons(song: PageSong(song)) { library.file([song]).first }
    }
}

/// YouTube's "E".
struct ExplicitBadge: View {
    @Environment(\.palette) private var palette
    var body: some View {
        Text("E").font(.custom("Inter-SemiBold", size: 9, relativeTo: .caption2)).foregroundStyle(Color(palette.background))
            .frame(width: 14, height: 14).background(Color(palette.textTertiary), in: RoundedRectangle(cornerRadius: 3)).accessibilityLabel("Explicit")
    }
}
