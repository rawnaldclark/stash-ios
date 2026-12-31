import Foundation

/// Makes Stash's own mixes and keeps them fresh (Android's MixGenerator, and its workers for refreshing, discovering and tagging). Daily Discover is 40 songs the listener
/// doesn't have, from artists like the ones they play. The others are what the listener asked for, from their own songs and from new ones.
public actor MixMaker {
    private let store: LibraryStore
    private let lastFm: LastFm
    private let pool: MixPool
    /// Whether songs that aren't on this phone play: then those of the services' playlists are the listener's too.
    private let isOnline: @Sendable () async -> Bool
    /// Who the listener is on Last.fm, when they have connected it.
    private let user: @Sendable () async -> String?
    /// Told each time a mix has changed.
    private let changed: @Sendable () async -> Void
    private let now: @Sendable () -> Date
    private let zone: TimeZone
    /// The mixes being made: a second request for one joins it.
    private var working: [Int64: Task<Void, Never>] = [:]
    private var all: Task<Void, Never>?
    /// Whether covers for playlists are being looked up, and whether more were asked for since.
    private var isCovering = false, wantsCovers = false

    /// So many new songs a mix takes in a day.
    static let aDay = 40

    public init(path: String, lastFm: LastFm, musicBrainz: MusicBrainz, isOnline: @escaping @Sendable () async -> Bool, user: @escaping @Sendable () async -> String? = { nil },
                changed: @escaping @Sendable () async -> Void = {}, now: @escaping @Sendable () -> Date = { Date() }, zone: TimeZone = .current) throws {
        store = try LibraryStore(path: path)
        self.lastFm = lastFm; self.isOnline = isOnline; self.user = user; self.changed = changed; self.now = now; self.zone = zone
        pool = MixPool(lastFm: lastFm, musicBrainz: musicBrainz, now: now)
        if try store.mixes().allSatisfy({ !$0.isDaily }) {
            var daily = MixForm()
            (daily.new, daily.length) = (1, 40)
            _ = try store.addMix(daily, isDaily: true, at: now())
        }
    }

    /// With what the app has: the library at [path], and what Last.fm said kept next to it.
    public init(path: String, keys: LastFmKeys, send: @escaping Send, isOnline: @escaping @Sendable () async -> Bool, user: @escaping @Sendable () async -> String? = { nil },
                changed: @escaping @Sendable () async -> Void = {}, now: @escaping @Sendable () -> Date = { Date() }) throws {
        try self.init(path: path, lastFm: LastFm(keys, path: URL(fileURLWithPath: path).deletingLastPathComponent().appendingPathComponent("lastfm.db").path, send: send, now: now),
                      musicBrainz: MusicBrainz(send: send, now: now), isOnline: isOnline, user: user, changed: changed, now: now)
    }

    // MARK: What there is

    public func mixes() throws -> [Mix] { try store.mixes() }
    /// The songs of the mixes that aren't on this phone.
    public func streams() throws -> [Track] { try store.streams(Array(Set(store.mixes().flatMap(\.songs).filter { $0 < 0 }.map { -$0 }))) }

    public func make(_ form: MixForm) throws -> Int64 { try store.addMix(form, at: now()) }
    public func change(_ mix: Int64, to form: MixForm) throws {
        working[mix]?.cancel()
        working[mix] = nil
        try store.changeMix(mix, to: form)
    }
    public func delete(_ mix: Int64) throws {
        working[mix]?.cancel()
        working[mix] = nil
        try store.deleteMix(mix)
    }
    public func setHidden(_ mix: Int64, _ isHidden: Bool) throws { try store.setHidden(mix, isHidden) }

    /// Leaves off what is being made: the listener has turned the mixes off.
    public func stop() {
        all?.cancel()
        working.values.forEach { $0.cancel() }
    }

    // MARK: When

    /// The listener's own day, as a number.
    private var today: Int { day(of: now()) }
    private func day(of date: Date) -> Int { Int(((date.timeIntervalSince1970 + Double(zone.secondsFromGMT(for: date))) / 86_400).rounded(.down)) }

    /// Refreshes the mixes that weren't yet today: each day opens with other songs. Called when Stash comes on the screen, and after a sync, which may have brought the first
    /// songs Daily Discover can go by.
    public func catchUp() async {
        if let all { return await all.value }
        let due = ((try? store.mixes()) ?? []).filter { mix in (mix.isDaily && mix.state == .empty) || mix.refreshedAt.map { day(of: $0) != today } ?? true }
        guard !due.isEmpty else { return }
        let task = Task {
            // The day's new order first, for all of them: that needs nobody's answer.
            for mix in due { await self.arrange(mix.id) }
            for mix in due { if !Task.isCancelled { await self.refresh(mix.id, byHand: false) } }
            if !Task.isCancelled { await self.tagSongs() }
        }
        all = task
        await task.value
        all = nil
    }

    /// Makes a mix again: the listener asked for it, or has just made it.
    public func refresh(_ mix: Int64) async { await refresh(mix, byHand: true) }

    private func refresh(_ mix: Int64, byHand: Bool) async {
        if let running = working[mix] {
            // It is on its way already: what is there now comes in another order meanwhile.
            if byHand, let mix = try? store.mixes().first(where: { $0.id == mix }) { try? await arrange(mix, UInt64(bitPattern: Int64(now().timeIntervalSince1970 * 1000))) }
            return await running.value
        }
        let task = Task { await self.work(on: mix, byHand: byHand) }
        working[mix] = task
        await task.value
        if working[mix] == task { working[mix] = nil }
    }

    private func work(on id: Int64, byHand: Bool) async {
        guard let mix = try? store.mixes().first(where: { $0.id == id }) else { return }
        // Asked for by hand it changes each time; by itself, once a day.
        let chance = byHand ? UInt64(bitPattern: Int64(now().timeIntervalSince1970 * 1000)) : UInt64(today)
        do {
            try await arrange(mix, chance)
            if mix.form.places.new > 0 {
                if mix.isDaily { try await take(findLikeArtists(), into: mix, chance) } else {
                    if byHand || mix.songs.isEmpty { try await pool.firstFew(mix.form) { try await self.take($0.songs.map { .init(artist: $0.artist, title: $0.title) }, into: mix, chance) } }
                    // No artist crowds the days the songs last.
                    let built = MixFit.spread(try await pool.build(mix.form).songs, by: { SongWords.name($0.artist) }, .max, most: 4)
                    try await take(built.map { .init(artist: $0.artist, title: $0.title) }, into: mix, chance)
                }
            }
            try Task.checkCancellation()
            try store.setRefreshed(id, at: now())
            await changed()
            try await lookUpCovers()
        } catch is CancellationError {} catch { Journal.shared.note("mixes", "couldn't be made this time: \(Journal.words(error))") }
    }

    private func take(_ finds: [LibraryStore.Find], into mix: Mix, _ chance: UInt64) async throws {
        try Task.checkCancellation()
        // What the listener has isn't new, and what they keep skipping isn't wanted.
        let have = Set(try store.owned(streaming: await isOnline()).map(\.key)), banned = try store.skipped(since: now().addingTimeInterval(-90 * 86_400), early: true).filter { $0.value >= 3 }
        let blocks = try store.blocks()
        let new = finds.filter { f in
            let key = SongWords.key(f.artist, f.title)
            return !have.contains(key) && banned[key] == nil && !blocks.has(f.artist, f.title)
        }
        if try store.add(new, to: mix.id, aDay: Self.aDay, at: now()) > 0 { try await arrange(mix, chance) }
    }

    // MARK: What a mix holds

    private func arrange(_ id: Int64) async { if let mix = try? store.mixes().first(where: { $0.id == id }) { try? await arrange(mix, UInt64(today)) } }

    /// Puts a mix together from the listener's songs and the new ones that were found for it.
    private func arrange(_ mix: Mix, _ chance: UInt64) async throws {
        let others = Set(try store.mixes().filter { $0.id != mix.id }.flatMap(\.songs)), places = mix.form.places
        let own = try await pick(mix.form, for: mix.id, but: others), taken = Set(own)
        let found = try store.finds(of: mix.id).filter { !taken.contains($0) }
        // One another mix has comes in only when there are too few.
        let free = found.filter { !others.contains($0) }, played = try heard(free)
        var new = Self.turn(free.filter { !played.contains($0) } + free.filter { played.contains($0) }, places.new, chance)
        if free.count < places.new { new += found.filter { others.contains($0) }.prefix(places.new - free.count) }
        // A mix that is mostly new opens with that; its cover is made of its first songs too.
        if try store.fill(mix: mix.id, with: mix.form.new >= 0.5 ? new + own : own + new) { await changed() }
    }

    private func heard(_ songs: [Int64]) throws -> Set<Int64> {
        let played = try store.played(since: .distantPast)
        return Set(try store.streams(songs.filter { $0 < 0 }.map { -$0 }).filter { played[SongWords.key($0.artist, $0.title)] != nil }.map(\.id))
    }

    /// Which of the songs found so far a mix has now: always some of the newest, the others by chance, and all of it in another order each time.
    static func turn(_ found: [Int64], _ places: Int, _ seed: UInt64) -> [Int64] {
        var chance = SameChance(seed)
        if found.count <= places { return found.shuffled(using: &chance) }
        let newest = min(places, Int((Double(places) * 0.3).rounded()))
        return (found.prefix(newest) + found.dropFirst(newest).shuffled(using: &chance).prefix(places - newest)).shuffled(using: &chance)
    }

    // MARK: The listener's own songs

    /// The listener's songs for a mix: those that are what it asks for, and of these the ones they play and finish, with some chance.
    private func pick(_ form: MixForm, for id: Int64, but others: Set<Int64>) async throws -> [Int64] {
        let places = form.places
        if places.own == 0, form.new >= 0.5 { return [] }
        let tags = try store.tags(), fits = Self.fits(form, try store.owned(streaming: await isOnline()).filter { !others.contains($0.id) }, tags)
        if fits.isEmpty { return [] }
        let at = now(), played = try store.played(since: at.addingTimeInterval(-180 * 86_400)), lately = try store.played(since: at.addingTimeInterval(-60 * 86_400))
        let skips = try store.skipped(since: at.addingTimeInterval(-14 * 86_400), early: false), plays = try store.played(since: at.addingTimeInterval(-14 * 86_400))
        let most = Double(played.values.map(\.plays).max() ?? 1), taste = Self.taste(played, tags, at)
        var chance = SameChance(UInt64(bitPattern: id) &* 1_000_003 ^ UInt64(today))
        func decay(_ latest: Double) -> Double { pow(0.5, max(0, at.timeIntervalSince1970 - latest) / (30 * 86_400)) }
        let ranked = MixPool.best(fits) { owned, fit -> Double in
            var rank = fit * 0.5 + Double.random(in: 0..<0.1, using: &chance)
            if let p = played[owned.key] { rank += 0.4 * log(1 + Double(p.plays)) / log(1 + most) * decay(p.latest) }
            if let t = tags[owned.key] { rank += 0.35 * Self.likeness(t.own + t.artist, taste) }
            rank += lately[owned.key] == nil ? 0.05 : 0.1
            // Skipped more often than not of late.
            let skipped = Double(skips[owned.key] ?? 0), met = skipped + Double(plays[owned.key]?.plays ?? 0)
            if met >= 3, skipped / met >= 0.4 { rank -= skipped / met >= 0.6 ? 0.6 : (skipped / met - 0.4) / 0.2 * 0.4 }
            return rank
        }.map(\.0)
        // Few new songs were asked for: where they are short, the listener's own fill the mix.
        let limit = form.new < 0.5 ? form.length : places.own
        return Self.apart(ranked, places.own).unique { $0.id }.map(\.id).filling(from: ranked.map(\.id), to: min(limit, ranked.count))
    }

    /// Never two of an artist after another, as long as there is somebody else.
    private static func apart(_ ranked: [Owned], _ places: Int) -> [Owned] {
        var left = ranked, out: [Owned] = []
        while out.count < places, !left.isEmpty {
            let last = out.last?.artist.lowercased()
            out.append(left.remove(at: left.firstIndex { $0.artist.lowercased() != last } ?? 0))
        }
        return out
    }

    /// The listener's songs that are what a mix asks for, and how well. Nothing is relaxed: a song nothing dates is in no mix of the 80s.
    static func fits(_ form: MixForm, _ owned: [Owned], _ tags: [String: LibraryStore.Tags]) -> [(Owned, Double)] {
        let words = form.words, genres = words.filter { !$0.isMood }, moods = words.filter(\.isMood), theirs = Set(form.seeds.map { SongWords.name($0.artist) })
        let decades = form.years.map { Set(MixFit.touched(by: $0)) }
        var seen = Set<String>()
        return owned.compactMap { song in
            // Two services' copies of a song are one.
            guard seen.insert(song.key).inserted else { return nil }
            let t = tags[song.key]
            if let decades, t.map({ ($0.own + $0.artist).contains { decades.contains($0.name) } }) != true { return nil }
            if words.isEmpty { return form.seeds.isEmpty ? (song, 0) : theirs.contains(SongWords.name(song.artist)) ? (song, 0.5) : nil }
            guard let t else { return nil }
            let read = MixFit.tags(own: t.own, artist: t.artist)
            let genre = genres.isEmpty ? 1 : form.isBlend ? genres.map { MixFit.fit(read, [$0]) }.max() ?? 0 : MixFit.fit(read, genres)
            let mood = moods.map { MixFit.carry(read, $0) }.max() ?? 0
            if genre <= 0 || (genres.isEmpty && mood <= 0) { return nil }
            return (song, moods.isEmpty ? genre : (genre + mood) / 2)
        }
    }

    /// What the listener's plays sound like, as one list of tags: what was played often and lately counts most.
    private static func taste(_ played: [String: LibraryStore.Played], _ tags: [String: LibraryStore.Tags], _ at: Date) -> [String: Double] {
        var sum: [String: Double] = [:]
        for (key, p) in played {
            guard let t = tags[key] else { continue }
            let weight = log(1 + Double(p.plays)) * pow(0.5, max(0, at.timeIntervalSince1970 - p.latest) / (30 * 86_400))
            for tag in t.own + t.artist { sum[tag.name, default: 0] += weight * tag.weight }
        }
        let size = sqrt(sum.values.reduce(0) { $0 + $1 * $1 })
        return size > 0 ? sum.mapValues { $0 / size } : [:]
    }

    private static func likeness(_ tags: [SongTag], _ taste: [String: Double]) -> Double {
        let size = sqrt(tags.reduce(0) { $0 + $1.weight * $1.weight })
        return size > 0 ? tags.reduce(0) { $0 + $1.weight * (taste[$1.name] ?? 0) } / size : 0
    }

    // MARK: Daily Discover

    /// The best known songs of artists like the ones the listener plays: those of the last two days first, then the month's, and for somebody who hasn't played anything yet, those they
    /// have most of.
    private func findLikeArtists() async throws -> [LibraryStore.Find] {
        let at = now()
        var seeds = try store.artistsPlayed(since: at.addingTimeInterval(-2 * 86_400), 8)
        if let user = await user() { seeds += (try? await lastFm.topArtists(of: user, in: .month, 8)) ?? [] }
        if seeds.count < 8 { seeds += try store.artistsPlayed(since: at.addingTimeInterval(-180 * 86_400), 8) }
        if seeds.isEmpty {
            var count: [String: (name: String, songs: Int)] = [:]
            for o in try store.owned(streaming: await isOnline()) where !o.artist.isEmpty { count[o.artist.lowercased(), default: (o.artist, 0)].songs += 1 }
            seeds = MixPool.best(count.values.sorted { $0.name < $1.name }) { Double($0.songs) }.prefix(8).map(\.name)
        }
        var found: [LibraryStore.Find] = [], reached = false, trouble: (any Error)?
        func ask<T>(_ read: () async throws -> [T]) async throws -> [T] {
            do {
                let answer = try await read()
                reached = true
                return answer
            } catch {
                try Task.checkCancellation()
                if (error as? LastFmProblem)?.isNothing == true { reached = true } else { trouble = error }
                return []
            }
        }
        for seed in seeds.unique(SongWords.name).prefix(8) {
            for like in try await ask({ try await lastFm.artists(like: seed, 5) }) {
                found += try await ask { try await lastFm.topSongs(of: like, 3) }.map { .init(artist: $0.artist, title: $0.title) }
            }
        }
        let have = Set(try store.owned(streaming: await isOnline()).map(\.key))
        if found.filter({ !have.contains(SongWords.key($0.artist, $0.title)) }).count < 20 {
            // Too few for a mix: the songs of what the listener's own sound like.
            for tag in try topTags() { found += try await ask { try await lastFm.topSongs(tagged: tag, 30) }.map { .init(artist: $0.artist, title: $0.title) } }
        }
        // Nobody answered: that isn't a mix of today.
        if !reached, let trouble { throw trouble }
        return found
    }

    private func topTags() throws -> [String] {
        let tags = try store.tags()
        var taste = Self.taste(try store.played(since: now().addingTimeInterval(-180 * 86_400)), tags, now())
        if taste.isEmpty { for t in tags.values { for tag in t.own + t.artist { taste[tag.name, default: 0] += 1 } } }
        return MixPool.best(taste.sorted { $0.key < $1.key }) { $0.value }.prefix(10).map(\.key)
    }

    // MARK: Covers and tags

    /// Last.fm names a song and nothing more: its cover and its length are asked for next.
    private func lookUpCovers() async throws { try await lookUp(store.findsWithoutCover(at: now()), changed) }

    /// The same for the songs in playlists that came without one. [shown] is told as they come in.
    public func coverPlaylists(_ shown: @escaping @Sendable () async -> Void) async {
        wantsCovers = true
        guard !isCovering else { return }
        isCovering = true
        defer { isCovering = false }
        while wantsCovers {
            wantsCovers = false
            guard await isOnline() else { return }
            do { try await lookUp(store.playlistSongsWithoutCover(at: now()), shown) } catch { Journal.shared.note("mixes", "covers couldn't be looked up: \(Journal.words(error))") }
        }
    }

    private func lookUp(_ songs: [(id: Int64, artist: String, title: String)], _ changed: @Sendable () async -> Void) async throws {
        var misses = 0, isNew = 0
        for song in songs {
            do {
                let about = try await lastFm.about(LastFm.Song(song.artist, song.title), .now)
                try store.setAbout(song.id, art: about.art, durationMs: about.durationMs, at: now())
                (misses, isNew) = (0, isNew + (about.art == nil ? 0 : 1))
                if isNew == 8 { isNew = 0; await changed() }
            } catch let problem as LastFmProblem where problem.isNothing { try store.setAbout(song.id, art: nil, durationMs: nil, at: now()) } catch {
                try Task.checkCancellation()
                misses += 1
                if misses == 5 { break }
            }
        }
        if isNew > 0 { await changed() }
    }

    /// Asks what the listener's own songs are called, a part of the library each time: that is what "Mostly yours" picks by.
    func tagSongs(_ limit: Int = 200) async {
        guard let tagged = try? store.tagged(), let owned = try? store.owned(streaming: await isOnline()) else { return }
        var misses = 0
        for song in owned.unique(\.key).filter({ !tagged.contains($0.key) && !SongWords.isBlank($0.key) }).prefix(limit) {
            let words = song.key.components(separatedBy: "|"), title = words.dropFirst().joined(separator: "|")
            do {
                var tags = try await nothing { try await self.lastFm.tags(of: LastFm.Song(song.artist, title), .patient) }, areArtists = false
                if tags.isEmpty { (tags, areArtists) = (try await nothing { try await self.lastFm.tags(ofArtist: song.artist, .patient) }, true) }
                try store.setTags(tags, areArtists: areArtists, of: song.key)
                misses = 0
            } catch {
                misses += 1
                if misses == 5 || Task.isCancelled { return }
            }
        }
    }

    /// An empty answer where Last.fm has nothing.
    private func nothing<T: Sendable>(_ read: @Sendable () async throws -> [T]) async throws -> [T] {
        do { return try await read() } catch let problem as LastFmProblem where problem.isNothing { return [] }
    }

    // MARK: For the mix builder

    /// The listener's songs that are what a mix asks for, best first: `Track` ids. And how two genres come together: in songs that are both, or in turns.
    public struct Fit: Equatable, Sendable {
        public enum Way: Sendable { case plain, both, turns }
        public let songs: [Int64]
        public let way: Way
    }

    /// Two genres are wanted in one song when the listener has at least eight of those. Nobody is asked.
    public func fit(_ form: MixForm) async throws -> Fit {
        guard form.genres.count == 2 else { return Fit(songs: try await fits(form), way: .plain) }
        var form = form
        form.isBlend = false
        let both = try await fits(form)
        if both.count >= 8 { return Fit(songs: both, way: .both) }
        form.isBlend = true
        return Fit(songs: try await fits(form), way: .turns)
    }

    func fits(_ form: MixForm) async throws -> [Int64] {
        MixPool.best(Self.fits(form, try store.owned(streaming: await isOnline()), try store.tags())) { $0.1 }.map(\.0.id)
    }

    /// What the listener has of each genre on the menu, of each feeling and of each decade: `Track` ids. What they have nothing of is left out.
    public struct Shelves: Sendable {
        public var genres: [String: [Int64]] = [:]
        public var moods: [Mood: [Int64]] = [:]
        public var decades: [Int: [Int64]] = [:]
    }

    public func shelves() async throws -> Shelves {
        let owned = try store.owned(streaming: await isOnline()).unique(\.key), tags = try store.tags()
        let genres = GenreNames.menu.flatMap(\.genres).map { ($0, Word(says: [$0])) }, moods = Mood.allCases.map { ($0, Word(says: $0.tags, isMood: true)) }
        let decades = stride(from: 1960, through: 2020, by: 10).map { ($0, MixFit.touched(by: $0...$0 + 9)[0]) }
        var out = Shelves()
        for song in owned {
            guard let t = tags[song.key] else { continue }
            let read = MixFit.tags(own: t.own, artist: t.artist)
            for (name, word) in genres where MixFit.carry(read, word) > 0 { out.genres[name, default: []].append(song.id) }
            for (mood, word) in moods where MixFit.carry(read, word) > 0 { out.moods[mood, default: []].append(song.id) }
            for (start, name) in decades where (t.own + t.artist).contains(where: { $0.name == name }) { out.decades[start, default: []].append(song.id) }
        }
        return out
    }
}

private extension Array where Element: Hashable {
    /// Itself, and then as many of [others] as it takes to be [count] long.
    func filling(from others: [Element], to count: Int) -> [Element] {
        guard self.count < count else { return self }
        let mine = Set(self)
        return self + others.filter { !mine.contains($0) }.prefix(count - self.count)
    }
}
