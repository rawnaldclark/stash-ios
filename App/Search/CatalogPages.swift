import StashKit
import SwiftUI

/// A page that has to be fetched first: a spinner, then the page, or why not with a way to try again.
struct Fetched<Page: Sendable, Content: View>: View {
    /// Why there is no page now, and none is fetched.
    var closed: String?
    let fetch: @Sendable () async throws -> Page
    @ViewBuilder let content: (Page) -> Content
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album
    @Environment(\.dismiss) private var dismiss
    @State private var page: Page?
    @State private var problem: String?
    @State private var tries = 0

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                IconButton("chevron.left", "Back", size: 19) { dismiss() }
                Spacer()
                ModeChip()
            }
            .padding(.horizontal, 8)
            if let closed {
                Text(closed).stashFont(.body).foregroundStyle(Color(palette.textSecondary)).multilineTextAlignment(.center).padding(32)
                    .frame(maxWidth: .infinity, maxHeight: .infinity).clearsChrome()
            } else if let page { content(page) } else if let problem {
                VStack(spacing: 12) {
                    Text("Couldn't load this page").stashFont(.titleSmall)
                    Text(problem).stashFont(.body).foregroundStyle(Color(palette.textSecondary)).multilineTextAlignment(.center)
                    Button("Retry") { self.problem = nil; tries += 1 }.stashFont(.bodyStrong).foregroundStyle(album.ink).padding(.top, 4)
                }
                .padding(32)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clearsChrome()
            } else {
                ProgressView().controlSize(.large).frame(maxWidth: .infinity, maxHeight: .infinity).clearsChrome().accessibilityLabel("Loading")
            }
        }
        .background(Color(palette.background).ignoresSafeArea())
        .stashPage()
        .task(id: closed == nil ? tries : -1) {
            guard page == nil, closed == nil else { return }
            do { page = try await fetch() } catch { if !Task.isCancelled { problem = Search.words(for: error) } }
        }
    }
}

/// An album on YouTube Music, or one of its playlists: its songs in order, to play, and to download one by one or all at once (Android's AlbumDiscoveryScreen).
struct AlbumView: View {
    let album: FoundAlbum
    @Environment(Search.self) private var search
    @Environment(Downloads.self) private var downloads
    @Environment(Library.self) private var library
    @Environment(Streams.self) private var streams
    @Environment(SyncModel.self) private var sync
    @State private var isSaving = false
    @Environment(\.palette) private var palette
    @Environment(\.album) private var look
    @State private var next: SearchPage.Place?

    var body: some View {
        Fetched(fetch: { [catalog = search.catalog, id = album.id] in try await catalog.album(id) }) { page in
            Standings(videos: page.songs.map(\.id)) { standing in
                List {
                    head(page, standing)
                    ForEach(Array(page.songs.enumerated()), id: \.element.id) { n, song in FoundSongRow(song: song, standing: standing[song.id], number: n + 1, among: page.songs, list: list(page)) }
                    if let about = page.about {
                        Text(about).stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary)).searchItem().padding(.top, 12)
                    }
                }
                .stashList()
                // A playlist's songs are from many albums: each has a way to its own.
                .environment(\.pageAbout, album.isPlaylist ? nil : .album)
            }
        }
        .navigationDestination(item: $next) { $0.page }
    }

    private func list(_ page: AlbumPage) -> PlayedFrom {
        album.isPlaylist ? .playlist(page.album.title, by: page.album.artist, page: album.id) : .album(page.album.title, page.album.artist, page: album.id)
    }

    /// Saved, the album is in Library › Albums. Nothing is downloaded by that.
    private func save(_ page: AlbumPage) -> some View {
        let saved = SavedAlbum.saved(page, in: sync.albums)
        return Button {
            isSaving = true
            Task {
                if let saved { library.message = await sync.forget(saved) ? "Removed from your albums" : "That couldn't be saved." }
                else { library.message = await sync.add(page.link, keeps: false) != nil ? "Saved to your albums" : "That couldn't be saved." }
                isSaving = false
            }
        } label: {
            Label(saved == nil ? "Save" : "Saved", systemImage: saved == nil ? "plus" : "checkmark")
                .stashFont(.bodyStrong)
                .frame(maxWidth: .infinity)
                .frame(height: 48)
                .foregroundStyle(saved == nil ? Color(palette.text) : look.ink)
                .background(Color(palette.elevated), in: RoundedRectangle(cornerRadius: 14))
        }
        .buttonStyle(Pressed())
        .disabled(isSaving)
        .accessibilityHint(saved == nil ? "Adds it to your albums" : "Removes it from your albums")
    }

    private func head(_ page: AlbumPage, _ standing: [String: Standing]) -> some View {
        let wanted = page.songs.filter { standing[$0.id] != nil }.count
        let here = page.songs.filter { if case .here = standing[$0.id] { true } else { false } }.count
        let missing = page.songs.filter { song in
            switch standing[song.id] { case nil, .failed: true; default: false }
        }
        // On mobile data, for one, nothing is being downloaded.
        let onTheWay = downloads.held ?? "Downloading \(wanted - here) of \(page.songs.count)"
        return VStack(spacing: 6) {
            RemoteCover(url: page.album.cover, corner: 14, size: 220).frame(width: 220, height: 220).padding(.bottom, 10)
            Text(page.album.title).stashFont(.title).multilineTextAlignment(.center).accessibilityAddTraits(.isHeader)
            if !page.album.artist.isEmpty {
                Button {
                    if let id = page.artistID { next = .artist(FoundArtist(id: id, name: page.album.artist)) }
                } label: {
                    Text(page.album.artist).stashFont(.bodyStrong).foregroundStyle(page.artistID == nil ? Color(palette.textSecondary) : look.ink)
                }
                .buttonStyle(.plain)
                .disabled(page.artistID == nil)
            }
            Text([page.album.kind ?? "Album", page.album.year ?? "", (page.length ?? "").replacingOccurrences(of: " \u{2022} ", with: " · ")].filter { !$0.isEmpty }.joined(separator: " · "))
                .stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary))
            if streams.isOnline { PlayButtons(found: { library.file(page.songs) }, list: list(page)) }
            Button { downloads.pick(missing) } label: {
                Label(missing.isEmpty ? (here == page.songs.count ? "Downloaded" : onTheWay) : (wanted == 0 ? "Download all" : "Download the rest"),
                      systemImage: missing.isEmpty && here == page.songs.count ? "checkmark" : "arrow.down")
                    .stashFont(.bodyStrong)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .frame(maxWidth: .infinity)
                    .frame(height: 48)
                    .foregroundStyle(missing.isEmpty ? Color(palette.textSecondary) : Color(palette.onAccent))
                    .background(missing.isEmpty ? Color(palette.elevated) : look.accent, in: RoundedRectangle(cornerRadius: 14))
            }
            .buttonStyle(Pressed())
            .disabled(missing.isEmpty)
            .padding(.top, 12)
            if !album.isPlaylist { save(page).padding(.top, 4) }
        }
        .frame(maxWidth: .infinity)
        .listRowInsets(EdgeInsets(top: 4, leading: 20, bottom: 14, trailing: 20))
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
    }
}

/// An artist on YouTube Music: their most played songs, albums and singles (Android's ArtistProfileScreen).
struct ArtistView: View {
    let artist: FoundArtist
    @Environment(Search.self) private var search
    @Environment(Library.self) private var library
    @Environment(Streams.self) private var streams
    @Environment(\.palette) private var palette
    @State private var next: SearchPage.Place?

    var body: some View {
        Fetched(fetch: { [catalog = search.catalog, id = artist.id] in try await catalog.artist(id) }) { page in
            Standings(videos: page.songs.map(\.id)) { standing in
                List {
                    VStack(spacing: 6) {
                        RemoteCover(url: page.artist.picture ?? artist.picture, corner: 80, size: 160).frame(width: 160, height: 160).padding(.bottom, 10)
                        Text(page.artist.name).stashFont(.headline).multilineTextAlignment(.center).accessibilityAddTraits(.isHeader)
                        if let audience = page.artist.audience { Text(audience).stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary)) }
                        if streams.isOnline, !page.songs.isEmpty {
                            PlayButtons(found: { library.file(page.songs) }, list: .artist(page.artist.name)) { .artist(page.artist.name, picture: page.artist.picture ?? artist.picture) }
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .listRowInsets(EdgeInsets(top: 4, leading: 20, bottom: 8, trailing: 20))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    if !page.songs.isEmpty {
                        SectionTitle("Popular")
                        ForEach(page.songs, id: \.id) { FoundSongRow(song: $0, standing: standing[$0.id], among: page.songs, list: .artist(page.artist.name)) }
                    }
                    if !page.albums.isEmpty {
                        SectionTitle("Albums")
                        Rail(items: page.albums) { a in Button { next = .album(a) } label: { AlbumCard(album: a) } }
                    }
                    if !page.singles.isEmpty {
                        SectionTitle("Singles & EPs")
                        Rail(items: page.singles) { a in Button { next = .album(a) } label: { AlbumCard(album: a) } }
                    }
                    if let about = page.about {
                        SectionTitle("About")
                        Text(about).stashFont(.body).foregroundStyle(Color(palette.textSecondary)).searchItem()
                    }
                }
                .stashList()
                .environment(\.pageAbout, .artist(page.artist.name))
            }
        }
        .navigationDestination(item: $next) { $0.page }
    }
}
