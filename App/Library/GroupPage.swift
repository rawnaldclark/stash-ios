import StashKit
import SwiftUI

private func describe(_ group: SongGroup, count: Int) -> String {
    let songs = count == 1 ? "1 song" : "\(count) songs"
    return group.artist.map { "\($0) · \(songs)" } ?? songs
}

/// An artist or an album in the Library's list.
struct GroupRow: View {
    let group: SongGroup
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(spacing: 12) {
            SongCover(track: group.tracks.first { $0.art != nil }, side: 56, corner: group.artist == nil ? 28 : 8)
            VStack(alignment: .leading, spacing: 2) {
                Text(group.name).stashFont(.body)
                Text(describe(group, count: group.tracks.count)).stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary))
            }
            .lineLimit(1)
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
    }
}

/// An artist's or an album's songs.
struct GroupPage: View {
    let group: SongGroup
    private var list: PlayedFrom { group.artist.map { .album(group.name, $0) } ?? .artist(group.name) }
    @Environment(Library.self) private var library
    @Environment(Player.self) private var player
    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss
    @State private var selection = Picking()
    /// One choice for every artist's page.
    @AppStorage(LibraryList.artistPage.key) private var sort = LibraryList.artistPage.standard
    @State private var isSorting = false
    @State private var query = ""
    @State private var isSearching = false
    @FocusState private var isTyping: Bool

    /// As the library has them now: one may have been liked or deleted since the page opened.
    private var tracks: [Track] {
        let ids = Set(group.tracks.map(\.id))
        return library.songs.filter { ids.contains($0.id) }.sorted(by: .recentlyAdded).sorted(by: group.artist == nil ? sort : .title)
    }

    var body: some View {
        let all = tracks, tracks = all.matching(query)
        VStack(spacing: 0) {
            HStack {
                IconButton("chevron.left", "Back", size: 19) { dismiss() }
                Spacer()
                IconButton("magnifyingglass", "Filter tracks", size: 19) {
                    query = ""
                    isSearching.toggle()
                    isTyping = isSearching
                }
                if group.artist == nil { IconButton("slider.horizontal.3", "Sort songs", size: 19) { isSorting = true } }
            }
            .padding(.horizontal, 8)
            List {
                header(all).songRow()
                if isSearching { FilterField(query: $query, isTyping: $isTyping).songRow() }
                if tracks.isEmpty, !query.isEmpty { Text("No matching songs").stashFont(.body).foregroundStyle(Color(palette.textSecondary)).frame(maxWidth: .infinity).padding(.vertical, 40).songRow() }
                ForEach(tracks) { track in
                    SongRow(track: track) { player.play(tracks, from: tracks.firstIndex(of: track) ?? 0, as: list) }
                }
            }
            .stashList()
            .jumpsToPlaying(tracks, isOn: !selection.isOn)
            .environment(\.pageAbout, group.artist == nil ? .artist(group.name) : .album)
        }
        .background(Color(palette.background).ignoresSafeArea())
        .picks(tracks, with: selection, canDelete: false)
        .stashPage()
        .sheet(isPresented: $isSorting) { SortSheet(list: .artistPage, sort: $sort).stashTheme() }
        .onChange(of: all.isEmpty) { _, gone in if gone { dismiss() } }
    }

    private func header(_ tracks: [Track]) -> some View {
        VStack(spacing: 6) {
            SongCover(track: tracks.first { $0.art != nil }, side: 200, corner: group.artist == nil ? 100 : 12)
            Text(group.name)
                .stashFont(.headline)
                .multilineTextAlignment(.center)
                .padding(.top, 10)
                .accessibilityAddTraits(.isHeader)
            Text(describe(group, count: tracks.count)).stashFont(.body).foregroundStyle(Color(palette.textSecondary))
            PlayButtons(tracks: tracks, list: list, radio: group.artist == nil ? { .artist(group.name, track: tracks.first { $0.art != nil }) } : nil)
        }
        .frame(maxWidth: .infinity)
    }
}

/// Play and Shuffle, over a list of songs.
struct PlayButtons: View {
    let tracks: () -> [Track]
    let list: PlayedFrom
    /// What a station from here starts from; nil where there is no button for one.
    let radio: (() async -> Stations.Pick)?
    @Environment(Player.self) private var player
    @Environment(Stations.self) private var stations
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album

    init(tracks: [Track], list: PlayedFrom, radio: (() async -> Stations.Pick)? = nil) { self.init(found: { tracks }, list: list, radio: radio) }
    /// [found]: songs that are looked up in the library only when they are to play.
    init(found: @escaping () -> [Track], list: PlayedFrom, radio: (() async -> Stations.Pick)? = nil) { tracks = found; self.list = list; self.radio = radio }

    var body: some View {
        HStack(spacing: 12) {
            button("Play", "play.fill", fill: album.accent, ink: album.onAccent) {
                player.setShuffled(false)
                player.play(tracks(), as: list)
            }
            button("Shuffle", "shuffle", fill: Color(palette.elevated), ink: Color(palette.text)) { player.shuffle(tracks(), as: list) }
            if let radio, stations.isPossible {
                IconButton("dot.radiowaves.left.and.right", "Start radio", size: 18) { Task { stations.ask(await radio()) } }
                    .frame(width: 44, height: 44)
                    .background(Color(palette.elevated), in: Circle())
            }
        }
        .padding(.top, 10)
    }

    private func button(_ title: LocalizedStringKey, _ icon: String, fill: Color, ink: Color, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .stashFont(.bodyStrong)
                .foregroundStyle(ink)
                .padding(.horizontal, 22)
                .frame(minHeight: 44)
                .background(fill, in: Capsule())
        }
        .buttonStyle(Pressed())
    }
}
