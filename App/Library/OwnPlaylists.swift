import StashKit
import PhotosUI
import SwiftUI

/// Where a song goes: one of the listener's own playlists, or a new one (Android's SaveToPlaylistSheet).
struct SaveToPlaylistSheet: View {
    let saving: Saving
    @Environment(SyncModel.self) private var sync
    @Environment(Library.self) private var library
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var isNaming = false

    /// From this many on there is a search field. Fewer fit on the sheet without scrolling.
    private static let searchFrom = 8

    var body: some View {
        let own = sync.own.filter { !$0.isAlbum }
        let searches = own.count >= Self.searchFrom, wanted = searches ? query.trimmingCharacters(in: .whitespaces) : ""
        let shown = own.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }.filter { wanted.isEmpty || $0.name.localizedStandardContains(wanted) }
        VStack(spacing: 0) {
            HStack {
                Text("Save to Playlist").stashFont(.title).accessibilityAddTraits(.isHeader)
                Spacer()
                IconButton("xmark", "Close", size: 16) { dismiss() }
            }
            .padding(.leading, 20)
            .padding(.trailing, 8)
            .padding(.top, 12)
            if searches { search }
            List {
                Button { isNaming = true } label: { line("plus", "Create New Playlist", nil).foregroundStyle(album.ink) }.songRow()
                if shown.isEmpty, !wanted.isEmpty {
                    Text("No playlists match “\(wanted)”.").stashFont(.body).foregroundStyle(Color(palette.textSecondary)).padding(.vertical, 8).songRow()
                }
                ForEach(shown) { playlist in
                    Button { save(to: playlist) } label: { line("text.badge.plus", playlist.name, playlist.songsLine) }.songRow()
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .scrollDismissesKeyboard(.immediately)
        }
        .foregroundStyle(Color(palette.text))
        .background(Color(palette.surface).ignoresSafeArea())
        // With the search field there has to be room above the keyboard.
        .presentationDetents(searches ? [.large] : [.medium, .large])
        .presentationDragIndicator(.visible)
        .asksForName("Create Playlist", "Create", isPresented: $isNaming) { name in
            Task { if let made = await sync.make(name, with: songs) { ended(made.name) } else { failed() } }
        }
        .task { await sync.load() }
    }

    private var songs: [Track] { saving.songs.map(library.current) }

    private func save(to playlist: Playlist) {
        Task { if await sync.save(songs, to: playlist) { ended(playlist.name) } else { failed() } }
    }
    private func ended(_ name: String) {
        library.message = "Saved to \(name)."
        saving.saved()
        dismiss()
    }
    private func failed() {
        library.message = "That couldn't be saved."
        dismiss()
    }

    private func line(_ icon: String, _ title: String, _ detail: String?) -> some View {
        HStack(spacing: 16) {
            Image(systemName: icon).font(.system(size: 20)).frame(width: 28).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).stashFont(.body)
                if let detail { Text(detail).stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary)) }
            }
            .lineLimit(1)
            Spacer(minLength: 0)
        }
        .frame(minHeight: 40)
        .contentShape(Rectangle())
    }

    private var search: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").font(.system(size: 15)).foregroundStyle(Color(palette.textSecondary)).accessibilityHidden(true)
            TextField("", text: $query, prompt: Text("Search playlists").foregroundStyle(Color(palette.textSecondary)))
                .stashFont(.body)
                .autocorrectionDisabled()
                .submitLabel(.done)
                .accessibilityLabel("Search playlists")
            if !query.isEmpty {
                Button { query = "" } label: { Image(systemName: "xmark").font(.system(size: 13)).frame(width: 44, height: 44).contentShape(Rectangle()) }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color(palette.textSecondary))
                    .accessibilityLabel("Clear search")
            }
        }
        .padding(.leading, 14)
        .frame(minHeight: 44)
        .background(Color(palette.glassBorderBright), in: Capsule())
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
    }
}

/// Asks for a playlist's name (Android's PlaylistNameDialog).
private struct AsksForName: ViewModifier {
    let title, confirm: LocalizedStringKey
    let before: String
    @Binding var isPresented: Bool
    let named: (String) -> Void
    @State private var name = ""

    func body(content: Content) -> some View {
        content
            // Ready before the dialog opens, which shows the name it finds then.
            .onAppear { name = before }
            .onChange(of: before) { _, now in name = now }
            .onChange(of: isPresented) { _, now in if !now { name = before } }
            .alert(title, isPresented: $isPresented) {
                TextField("Playlist name", text: Binding { name } set: { name = String($0.prefix(Playlist.longestName)) }).textInputAutocapitalization(.sentences)
                Button("Cancel", role: .cancel) {}
                Button(confirm) { if !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { named(name) } }
            }
    }
}

extension View {
    /// A name without a letter in it does nothing.
    func asksForName(_ title: LocalizedStringKey, _ confirm: LocalizedStringKey, before: String = "", isPresented: Binding<Bool>, _ named: @escaping (String) -> Void) -> some View {
        modifier(AsksForName(title: title, confirm: confirm, before: before, isPresented: isPresented, named: named))
    }

    /// The dialogs of `OwnPlaylistActions`. [removed] is told once the playlist is gone.
    func managesOwn(_ playlist: Playlist, _ asked: Binding<OwnPlaylistActions.Ask?>, removed: @escaping () -> Void = {}) -> some View {
        modifier(ManagesOwn(playlist: playlist, asked: asked, removed: removed))
    }
}

/// What can be done with a playlist the listener made: the rows of its menu.
struct OwnPlaylistActions: View {
    enum Ask { case rename, remove, picture }
    let playlist: Playlist
    @Binding var asked: Ask?
    @Environment(SyncModel.self) private var sync
    @Environment(Library.self) private var library

    var body: some View {
        Button("Rename Playlist", systemImage: "pencil") { asked = .rename }
        Button(playlist.hasPicture ? "Change Image" : "Add Image", systemImage: "photo") { asked = .picture }
        if playlist.hasPicture { Button("Remove Image", systemImage: "photo.badge.minus") { Task { if !(await sync.setPicture(nil, of: playlist, in: library)) { library.message = "That couldn't be saved." } } } }
        Button("Remove Playlist", systemImage: "trash", role: .destructive) { asked = .remove }
    }
}

private struct ManagesOwn: ViewModifier {
    let playlist: Playlist
    @Binding var asked: OwnPlaylistActions.Ask?
    let removed: () -> Void
    @State private var picked: PhotosPickerItem?
    @Environment(SyncModel.self) private var sync
    @Environment(Library.self) private var library

    private func asks(_ ask: OwnPlaylistActions.Ask) -> Binding<Bool> { Binding { asked == ask } set: { if !$0, asked == ask { asked = nil } } }

    func body(content: Content) -> some View {
        content
            .photosPicker(isPresented: asks(.picture), selection: $picked, matching: .images)
            .onChange(of: picked) { _, now in
                guard let now else { return }
                picked = nil
                Task {
                    // Nil: what was picked can't be read as a picture.
                    let data = try? await now.loadTransferable(type: Data.self)
                    var isKept = false
                    if let data { isKept = await sync.setPicture(data, of: playlist, in: library) }
                    if !isKept { library.message = "That picture couldn't be used." }
                }
            }
            .asksForName("Rename Playlist", "Rename", before: playlist.name, isPresented: asks(.rename)) { name in
                Task { if !(await sync.rename(playlist, to: name)) { library.message = "That couldn't be saved." } }
            }
            .confirmationDialog("Remove “\(playlist.name)”?", isPresented: asks(.remove), titleVisibility: .visible) {
                Button("Remove", role: .destructive) {
                    Task {
                        guard await sync.remove(playlist) else { return library.message = "That couldn't be saved." }
                        if playlist.hasPicture, let picture = playlist.artName { library.musicFiles.deleteCover(picture) }
                        removed()
                    }
                }
            } message: {
                Text("The playlist is removed from your library; its songs stay. This cannot be undone.")
            }
    }
}

/// A playlist's picture: the service's, or for one the listener made the cover of its first song that has one.
struct PlaylistCover: View {
    let playlist: Playlist
    let side: CGFloat
    var corner: CGFloat = 8

    var body: some View {
        if playlist.isOwn || playlist.isFollowed, playlist.artURL == nil { Cover(name: playlist.artName, side: side, corner: corner) } else {
            RemoteCover(url: playlist.artURL, corner: corner, size: side).frame(width: side, height: side)
        }
    }
}

/// What a press and hold on a playlist or a service's mix offers, on Home and in the Library (Android's sheets there).
struct PlaylistActions: View {
    let playlist: Playlist
    /// On Home; nil in the Library, whose list can be pinned.
    var open: (() -> Void)?
    @Environment(SyncModel.self) private var sync
    @Environment(Library.self) private var library
    @Environment(Mixes.self) private var mixes
    @Environment(Search.self) private var search
    @Environment(Listening.self) private var listening
    @Environment(Streams.self) private var streams
    @Environment(Player.self) private var player
    @Environment(Sharing.self) private var sharing

    private var isMix: Bool { playlist.kind == .mix }
    private var isFirst: Bool { playlist.firstSince != nil }

    var body: some View {
        if open == nil {
            Button(playlist.isPinned ? "Unpin Playlist" : "Pin Playlist", systemImage: playlist.isPinned ? "pin.slash" : "pin") { Task { await sync.setPinned(playlist.id, !playlist.isPinned) } }
        }
        if isMix {
            Button(isFirst ? "Remove from favorites" : "Favorite", systemImage: isFirst ? "heart.fill" : "heart") { place(isFirst ? .itsOwn : .first) }
            if open != nil { Button("Hide from Home", systemImage: "minus.circle") { place(.off) } } else if playlist.isOffHome {
                Button("Show on Home", systemImage: "house") { place(.itsOwn) }
            }
        } else if open != nil || isFirst {
            Button("Remove from Home", systemImage: "minus.circle") { place(.off) }
        } else {
            Button("Show on Home", systemImage: "house") { place(.first) }
        }
        if let open { Button("Open", systemImage: "arrow.forward", action: open) }
        if open == nil || !isMix {
            Button("Play All", systemImage: "play") { songs { listening.play($0, isOnline: streams.isOnline, as: .playlist(playlist), on: player) } }
        }
        if open == nil { Button("Add to Queue", systemImage: "text.append") { songs { player.addToQueue($0) } } }
        if Included.shareMix, playlist.count > 0 { Button("Share mix", systemImage: "square.and.arrow.up") { sharing.opening = .init(playlist) } }
    }

    private func place(_ place: HomePlace) { Task { await sync.place(playlist.id, place) } }

    private func songs(_ then: @escaping ([Track]) -> Void) {
        Task {
            let found = await listening.songs(of: .playlist(playlist), sync, mixes, search.catalog, isOnline: streams.isOnline)
            if found.isEmpty { library.message = streams.isOnline ? "This playlist has no songs yet." : Listening.noneHere } else { then(found) }
        }
    }
}

/// A playlist in the Library's list. Holding one opens what can be done with it.
struct PlaylistRow: View {
    let playlist: Playlist
    let open: () -> Void
    @Environment(Sharing.self) private var sharing
    @Environment(Library.self) private var library
    @State private var asked: OwnPlaylistActions.Ask?
    @State private var isLeaving = false

    var body: some View {
        Button(action: open) { PlaylistText(playlist: playlist, showsPin: true) }
            .songRow()
            .contextMenu {
                PlaylistActions(playlist: playlist)
                if playlist.isOwn { OwnPlaylistActions(playlist: playlist, asked: $asked) }
                if playlist.isFollowed { Button("Unfollow", systemImage: "person.badge.minus", role: .destructive) { isLeaving = true } }
            }
            .confirmationDialog("Unfollow “\(playlist.name)”?", isPresented: $isLeaving, titleVisibility: .visible) {
                Button("Unfollow", role: .destructive) { Task { if !(await sharing.unfollow(playlist.id)) { library.message = "Couldn't unfollow this mix. Try again." } } }
            } message: { Text("The playlist leaves your library. Its songs that are on this phone stay.") }
            .managesOwn(playlist, $asked)
    }
}
