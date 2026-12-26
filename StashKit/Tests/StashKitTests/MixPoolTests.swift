import XCTest
@testable import StashKit

/// Android's MixPoolTest: what gets into a mix, and what doesn't.
final class MixPoolTests: XCTestCase {
    private typealias Song = LastFm.Song
    private var world: MusicWorld!
    private var pool: MixPool!

    override func setUp() {
        world = MusicWorld()
        pool = MixPool(lastFm: world.lastFm(), musicBrainz: world.musicBrainz, now: { [world] in world!.now })
    }

    private func form(_ genres: String..., years: ClosedRange<Int>? = nil, moods: [Mood] = []) -> MixForm {
        var f = MixForm()
        (f.genres, f.moods, f.firstYear, f.lastYear) = (genres, moods, years?.lowerBound, years?.upperBound)
        return f
    }

    func testAMixOfTwoGenresKeepsOnlySongsThatAreBoth() async throws {
        world.songs(tagged: "shoegaze", [Song("Slowdive", "Alison"), Song("Ride", "Vapour Trail")])
        world.songs(tagged: "dream pop", [Song("Beach House", "Space Song"), Song("Slowdive", "When the Sun Hits")])
        world.tags(ofArtist: "Slowdive", ["shoegaze": 1, "dream pop": 0.7])
        world.tags(ofArtist: "Ride", ["shoegaze": 1, "britpop": 0.4])
        world.tags(ofArtist: "Beach House", ["dream pop": 1, "indie": 0.6])
        for title in ["Alison", "When the Sun Hits"] { world.tags(of: Song("Slowdive", title), ["shoegaze": 1, "dream pop": 0.8, "90s": 0.3]) }
        world.tags(of: Song("Ride", "Vapour Trail"), ["shoegaze": 1, "britpop": 0.5, "90s": 0.3])
        world.tags(of: Song("Beach House", "Space Song"), ["dream pop": 1, "indie": 0.5, "2015": 0.3])
        let built = try await pool.build(form("shoegaze", "dream pop"))
        XCTAssertEqual(Set(built.songs.map(\.title)), ["Alison", "When the Sun Hits"])
        XCTAssertEqual(built.looked, 4)
    }

    func testABlendTakesTurns() async throws {
        world.songs(tagged: "dub", [Song("King Tubby", "A"), Song("Scientist", "B")])
        world.songs(tagged: "jazz", [Song("Miles Davis", "C"), Song("Bill Evans", "D")])
        for (artist, title) in [("King Tubby", "A"), ("Scientist", "B")] {
            world.tags(ofArtist: artist, ["dub": 1, "reggae": 0.2, "roots": 0.2])
            world.tags(of: Song(artist, title), ["dub": 1, "reggae": 0.2, "roots": 0.2])
        }
        for (artist, title) in [("Miles Davis", "C"), ("Bill Evans", "D")] {
            world.tags(ofArtist: artist, ["jazz": 1, "bebop": 0.2, "cool": 0.2])
            world.tags(of: Song(artist, title), ["jazz": 1, "bebop": 0.2, "cool": 0.2])
        }
        var both = form("dub", "jazz")
        both.isBlend = true
        let built = try await pool.build(both)
        XCTAssertEqual(built.songs.map { ["A", "B"].contains($0.title) }, [true, false, true, false])
    }

    func testAMixWithYearsKeepsOnlySongsFirstReleasedInThem() async throws {
        let punk = ["punk": 1, "punk rock": 0.6, "hardcore": 0.3]
        world.artists(tagged: "punk", "Bad Religion")
        world.tags(ofArtist: "Bad Religion", punk)
        world.songs(of: "Bad Religion", ["Infected", "Suffer", "Sorrow"].map { Song("Bad Religion", $0) })
        for title in ["Infected", "Suffer", "Sorrow"] { world.tags(of: Song("Bad Religion", title), punk) }
        world.recordings(where: { $0.contains("firstreleasedate") }, [("Bad Religion", "Infected", "1994-08-30"), ("Bad Religion", "Suffer", "1995-01-01")])
        world.recordings(where: { $0.contains("recording:\"Infected\"") }, [("Bad Religion", "Infected", "1994-08-30")])
        world.recordings(where: { $0.contains("recording:\"Suffer\"") }, [("Bad Religion", "Suffer", "1995-01-01"), ("Bad Religion", "Suffer", "1988-09-08")])
        let built = try await pool.build(form("punk", years: 1990...1999))
        XCTAssertEqual(built.songs.map(\.title), ["Infected"], "a live recording of 1995 doesn't make a song of 1988 one of the 90s")
        XCTAssertEqual(built.songs.first?.year, 1994)
        XCTAssertFalse(world.questions.contains { MusicWorld.fields($0)["track"] == "Sorrow" })
    }

    func testAnOlderRecordingDatesAMuchRecordedSong() async throws {
        let jazz = ["jazz": 1, "vocal jazz": 0.6, "swing": 0.3]
        world.artists(tagged: "jazz", "Ella Fitzgerald")
        world.tags(ofArtist: "Ella Fitzgerald", jazz)
        world.songs(of: "Ella Fitzgerald", [Song("Ella Fitzgerald", "Summertime"), Song("Ella Fitzgerald", "Misty")])
        for title in ["Summertime", "Misty"] { world.tags(of: Song("Ella Fitzgerald", title), jazz) }
        world.recordings(where: { $0.contains("firstreleasedate") }, [("Ella Fitzgerald", "Summertime", "1964-01-01"), ("Ella Fitzgerald", "Misty", "1960-01-01")])
        world.recordings(where: { $0.contains("recording:\"Summertime\"") }, [("Ella Fitzgerald", "Summertime", "1964-01-01")])
        world.recordings(where: { $0.contains("recording:\"Misty\"") }, [("Ella Fitzgerald", "Misty", "1960-01-01")])
        world.recordings(where: { $0.contains("recording:\"Summertime\"") && $0.contains("1000 TO 1959") }, [("Ella Fitzgerald", "Summertime", "1957-08-01")])
        world.recordings(where: { $0.contains("recording:\"Misty\"") && $0.contains("1000 TO 1959") }, [])
        let built = try await pool.build(form("jazz", years: 1960...1969))
        XCTAssertEqual(built.songs.map(\.title), ["Misty"])
    }

    func testABusyMusicBrainzIsAskedAgain() async throws {
        let pop = ["indie pop": 1, "indie": 0.6, "jangle pop": 0.3], song = ("Orange Juice", "Rip It Up", "1982-11-01")
        world.tags(ofArtist: "Orange Juice", pop)
        world.songs(of: "Orange Juice", [Song("Orange Juice", "Rip It Up")])
        world.tags(of: Song("Orange Juice", "Rip It Up"), pop)
        world.recordings(where: { $0.contains("firstreleasedate") }, [song])
        world.recordings(where: { $0.hasPrefix("tag:\"indie pop\"") }, nil, [song])
        world.recordings(where: { $0.contains("recording:\"Rip It Up\"") }, nil, nil, [song])
        world.recordings(where: { $0.contains("1000 TO 1979") }, [])
        let built = try await pool.build(form("indie pop", years: 1980...1989))
        XCTAssertEqual(built.songs.map(\.title), ["Rip It Up"], "an artist MusicBrainz files under the genre in those years")
    }

    func testAMixThatSoundsLikeSomeSongs() async throws {
        let star = Song("Mazzy Star", "Fade Into You"), zebra = Song("Beach House", "Zebra")
        world.songs(like: star, [Song("Slowdive", "Alison", match: 0.9), Song("Low", "Words", match: 0.5), Song("Beach House", "Zebra", match: 0.4)])
        world.songs(like: zebra, [Song("Low", "Words", match: 0.8), Song("Grouper", "Heavy Water", match: 0.3)])
        var like = MixForm()
        like.seeds = [star, zebra].map { .init(artist: $0.artist, title: $0.title) }
        let built = try await pool.build(like)
        XCTAssertEqual(built.songs.map(\.title), ["Words", "Alison", "Heavy Water"], "nearest to most of them first, and never one of them")

        // With a genre, the songs beside it still have to be that.
        world.tags(of: Song("Slowdive", "Alison"), ["shoegaze": 1, "dream pop": 0.8, "indie": 0.3])
        world.tags(of: Song("Low", "Words"), ["slowcore": 1, "indie": 0.6, "sad": 0.3])
        like.genres = ["shoegaze"]
        let gated = try await pool.build(like)
        XCTAssertEqual(gated.songs.map(\.title), ["Alison"])
    }

    func testASongWithTheFeelingThatIsNotTheGenreStaysOut() async throws {
        world.songs(tagged: "sad", [Song("Radiohead", "No Surprises")])
        world.artists(tagged: "hip-hop", "Atmosphere")
        world.tags(ofArtist: "Radiohead", ["alternative": 1, "rock": 0.8, "sad": 0.1])
        world.tags(ofArtist: "Atmosphere", ["hip-hop": 1, "underground hip-hop": 0.7])
        world.songs(of: "Atmosphere", [Song("Atmosphere", "Yesterday")])
        world.tags(of: Song("Atmosphere", "Yesterday"), ["hip-hop": 1, "sad": 0.6, "underground": 0.3])
        world.tags(of: Song("Radiohead", "No Surprises"), ["alternative": 1, "sad": 0.6, "rock": 0.5])
        let built = try await pool.build(form("hip-hop", moods: [.melancholy]))
        XCTAssertEqual(built.songs.map(\.title), ["Yesterday"])
        XCTAssertGreaterThan(try XCTUnwrap(built.songs.first).fit, 0.7)
    }

    // MARK: The first songs

    func testTheFirstSongsComeFromTheGenresOwnList() async throws {
        world.songs(tagged: "shoegaze", [Song("Slowdive", "Alison"), Song("Oasis", "Wonderwall"), Song("Ride", "Vapour Trail")])
        for s in [Song("Slowdive", "Alison"), Song("Ride", "Vapour Trail")] { world.tags(of: s, ["shoegaze": 1, "dream pop": 0.5, "90s": 0.3]) }
        world.tags(of: Song("Oasis", "Wonderwall"), ["britpop": 1, "rock": 0.8, "90s": 0.5])
        let first = try await pool.quick(form("shoegaze"))
        XCTAssertEqual(Set(first.songs.map(\.title)), ["Alison", "Vapour Trail"])
        XCTAssertEqual(world.count("artist.getTopTags") + world.count("tag.getTopArtists"), 0, "no artist is read")
    }

    func testTheFirstSongsOfAMixWithYears() async throws {
        world.songs(tagged: "punk", [Song("Blink-182", "Dammit"), Song("Ramones", "Blitzkrieg Bop"), Song("Rancid", "Ruby Soho"), Song("Green Day", "Basket Case")])
        world.tags(of: Song("Green Day", "Basket Case"), ["punk": 1, "90s": 0.6, "rock": 0.4])
        world.tags(of: Song("Ramones", "Blitzkrieg Bop"), ["punk": 1, "70s": 0.6, "90s": 0.2])
        world.tags(of: Song("Rancid", "Ruby Soho"), ["punk": 1, "1995": 0.3, "ska punk": 0.4])
        world.tags(of: Song("Blink-182", "Dammit"), ["punk": 1, "pop punk": 0.6, "rock": 0.4])
        let first = try await pool.quick(form("punk", years: 1990...1999))
        XCTAssertEqual(Set(first.songs.prefix(2).map(\.title)), ["Basket Case", "Ruby Soho"], "those whose tags say the years lead")
        XCTAssertEqual(first.songs.dropFirst(2).map(\.title), ["Dammit"])
    }

    func testTheFirstSongsAreHandedOverOnceTheirYearIsSure() async throws {
        let police = Song("The Police", "Roxanne"), jovi = Song("Bon Jovi", "Livin' on a Prayer")
        world.songs(tagged: "rock", [jovi, police])
        for s in [jovi, police] { world.tags(of: s, ["rock": 1, "80s": 0.6, "classic rock": 0.4]) }
        world.recordings(where: { $0.hasPrefix("((recording:") && $0.contains("1980 TO 1989") }, [("Bon Jovi", jovi.title, "1986-08-18"), ("The Police", police.title, "1984-01-01")])
        world.recordings(where: { $0.hasPrefix("((recording:") && $0.contains("1000 TO 1979") }, [("The Police", police.title, "1978-04-07")])
        var handed: [MixPool.Song] = []
        try await pool.firstFew(form("rock", years: 1980...1989)) { handed += $0.songs }
        XCTAssertEqual(handed.map(\.title), [jovi.title])
        XCTAssertEqual(handed.map(\.year), [1986])
    }

    func testTheFirstSongsNeverWaitAndTheFullBuildLeavesRoom() async throws {
        world.takes = 0.1
        let songs = (1...72).map { Song("Artist \($0)", "Song \($0)") }
        world.songs(tagged: "shoegaze", songs)
        for s in songs { world.tags(of: s, ["shoegaze": 1, "a": 0.5, "b": 0.4]) }
        _ = try await pool.quick(form("shoegaze"), want: 1000)
        XCTAssertEqual(world.waited, 0)
        _ = try await pool.build(form("shoegaze"))
        XCTAssertGreaterThan(world.waited, 0)
    }
}
