import XCTest
@testable import StashKit

final class MixMakerTests: XCTestCase {
    private typealias Song = LastFm.Song
    private var world: MusicWorld!
    private var path = ""
    private var store: LibraryStore!
    private var online = true
    private final class Count: @unchecked Sendable { var changes = 0 }
    private let count = Count()

    override func setUpWithError() throws {
        world = MusicWorld()
        path = NSTemporaryDirectory() + UUID().uuidString + ".db"
        store = try LibraryStore(path: path)
    }

    private func maker(user: String? = nil) throws -> MixMaker {
        let online = online
        return try MixMaker(path: path, lastFm: world.lastFm(), musicBrainz: world.musicBrainz, isOnline: { online }, user: { user }, changed: { [count] in count.changes += 1 },
                            now: { [world] in world!.now }, zone: .gmt)
    }

    @discardableResult
    private func own(_ artist: String, _ title: String, _ tags: [String: Double] = [:]) throws -> Track {
        if !tags.isEmpty { try store.setTags(tags.map { SongTag($0.key, $0.value) }.sorted { $0.weight > $1.weight }, areArtists: false, of: SongWords.key(artist, title)) }
        return try store.add(Track(title: title, artist: artist, durationMs: 200_000, fileName: "\(artist)-\(title)"))
    }

    private func play(_ track: Track, daysAgo: Double = 0) throws {
        var listen = Listen(track, length: 200, at: world.now.addingTimeInterval(-daysAgo * 86_400))
        XCTAssertTrue(listen.sounded(150))
        _ = try store.add(listen)
    }

    /// An artist like another, with songs.
    private func like(_ artist: String, _ names: String, _ songs: Int = 3) {
        world.artists(like: artist, names)
        world.songs(of: names, (1...max(songs, 1)).map { Song(names, "\(names) \($0)") })
    }

    private func titles(_ maker: MixMaker, _ n: Int = 0) async throws -> [String] {
        let mix = try await maker.mixes()[n], streams = try await maker.streams(), tracks = try store.tracks()
        return mix.songs.map { id in (streams + tracks).first { $0.id == id }?.title ?? "?" }
    }

    // MARK: Daily Discover

    func testDailyDiscoverIsSongsTheListenerDoesNotHaveFromArtistsLikeTheirs() async throws {
        let mine = try own("Low", "Words")
        try own("Codeine", "Codeine 2")
        try play(mine)
        like("Low", "Codeine")
        world.about(Song("Codeine", "Codeine 1"), art: "https://lastfm.freetls.fastly.net/i/u/300x300/aa.png", ms: 180_000)
        let maker = try maker(), before = try await maker.mixes()
        XCTAssertEqual(before.map(\.name), ["Daily Discover"])
        XCTAssertEqual(before[0].state, .building)

        await maker.catchUp()
        let mix = try await maker.mixes()[0], found = try await maker.streams().sorted { $0.title < $1.title }
        XCTAssertEqual(mix.state, .ready)
        XCTAssertEqual(found.map(\.title), ["Codeine 1", "Codeine 3"], "not the one that is here already")
        XCTAssertEqual(Set(mix.songs), Set(found.map(\.id)))
        XCTAssertEqual(found[0].stream?.artURL, "https://lastfm.freetls.fastly.net/i/u/770x0/aa.jpg")
        XCTAssertEqual(found[0].durationMs, 180_000)
        XCTAssertEqual(found[0].asked?.song.artists, ["Codeine"])
        XCTAssertGreaterThan(count.changes, 0)

        // They are in no list of the library's: a song is the listener's once they like it.
        XCTAssertEqual(try store.streams(), [])
        try store.setLiked(song: -found[0].id, at: world.now)
        XCTAssertEqual(try store.streams().map(\.title), ["Codeine 1"])

        // Once a day is enough.
        let asked = world.questions.count
        await maker.catchUp()
        XCTAssertEqual(world.questions.count, asked)
    }

    /// A link says what a mix's songs are called and nothing of their covers.
    func testAFollowedMixGetsItsCovers() async throws {
        func said(_ title: String, _ artist: String, _ video: String? = nil) throws -> SharedSong {
            try XCTUnwrap(SharedSong(title: title, artist: artist, durationMs: 193_000, youTube: video))
        }
        world.about(Song("Low", "Words"), art: "https://lastfm.freetls.fastly.net/i/u/300x300/aa.png", ms: 180_000)
        world.about(Song("Ride", "Vapour Trail"), art: "https://lastfm.freetls.fastly.net/i/u/300x300/bb.png", ms: 180_000)
        let mix = SharedMix(id: "Mix00001", version: 1, name: "Late Drives", by: "Ines", covers: [],
                            songs: [try said("Words", "Low"), try said("Vapour Trail", "Ride, Guest"), try said("Unheard Of", "Nobody"), try said("Lorelei", "Cocteau Twins", "video000001")])
        let list = try store.follow(mix, at: world.now)
        func covers() throws -> [String?] { try store.songs(in: list).map(\.song.artURL) }
        XCTAssertEqual(try covers(), [nil, nil, nil, "https://i.ytimg.com/vi/video000001/hqdefault.jpg"])

        online = false
        try await maker().coverPlaylists {}
        XCTAssertEqual(world.count("track.getInfo"), 0, "nothing is asked without a connection")
        online = true
        let maker = try maker(), shown = Count()
        await maker.coverPlaylists { shown.changes += 1 }
        let found = ["https://lastfm.freetls.fastly.net/i/u/770x0/aa.jpg", "https://lastfm.freetls.fastly.net/i/u/770x0/bb.jpg", nil, "https://i.ytimg.com/vi/video000001/hqdefault.jpg"]
        XCTAssertEqual(try covers(), found)
        XCTAssertEqual(try store.songs(in: list).map(\.song.durationMs), [193_000, 193_000, 193_000, 193_000], "the link's own lengths stay")
        XCTAssertEqual(shown.changes, 1)
        XCTAssertEqual(count.changes, 0, "no mix of Stash's has changed")

        // What nobody knows isn't asked about each time.
        let asked = world.questions.count
        await maker.coverPlaylists { shown.changes += 1 }
        XCTAssertEqual(world.questions.count, asked)
        XCTAssertEqual(shown.changes, 1)

        // The owner's changes leave the covers as they are.
        try store.update(list, to: SharedMix(id: "Mix00001", version: 2, name: "Late Drives", by: "Ines", covers: [], songs: Array(mix.songs.prefix(2))), at: world.now)
        XCTAssertEqual(try covers(), Array(found.prefix(2)))
    }

    func testNothingPlayedYetGoesByWhatTheListenerHas() async throws {
        for n in 1...3 { try own("Slowdive", "Song \(n)") }
        try own("Ride", "Vapour Trail")
        like("Slowdive", "Lush")
        like("Ride", "Chapterhouse")
        let maker = try maker()
        await maker.catchUp()
        let all = try await titles(maker)
        XCTAssertEqual(Set(all), ["Lush 1", "Lush 2", "Lush 3", "Chapterhouse 1", "Chapterhouse 2", "Chapterhouse 3"])
    }

    func testWhoIsConnectedToLastFmIsKnownFromThere() async throws {
        world.artists(of: "someone", "Bark Psychosis")
        like("Bark Psychosis", "Talk Talk")
        let maker = try maker(user: "someone")
        await maker.catchUp()
        let all = try await titles(maker)
        XCTAssertEqual(Set(all), ["Talk Talk 1", "Talk Talk 2", "Talk Talk 3"])
    }

    func testATurnedOffServerLeavesTheMixForLater() async throws {
        try play(try own("Low", "Words"))
        world.fail([Int](repeating: 500, count: 200).first!, 500, 500, 500, 500, 500, 500, 500)
        let maker = try maker()
        await maker.catchUp()
        let broken = try await maker.mixes()[0]
        XCTAssertEqual(broken.state, .building)
        world.fail()
        like("Low", "Codeine")
        await maker.catchUp()
        let mended = try await maker.mixes()[0]
        XCTAssertEqual(mended.state, .ready)
    }

    func testNothingToGoByIsAnEmptyMix() async throws {
        let maker = try maker()
        await maker.catchUp()
        let mix = try await maker.mixes()[0]
        XCTAssertEqual(mix.state, .empty)
    }

    func testAMixTakesInSoManyADayAndOpensDifferentlyTomorrow() async throws {
        let mine = try own("Low", "Words")
        try play(mine)
        world.artists(like: "Low", "A", "B", "C", "D", "E")
        // Sixty songs: three artists' lists are longer than asked for here.
        for a in ["A", "B", "C", "D", "E"] { world.songs(of: a, (1...12).map { Song(a, "\(a)\($0)") }) }
        let maker = try maker()
        await maker.catchUp()
        let first = try await titles(maker)
        XCTAssertEqual(first.count, 40)
        let same = try MixMaker(path: path, lastFm: world.lastFm(), musicBrainz: world.musicBrainz, isOnline: { true }, now: { [world] in world!.now }, zone: .gmt)
        await same.catchUp()
        let again = try await titles(same)
        XCTAssertEqual(again, first, "the same all day, also after a restart")

        world.pass(86_400)
        try play(mine)
        await maker.catchUp()
        let second = try await titles(maker)
        XCTAssertEqual(second.count, 40)
        XCTAssertFalse(Set(second).isSubset(of: first), "the ones that waited are in")
        XCTAssertEqual(try store.finds(of: 1).count, 60)
    }

    func testWhatIsSkippedOverAndOverIsNotFoundAgain() async throws {
        try play(try own("Low", "Words"))
        like("Low", "Codeine")
        let skipped = try store.file([RemoteTrack(id: "x", title: "Codeine 1", artists: ["Codeine"], album: "", durationMs: 0)], from: "spotify")[0]
        for _ in 0..<3 { try store.addSkip(of: Track(streaming: skipped), at: 5, on: world.now) }
        let maker = try maker()
        await maker.catchUp()
        let all = try await titles(maker)
        XCTAssertEqual(Set(all), ["Codeine 2", "Codeine 3"])
    }

    func testAskedForByHandItComesInAnotherOrder() async throws {
        try play(try own("Low", "Words"))
        for a in ["A", "B", "C", "D"] { world.songs(of: a, (1...3).map { Song(a, "\(a)\($0)") }) }
        world.artists(like: "Low", "A", "B", "C", "D")
        let maker = try maker()
        await maker.catchUp()
        let before = try await titles(maker)
        world.pass(60)
        await maker.refresh(1)
        let after = try await titles(maker)
        XCTAssertNotEqual(before, after)
        XCTAssertEqual(Set(before), Set(after))
    }

    // MARK: The listener's mixes

    private func form(_ genres: String..., new: Double, length: Int = 40) -> MixForm {
        var f = MixForm()
        (f.genres, f.new, f.length) = (genres, new, length)
        return f
    }

    func testAMixOfTheListenersOwnSongsAndNewOnes() async throws {
        let dub = ["dub": 1.0, "reggae": 0.4]
        let mine = try (1...6).map { try own("Artist \($0)", "Mine \($0)", dub) }
        try own("Slayer", "Raining Blood", ["thrash metal": 1])
        try play(mine[4])
        let new = (1...30).map { Song("New \($0)", "Song \($0)") }
        world.songs(tagged: "dub", new + [Song("Slayer", "Dittohead"), Song("Artist 1", "Mine 1")])
        for s in new { world.tags(of: s, ["dub": 1, "reggae": 0.5, "roots": 0.3]) }
        world.tags(of: Song("Slayer", "Dittohead"), ["thrash metal": 1, "metal": 0.8, "speed metal": 0.4])
        let maker = try maker(), id = try await maker.make(form("dub", new: 0.5, length: 8))
        await maker.refresh(id)
        let all = try await titles(maker, 1)
        XCTAssertEqual(all.count, 8)
        XCTAssertEqual(all.prefix(4).filter { $0.hasPrefix("Song") }.count, 4, "a mix that is half new opens with that")
        XCTAssertEqual(all.suffix(4).filter { $0.hasPrefix("Mine") }.count, 4)
        XCTAssertTrue(all.contains("Mine 5"), "one that is played comes before one that isn't")
        XCTAssertFalse(all.contains { ["Raining Blood", "Dittohead"].contains($0) })
        let mix = try await maker.mixes()[1]
        XCTAssertEqual(mix.name, "Dub Mix")
    }

    func testMostlyTheListenersOwnFillsUpWithTheirs() async throws {
        for n in 1...12 { try own("Artist \(n % 3)", "Mine \(n)", ["jazz": 1]) }
        let maker = try maker(), id = try await maker.make(form("jazz", new: 0.25, length: 10))
        await maker.refresh(id)
        let mix = try await maker.mixes()[1], tracks = try store.tracks(), artists = mix.songs.map { id in tracks.first { $0.id == id }!.artist }
        XCTAssertEqual(mix.songs.count, 10, "nothing new was found, so the listener's own songs take its places")
        XCTAssertFalse(zip(artists.prefix(7), artists.prefix(7).dropFirst()).contains { $0 == $1 })
    }

    func testNothingThatFitsIsAnEmptyMixAndOtherPicksStartItOver() async throws {
        world.songs(tagged: "techno", [Song("Jeff Mills", "The Bells")])
        world.tags(of: Song("Jeff Mills", "The Bells"), ["techno": 1, "detroit": 0.4, "minimal": 0.3])
        let maker = try maker(), id = try await maker.make(form("fado", new: 0.85))
        await maker.refresh(id)
        let empty = try await maker.mixes()[1]
        XCTAssertEqual(empty.state, .empty)
        try await maker.change(id, to: form("techno", new: 0.85))
        let changed = try await maker.mixes()[1]
        XCTAssertEqual(changed.state, .building)
        await maker.refresh(id)
        let all = try await titles(maker, 1)
        XCTAssertEqual(all, ["The Bells"])
        // Only another name keeps what it has.
        var named = form("techno", new: 0.85)
        named.name = "Late"
        try await maker.change(id, to: named)
        let renamed = try await maker.mixes()[1]
        XCTAssertEqual(renamed.name, "Late")
        XCTAssertEqual(renamed.state, .ready)

        try await maker.delete(id)
        XCTAssertEqual(try store.mixes().count, 1)
        XCTAssertEqual(try store.db.query("SELECT COUNT(*) FROM songs") { $0.int(0) }, [0], "its songs go with it")
    }

    func testASongAServiceListsIsThatSongAndADownloadedOneIsItsFile() async throws {
        let listed = try store.file([RemoteTrack(id: "sp1", title: "The Bells (Remastered)", artists: ["Jeff Mills"], album: "Waveform", artURL: "a", durationMs: 1000)], from: "spotify")[0]
        world.songs(tagged: "techno", [Song("Jeff Mills", "The Bells")])
        world.tags(of: Song("Jeff Mills", "The Bells"), ["techno": 1, "detroit": 0.4, "minimal": 0.3])
        let maker = try maker(), id = try await maker.make(form("techno", new: 0.85))
        await maker.refresh(id)
        let mix = try await maker.mixes()[1]
        XCTAssertEqual(mix.songs, [-listed.id])
        let file = try own("Jeff Mills", "The Bells")
        try store.db.run("UPDATE songs SET track_id = ? WHERE id = ?", [.int(file.id), .int(listed.id)])
        let here = try await maker.mixes()[1]
        XCTAssertEqual(here.songs, [file.id])
    }

    // MARK: The builder

    func testWhatTheListenerHasOfEachGenreFeelingAndDecade() async throws {
        let dub = try own("A", "1", ["dub": 1, "chill": 0.3, "70s": 0.2]), jazz = try own("B", "2", ["jazz": 1, "1959": 0.2])
        try own("C", "3")
        let maker = try maker(), shelves = try await maker.shelves()
        XCTAssertEqual(shelves.genres, ["dub": [dub.id], "jazz": [jazz.id]])
        XCTAssertEqual(shelves.moods, [.chill: [dub.id]])
        XCTAssertEqual(shelves.decades, [1970: [dub.id]])
        var asked = form("dub", new: 0.85)
        (asked.firstYear, asked.lastYear) = (1970, 1979)
        let seventies = try await maker.fits(asked)
        XCTAssertEqual(seventies, [dub.id])
        (asked.firstYear, asked.lastYear) = (1980, 1989)
        let eighties = try await maker.fits(asked)
        XCTAssertEqual(eighties, [])
        var both = form("dub", "jazz", new: 0.85)
        let same = try await maker.fits(both)
        XCTAssertEqual(same, [])
        both.isBlend = true
        let either = try await maker.fits(both)
        XCTAssertEqual(Set(either), [dub.id, jazz.id])
    }

    func testTwoGenresAreInOneSongWhereThereAreEnoughOfThose() async throws {
        for n in 1...7 { try own("Both \(n)", "\(n)", ["dub": 1, "techno": 0.8]) }
        try own("One", "1", ["dub": 1])
        let maker = try maker(), few = try await maker.fit(form("dub", "techno", new: 0.5))
        XCTAssertEqual(few.way, .turns)
        XCTAssertEqual(few.songs.count, 8)
        try own("Both 8", "8", ["dub": 1, "techno": 0.8])
        let enough = try await maker.fit(form("dub", "techno", new: 0.5)), plain = try await maker.fit(form("dub", new: 0.5))
        XCTAssertEqual(enough.way, .both)
        XCTAssertEqual(enough.songs.count, 8)
        XCTAssertEqual(plain.way, .plain)
        XCTAssertEqual(plain.songs.count, 9)
    }

    func testTheFirstSongsMakeDailyDiscoverTheSameDay() async throws {
        let maker = try maker()
        await maker.catchUp()
        try own("Low", "Words")
        like("Low", "Codeine")
        await maker.catchUp()
        let mix = try await maker.mixes()[0]
        XCTAssertEqual(mix.state, .ready)
        try await maker.setHidden(mix.id, true)
        let hidden = try await maker.mixes()[0]
        XCTAssertTrue(hidden.isHidden)
    }

    func testTheListenersSongsGetTheirTagsOnce() async throws {
        try own("Low", "Words")
        try own("Nobody", "Untagged")
        world.tags(of: Song("Low", "words"), ["slowcore": 1])
        world.tags(ofArtist: "Nobody", [:])
        let maker = try maker()
        await maker.tagSongs()
        XCTAssertEqual(try store.tags().mapValues { $0.own.map(\.name) }, ["low|words": ["slowcore"]])
        let asked = world.questions.count
        await maker.tagSongs()
        XCTAssertEqual(world.questions.count, asked, "one without any isn't asked about each day")
    }
}
