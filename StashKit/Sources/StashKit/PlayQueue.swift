import Foundation

public enum RepeatMode: String, CaseIterable, Sendable { case off, all, one }

/// What plays and what comes next. A song can be in it twice, so each place has its own id.
public struct PlayQueue: Equatable, Sendable {
    public struct Entry: Identifiable, Equatable, Sendable {
        public let id: UUID
        public internal(set) var track: Track
        /// Put here with Play next.
        let isNext: Bool
        /// The list it came with.
        public let from: PlayedFrom
        public init(_ track: Track, from: PlayedFrom = .alone) { self.init(track, isNext: false, from: from) }
        init(_ track: Track, isNext: Bool, from: PlayedFrom = .alone) { id = UUID(); self.track = track; self.isNext = isNext; self.from = from }
    }

    /// In the order they play.
    public internal(set) var entries: [Entry] = []
    public internal(set) var index = 0
    public internal(set) var isShuffled = false
    public var repeatMode: RepeatMode = .off
    /// The order to go back to when shuffle is switched off.
    var unshuffled: [UUID] = []

    public init() {}

    public var current: Entry? { entries.indices.contains(index) ? entries[index] : nil }
    public var upNext: ArraySlice<Entry> { entries.dropFirst(index + 1) }

    /// Plays [tracks] from [start]. While shuffle is on the song tapped is first and every other one follows it.
    public mutating func play(_ tracks: [Track], from start: Int, as list: PlayedFrom = .alone, using rng: inout some RandomNumberGenerator) {
        entries = tracks.map { Entry($0, from: list) }
        unshuffled = entries.map(\.id)
        index = entries.isEmpty ? 0 : min(max(0, start), entries.count - 1)
        if isShuffled { shuffleFromCurrent(&rng) }
    }

    /// Shuffle starts at the playing song, so no song is left behind it unplayed (Android's #1089).
    public mutating func setShuffled(_ on: Bool, using rng: inout some RandomNumberGenerator) {
        guard on != isShuffled else { return }
        isShuffled = on
        if on { shuffleFromCurrent(&rng); return }
        let playing = current?.id
        let place = Dictionary(uniqueKeysWithValues: unshuffled.enumerated().map { ($1, $0) })
        entries.sort { place[$0.id, default: .max] < place[$1.id, default: .max] }
        index = entries.firstIndex { $0.id == playing } ?? 0
    }

    private mutating func shuffleFromCurrent(_ rng: inout some RandomNumberGenerator) {
        guard let playing = current else { return }
        entries.remove(at: index)
        entries.shuffle(using: &rng)
        entries.insert(playing, at: 0)
        index = 0
    }

    /// What plays when this song ends ([skipping]: when Next is pressed, which repeat-one doesn't hold back).
    public func following(skipping: Bool = false) -> Entry? {
        guard !entries.isEmpty else { return nil }
        if repeatMode == .one, !skipping { return current }
        if index + 1 < entries.count { return entries[index + 1] }
        return repeatMode == .off ? nil : entries[0]
    }

    /// Moves on; false at the end, where nothing changes.
    public mutating func advance(skipping: Bool = false) -> Bool {
        guard let next = following(skipping: skipping) else { return false }
        return jump(to: next.id)
    }

    /// Back one song; false at the start with repeat off.
    public mutating func goBack() -> Bool {
        if index > 0 { index -= 1; return true }
        guard repeatMode != .off, entries.count > 1 else { return false }
        index = entries.count - 1
        return true
    }

    @discardableResult
    public mutating func jump(to id: UUID) -> Bool {
        guard let i = entries.firstIndex(where: { $0.id == id }) else { return false }
        index = i
        return true
    }

    /// After the playing song, behind those put there before it: several play in the order they were added.
    public mutating func playNext(_ track: Track) {
        var place = entries.isEmpty ? 0 : index + 1
        while place < entries.count, place > 0, entries[place].isNext { place += 1 }
        insert(Entry(track, isNext: !entries.isEmpty), at: place)
    }
    public mutating func append(_ track: Track, from list: PlayedFrom = .alone) { insert(Entry(track, from: list), at: entries.count) }

    /// Adds a station's songs after the last one, without those that are in the queue already. Returns how many came in.
    @discardableResult
    public mutating func join(_ tracks: [Track], as list: PlayedFrom = .alone) -> Int {
        var ids = Set(entries.map(\.track.id)), words = Set(entries.map { SongWords.key($0.track.artist, $0.track.title) })
        let new = tracks.filter { ids.insert($0.id).inserted && words.insert(SongWords.key($0.artist, $0.title)).inserted }
        for track in new { append(track, from: list) }
        return new.count
    }

    /// The song that plays stays where it is, and [tracks] take the place of all others.
    public mutating func lead(_ tracks: [Track], as list: PlayedFrom = .alone) {
        guard let playing = current else { return }
        entries = [playing]
        unshuffled = [playing.id]
        index = 0
        join(tracks, as: list)
    }

    private mutating func insert(_ entry: Entry, at place: Int) {
        // In the order shuffle goes back to, it follows the same song it follows here.
        let after = place > 0 ? unshuffled.firstIndex(of: entries[place - 1].id) : nil
        unshuffled.insert(entry.id, at: place == entries.count ? unshuffled.count : (after.map { $0 + 1 } ?? 0))
        entries.insert(entry, at: place)
    }

    /// Removes a song that isn't the playing one.
    public mutating func remove(_ id: UUID) {
        guard let i = entries.firstIndex(where: { $0.id == id }), i != index else { return }
        entries.remove(at: i)
        unshuffled.removeAll { $0 == id }
        if i < index { index -= 1 }
    }

    /// A song that was streaming has come to this phone, or the other way round: every place that has it has the new one.
    public mutating func replace(_ id: Int64, with track: Track) {
        for i in entries.indices where entries[i].track.id == id { entries[i].track = track }
    }

    /// Moves the upcoming song at [from] to [to], both counted in [upNext].
    public mutating func moveUpNext(from: Int, to: Int) {
        let first = index + 1
        guard upNext.indices.contains(first + from), upNext.indices.contains(first + to), from != to else { return }
        let entry = entries.remove(at: first + from)
        entries.insert(entry, at: first + to)
        if !isShuffled { unshuffled = entries.map(\.id) }
    }
}
