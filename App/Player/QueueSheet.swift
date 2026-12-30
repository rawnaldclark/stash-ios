import StashKit
import SwiftUI

/// Android's queue: what plays, then what's next. Tap to jump, hold to move, swipe to remove.
struct QueueSheet: View {
    @Environment(Player.self) private var player
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album
    @Environment(\.dismiss) private var dismiss
    /// The song that was taken out last, and where it was.
    @State private var removed: Removed?

    private struct Removed: Equatable { let entry: PlayQueue.Entry, place: Int }

    var body: some View {
        let next = Array(player.queue.upNext)
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Queue").stashFont(.title).accessibilityAddTraits(.isHeader)
                    if let source = player.queue.current?.from.source { small("Playing from \(source)") }
                    if !player.queue.entries.isEmpty { small("\(player.queue.index + 1) of \(player.queue.entries.count) tracks") }
                }
                Spacer()
                IconButton("xmark", "Close", size: 16) { dismiss() }
            }
            .padding(.leading, 20)
            .padding(.trailing, 8)
            .padding(.top, 12)
            List {
                if let now = player.queue.current {
                    HStack(spacing: 12) {
                        SongText(track: now.track, isCurrent: true)
                        Image(systemName: "waveform").foregroundStyle(album.ink).accessibilityLabel("Now playing")
                    }
                    .songRow()
                }
                Section {
                    ForEach(next) { entry in
                        Button { player.jump(to: entry.id) } label: { SongText(track: entry.track, isCurrent: false) }
                            .songRow()
                            .swipeActions { Button("Remove", role: .destructive) { remove(entry) } }
                    }
                    .onMove { from, to in
                        // A list counts the place before the row is taken out.
                        if let from = from.first { player.moveUpNext(from: from, to: to > from ? to - 1 : to) }
                    }
                } header: {
                    Text(next.isEmpty ? "No upcoming tracks" : "Up Next")
                        .stashFont(.titleSmall)
                        .foregroundStyle(Color(palette.textSecondary))
                        .textCase(nil)
                        .padding(.vertical, 4)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
        }
        .overlay(alignment: .bottom) {
            if let removed {
                Notice(message: "Removed \(removed.entry.track.title)", undo: { player.putBack(removed.entry, at: removed.place) }) { self.removed = nil }.id(removed.entry.id)
            }
        }
        .background(Color(palette.surface).ignoresSafeArea())
        .presentationDetents([.large, .medium])
        .presentationDragIndicator(.visible)
    }

    private func small(_ line: String) -> some View { Text(verbatim: line).stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary)).lineLimit(1) }

    /// One offer to undo at a time.
    private func remove(_ entry: PlayQueue.Entry) {
        guard let place = player.queue.place(of: entry.id) else { return }
        player.removeFromQueue(entry.id)
        removed = Removed(entry: entry, place: place)
    }
}
