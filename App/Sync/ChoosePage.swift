import StashKit
import SwiftUI

/// One account's playlists, mixes and liked songs, each with a circle that keeps it on this phone (Android's ManagePlaylistsScreen).
struct ChoosePage: View {
    let service: Service
    @Environment(SyncModel.self) private var sync
    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss
    /// `-list mixes`: for the screenshots.
    @State private var tab = UserDefaults.standard.string(forKey: "list") == "mixes" ? Playlist.Kind.mix : .playlist
    @State private var query = ""
    @State private var opened: Playlist?

    var body: some View {
        let all = sync.playlists(of: service), shown = all.filter { matches($0) }
        VStack(spacing: 0) {
            HStack {
                IconButton("chevron.left", "Back", size: 19) { dismiss() }
                Spacer()
            }
            .padding(.horizontal, 8)
            List {
                heading(shown.filter { !$0.isOn }).row()
                search.row()
                tabs(all).row(sides: 0)
                if shown.isEmpty { nothing.row() }
                // What Stack means, once, above the mixes that have it.
                if shown.contains(where: canStack) {
                    Text("Stack a mix to keep every song it brings you. Each sync adds the new ones and removes none.")
                        .stashFont(.bodySmall)
                        .foregroundStyle(Color(palette.textSecondary))
                        .row()
                }
                ForEach(shown) { row($0).row() }
            }
            .stashList()
            .scrollDismissesKeyboard(.immediately)
        }
        .background(alignment: .top) { AmbientBackdrop(arts: all.compactMap(\.artURL), height: 400) }
        .background(Color(palette.background).ignoresSafeArea())
        .stashPage()
        .navigationDestination(item: $opened) { PlaylistPage(playlist: $0) }
    }

    private func matches(_ p: Playlist) -> Bool {
        let wanted = query.trimmingCharacters(in: .whitespaces)
        return p.kind == tab && (wanted.isEmpty || p.name.localizedStandardContains(wanted))
    }

    private var nothing: some View {
        Text(query.isEmpty ? "Nothing here yet. It fills in as Sync reads your account." : "No playlists matching “\(query)”")
            .stashFont(.body)
            .foregroundStyle(Color(palette.textSecondary))
            .padding(.vertical, 12)
    }

    private func heading(_ unsaved: [Playlist]) -> some View {
        HStack(alignment: .bottom) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Circle().fill(Color(service.brand)).frame(width: 8, height: 8)
                    Text("Pick what to keep on this phone").stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary))
                }
                Text(service.name).font(.custom("SpaceGrotesk-Medium", size: 30, relativeTo: .largeTitle)).tracking(-0.5).accessibilityAddTraits(.isHeader)
            }
            Spacer(minLength: 8)
            if tab == .playlist, !unsaved.isEmpty {
                Button { save(unsaved.map(\.id), true) } label: { Text("Save all").stashFont(.bodyStrong).frame(minHeight: 44).contentShape(Rectangle()) }
                    .buttonStyle(Pressed())
            }
        }
    }

    private var search: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").font(.system(size: 15)).foregroundStyle(Color(palette.textSecondary)).accessibilityHidden(true)
            TextField("", text: $query, prompt: Text("Search playlists and mixes").foregroundStyle(Color(palette.textSecondary)))
                .stashFont(.body)
                .autocorrectionDisabled()
                .submitLabel(.done)
                .accessibilityLabel("Search playlists and mixes")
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
        .padding(.top, 10)
    }

    private func tabs(_ all: [Playlist]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                pill("Playlists \(all.filter { $0.kind == .playlist }.count)", .playlist)
                pill("Mixes \(all.filter { $0.kind == .mix }.count)", .mix)
                if all.contains(where: { $0.kind == .liked }) { pill("Liked", .liked) }
            }
            .padding(.horizontal, 20)
        }
    }

    private func pill(_ title: String, _ t: Playlist.Kind) -> some View {
        let lit = tab == t
        return Button { tab = t } label: {
            Text(title)
                .stashFont(.bodyStrong)
                .foregroundStyle(Color(lit ? palette.background : palette.text))
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(Color(lit ? palette.text : palette.glassBorderBright), in: Capsule())
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(lit ? .isSelected : [])
    }

    private func row(_ playlist: Playlist) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 0) {
                Button { opened = playlist } label: { PlaylistText(playlist: playlist) }.buttonStyle(.plain)
                if canStack(playlist) {
                    StackPill(playlist: playlist) { Task { await sync.setStacking(playlist.id, !playlist.stacks) } }.padding(.leading, 70)
                }
            }
            SaveCircle(isOn: playlist.isOn, name: playlist.name) { save([playlist.id], !playlist.isOn) }
        }
    }

    /// One that stacks keeps its switch, whatever the service calls it now.
    private func canStack(_ playlist: Playlist) -> Bool { playlist.isStackable || playlist.stacks }

    private func save(_ ids: [Int64], _ on: Bool) { Task { await sync.pick(ids, on) } }
}

/// A playlist in a list: its cover, its name, how many songs.
struct PlaylistText: View {
    let playlist: Playlist
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(spacing: 14) {
            PlaylistCover(playlist: playlist, side: 56)
            VStack(alignment: .leading, spacing: 2) {
                Text(playlist.name).font(.custom("Inter-SemiBold", size: 16, relativeTo: .body))
                Text(playlist.keptLine).stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary))
            }
            .lineLimit(1)
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
    }
}

/// A mix's Stack switch: an outline while the mix has this week's songs only, filled while it keeps them all (Android's StackPill).
private struct StackPill: View {
    let playlist: Playlist
    let toggle: () -> Void
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: 5) {
                Image(systemName: "square.stack.3d.up.fill").font(.system(size: 11))
                Text(playlist.stacks ? "Stacking" : "Stack").font(.custom("Inter-SemiBold", size: 12, relativeTo: .caption))
            }
            .foregroundStyle(playlist.stacks ? album.ink : Color(palette.textSecondary))
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(playlist.stacks ? album.accent.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 12))
            .overlay { if !playlist.stacks { RoundedRectangle(cornerRadius: 12).strokeBorder(Color(palette.textSecondary).opacity(0.4)) } }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Stack: \(playlist.name)")
        .accessibilityValue(playlist.stacks ? "Keeps every song" : "Shows this week's songs only")
        .accessibilityAddTraits(.isToggle)
    }
}

/// A download arrow in a circle, filled once the playlist is kept on the phone.
struct SaveCircle: View {
    let isOn: Bool
    let name: String
    let toggle: () -> Void
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album

    var body: some View {
        Button(action: toggle) {
            Image(systemName: "arrow.down")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(isOn ? album.onAccent : Color(palette.textSecondary))
                .frame(width: 28, height: 28)
                .background(isOn ? album.accent : .clear, in: Circle())
                .overlay { if !isOn { Circle().strokeBorder(Color(palette.textSecondary).opacity(0.6), lineWidth: 1.5) } }
                .frame(width: 44, height: 44)
                .contentShape(Circle())
        }
        .buttonStyle(Pressed())
        .accessibilityLabel("Save \(name)")
        .accessibilityValue(isOn ? "Saved" : "Not saved")
        .accessibilityAddTraits(.isToggle)
    }
}

/// A playlist's songs. Those whose file is here play. The rest stream while Stash is Online; Offline they wait, dimmed, for their download.
/// One the listener made can be renamed and removed here, and songs taken out of it.
struct PlaylistPage: View {
    let playlist: Playlist
    @Environment(SyncModel.self) private var sync
    @Environment(Library.self) private var library
    @Environment(Player.self) private var player
    @Environment(Streams.self) private var streams
    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss
    /// Nil until they've been read from the library.
    @State private var songs: [SyncedSong]?
    @State private var selection = Picking()
    @State private var asked: OwnPlaylistActions.Ask?
    @State private var text: TextFile?

    private struct Showing: Equatable { let playlist: Playlist, changes: Int }

    var body: some View {
        let now = sync.current(playlist)
        let tracks = Dictionary(library.songs.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }), isOnline = streams.isOnline
        let rows: [(SyncedSong, Track?)] = (songs ?? []).map { song in (song, song.trackID.flatMap { tracks[$0] } ?? (isOnline ? tracks[-song.id] ?? Track(streaming: song) : nil)) }
        let here = rows.compactMap(\.1)
        VStack(spacing: 0) {
            HStack {
                IconButton("chevron.left", "Back", size: 19) { dismiss() }
                Spacer()
                SaveCircle(isOn: now.isOn, name: now.name) { Task { await sync.pick([now.id], !now.isOn) } }
                if now.isOwn || !rows.isEmpty {
                    Menu {
                        if !rows.isEmpty { SaveAsText(text: $text) { rows.map { $0.1 ?? Track(streaming: $0.0) } } }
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
                if songs != nil {
                    if rows.isEmpty, now.isOwn { noSongs.songRow() } else if rows.isEmpty { waiting(now).songRow() }
                    ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                        if let track = row.1 {
                            SongRow(track: track, take: now.isOwn ? { take(row.0, from: now) } : nil) { player.play(here, from: here.firstIndex { $0.id == track.id } ?? 0, as: .playlist(now)) }
                        } else {
                            WaitingRow(title: row.0.song.title, artist: row.0.song.artists.joined(separator: ", "), art: row.0.song.artURL)
                                .songRow()
                                .contextMenu { if now.isOwn { TakeButton { take(row.0, from: now) } } }
                        }
                    }
                }
            }
            .stashList()
        }
        .background(Color(palette.background).ignoresSafeArea())
        .picks(here, with: selection)
        .stashPage()
        .managesOwn(now, $asked) { dismiss() }
        .savesText($text, as: now.name)
        .task(id: Showing(playlist: now, changes: now.isOwn ? sync.ownChanges : 0)) {
            songs = await sync.songs(in: now.id)
            if isOnline, now.syncedAt == nil { await sync.read(now) }
        }
    }

    private func take(_ song: SyncedSong, from now: Playlist) {
        Task { library.message = await sync.take(song, from: now) ? "Removed from this playlist." : "That couldn't be saved." }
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

private extension View {
    func row(sides: CGFloat = 20) -> some View {
        listRowInsets(EdgeInsets(top: 6, leading: sides, bottom: 6, trailing: sides == 0 ? 0 : 12)).listRowBackground(Color.clear).listRowSeparator(.hidden)
    }
}
