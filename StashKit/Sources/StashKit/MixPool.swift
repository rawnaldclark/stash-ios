import Foundation

/// The new songs of a mix (Android's MixPool): found on Last.fm, kept only when the song's own tags carry every pick, and for a mix with years only
/// when MusicBrainz says it first came out in them. Where songs are looked for is generous and what is kept is strict, so a mix that few songs fit
/// is short, and never filled up with songs that don't.
actor MixPool {
    struct Song: Equatable, Sendable {
        var artist, title: String
        /// How well its tags are what was asked for.
        var fit: Double
        var year: Int?
        /// Read by its own tags. One that nobody tagged is read by its artist's, and comes after those.
        var isOwn = true
        var plays = 0
        var mood = 0.0
        /// How much it is played beside the songs the mix should sound like.
        var near = 0.0
        var key: String { SongWords.key(artist, title) }
    }

    struct Built: Equatable, Sendable {
        var songs: [Song] = []
        /// How many songs were read to find them.
        var looked = 0
    }

    private let lastFm: LastFm
    private let musicBrainz: MusicBrainz
    private let now: @Sendable () -> Date
    /// When songs first came out, by key; 0 where MusicBrainz doesn't know.
    private var years: [String: Int] = [:]
    private var eras: [String: [String]] = [:]

    init(lastFm: LastFm, musicBrainz: MusicBrainz, now: @escaping @Sendable () -> Date = { Date() }) { self.lastFm = lastFm; self.musicBrainz = musicBrainz; self.now = now }

    private struct Candidate: Sendable {
        let song: LastFm.Song
        var key: String { SongWords.key(song.artist, song.title) }
    }

    /// Songs to look at, each once, in the order they came.
    private struct Candidates {
        private(set) var all: [Candidate] = []
        private var known = Set<String>()
        mutating func add(_ songs: [LastFm.Song]) { for s in songs where known.insert(SongWords.key(s.artist, s.title)).inserted { all.append(Candidate(song: s)) } }
    }

    // MARK: What everything is asked through

    /// An answer; empty when Last.fm has nothing there, and nil when it couldn't be asked, which isn't the same.
    private func ask<T: Sendable>(_ read: @Sendable (LastFm) async throws -> [T]) async throws -> [T]? {
        do { return try await read(lastFm) } catch let problem as LastFmProblem where problem.isNothing { return [] } catch LastFmProblem.said { return [] } catch {
            try Task.checkCancellation()
            return nil
        }
    }

    /// [work] for each, a few at a time, in the same order.
    private func each<A: Sendable, B: Sendable>(_ items: [A], _ atOnce: Int, _ work: @escaping @Sendable (A) async throws -> B) async throws -> [B] {
        try await withThrowingTaskGroup(of: (Int, B).self) { group in
            var out = [B?](repeating: nil, count: items.count), next = 0
            func start() { if next < items.count { let n = next, item = items[n]; group.addTask { (n, try await work(item)) }; next += 1 } }
            for _ in 0..<atOnce { start() }
            while let (n, made) = try await group.next() { out[n] = made; start() }
            return out.compactMap { $0 }
        }
    }

    private func dayChance(_ form: MixForm) -> UInt64 {
        var chance = SameChance("\(form.key)@\(Int((now().timeIntervalSince1970 + Double(TimeZone.current.secondsFromGMT(for: now()))) / 86_400))")
        return chance.next()
    }

    /// Two genres that take turns are two mixes.
    private func blended(_ form: MixForm, _ make: (MixForm) async throws -> Built) async throws -> Built {
        guard form.isBlend, form.genres.count > 1 else { return try await make(form) }
        var parts: [Built] = [], seen = Set<String>()
        for genre in form.genres { parts.append(try await make(form.only(genre))) }
        return Built(songs: MixFit.turns(parts.map(\.songs)).filter { seen.insert($0.key).inserted }, looked: parts.reduce(0) { $0 + $1.looked })
    }

    /// The songs played beside the ones the mix should sound like, the nearest to most of them first.
    private func beside(_ seeds: [MixForm.Seed], _ pace: LastFm.Pace) async throws -> (near: [String: Double], songs: [LastFm.Song]) {
        guard !seeds.isEmpty else { return ([:], []) }
        let theirs = Set(seeds.map { SongWords.key($0.artist, $0.title) })
        let lists = try await each(seeds, 3) { [self] seed in try await ask { try await $0.songs(like: LastFm.Song(seed.artist, seed.title), 100, pace) } ?? [] }
        var near: [String: Double] = [:], songs = Candidates()
        for s in lists.joined() where !theirs.contains(SongWords.key(s.artist, s.title)) { near[SongWords.key(s.artist, s.title), default: 0] += s.match / Double(seeds.count) }
        songs.add(lists.joined().filter { near[SongWords.key($0.artist, $0.title)] != nil })
        return (near, Self.best(songs.all) { near[$0.key] ?? 0 }.map(\.song))
    }

    // MARK: The first songs

    /// A mix's first songs, in seconds: what somebody who has just made it waits for. `build` reads hundreds of artists before its first song; this reads
    /// only the songs Last.fm lists under each pick, and stops as soon as [want] fit. The same rule says who is in.
    /// [early]: for a mix with years, only the few songs likeliest to be of them, so that it answers at once.
    func quick(_ form: MixForm, want: Int = 45, early: Bool = false) async throws -> Built {
        try await blended(form) { try await self.quickOne($0, form.isBlend && form.genres.count > 1 ? want / form.genres.count + 1 : want, early) }
    }

    /// `quick`'s songs a few at a time: at once for a mix without years, and with years as MusicBrainz confirms each song first came out in them.
    /// Tags alone put a song of 1975 in the 80s too often.
    func firstFew(_ form: MixForm, _ hand: (Built) async throws -> Void) async throws {
        guard let span = form.years else {
            let first = try await quick(form)
            return first.songs.isEmpty ? () : try await hand(first)
        }
        var asked = Set<String>()
        for early in [true, false] {
            let songs = try await quick(form, early: early).songs.filter { !asked.contains($0.key) }
            var order: [String] = [], byArtist: [String: [Song]] = [:]
            for s in songs {
                let artist = SongWords.name(s.artist)
                if byArtist[artist] == nil { order.append(artist) }
                byArtist[artist, default: []].append(s)
            }
            let turns = Array(MixFit.turns(order.map { byArtist[$0]! }).prefix(64))
            for start in stride(from: 0, to: turns.count, by: 8) {
                let group = Array(turns[start..<min(start + 8, turns.count)])
                asked.formUnion(group.map(\.key))
                let found = try await firstYears(group, span)
                let sure = group.compactMap { s in found[s.key].map { year in var s = s; s.year = year; return s } }
                if !sure.isEmpty { try await hand(Built(songs: sure, looked: group.count)) }
            }
        }
    }

    private func quickOne(_ form: MixForm, _ want: Int, _ early: Bool) async throws -> Built {
        let words = form.words, genres = words.filter { !$0.isMood }, gates = genres.isEmpty ? words : genres, ranks = genres.isEmpty ? [] : words.filter(\.isMood)
        if words.isEmpty && form.seeds.isEmpty { return Built() }
        // There is no list of the years' songs to begin with: that is left to the full build.
        if form.years != nil && genres.isEmpty { return Built() }
        var songs = Candidates(), filed = Set<String>()
        let (near, beside) = try await beside(form.seeds, .now)
        songs.add(beside)

        // Each pick's list, a few pages deep: a genre's first hundred songs are often a handful of artists.
        let tags = gates.flatMap(\.says).unique { $0 }
        let pages = try await each(tags.flatMap { t in (1...3).map { (t, $0) } }, 6) { [self] (tag, page) in try await ask { try await $0.topSongs(tagged: tag, 100, page: page) } ?? [] }
        let lists = tags.indices.map { i in Array(pages[i * 3..<i * 3 + 3].joined()) }
        // A song on more of the lists is likelier to be every pick at once. Then in the lists' order, an artist's third song after everybody's first two.
        var times: [String: Int] = [:], nth: [String: Int] = [:]
        for list in lists { for key in Set(list.map { SongWords.key($0.artist, $0.title) }) { times[key, default: 0] += 1 } }
        let listed = MixFit.turns(lists).unique { SongWords.key($0.artist, $0.title) }.enumerated().map { place, song -> (rank: (Int, Int, Int), song: LastFm.Song) in
            nth[SongWords.name(song.artist), default: 0] += 1
            return ((-times[SongWords.key(song.artist, song.title), default: 0], nth[SongWords.name(song.artist)]! > 2 ? 1 : 0, place), song)
        }.sorted { $0.rank < $1.rank }.map(\.song)
        if let span = form.years {
            // MusicBrainz confirms about a song a second, so the likeliest go first: those also listed under the decade, those by an artist listed there, and
            // the best known songs of the artists MusicBrainz files under the genre in those years.
            let decade = try await each(MixFit.decades(in: span), 6) { [self] tag in try await ask { try await $0.topSongs(tagged: tag, 100) } ?? [] }.flatMap { $0 }
            let ofDecade = Set(decade.map { SongWords.key($0.artist, $0.title) }), artists = Set(decade.map { SongWords.name($0.artist) })
            songs.add(listed.filter { ofDecade.contains(SongWords.key($0.artist, $0.title)) })
            songs.add(listed.filter { artists.contains(SongWords.name($0.artist)) })
            let era = early ? [] : Array(try await eraArtists(genres, span).prefix(24))
            filed = Set(era.map(SongWords.name))
            let theirs = try await each(era, 6) { [self] artist in Array((try await ask { try await $0.topSongs(of: artist, 100) } ?? []).prefix(3)) }
            for (artist, best) in zip(era, theirs).filter({ !$0.1.isEmpty }).sorted(by: { $0.1.map(\.plays).max()! > $1.1.map(\.plays).max()! }) {
                songs.add(best.map { LastFm.Song(artist, $0.title) })
            }
        }
        songs.add(listed)

        // Only songs to sound like were asked for: there is nothing to read a song's tags against.
        if gates.isEmpty { return Built(songs: ranked(songs.all.map { Song(artist: $0.song.artist, title: $0.song.title, fit: 1, near: near[$0.key] ?? 0) }, form), looked: 0) }
        var built = Built(), tagged = Set<String>()
        let reads = Array(songs.all.prefix(early ? 24 : 72)), span = form.years, isFiled = filed
        for start in stride(from: 0, to: reads.count, by: 24) {
            // Enough songs, of enough artists that two an artist still make a whole mix.
            if built.songs.count >= want, Set(built.songs.map { SongWords.name($0.artist) }).count >= want / 2 { break }
            let part = Array(reads[start..<min(start + 24, reads.count)])
            built.looked += part.count
            let read = try await each(part, 6) { [self] c -> (Song, isTagged: Bool)? in
                guard let own = try await ask({ try await $0.tags(of: c.song) }) else { return nil }
                // One with too few tags of its own is left to the full build, unless it was asked for by a seed, or is by an artist filed under the genre:
                // Last.fm has no tags for many older songs, well known ones too.
                var artist: [SongTag] = []
                if own.count < MixFit.ownTags {
                    guard near[c.key] != nil || isFiled.contains(SongWords.name(c.song.artist)) else { return nil }
                    artist = try await ask { try await $0.tags(ofArtist: c.song.artist) } ?? []
                }
                let isDated = span.flatMap { MixFit.isDated(own, in: $0) }
                if isDated == false { return nil }
                let tags = MixFit.tags(own: own, artist: artist)
                let mood = ranks.map { MixFit.carry(tags, $0) }.max().map { $0 > 0 ? 0.5 + 0.5 * $0 : 0 } ?? 0
                return (Song(artist: c.song.artist, title: c.song.title, fit: MixFit.fit(tags, gates), isOwn: own.count >= MixFit.ownTags, mood: mood, near: near[c.key] ?? 0), isDated == true)
            }
            for case let (song, isTagged)? in read where song.fit > 0 {
                built.songs.append(song)
                if isTagged { tagged.insert(song.key) }
            }
        }
        let all = ranked(built.songs, form)
        built.songs = all.filter { tagged.contains($0.key) } + all.filter { !tagged.contains($0.key) }
        return built
    }

    /// Best first. The day decides between songs that fit about as well, so that tomorrow's mix opens differently.
    private func ranked(_ songs: [Song], _ form: MixForm) -> [Song] {
        let day = dayChance(form)
        func rank(_ s: Song) -> Double {
            // A song people play goes a little ahead of one nobody does.
            let known: Double = min(log10(Double(s.plays) + 1) / 6, 1), chance = SameChance.of(s.key, day)
            return s.fit + 0.6 * s.mood + s.near + 0.15 * known + 0.15 * chance
        }
        return Self.best(songs, by: rank)
    }

    /// The highest first; those that are even stay in their order.
    static func best<T>(_ items: [T], by rank: (T) -> Double) -> [T] {
        let ranked: [(Double, Int, T)] = items.enumerated().map { (rank($0.element), $0.offset, $0.element) }
        return ranked.sorted { $0.0 != $1.0 ? $0.0 > $1.0 : $0.1 < $1.1 }.map(\.2)
    }

    // MARK: The full build

    /// Enough fitting songs for a mix and a few refreshes of it. It reads for minutes, and leaves room for whoever is in a hurry.
    func build(_ form: MixForm, want: Int = 90) async throws -> Built {
        try await blended(form) { try await self.buildOne($0, form.isBlend && form.genres.count > 1 ? want / form.genres.count + 1 : want) }
    }

    private func buildOne(_ form: MixForm, _ want: Int) async throws -> Built {
        let words = form.words, genres = words.filter { !$0.isMood }, moods = words.filter(\.isMood)
        if words.isEmpty && form.seeds.isEmpty { return Built() }
        // Every tag that says a pick: its top songs, and its top artists.
        let topSongs = try await each(words.flatMap(\.says).unique { $0 }, 3) { [self] tag in try await ask { try await $0.topSongs(tagged: tag, 100, .patient) } ?? [] }
        let moodArtists = try await each(moods.flatMap(\.says).unique { $0 }, 3) { [self] tag in try await ask { try await $0.topArtists(tagged: tag, 100, .patient) } ?? [] }
        let topArtists = try await each(genres.flatMap(\.says).unique { $0 }, 3) { [self] tag in try await ask { try await $0.topArtists(tagged: tag, 100, .patient) } ?? [] }
        let asked = Array((MixFit.turns(topArtists) + MixFit.turns(moodArtists) + MixFit.turns(topSongs.map { $0.map(\.artist) })).unique(SongWords.name).prefix(300))
        var artistTags: [String: [SongTag]] = [:]
        func readTags(_ artists: [String]) async throws {
            let read = try await each(artists, 3) { [self] artist in try await ask { try await $0.tags(ofArtist: artist, .patient) } ?? [] }
            for (artist, tags) in zip(artists, read) { artistTags[SongWords.name(artist)] = tags }
        }
        try await readTags(asked)

        // What the feeling sounds like: the tags its most tagged artists carry besides it. Hardly any song is tagged with a feeling, so within the genres this
        // is what ranks the rest toward it.
        var profile: [String: Double] = [:]
        if !genres.isEmpty, !moods.isEmpty {
            for artist in MixFit.turns(moodArtists).unique(SongWords.name).prefix(80) {
                for tag in MixFit.lead(artistTags[SongWords.name(artist)] ?? []) where !moods.contains(where: { $0.says.contains { MixFit.says(tag.name, $0) } }) {
                    profile[MixFit.spoken(tag.name), default: 0] += tag.weight
                }
            }
            let top = Self.best(profile.sorted { $0.key < $1.key }) { $0.value }.prefix(30), most = top.first?.value ?? 1
            profile = Dictionary(uniqueKeysWithValues: top.map { ($0.key, $0.value / most) })
        }
        let sounds = profile
        @Sendable func nearness(_ tags: [SongTag]) -> Double { min(MixFit.lead(tags).reduce(0) { $0 + $1.weight * (sounds[MixFit.spoken($1.name)] ?? 0) } / 1.2, 1) }

        /// How much an artist is every genre at once, leaning to those whose tags say the feeling too. The song is judged strictly later.
        func lean(_ artist: String) -> Double {
            guard let tags = artistTags[SongWords.name(artist)] else { return 0 }
            var product = 1.0
            for genre in genres {
                let c = MixFit.carry(tags, genre, least: 0)
                if c <= 0 { return 0 }
                product *= c
            }
            let genre = genres.isEmpty ? 1 : pow(product, 1 / Double(genres.count)), mood = moods.reduce(0) { $0 + MixFit.carry(tags, $1, least: 0) } + nearness(tags)
            // A small genre's top list is led by artists hardly anybody plays, whose one tag is the genre. The known ones have many.
            return sqrt(genre) * (0.2 + 0.8 * min(Double(tags.count) / 25, 1)) * (moods.isEmpty ? 1 : 0.3 + mood)
        }
        let prime = Self.best(asked.map { ($0, lean($0)) }.filter { $0.1 > 0 }) { $0.1 }.map(\.0)

        var songs = Candidates()
        let (near, beside) = try await beside(form.seeds, .patient)
        songs.add(beside)
        if let span = form.years {
            // A genre's top artists are mostly today's, so the ones MusicBrainz files under it in those years are asked first. Last.fm's tags still decide.
            let filed = try await eraArtists(genres, span)
            try await readTags(Array(filed.filter { artistTags[SongWords.name($0)] == nil }.prefix(80)))
            for artist in MixFit.turns([filed.filter { lean($0) > 0 }, prime]).unique(SongWords.name).prefix(150) {
                if songs.all.count >= want * 2 { break }
                guard let titles = try await titles(of: artist, in: span), !titles.isEmpty else { continue }
                let best = try await ask { try await $0.topSongs(of: artist, 100, .patient) } ?? []
                songs.add(best.filter { titles.contains(SongWords.title($0.title)) }.prefix(12).map { LastFm.Song(artist, $0.title, plays: $0.plays) })
            }
        } else {
            let listed = MixFit.turns(topSongs)
            songs.add(listed.filter { lean($0.artist) > 0 }.map { LastFm.Song($0.artist, $0.title) })
            songs.add(MixFit.turns(try await each(Array(prime.prefix(40)), 3) { [self] artist in Array((try await ask { try await $0.topSongs(of: artist, 50, .patient) } ?? []).prefix(12)) }))
            songs.add(listed.map { LastFm.Song($0.artist, $0.title) })
        }

        // Each song's own tags, a few at a time, until enough fit. A feeling ranks the genres' songs; it says who is in only where there is no genre.
        let gates = genres.isEmpty ? words : genres, ranks = genres.isEmpty ? [] : moods
        if gates.isEmpty { return Built(songs: ranked(songs.all.map { Song(artist: $0.song.artist, title: $0.song.title, fit: 1, near: near[$0.key] ?? 0) }, form)) }
        var built = Built()
        let reads = Array(songs.all.prefix(300))
        for start in stride(from: 0, to: reads.count, by: 12) {
            let own = built.songs.filter(\.isOwn).count
            if own >= want, ranks.isEmpty || built.looked >= 200 || built.songs.filter({ $0.mood >= 0.5 }).count >= 40 { break }
            let part = Array(reads[start..<min(start + 12, reads.count)]), known = artistTags
            built.looked += part.count
            built.songs += try await each(part, 3) { [self] c -> Song? in
                // No answer isn't "no tags": that song isn't judged this time.
                guard let own = try await ask({ try await $0.tags(of: c.song, .patient) }) else { return nil }
                let name = SongWords.name(c.song.artist)
                var artist: [SongTag] = []
                if own.count < MixFit.ownTags { artist = if let tags = known[name] { tags } else { try await ask { try await $0.tags(ofArtist: c.song.artist, .patient) } ?? [] } }
                let tags = MixFit.tags(own: own, artist: artist)
                // The feeling by the song's own tags, else by its artist's, which say less, else by how near the song is to what it sounds like.
                var mood = ranks.map { word -> Double in
                    let c = MixFit.carry(tags, word)
                    return c > 0 ? 0.5 + 0.5 * c : MixFit.carry(known[name] ?? [], word, least: 0) > 0 ? 0.3 : 0
                }.max() ?? 0
                if mood == 0, !ranks.isEmpty { mood = 0.4 * nearness(tags) }
                return Song(artist: c.song.artist, title: c.song.title, fit: MixFit.fit(tags, gates), isOwn: own.count >= MixFit.ownTags, plays: c.song.plays, mood: mood, near: near[c.key] ?? 0)
            }
            // One nobody tagged counts only when people plainly play it, or play it beside a song the mix should sound like.
            .compactMap { $0 }.filter { $0.fit > 0 && ($0.isOwn || $0.plays >= 50_000 || $0.near > 0) }
        }
        let all = ranked(built.songs, form)
        built.songs = all.filter(\.isOwn) + all.filter { !$0.isOwn }
        guard let span = form.years else { return built }

        // The song's own first release has the last word: a later recording of an older song is dated by the older one.
        var dated: [Song] = [], count: [String: Int] = [:], checks = 0
        for var song in built.songs where dated.count < want && checks < 150 && count[SongWords.name(song.artist), default: 0] < 3 {
            checks += 1
            guard let year = try await firstYear(song, from: span.lowerBound), span.contains(year) else { continue }
            song.year = year
            dated.append(song)
            count[SongWords.name(song.artist), default: 0] += 1
        }
        built.songs = dated
        return built
    }

    // MARK: When songs came out

    /// How sure MusicBrainz has to be that a recording is the song.
    private static let sure = 90
    private static func within(_ from: Int, _ to: Int) -> String { "firstreleasedate:[\(from) TO \(to)-12-31]" }
    private static func named(_ song: Song) -> String { "recording:\(MusicBrainz.quoted(song.title)) AND artist:\(MusicBrainz.quoted(song.artist))" }

    /// The artists MusicBrainz files under the genres with a recording first out in [span], most of them first.
    private func eraArtists(_ genres: [Word], _ span: ClosedRange<Int>) async throws -> [String] {
        let key = genres.map(\.says[0]).joined(separator: "+") + "|\(span)"
        if let known = eras[key] { return known }
        var isAnswered = true, lists: [[String]] = []
        for tag in genres.flatMap(\.says).unique({ $0 }).prefix(4) {
            let answer = try await musicBrainz.search("tag:\(MusicBrainz.quoted(tag)) AND \(Self.within(span.lowerBound, span.upperBound))", 100)
            if answer == nil { isAnswered = false }
            lists.append((answer?.found ?? []).compactMap(\.artists.first).unique(SongWords.name))
        }
        let all = MixFit.turns(lists).unique(SongWords.name)
        // A busy moment isn't "no artists".
        if isAnswered { eras[key] = all }
        return all
    }

    /// The titles of [artist]'s recordings that first came out in [span]; nil when MusicBrainz didn't answer.
    private func titles(of artist: String, in span: ClosedRange<Int>) async throws -> Set<String>? {
        let name = SongWords.name(artist)
        return try await musicBrainz.search("artist:\(MusicBrainz.quoted(artist)) AND \(Self.within(span.lowerBound, span.upperBound))", 100).map { answer in
            Set(answer.found.filter { $0.artists.contains { SongWords.name($0) == name } }.map { SongWords.title($0.title) })
        }
    }

    /// The year a song first came out: the earliest of the recordings MusicBrainz is sure are it.
    private func firstYear(_ song: Song, from: Int) async throws -> Int? {
        if let known = years[song.key] { return known > 0 ? known : nil }
        guard let answer = try await musicBrainz.search(Self.named(song), 25) else { return nil }
        func earliest(_ answer: MusicBrainz.Answer) -> Int? { answer.found.filter { $0.score >= Self.sure }.compactMap(\.year).min() }
        var year = earliest(answer)
        // A much recorded song has more recordings than one answer holds: a year in the ones asked for is believed when there is no older recording.
        if let found = year, found >= from {
            guard let before = try await musicBrainz.search("\(Self.named(song)) AND \(Self.within(1000, from - 1))", 10) else { return nil }
            year = earliest(before) ?? found
        }
        years[song.key] = year ?? 0
        return year
    }

    /// The years [songs] first came out, for those that did in [span]: several songs to one question, because one song a question is one song a second. A song has a
    /// year here only with a recording from inside the years and none from before. Where an answer can't hold them all, it is asked again in halves.
    private func firstYears(_ songs: [Song], _ span: ClosedRange<Int>) async throws -> [String: Int] {
        var out: [String: Int] = [:], left: [Song] = []
        for s in songs { if let known = years[s.key] { if span.contains(known) { out[s.key] = known } } else { left.append(s) } }
        if left.count == 1 { if let year = try await firstYear(left[0], from: span.lowerBound), span.contains(year) { out[left[0].key] = year } }
        guard left.count > 1 else { return out }
        let any = "(" + left.map { "(\(Self.named($0)))" }.joined(separator: " OR ") + ")"
        func halves(_ songs: [Song]) async throws {
            let half = (songs.count + 1) / 2
            for part in [songs[..<half], songs[half...]] where !part.isEmpty { out.merge(try await firstYears(Array(part), span)) { $1 } }
        }
        func earliest(_ answer: MusicBrainz.Answer) -> [String: Int] {
            let asked = Set(left.map(\.key))
            var years: [String: Int] = [:]
            for r in answer.found { for artist in r.artists { if let year = r.year, asked.contains(SongWords.key(artist, r.title)) { years[SongWords.key(artist, r.title), default: year] = min(years[SongWords.key(artist, r.title)] ?? year, year) } } }
            return years
        }
        guard let inside = try await musicBrainz.search("\(any) AND \(Self.within(span.lowerBound, span.upperBound))", 100) else { return out }
        if inside.isCut { try await halves(left); return out }
        let found = earliest(inside)
        if found.isEmpty { return out }
        guard let before = try await musicBrainz.search("\(any) AND \(Self.within(1000, span.lowerBound - 1))", 100) else { return out }
        if before.isCut { try await halves(left.filter { found[$0.key] != nil }); return out }
        let older = earliest(before)
        for (key, year) in found {
            years[key] = older[key] ?? year
            if older[key] == nil { out[key] = year }
        }
        return out
    }
}

extension Sequence {
    /// The first of each that [key] calls the same.
    func unique<K: Hashable>(_ key: (Element) -> K) -> [Element] {
        var seen = Set<K>()
        return filter { seen.insert(key($0)).inserted }
    }
}
