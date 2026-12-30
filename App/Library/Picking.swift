import StashKit
import SwiftUI

/// Picking several songs of a list (Android's SelectionState): holding one begins it, and it is over when none is picked.
@MainActor @Observable
final class Picking {
    private(set) var ids: Set<Int64> = []
    var isOn: Bool { !ids.isEmpty }

    func has(_ track: Track) -> Bool { ids.contains(track.id) }
    func toggle(_ track: Track) { if ids.remove(track.id) == nil { ids.insert(track.id) } }
    /// Every song there is; again, none.
    func all(of songs: [Track]) {
        let all = Set(songs.map(\.id))
        ids = ids == all ? [] : all
    }
    /// Those that have left the list aren't picked any more.
    func keep(_ songs: [Track]) { if isOn { ids.formIntersection(songs.map(\.id)) } }
    func clear() { ids = [] }
}

private struct PickingKey: EnvironmentKey { static let defaultValue: Picking? = nil }

extension EnvironmentValues {
    /// What a row's holding picks in; nil on a page where nothing is picked.
    var picking: Picking? {
        get { self[PickingKey.self] }
        set { self[PickingKey.self] = newValue }
    }
}

extension View {
    /// Lets the listener pick among [songs], and do one thing with all of them (Android's SelectionScaffoldOverlay). [canDelete]: Android deletes from
    /// the Library's lists and from playlists, not from an artist's or an album's page.
    func picks(_ songs: [Track], with picking: Picking, canDelete: Bool = true) -> some View { modifier(Picks(songs: songs, picking: picking, canDelete: canDelete)) }
}

private struct Picks: ViewModifier {
    let songs: [Track]
    let picking: Picking
    let canDelete: Bool
    @Environment(Player.self) private var player
    @Environment(Library.self) private var library
    @Environment(Downloads.self) private var downloads
    @Environment(SyncModel.self) private var sync
    @Environment(Pages.self) private var pages
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album
    @State private var asksToDelete = false
    @State private var asksToDownload = false

    private var picked: [Track] {
        var seen = Set<Int64>()
        return songs.filter { picking.has($0) && seen.insert($0.id).inserted }
    }
    /// Those with a file on this phone, and those without one.
    private var here: [Track] { picked.filter(\.isHere) }
    private var away: [Int64] { picked.compactMap(\.stream?.id) }

    func body(content: Content) -> some View {
        content
            .environment(\.picking, picking)
            .overlay(alignment: .top) { if picking.isOn { top.transition(.opacity) } }
            .overlay(alignment: .bottom) { if picking.isOn { bottom.transition(.opacity) } }
            .animation(.easeOut(duration: 0.2), value: picking.isOn)
            .onChange(of: picking.isOn) { _, isOn in pages.isPicking = isOn }
            .onChange(of: songs.map(\.id)) { picking.keep(songs) }
            .onDisappear { if picking.isOn { picking.clear(); pages.isPicking = false } }
            .confirmationDialog(here.count == 1 ? "Delete 1 song?" : "Delete \(here.count) songs?", isPresented: $asksToDelete, titleVisibility: .visible) {
                Button("Delete", role: .destructive) { delete(here) }
            } message: {
                Text(here.count == 1 ? "The file is removed from this iPhone." : "The files are removed from this iPhone.")
            }
            .confirmationDialog("Download \(away.count) songs?", isPresented: $asksToDownload, titleVisibility: .visible) {
                Button("Download") { download() }
            } message: {
                Text("This queues \(away.count) downloads and can use a lot of data and storage.")
            }
    }

    private var top: some View {
        HStack(spacing: 4) {
            IconButton("xmark", "Exit selection", size: 17) { picking.clear() }
            Text("\(picking.ids.count) selected").stashFont(.titleSmall).lineLimit(1).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            Button { picking.all(of: songs) } label: {
                Label("Select all", systemImage: "checklist.checked").stashFont(.bodyStrong).foregroundStyle(album.ink).padding(.horizontal, 12).frame(minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 4)
        .frame(minHeight: 56)
        .background { bar(.top) }
    }

    private var bottom: some View {
        HStack(alignment: .top, spacing: 0) {
            action("Add to queue", "text.append") { each { player.addToQueue($0) } }
            action("Add to playlist", "text.badge.plus") { sync.saving = Saving(songs: picked) { picking.clear() } }
            // On an iPhone, a download that goes and a song that is deleted are one and the same: a service's song streams again after it.
            if !away.isEmpty { action("Download", "arrow.down.circle") { if away.count > 100 { asksToDownload = true } else { download() } } }
            if canDelete, !here.isEmpty { action("Delete", "trash") { asksToDelete = true } }
            action("Play next", "text.line.first.and.arrowtriangle.forward") { each { player.playNext($0) } }
        }
        .padding(8)
        .frame(minHeight: 64)
        .background { bar(.bottom) }
    }

    private func bar(_ edge: Edge.Set) -> some View {
        Color(palette.surface).opacity(0.96)
            .overlay(alignment: edge == .top ? .bottom : .top) { Color(palette.glassBorderBright).frame(height: 1) }
            .ignoresSafeArea(edges: edge)
    }

    private func action(_ title: LocalizedStringKey, _ icon: String, _ work: @escaping () -> Void) -> some View {
        Button(action: work) {
            VStack(spacing: 4) {
                Image(systemName: icon).font(.system(size: 20)).frame(height: 26)
                Text(title).stashFont(.label).foregroundStyle(Color(palette.textSecondary)).lineLimit(1).minimumScaleFactor(0.7)
            }
            .frame(maxWidth: .infinity, minHeight: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(Pressed())
        .foregroundStyle(Color(palette.text))
    }

    private func each(_ work: (Track) -> Void) {
        let songs = picked
        picking.clear()
        for song in songs { work(song) }
    }

    private func download() {
        let songs = away
        picking.clear()
        downloads.want(songs)
        library.message = "Queued \(songs.count) \(songs.count == 1 ? "song" : "songs") for download."
    }

    private func delete(_ songs: [Track]) {
        picking.clear()
        for song in songs {
            player.forget(song)
            library.delete(song)
        }
        library.message = "Deleted \(songs.count) \(songs.count == 1 ? "song" : "songs")."
    }
}

/// Songs that are to be saved to a playlist, on the sheet that asks for which.
struct Saving: Identifiable {
    let id = UUID()
    let songs: [Track]
    /// Told once they are saved.
    var saved: @MainActor () -> Void = {}

    init(songs: [Track], saved: @escaping @MainActor () -> Void = {}) { self.songs = songs; self.saved = saved }
    init?(_ song: Track?) { guard let song else { return nil }; self.init(songs: [song]) }
}
