import Foundation

/// What a station starts from: songs, artists, or the songs of a playlist.
public struct RadioSeed: Equatable, Sendable {
    public struct Song: Equatable, Sendable {
        public var title, artist: String
        /// Its video on YouTube, when that is known.
        public var video: String?
        public init(_ title: String, by artist: String, video: String? = nil) { self.title = title; self.artist = artist; self.video = video }
    }

    public var songs: [Song], artists: [String]
    public init(songs: [Song] = [], artists: [String] = []) { self.songs = songs; self.artists = artists }
    public var isEmpty: Bool { songs.isEmpty && artists.isEmpty }

    /// The songs of a playlist that a station goes by, the same ones for the same [words] (Android's PlaylistSeeds): those the listener likes or plays most, the latest additions, and
    /// then some of every part of what is left.
    public static func cut(_ tracks: [Track], for words: String, _ most: Int = 25) -> [Track] {
        let all = tracks.filter { !$0.title.isEmpty && !$0.artist.isEmpty }.unique { SongWords.key($0.artist, $0.title) }
        if all.count <= most { return all }
        var chance = SameChance(words), picked = Array(MixPool.best(all.filter { $0.isLiked || $0.playCount > 0 }) { ($0.isLiked ? 1e9 : 0) + Double($0.playCount) }.prefix(most * 2 / 5))
        func rest() -> [Track] { all.filter { t in !picked.contains { $0.id == t.id } } }
        picked += MixPool.best(rest()) { $0.addedAt.timeIntervalSince1970 }.prefix(most * 8 / 25)
        let left = rest(), step = Double(left.count) / Double(most - picked.count)
        for n in 0..<(most - picked.count) {
            let from = Int(Double(n) * step), to = min(max(Int(Double(n + 1) * step), from + 1), left.count)
            picked.append(left[Int.random(in: from..<to, using: &chance)])
        }
        return picked
    }

    /// One name for the same start, in whatever order it was put together.
    var words: String { (artists + songs.map { "\($0.artist)\u{2}\($0.title)" }).map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.sorted().joined(separator: "\u{1}") }
}

/// Stash's own radio (Android's StashRadioEngine): songs of artists near what it starts from, past the best known ones, and none the listener heard in the last two weeks. The same
/// start opens the same way all day, and another way tomorrow. An artist who is skipped early comes later, and one skipped twice not again.
public actor Radio {
    /// What a station opens with, for the page it is started on.
    public struct Preview: Equatable, Sendable {
        public struct Song: Equatable, Sendable {
            public let track: RemoteTrack
            /// Which of the artists it starts from its artist is like.
            public let near: [String]
        }
        /// The artists it draws on most.
        public let leans: [String]
        /// Its first songs after the start's own.
        public let firstUp: [Song]
    }

    private let lastFm: LastFm
    private let youTube: YouTubeSound
    private let families: ArtistFamilies
    private let store: LibraryStore
    private let now: @Sendable () -> Date
    private let zone: TimeZone
    private var stations: [Int: Station] = [:]
    private var count = 0
    /// The station that was last shown, kept for its start.
    private var shown: (seed: RadioSeed, reach: RadioReach, day: Int, at: Date, made: Task<Made, any Error>)?
    /// What YouTube's radio played after a video today: it answers differently each time, and a station opens the same all day.
    private var after: [String: (day: Int, songs: [RemoteTrack])] = [:]

    private struct Made: Sendable { let station: Int, first: [RemoteTrack] }

    static let batch = 12

    public init(path: String, lastFm: LastFm, youTube: YouTubeSound, musicBrainz: MusicBrainz, now: @escaping @Sendable () -> Date = { Date() }, zone: TimeZone = .current) throws {
        store = try LibraryStore(path: path)
        self.lastFm = lastFm; self.youTube = youTube; self.now = now; self.zone = zone
        families = ArtistFamilies(musicBrainz)
    }

    /// With what the app has: the library at [path], and what Last.fm said kept next to it.
    public init(path: String, keys: LastFmKeys, send: @escaping Send, youTube: @escaping Send) throws {
        try self.init(path: path, lastFm: LastFm(keys, path: URL(fileURLWithPath: path).deletingLastPathComponent().appendingPathComponent("lastfm.db").path, send: send),
                      youTube: YouTubeSound(send: youTube), musicBrainz: MusicBrainz(send: send))
    }

    private var today: Int { Int(((now().timeIntervalSince1970 + Double(zone.secondsFromGMT(for: now()))) / 86_400).rounded(.down)) }

    // MARK: Starting

    /// What a station from here would open with. The one that is shown is the one that starts.
    public func preview(_ seed: RadioSeed, _ reach: RadioReach) async throws -> Preview {
        let made = try await made(seed, reach).value
        guard let station = stations[made.station] else { return Preview(leans: [], firstUp: []) }
        return Preview(leans: station.ranked.prefix(4).map(\.name), firstUp: made.first.filter { !station.own.contains($0.id) }.prefix(3).map { track in
            let key = SongWords.name(track.artists.first ?? "")
            return Preview.Song(track: track, near: station.ranked.first { $0.key == key }?.near ?? [])
        })
    }

    /// Starts a station: its number, for `more`, and its first songs. None means nothing is like it, as far as anybody knows.
    public func start(_ seed: RadioSeed, _ reach: RadioReach) async throws -> (station: Int, songs: [RemoteTrack]) {
        let made = made(seed, reach)
        shown = nil
        let ready = try await made.value
        // Two can be started at once: the listener's own, while one was looked for to follow the queue. Neither may throw the other out.
        stations = stations.filter { $0.key == ready.station || $0.key > count - 3 }
        return (ready.station, ready.first)
    }

    /// The next songs of a station; none once it is over.
    public func more(of station: Int) async -> [RemoteTrack] {
        guard let station = stations[station] else { return [] }
        return await next(Self.batch, of: station)
    }

    private func made(_ seed: RadioSeed, _ reach: RadioReach) -> Task<Made, any Error> {
        if let shown, shown.seed == seed, shown.reach == reach, shown.day == today, now().timeIntervalSince(shown.at) < 600 { return shown.made }
        shown?.made.cancel()
        let made = Task { try await self.build(seed, reach) }
        shown = (seed, reach, today, now(), made)
        return made
    }

    private func build(_ seed: RadioSeed, _ reach: RadioReach) async throws -> Made {
        var chance = SameChance(seed.words + "@\(today)")
        let station = Station(seed, reach, at: now(), chance: chance.next())
        try await prepare(station)
        let first = await next(Self.batch, of: station)
        try Task.checkCancellation()
        count += 1
        stations[count] = station
        return Made(station: count, first: first)
    }

    // MARK: A station

    /// A song found near the start; [video] is set when YouTube named it itself.
    private struct Near: Sendable { let artist, title: String, match: Double, track: RemoteTrack? }
    private struct Pick { let artist, title: String, track: RemoteTrack?, isOwn: Bool }

    private final class Station {
        let seed: RadioSeed, reach: RadioReach, startedAt: Date, chance: UInt64
        /// The artists it starts from, and how much each counts: a song of theirs one, their own name two.
        let weights: [(name: String, weight: Double)]
        var family: [ArtistFamily] = []
        var starts: [StationPlan.Start] = []
        var ranked: [StationPlan.Artist] = []
        var widened = 0, round = 1
        /// By an artist's key: their songs that were found near the start, their best known ones, how many of those were drawn, and how many are in the station.
        var near: [String: [Near]] = [:], top: [String: [LastFm.Song]] = [:], drawn: [String: Int] = [:], uses: [String: Int] = [:]
        var dropped = Set<String>()
        /// The words of songs that were heard lately, with when, of those that aren't wanted, and of those already given.
        var heard: [String: Double] = [:], banned = Set<String>(), given = Set<String>()
        /// The videos that were given, and those of them that are the start's own.
        var videos = Set<String>(), own = Set<String>()
        var recent: [String] = [], recentFamilies: [ArtistFamily] = []
        var waiting: [Pick] = [], turn = 0, place = 0

        init(_ seed: RadioSeed, _ reach: RadioReach, at date: Date, chance: UInt64) {
            self.seed = seed; self.reach = reach; startedAt = date; self.chance = chance
            var all: [(name: String, weight: Double)] = []
            for (name, weight) in seed.songs.map({ (Radio.first($0.artist), 1.0) }) + seed.artists.map({ ($0, 2.0) }) {
                if let n = all.firstIndex(where: { $0.name == name }) { all[n].weight += weight } else { all.append((name, weight)) }
            }
            weights = Array(MixPool.best(all) { $0.weight }.prefix(8))
        }

        func isUsable(_ artist: String, _ title: String) -> Bool {
            let words = SongWords.key(artist, title)
            return !SongWords.isBlank(words) && !given.contains(words) && !banned.contains(words) && heard[words] == nil
        }
        func rank() {
            ranked = StationPlan.rank(starts, reach: reach, seed: chance, widened: widened, isOut: dropped.contains) { name in family.contains { $0.has(name) } }
        }
    }

    /// The first name of a credit, which is whose radio it is.
    static func first(_ credit: String) -> String {
        let name = credit.replacing(#"(?i)\s*(?:,|;|\s(?:feat\.?|ft\.?|featuring)\s).*$"#, "").trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? credit : name
    }

    private func prepare(_ station: Station) async throws {
        let at = now(), names = station.weights.map(\.name), songs = station.seed.songs.prefix(5)
        station.heard = try store.played(since: at.addingTimeInterval(-14 * 86_400)).mapValues(\.latest)
        for words in try store.skipped(since: at.addingTimeInterval(-14 * 86_400), early: false).keys where station.heard[words] == nil { station.heard[words] = at.timeIntervalSince1970 }
        station.banned = Set(try store.skipped(since: at.addingTimeInterval(-90 * 86_400), early: true).filter { $0.value >= 3 }.keys).union(try store.blocked().map(\.id))

        // All at once: who is like the artists, which songs are like the songs, and which names are the same people.
        async let family = families(of: names)
        async let like = withTaskGroup(of: (Int, [StationPlan.Like], [Near]).self) { group in
            for (n, name) in names.enumerated() { group.addTask { await self.like(name, n) } }
            return await group.reduce(into: [Int: ([StationPlan.Like], [Near])]()) { $0[$1.0] = ($1.1, $1.2) }
        }
        async let close = withTaskGroup(of: (Int, [Near]).self) { group in
            for (n, song) in songs.enumerated() { group.addTask { (n, await self.near(song)) } }
            return await group.reduce(into: [Int: [Near]]()) { $0[$1.0] = $1.1 }
        }
        let (artists, theirs) = await (like, close)
        try Task.checkCancellation()
        for (n, start) in station.weights.enumerated() {
            guard let (like, songs) = artists[n] else { continue }
            station.starts.append(.init(name: start.name, weight: start.weight, like: like))
            for song in songs { station.near[SongWords.name(song.artist), default: []].append(song) }
        }
        for (n, song) in songs.enumerated() {
            let near = theirs[n] ?? []
            for song in near { station.near[SongWords.name(song.artist), default: []].append(song) }
            station.starts.append(.init(name: Self.first(song.artist), weight: 1, like: near.unique { SongWords.name($0.artist) }.map { .init(name: $0.artist, match: $0.match) }))
        }
        station.family = await family
        station.rank()

        // The first artists' songs, also at once: one by one, the first batch would wait for each.
        let first = station.ranked.prefix(14).map(\.name), reach = station.reach
        for (key, top) in await withTaskGroup(of: (String, [LastFm.Song]?).self, returning: [(String, [LastFm.Song]?)].self, body: { group in
            for name in first { group.addTask { (SongWords.name(name), try? await self.lastFm.topSongs(of: name, reach.songs)) } }
            return await group.reduce(into: []) { $0.append($1) }
        }) { if let top { station.top[key] = top } }

        // The start's own songs: the first always plays; a playlist's others come in today's order, without what was heard lately.
        if let first = station.seed.songs.first {
            var chance = SameChance(station.chance)
            let others = station.seed.songs.dropFirst().filter { station.isUsable($0.artist, $0.title) }.shuffled(using: &chance)
            station.waiting = ([first] + others).map { Pick(artist: $0.artist, title: $0.title, track: Self.track($0), isOwn: true) }
        }
    }

    private static func track(_ song: RadioSeed.Song) -> RemoteTrack? { song.video.map { RemoteTrack(id: $0, title: song.title, artists: [song.artist]) } }

    /// Whom MusicBrainz knows the artists to be too. It takes one question a second, so a station waits only a moment; what comes later serves its next songs.
    private func families(of names: [String]) async -> [ArtistFamily] {
        await withTaskGroup(of: (Int, ArtistFamily).self) { group in
            for (n, name) in names.enumerated() { group.addTask { (n, await self.families.of(name, within: 3)) } }
            return await group.reduce(into: [Int: ArtistFamily]()) { $0[$1.0] = $1.1 }
        }.sorted { $0.key < $1.key }.map(\.value)
    }

    /// Who is like an artist. One Last.fm hardly knows (a small artist, or the name of a channel on YouTube) still gets a station: from what YouTube's radio plays after their songs,
    /// and then from who is known for the same words.
    private func like(_ name: String, _ n: Int) async -> (Int, [StationPlan.Like], [Near]) {
        var like = ((try? await lastFm.near(name, 100)) ?? []).map { StationPlan.Like(name: $0.name, match: $0.match) }, songs: [Near] = []
        var known = Set(like.map { SongWords.name($0.name) } + [SongWords.name(name)])
        func add(_ name: String, _ match: Double) { if known.insert(SongWords.name(name)).inserted { like.append(.init(name: name, match: match)) } }
        if like.count < 10 {
            let own = await ownSongs(of: name)
            songs = own.map { Near(artist: name, title: $0.title, match: 1, track: $0) }
            for song in await played(after: own.prefix(2).map(\.id)) {
                add(song.artist, song.match)
                songs.append(song)
            }
        }
        if like.count < 10 {
            let words = MixPool.best((try? await lastFm.tags(ofArtist: name)) ?? []) { $0.weight }.prefix(2).map(\.name)
            var lists: [[String]] = []
            for word in words { lists.append((try? await lastFm.topArtists(tagged: word, 60)) ?? []) }
            // The words in turn, so that one doesn't fill the station before the other is heard.
            for row in 0..<(lists.map(\.count).max() ?? 0) { for list in lists where row < list.count { add(list[row], 0.25) } }
        }
        return (n, like, songs)
    }

    /// A few songs of an artist on YouTube. A result under another name isn't used: a search for a small artist brings strangers.
    private func ownSongs(of artist: String) async -> [RemoteTrack] {
        let key = SongWords.name(artist)
        return Array(((try? await youTube.search(artist))?.songs ?? []).filter { $0.artists.contains { SongWords.name($0) == key } }.prefix(6))
    }

    /// The songs that are like a song. Where Last.fm has few, YouTube's radio is asked too.
    private func near(_ song: RadioSeed.Song) async -> [Near] {
        let artist = Self.first(song.artist)
        let near = ((try? await lastFm.songs(like: LastFm.Song(artist, song.title), 100)) ?? []).map { Near(artist: $0.artist, title: $0.title, match: $0.match, track: nil) }
        if near.count >= 10 { return near }
        var video = song.video
        if video == nil { video = (try? await youTube.song(artist, song.title))?.id }
        return near + (await played(after: video.map { [$0] } ?? []))
    }

    /// What YouTube's radio plays after each of these videos, the stations taken in turn. The nearer the start of one, the nearer the song.
    private func played(after videos: [String]) async -> [Near] {
        var lists: [[RemoteTrack]] = []
        for video in videos {
            if let kept = after[video], kept.day == today { lists.append(kept.songs); continue }
            let songs = (try? await youTube.radio(after: video)) ?? []
            if !songs.isEmpty {
                after = after.filter { $0.value.day == today }
                after[video] = (today, songs)
            }
            lists.append(songs)
        }
        var out: [Near] = []
        for row in 0..<(lists.map(\.count).max() ?? 0) {
            for list in lists where row < list.count {
                out.append(Near(artist: Self.first(list[row].artists.first ?? ""), title: list[row].title, match: max(0.3, 0.9 - Double(row) * 0.015), track: list[row]))
            }
        }
        return out.unique { $0.track?.id }
    }

    // MARK: Its songs

    private func next(_ size: Int, of station: Station) async -> [RemoteTrack] {
        if station.place > 0 {
            learn(station)
            let family = await families(known: station.weights.map(\.name))
            if family != station.family { station.family = family; station.rank() }
        }
        var out: [RemoteTrack] = []
        for _ in 0..<3 where out.count < size {
            // The places left are planned as if every song will be found, and all are looked up at once: one by one, twelve songs wait for twelve searches.
            var picks: [Pick] = []
            while out.count + picks.count < size {
                let isOwn = StationPlan.isStartsTurn(station.place + picks.count)
                var pick = isOwn ? await ownPick(station) : await likePick(station)
                if pick == nil { pick = isOwn ? await likePick(station) : await ownPick(station) }
                guard let pick else { break }
                picks.append(pick)
                await note(pick, station)
            }
            if picks.isEmpty || Task.isCancelled { break }
            for (pick, track) in zip(picks, await found(picks)) {
                // Two titles can be one video.
                guard let track, out.count < size, station.videos.insert(track.id).inserted else { continue }
                if pick.isOwn { station.own.insert(track.id) }
                out.append(track)
                station.place += 1
            }
        }
        return out
    }

    private func found(_ picks: [Pick]) async -> [RemoteTrack?] {
        let wanted = picks.map { (artist: Self.first($0.artist), title: $0.title, track: $0.track) }
        var out = [RemoteTrack?](repeating: nil, count: picks.count)
        // Five at a time.
        for start in stride(from: 0, to: wanted.count, by: 5) {
            await withTaskGroup(of: (Int, RemoteTrack?).self) { group in
                for n in start..<min(start + 5, wanted.count) {
                    let song = wanted[n]
                    group.addTask {
                        if let track = song.track, track.artURL != nil { return (n, track) }
                        return (n, (try? await self.youTube.song(song.artist, song.title)) ?? song.track)
                    }
                }
                for await (n, track) in group { out[n] = track }
            }
        }
        return out
    }

    /// Counts a pick as played, for what comes after it: no song twice, and an artist and their family only now and then.
    private func note(_ pick: Pick, _ station: Station) async {
        station.given.insert(SongWords.key(pick.artist, pick.title))
        station.recent = Array((station.recent + [SongWords.name(pick.artist)]).suffix(StationPlan.artistGap))
        station.recentFamilies = Array((station.recentFamilies + (await families(known: [pick.artist]))).suffix(StationPlan.familyGap))
    }

    private func families(known names: [String]) async -> [ArtistFamily] {
        var out: [ArtistFamily] = []
        for name in names { out.append(await families.known(name)) }
        return out
    }

    /// A song of what it started from.
    private func ownPick(_ station: Station) async -> Pick? {
        if !station.waiting.isEmpty { return station.waiting.removeFirst() }
        for _ in station.weights {
            let name = station.weights[station.turn % station.weights.count].name
            station.turn += 1
            if let song = await song(of: name, station).pick { return Pick(artist: song.artist, title: song.title, track: song.track, isOwn: true) }
        }
        // Nothing new is left of them: the song heard longest ago rather than none.
        return station.seed.songs.filter { !station.given.contains(SongWords.key($0.artist, $0.title)) }
            .min { station.heard[SongWords.key($0.artist, $0.title)] ?? 0 < station.heard[SongWords.key($1.artist, $1.title)] ?? 0 }
            .map { Pick(artist: $0.artist, title: $0.title, track: Self.track($0), isOwn: true) }
    }

    /// A song of the next artist whose turn it is.
    private func likePick(_ station: Station) async -> Pick? {
        while !Task.isCancelled {
            for artist in station.ranked where !station.dropped.contains(artist.key) && station.uses[artist.key, default: 0] < station.round && !station.recent.contains(artist.key) {
                if station.recentFamilies.contains(where: { $0.has(artist.name) }) { continue }
                let song = await song(of: artist.name, station)
                if let pick = song.pick {
                    station.uses[artist.key, default: 0] += 1
                    return pick
                }
                // No answer: their turn waits a round. No song left: they are done.
                if song.isUnanswered { station.uses[artist.key] = station.round } else { station.dropped.insert(artist.key) }
            }
            if station.round < 3 { station.round += 1 } else if station.widened < 60 {
                station.widened += 15
                station.round = 1
                station.rank()
            } else { return nil }
        }
        return nil
    }

    /// One of an artist's songs: one that was found near the start, or else one of their best known, drawn with dice of its own, so that a lookup that fails changes no other song.
    private func song(of artist: String, _ station: Station) async -> (pick: Pick?, isUnanswered: Bool) {
        let key = SongWords.name(artist)
        if let near = station.near[key]?.first(where: { station.isUsable(artist, $0.title) }) { return (Pick(artist: artist, title: near.title, track: near.track, isOwn: false), false) }
        if station.top[key] == nil {
            for _ in 0..<2 where station.top[key] == nil {
                do { station.top[key] = try await lastFm.topSongs(of: artist, station.reach.songs) } catch let problem as LastFmProblem where problem.isNothing { station.top[key] = [] } catch {}
            }
        }
        guard let all = station.top[key] else { return (nil, true) }
        let top = all.prefix(station.reach.songs).filter { station.isUsable(artist, $0.title) }, drawn = station.drawn[key, default: 0]
        station.drawn[key] = drawn + 1
        let place = StationPlan.pick(top.indices.map(station.reach.weight(song:)), SameChance.of("\(key)\u{1}\(drawn)", station.chance))
        return (place.map { Pick(artist: artist, title: top[$0].title, track: nil, isOwn: false) }, false)
    }

    /// Goes by what was skipped within half a minute since the station started: once, and the artist waits a round; twice, and they are out.
    private func learn(_ station: Station) {
        guard let skipped = try? store.artistsSkipped(since: station.startedAt) else { return }
        for (key, times) in skipped {
            if times >= 2 { station.dropped.insert(key) } else { station.uses[key] = max(station.uses[key] ?? 0, station.round) }
        }
        station.rank()
    }
}

/// Which names are the same people, as MusicBrainz has it: an artist's other names, their bands, and what else those people make. Kept while Stash is open.
actor ArtistFamilies {
    private let musicBrainz: MusicBrainz
    private var found: [String: ArtistFamily] = [:]
    private var asking = Set<String>()

    init(_ musicBrainz: MusicBrainz) { self.musicBrainz = musicBrainz }

    /// What is known now; what the name alone tells, when nothing is.
    func known(_ name: String) -> ArtistFamily { found[SongWords.name(name)] ?? ArtistFamily(name) }

    /// Asks, and waits so many seconds at most. An answer that comes later is kept all the same.
    func of(_ name: String, within seconds: Double) async -> ArtistFamily {
        let key = SongWords.name(name)
        if found[key] == nil {
            if asking.insert(key).inserted { Task { await self.ask(name) } }
            let end = Date().addingTimeInterval(seconds)
            while asking.contains(key), Date() < end, !Task.isCancelled { try? await Task.sleep(nanoseconds: 20_000_000) }
        }
        return known(name)
    }

    private func ask(_ name: String) async {
        let key = SongWords.name(name)
        if let names = try? await musicBrainz.family(of: name) { found[key] = ArtistFamily(name, with: names) }
        asking.remove(key)
    }
}

extension LibraryStore {
    /// Whose songs were left within their first half minute since [date], and how often, by the artist's key.
    func artistsSkipped(since date: Date) throws -> [String: Int] {
        var all: [String: Int] = [:]
        for artist in try db.query("""
            SELECT COALESCE(t.artist, s.artists) FROM skips k LEFT JOIN tracks t ON t.id = k.track_id LEFT JOIN songs s ON s.id = k.song_id WHERE k.at >= ? AND k.position_ms <= 30000
            """, [.real(date.timeIntervalSince1970)], { $0.text(0) ?? "" }) {
            all[SongWords.name(artist.components(separatedBy: Self.artistMark).first ?? ""), default: 0] += 1
        }
        return all
    }
}
