import Foundation

/// The queue as it's kept between launches: songs by id, so a big one stays small and titles are never out of date.
public struct SavedQueue: Codable, Equatable, Sendable {
    var songs: [Int64]
    /// Each place's position in the order shuffle goes back to.
    var unshuffled: [Int]
    var index: Int
    var isShuffled: Bool
    var repeatMode: String
    /// The lists its songs came with, and which of them each song did. Not there in a queue that 0.2.0 kept.
    var lists: [PlayedFrom]?
    var list: [Int]?
}

extension SavedQueue {
    /// The songs that weren't on this phone, as the library's list of services' songs numbers them.
    public var streams: [Int64] { Array(Set(songs.filter { $0 < 0 }.map { -$0 })) }
}

extension PlayQueue {
    public var saved: SavedQueue {
        let place = Dictionary(uniqueKeysWithValues: unshuffled.enumerated().map { ($1, $0) })
        var lists: [PlayedFrom] = [], number: [PlayedFrom: Int] = [:]
        let list = entries.map { entry in
            if let known = number[entry.from] { return known }
            lists.append(entry.from)
            number[entry.from] = lists.count - 1
            return lists.count - 1
        }
        return SavedQueue(songs: entries.map(\.track.id), unshuffled: entries.map { place[$0.id] ?? 0 }, index: index,
                          isShuffled: isShuffled, repeatMode: repeatMode.rawValue, lists: lists, list: list)
    }

    /// Puts a saved queue back with the songs still in the library. `keptSong` is false when the one that was playing is gone. [files]: for
    /// services' songs that have come to this phone since, their file's `Track`.
    public static func restored(_ saved: SavedQueue, from library: [Track], files: [Int64: Int64] = [:]) -> (queue: PlayQueue, keptSong: Bool)? {
        guard saved.songs.count == saved.unshuffled.count, saved.songs.indices.contains(saved.index) else { return nil }
        var known = Dictionary(library.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for song in saved.streams { if let file = files[song], let track = known[file] { known[-song] = track } }
        var entries: [(entry: Entry, home: Int)] = []
        var index = 0
        for (i, id) in saved.songs.enumerated() {
            if i == saved.index { index = entries.count }
            let list = saved.list.flatMap { $0.indices.contains(i) ? $0[i] : nil }.flatMap { n in saved.lists.flatMap { $0.indices.contains(n) ? $0[n] : nil } }
            if let track = known[id] { entries.append((Entry(track, from: list ?? .alone), saved.unshuffled[i])) }
        }
        guard !entries.isEmpty else { return nil }
        var queue = PlayQueue()
        queue.entries = entries.map(\.entry)
        queue.unshuffled = entries.sorted { $0.home < $1.home }.map(\.entry.id)
        queue.index = min(index, entries.count - 1)
        queue.isShuffled = saved.isShuffled
        queue.repeatMode = RepeatMode(rawValue: saved.repeatMode) ?? .off
        return (queue, known[saved.songs[saved.index]] != nil)
    }
}
