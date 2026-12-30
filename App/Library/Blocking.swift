import StashKit
import SwiftUI

extension View {
    /// Asks before [songs] go (Android's delete dialogs). An iPhone's dialog has no box to tick, so "Delete & Block" is a button of its own. A song without a file can't just go: its
    /// service has it still, and only a block keeps it out.
    func asksToDelete(_ songs: [Track], isPresented: Binding<Bool>, then: @escaping (Int) -> Void = { _ in }) -> some View { modifier(AsksToDelete(songs: songs, isPresented: isPresented, then: then)) }
}

private struct AsksToDelete: ViewModifier {
    let songs: [Track]
    @Binding var isPresented: Bool
    let then: (Int) -> Void
    @Environment(Player.self) private var player
    @Environment(Library.self) private var library

    private var here: [Track] { songs.filter(\.isHere) }
    private var title: String { songs.count == 1 ? "Delete \(songs[0].title)?" : "Delete \(counted(songs.count, "song", "songs"))?" }
    private var words: String {
        let block = "Blocked songs never re-download. Unblock them later in the Sync tab, under History."
        switch here.count {
        case 0: return block
        case 1: return "The file is removed from this iPhone. " + block
        default: return "\(here.count) files are removed from this iPhone. " + block
        }
    }

    func body(content: Content) -> some View {
        content.confirmationDialog(title, isPresented: $isPresented, titleVisibility: .visible) {
            if !here.isEmpty {
                Button(here.count < songs.count ? "Delete \(counted(here.count, "file", "files"))" : "Delete", role: .destructive) {
                    let gone = here
                    for song in gone {
                        player.forget(song)
                        library.delete(song)
                    }
                    then(gone.count)
                }
            }
            Button("Delete & Block", role: .destructive) {
                let gone = songs
                for song in gone { player.forget(song) }
                library.block(gone)
                then(gone.count)
            }
        } message: { Text(words) }
    }
}

/// On the Sync tab's History page (Android's LibraryMaintenanceCard): how many songs are held back, and the way to them.
struct BlockedSongsCard: View {
    @Environment(Library.self) private var library
    @Environment(\.palette) private var palette
    @State private var isOpen = UserDefaults.standard.string(forKey: "page") == "blocked"

    var body: some View {
        Button { isOpen = true } label: {
            HStack(spacing: 16) {
                Image(systemName: "nosign").font(.system(size: 20)).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Blocked Songs").stashFont(.body)
                    Text(library.blocked.isEmpty ? "No blocked songs" : "\(counted(library.blocked.count, "song", "songs")) will never re-download").stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary))
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.system(size: 13, weight: .medium)).foregroundStyle(Color(palette.textSecondary)).accessibilityHidden(true)
            }
            .padding(16)
            .contentShape(Rectangle())
        }
        .buttonStyle(Pressed())
        .glassCard()
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .navigationDestination(isPresented: $isOpen) { BlockedSongsPage() }
    }
}

/// Every song that stays out of the syncs, and the way back for each (Android's BlockedSongsScreen).
struct BlockedSongsPage: View {
    @Environment(Library.self) private var library
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                IconButton("chevron.left", "Back", size: 19) { dismiss() }
                Text("Blocked Songs").stashFont(.title).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 8)
            if library.blocked.isEmpty { none } else { list }
        }
        .background(Color(palette.background).ignoresSafeArea())
        .stashPage()
    }

    private var none: some View {
        VStack(spacing: 4) {
            Image(systemName: "nosign").font(.system(size: 64)).foregroundStyle(album.ink.opacity(0.4)).padding(.bottom, 12).accessibilityHidden(true)
            Text("No blocked songs").stashFont(.titleSmall)
            Text("Songs you block with “Delete & Block” show up here. Tap Unblock to re-allow them on the next sync.")
                .stashFont(.body)
                .foregroundStyle(Color(palette.textSecondary))
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, 32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var list: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                Text("These songs are skipped during every sync. Tap Unblock to re-allow one.").stashFont(.body).foregroundStyle(Color(palette.textSecondary)).padding(.horizontal, 20)
                Text(counted(library.blocked.count, "song", "songs")).stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary)).padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 12)
                ForEach(library.blocked) { song in
                    HStack(spacing: 12) {
                        Image(systemName: "music.note")
                            .font(.system(size: 20))
                            .foregroundStyle(Color(palette.textTertiary))
                            .frame(width: 48, height: 48)
                            .background(Color(palette.surface), in: RoundedRectangle(cornerRadius: 8))
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(song.title).stashFont(.body).lineLimit(1)
                            Text(song.artist).stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary)).lineLimit(1)
                        }
                        .accessibilityElement(children: .combine)
                        Spacer(minLength: 0)
                        Button { withAnimation(.easeOut(duration: 0.2)) { library.unblock(song) } } label: {
                            Text("Unblock").stashFont(.bodyStrong).foregroundStyle(album.ink).frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                        }
                        .buttonStyle(Pressed())
                        .accessibilityLabel("Unblock \(song.title)")
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 10)
                    Color(palette.glassBorder).frame(height: 1).padding(.leading, 80).padding(.trailing, 20)
                }
            }
            .padding(.bottom, 24)
        }
        .clearsChrome()
    }
}
