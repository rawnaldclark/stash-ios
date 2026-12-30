import StashKit
import SwiftUI

extension PlaylistSort {
    var name: String {
        switch self {
        case .listed: "Playlist order"
        case .recentlyAdded: "Recently added"
        case .title: "Title"
        case .artist: "Artist"
        case .album: "Album"
        case .mostPlayed: "Most played"
        case .recentlyPlayed: "Recently played"
        case .duration: "Duration"
        case .fileSize: "File size"
        }
    }

    private static let key = "playlistSorts"
    private static func place(_ playlist: Playlist) -> String { "\(playlist.service) \(playlist.ref)" }

    /// The one that was picked for [playlist]. An album has only its own order.
    static func kept(for playlist: Playlist, in defaults: UserDefaults = .standard) -> Self {
        if playlist.isAlbum { return .listed }
        return (defaults.dictionary(forKey: key)?[place(playlist)] as? String).flatMap(Self.init) ?? .listed
    }

    func keep(for playlist: Playlist, in defaults: UserDefaults = .standard) {
        var all = defaults.dictionary(forKey: Self.key) ?? [:]
        all[Self.place(playlist)] = self == .listed ? nil : rawValue
        defaults.set(all, forKey: Self.key)
    }
}

extension Playlist {
    /// Edit order's way back, named after where that order comes from.
    var itsOrder: String {
        if kind == .mix { return "Use mix order" }
        switch service {
        case Service.spotify.rawValue: return "Use Spotify order"
        case Service.youtubeMusic.rawValue: return "Use YouTube order"
        default: return "Use original order"
        }
    }
}

/// A playlist's songs. Those whose file is here play. The rest stream while Stash is Online; Offline they wait, dimmed, for their download.
/// Each playlist has a sort and an order of its own. One the listener made can be renamed and removed here, and songs taken out of it.
struct PlaylistPage: View {
    let playlist: Playlist
    @Environment(SyncModel.self) private var sync
    @Environment(Library.self) private var library
    @Environment(Player.self) private var player
    @Environment(Streams.self) private var streams
    @Environment(Listening.self) private var listening
    @Environment(Sharing.self) private var sharing
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album
    @Environment(\.dismiss) private var dismiss
    /// Nil until they've been read from the library.
    @State private var songs: [SyncedSong]?
    /// What the page lists: nil until that has been worked out.
    @State private var rows: [ListedSong]?
    /// What the sort asks of the library and the files.
    @State private var facts = SongFacts()
    /// The same in the playlist's own order, while the listener moves songs.
    @State private var ordering: [ListedSong]?
    @State private var sort: PlaylistSort
    @State private var query = ""
    @State private var isSearching = false
    @State private var isResetting = false
    @State private var selection = Picking()
    @State private var asked: OwnPlaylistActions.Ask?
    @State private var text: TextFile?
    @FocusState private var isTyping: Bool

    init(playlist: Playlist) {
        self.playlist = playlist
        _sort = State(initialValue: .kept(for: playlist))
    }

    private struct Asking: Equatable { let sort: PlaylistSort, changes: Int }
    private struct Showing: Equatable { let playlist: Playlist, changes: Int, blocked: [BlockedSong] }
    private struct Wanted: Equatable, Sendable {
        let songs: [SyncedSong]?, library: [Track], isOnline: Bool, sort: PlaylistSort, isLiked: Bool, query: String, facts: SongFacts
        var rows: [ListedSong]? { songs.map { ListedSong.of($0, in: library, isOnline: isOnline, by: sort, isLiked: isLiked, matching: query, facts) } }
    }

    var body: some View {
        let now = sync.current(playlist), shown = ordering ?? rows ?? [], here = shown.compactMap(\.track)
        let wanted = Wanted(songs: songs, library: library.songs, isOnline: streams.isOnline, sort: sort, isLiked: now.kind == .liked, query: query, facts: facts)
        VStack(spacing: 0) {
            HStack {
                IconButton("chevron.left", "Back", size: 19) { if ordering != nil { stopOrdering() } else { dismiss() } }
                Spacer()
                if ordering == nil, songs?.isEmpty == false {
                    IconButton("magnifyingglass", "Filter tracks", size: 19) {
                        query = ""
                        isSearching.toggle()
                        isTyping = isSearching
                    }
                }
                SaveCircle(isOn: now.isOn, name: now.name) { Task { await sync.pick([now.id], !now.isOn) } }
                if now.isOwn || !shown.isEmpty {
                    Menu {
                        if !shown.isEmpty { Button("Share mix", systemImage: "square.and.arrow.up") { sharing.opening = .init(now) } }
                        if !shown.isEmpty { SaveAsText(text: $text) { shown.map(\.shown) } }
                        if now.isOwn { OwnPlaylistActions(asked: $asked) }
                    } label: {
                        Image(systemName: "ellipsis").font(.system(size: 19, weight: .medium)).frame(width: 48, height: 48).contentShape(Rectangle())
                    }
                    .foregroundStyle(Color(palette.text))
                    .accessibilityLabel("More options")
                }
            }
            .padding(.horizontal, 8)
            List {
                header(now, here).songRow()
                if now.isFollowed, ordering == nil { FollowedLine(playlist: now) { dismiss() }.songRow() }
                if isSearching { filter.songRow() }
                if ordering != nil { orderBar.songRow() } else if rows != nil {
                    if !query.isEmpty {
                        if shown.isEmpty { Text("No matching songs").stashFont(.body).foregroundStyle(Color(palette.textSecondary)).frame(maxWidth: .infinity).padding(.vertical, 40).songRow() }
                    } else if shown.isEmpty {
                        if now.isOwn { noSongs.songRow() } else { waiting(now).songRow() }
                    } else if !now.isAlbum, !selection.isOn, shown.count >= 2 { sortBar(now).songRow() }
                }
                ForEach(shown) { row in
                    if ordering != nil { OrderRow(track: row.shown) { move(row, to: $0, in: now) } } else if let track = row.track {
                        SongRow(track: track, take: now.isOwn ? { take(row.song, from: now) } : nil) { player.play(here, from: here.firstIndex { $0.id == track.id } ?? 0, as: .playlist(now)) }
                    } else {
                        WaitingRow(title: row.shown.title, artist: row.shown.artist, art: row.song.song.artURL)
                            .songRow()
                            .contextMenu { if now.isOwn { TakeButton { take(row.song, from: now) } } }
                    }
                }
                .onMove(perform: ordering == nil ? nil : { from, to in dragged(from, to, in: now) })
                if ordering != nil, now.isReordered {
                    Button(now.itsOrder) { isResetting = true }.stashFont(.bodyStrong).foregroundStyle(album.ink).buttonStyle(Pressed()).frame(maxWidth: .infinity, minHeight: 48).padding(.vertical, 8).songRow()
                }
            }
            .stashList()
            .environment(\.editMode, .constant(ordering == nil ? .inactive : .active))
        }
        .background(Color(palette.background).ignoresSafeArea())
        .picks(here, with: selection)
        .stashPage()
        .managesOwn(now, $asked) { dismiss() }
        .savesText($text, as: now.name)
        .confirmationDialog("\(now.itsOrder)?", isPresented: $isResetting, titleVisibility: .visible) {
            Button("Replace", role: .destructive) { reset(now) }
        } message: { Text("Your order for this playlist is replaced. Songs keep downloading and playing as before.") }
        .task(id: Showing(playlist: now, changes: now.isOwn || now.isFollowed ? sync.ownChanges : 0, blocked: library.blocked)) {
            songs = await sync.songs(in: now.id)
            if streams.isOnline, now.syncedAt == nil { await sync.read(now) }
        }
        .task(id: now.isFollowed) { if !now.isFollowed, let news = await sharing.news(of: now.id) { library.message = news } }
        .task(id: Asking(sort: sort, changes: listening.changes)) {
            if sort == .recentlyPlayed { facts = await listening.facts(plays: true, services: false, genres: false) }
            if sort == .fileSize { facts.sizes = await library.musicFiles.sizes() }
        }
        .task(id: wanted) {
            // Off the main thread: a list of thousands takes long enough to make typing stutter.
            let made = await Task.detached(priority: .userInitiated) { wanted.rows }.value
            guard !Task.isCancelled else { return }
            rows = made
            #if DEBUG
            // `-ordering YES`, `-filter <words>`: for the screenshots.
            if made?.isEmpty == false, ordering == nil, UserDefaults.standard.bool(forKey: "ordering") { startOrdering(now) }
            if made?.isEmpty == false, let words = UserDefaults.standard.string(forKey: "filter"), !isSearching { (isSearching, query) = (true, words) }
            #endif
        }
    }

    private func take(_ song: SyncedSong, from now: Playlist) {
        Task { library.message = await sync.take(song, from: now) ? "Removed from this playlist." : "That couldn't be saved." }
    }

    // MARK: Its order

    private func pick(_ new: PlaylistSort, for now: Playlist) {
        sort = new
        new.keep(for: now)
    }

    private func listed(_ now: Playlist) -> [ListedSong] { ListedSong.of(songs ?? [], in: library.songs, isOnline: streams.isOnline) }

    /// It starts on the whole list, in the playlist's own order, which is what changes here: the search closes, and a sort goes.
    private func startOrdering(_ now: Playlist) {
        pick(.listed, for: now)
        (query, isSearching) = ("", false)
        selection.clear()
        ordering = listed(now)
    }

    private func stopOrdering() {
        guard let ordering else { return }
        songs = ordering.map(\.song)
        rows = ordering
        self.ordering = nil
    }

    private func dragged(_ from: IndexSet, _ to: Int, in now: Playlist) {
        guard let first = from.first, let row = ordering?[first] else { return }
        // Where it stood counts too in what a drag says.
        move(row, to: to > first ? to - 1 : to, in: now)
    }

    /// [to]: the place it has in the list from then on.
    private func move(_ row: ListedSong, to place: Int, in now: Playlist) {
        guard var order = ordering, let from = order.firstIndex(where: { $0.id == row.id }) else { return }
        let to = min(max(place, 0), order.count - 1)
        guard to != from else { return }
        order.insert(order.remove(at: from), at: to)
        ordering = order
        let next = to + 1 < order.count ? order[to + 1].song : nil, last = to > 0 ? order[to - 1].song : nil
        Task {
            guard !(await sync.move(row.song, in: now, before: next, after: last)) else { return }
            library.message = "Couldn't change the order. Try again."
            songs = await sync.songs(in: now.id)
            if ordering != nil { ordering = listed(now) }
        }
    }

    private func reset(_ now: Playlist) {
        Task {
            guard await sync.forgetOrder(of: now) else { return library.message = "Couldn't change the order. Try again." }
            songs = await sync.songs(in: now.id)
            if ordering != nil { ordering = listed(now) }
        }
    }

    // MARK: Above the songs

    private var orderBar: some View {
        HStack {
            Text("Drag \(Image(systemName: "line.3.horizontal")) to move a song").stashFont(.body).foregroundStyle(Color(palette.textTertiary))
            Spacer(minLength: 8)
            Button("Done") { stopOrdering() }.stashFont(.bodyStrong).foregroundStyle(album.ink).buttonStyle(Pressed()).frame(minWidth: 48, minHeight: 44)
        }
    }

    private func sortBar(_ now: Playlist) -> some View {
        HStack {
            Menu {
                Picker("Sort", selection: Binding { sort } set: { pick($0, for: now) }) { ForEach(PlaylistSort.allCases, id: \.self) { Text($0.name).tag($0) } }
            } label: {
                Label(sort.name, systemImage: "arrow.up.arrow.down").stashFont(.bodyStrong).lineLimit(1).frame(minHeight: 44).contentShape(Rectangle())
            }
            .accessibilityLabel("Sort songs")
            .accessibilityValue(sort.name)
            Spacer(minLength: 8)
            Button("Edit order") { startOrdering(now) }.stashFont(.bodyStrong).buttonStyle(Pressed()).frame(minHeight: 44)
        }
        .foregroundStyle(album.ink)
    }

    private var filter: some View {
        HStack(spacing: 12) {
            Image(systemName: "magnifyingglass").foregroundStyle(Color(palette.textTertiary)).accessibilityHidden(true)
            TextField("", text: $query, prompt: Text("Filter tracks").foregroundStyle(Color(palette.textTertiary)))
                .stashFont(.body).focused($isTyping).autocorrectionDisabled().submitLabel(.done).accessibilityLabel("Filter tracks")
            if !query.isEmpty {
                Button { query = "" } label: { Image(systemName: "xmark").frame(width: 32, height: 32) }.buttonStyle(.plain).foregroundStyle(Color(palette.textTertiary)).accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 52)
        .background(Color(palette.glass), in: RoundedRectangle(cornerRadius: 16))
        .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(Color(palette.glassBorder)) }
    }

    private var noSongs: some View {
        VStack(spacing: 8) {
            Text("No songs yet").stashFont(.title)
            Text("Tap \(Image(systemName: "ellipsis")) beside any song, then Save to Playlist, and it shows up here.")
                .stashFont(.body).foregroundStyle(Color(palette.textSecondary)).multilineTextAlignment(.center)
        }
        .padding(.top, 24)
        .frame(maxWidth: .infinity)
    }

    private func header(_ now: Playlist, _ here: [Track]) -> some View {
        VStack(spacing: 6) {
            PlaylistCover(playlist: now, side: 200, corner: 12)
            Text(now.name).stashFont(.headline).multilineTextAlignment(.center).padding(.top, 10).accessibilityAddTraits(.isHeader)
            Text(now.keptLine).stashFont(.body).foregroundStyle(Color(palette.textSecondary))
            if !here.isEmpty { PlayButtons(tracks: here, list: .playlist(now)) { await library.pick(now, sync) } }
        }
        .frame(maxWidth: .infinity)
    }

    private func waiting(_ now: Playlist) -> some View {
        let text = if now.syncedAt != nil { "This playlist is empty." } else if now.isOn || streams.isOnline { "Its songs show up here once they've been read." } else {
            "Tap the arrow to keep this playlist on your phone."
        }
        return Text(text).stashFont(.body).foregroundStyle(Color(palette.textSecondary)).multilineTextAlignment(.center).padding(.top, 12).frame(maxWidth: .infinity)
    }
}

/// A song while the listener moves songs: it has a handle, and a tap doesn't play it.
private struct OrderRow: View {
    let track: Track
    /// Moves it to a place in the list, for whoever can't drag.
    let move: (Int) -> Void
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(spacing: 12) {
            SongCover(track: track, side: 48)
            VStack(alignment: .leading, spacing: 2) {
                Text(track.title).stashFont(.body)
                Text(track.artist).stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary))
            }
            .lineLimit(1)
            Spacer(minLength: 0)
        }
        .songRow()
        .accessibilityElement(children: .combine)
        .accessibilityAction(named: "Move to beginning") { move(0) }
        .accessibilityAction(named: "Move to end") { move(.max) }
    }
}
