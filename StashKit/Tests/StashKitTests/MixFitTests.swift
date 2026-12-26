import XCTest
@testable import StashKit

final class MixFitTests: XCTestCase {
    private func tags(_ t: KeyValuePairs<String, Double>) -> [SongTag] { t.map { SongTag($0.key, $0.value) } }
    private func genre(_ name: String) -> Word { Word(says: [name]) }

    func testATagSaysAWordHoweverItIsSpelled() {
        for (tag, word) in [("Hip-Hop", "hip hop"), ("lofi", "lo-fi"), ("indie rock", "rock"), ("lofi hip hop", "hip-hop"), ("R&B", "r&b"), ("rnb", "r&b"), ("r'n'b", "r&b"),
                            ("liquid dnb", "drum and bass"), ("drum n bass", "drum and bass")] { XCTAssertTrue(MixFit.says(tag, word), tag) }
        for (tag, word) in [("dubstep", "dub"), ("popular", "pop"), ("", "pop")] { XCTAssertFalse(MixFit.says(tag, word), tag) }
    }

    func testEveryPickHasToBeCarried() {
        let words = [genre("shoegaze"), genre("dream pop")]
        XCTAssertEqual(MixFit.fit(tags(["shoegaze": 1, "noise pop": 0.6, "indie": 0.4]), words), 0)
        XCTAssertEqual(MixFit.fit(tags(["shoegaze": 1, "dream pop": 0.64, "indie": 0.4]), words), 0.8, accuracy: 0.001)
        XCTAssertEqual(MixFit.carry(tags(["hip-hop": 1, "rap": 0.8, "shoegaze": 0.02]), genre("shoegaze")), 0, "a stray tag")
        let far = (1...12).map { SongTag("tag\($0)", 1 - Double($0) * 0.04) } + [SongTag("jazz", 0.45)]
        XCTAssertEqual(MixFit.carry(MixFit.tags(own: far, artist: []), genre("jazz")), 0, "beyond the leading twelve")
    }

    func testMoodsAndTheArtistsTags() {
        let sad = Word(says: Mood.melancholy.tags, isMood: true)
        XCTAssertEqual(MixFit.carry(tags(["house": 1, "sad": 0.5]), sad), 0.5)
        XCTAssertEqual(MixFit.carry(tags(["house": 1, "happy": 0.5]), sad), 0)
        let few = MixFit.tags(own: tags(["seen live": 1]), artist: tags(["doom metal": 1, "sludge": 0.5]))
        XCTAssertEqual(MixFit.carry(few, genre("doom metal")), 0.6, accuracy: 0.001)
        let enough = MixFit.tags(own: tags(["a": 1, "b": 0.5, "c": 0.4]), artist: tags(["doom metal": 1]))
        XCTAssertEqual(MixFit.carry(enough, genre("doom metal")), 0)
    }

    func testTheOrderKeepsAnArtistApart() {
        let mix = MixFit.spread(["a1", "a2", "a3", "b1", "c1", "d1", "e1", "f1", "g1"], by: { String($0.prefix(1)) }, 9)
        XCTAssertEqual(mix, ["a1", "b1", "c1", "d1", "e1", "f1", "a2", "g1"])
    }

    func testYearsInTags() {
        let nineties = 1990...1999
        for t in ["1994", "90s", "1990s", "90's"] { XCTAssertTrue(MixFit.says(t, in: nineties), t) }
        for t in ["80s", "2004", "90s rock"] { XCTAssertFalse(MixFit.says(t, in: nineties), t) }
        XCTAssertFalse(MixFit.says("90s", in: 1994...1997), "a decade says nothing about a few years of it")
        XCTAssertTrue(MixFit.says("1995", in: 1994...1997))
        XCTAssertTrue(MixFit.says("00s", in: 2000...2009))
        XCTAssertTrue(MixFit.says("10s", in: 2000...2029))
        XCTAssertEqual(MixFit.decades(in: nineties), ["90s"])
        XCTAssertEqual(MixFit.decades(in: 1995...2019), ["00s", "10s"])
        XCTAssertEqual(MixFit.decades(in: 1994...1997), [])
        XCTAssertEqual(MixFit.touched(by: 1994...2003), ["90s", "2000s"])
        XCTAssertEqual(MixFit.isDated(tags(["rock": 1, "80s": 0.6, "classic rock": 0.5]), in: 1980...1989), true)
        XCTAssertEqual(MixFit.isDated(tags(["classic rock": 1, "70s": 0.5, "80s": 0.2]), in: 1980...1989), false, "a song of the 70s, played through the 80s")
        XCTAssertNil(MixFit.isDated(tags(["rock": 1]), in: 1980...1989))
    }

    func testAMixIsNamedAfterItsPicks() {
        var form = MixForm()
        XCTAssertFalse(form.isValid)
        (form.genres, form.moods) = (["dub", "house"], [.chill])
        XCTAssertEqual(form.shownName, "Dub · House Mix")
        form.name = "  Late "
        XCTAssertEqual(form.shownName, "Late")
        var other = form
        other.genres.reverse()
        XCTAssertEqual(form.key, other.key)
        form = MixForm()
        form.seeds = [.init(artist: "Low", title: "Words"), .init(artist: "Low", title: "Sunflower")]
        XCTAssertEqual(form.shownName, "Like Words + 1 more")
        (form.new, form.length) = (0.85, 40)
        XCTAssertEqual(form.places.new, 34)
        XCTAssertEqual(form.places.own, 6)
    }

    func testSongsAreComparedByTheirWords() {
        XCTAssertEqual(SongWords.key("B & A", "Don't Stop (feat. X) [Live]"), "a, b|don't stop")
        XCTAssertEqual(SongWords.key("The Beatles", "Something ft. Someone"), "the beatles|something")
        XCTAssertTrue(SongWords.isBlank(SongWords.key("Low", "(Intro)")))
        XCTAssertEqual(SongWords.name("[bsd.u]"), SongWords.name("BSD.U"))
        XCTAssertEqual(SongWords.name("The Cure"), "cure")
        XCTAssertEqual(SongWords.name("†††"), "†††")
    }

    // MARK: Say it

    private func read(_ text: String) -> [SayIt.Chip] { SayIt.read(text).chips }

    func testWhatIsTypedIsRead() {
        XCTAssertEqual(read("shoegaze from the 80s"), [.genre("shoegaze"), .years(1980, 1989)])
        XCTAssertEqual(read("disco from the 70s"), [.genre("disco"), .years(1970, 1979)])
        XCTAssertEqual(read("lofi hip hop"), [.genre("lo-fi"), .genre("hip-hop")])
        XCTAssertEqual(read("Drum & Bass"), [.genre("drum and bass")])
        XCTAssertEqual(read("dnb"), [.genre("drum and bass")])
        XCTAssertEqual(read("some R&B please"), [.genre("r&b")])
        XCTAssertEqual(read("rap"), [.genre("rap")])
        XCTAssertEqual(read("trip hop"), [.genre("trip-hop")])
        XCTAssertEqual(read("indie rock"), [.genre("indie rock")])
        XCTAssertEqual(read("dream pop and pop"), [.genre("dream pop"), .genre("pop")])
        XCTAssertEqual(read("sad hip-hop"), [.mood(.melancholy), .genre("hip-hop")])
        XCTAssertEqual(read("chillout"), [.mood(.chill)])
        XCTAssertEqual(read("ambient"), [.genre("ambient")], "a genre before a feeling")
        XCTAssertEqual(read("soul"), [.genre("soul")])
        XCTAssertEqual(SayIt.read("grunge and post-punk and psychedelic rock").unknown, [])
        XCTAssertEqual(SayIt.read("   "), SayIt.Read())
    }

    func testYearsArtistsAndWhatIsNotUnderstood() {
        XCTAssertEqual(read("1994-2003"), [.years(1994, 2003)])
        XCTAssertEqual(read("2003 to 1994"), [.years(1994, 2003)])
        XCTAssertEqual(read("1990s"), [.years(1990, 1999)])
        XCTAssertEqual(read("'10s"), [.years(2010, 2019)])
        XCTAssertEqual(read("nineties"), [.years(1990, 1999)])
        XCTAssertEqual(read("1977"), [.years(1977, 1977)])
        XCTAssertEqual(read("70s and 80s punk"), [.genre("punk"), .years(1970, 1989)])
        XCTAssertEqual(SayIt.read("jazz like MF DOOM", artists: ["MF DOOM", "Slowdive"]).chips, [.genre("jazz"), .artist("MF DOOM")])
        let odd = SayIt.read("shoegaze for rainy bicycles")
        XCTAssertEqual(odd.chips, [.genre("shoegaze")])
        XCTAssertEqual(odd.unknown, ["rainy", "bicycles"])
    }

    func testGenresAreShownWell() {
        XCTAssertEqual(["hip-hop", "r&b", "drum and bass", "idm", "k-pop", "singer-songwriter"].map(GenreNames.shown), ["Hip-Hop", "R&B", "Drum and Bass", "IDM", "K-Pop", "Singer-Songwriter"])
    }
}
