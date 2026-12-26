import XCTest
@testable import StashKit

final class MixDraftTests: XCTestCase {
    func testAThirdGenreTakesThePlaceOfTheFirst() {
        var draft = MixDraft()
        XCTAssertFalse(draft.form.isValid)
        for genre in ["dub", "jazz", "house"] { draft.toggle(genre: genre) }
        XCTAssertEqual(draft.form.genres, ["jazz", "house"])
        draft.toggle(genre: "jazz")
        draft.toggle(mood: .chill)
        XCTAssertEqual(draft.form.genres, ["house"])
        XCTAssertEqual(draft.form.shownName, "House · Chill Mix")
    }

    func testDecadesStretchAndComeOff() {
        var draft = MixDraft()
        func years(_ taps: Int...) -> ClosedRange<Int>? {
            for t in taps { draft.tap(decade: t) }
            return draft.form.years
        }
        XCTAssertEqual(years(1980), 1980...1989)
        XCTAssertEqual(years(2000), 1980...2009)
        XCTAssertTrue(draft.has(decade: 1990))
        XCTAssertFalse(draft.has(decade: 1970))
        XCTAssertEqual(years(1990), 1990...1999, "one in the middle is picked alone")
        XCTAssertEqual(years(1970), 1970...1999)
        XCTAssertEqual(years(1970), 1980...1999)
        XCTAssertEqual(years(1990), 1980...1989)
        XCTAssertNil(years(1980))
        draft.set(years: 1950...2029)
        XCTAssertNil(draft.form.years, "all of them is any time")
        draft.set(years: 1975...1983)
        XCTAssertEqual(years(1980), 1975...1989)
    }

    func testYearsAreShownAsDecadesWhereTheyAre() {
        XCTAssertEqual([1990...1999, 1970...1999, 2000...2009, 1994...1994, 1975...1983].map(MixDraft.shown), ["90s", "70s-90s", "00s", "1994", "1975-1983"])
    }

    func testFiveSongsAtMostAndTheSameOneOnce() {
        var draft = MixDraft()
        for n in 1...6 { draft.toggle(.init(artist: "Low", title: "Song \(n)")) }
        XCTAssertTrue(draft.isFull)
        XCTAssertFalse(draft.has(.init(artist: "Low", title: "Song 6")))
        XCTAssertTrue(draft.has(.init(artist: "LOW", title: "Song 1")))
        draft.toggle(.init(artist: "low", title: "Song 1"))
        XCTAssertEqual(draft.form.seeds.count, 4)
        XCTAssertFalse(draft.isFull)
    }

    func testNewWordsReplaceTheOldOnesPicksAndNotTheTappedOnes() {
        var draft = MixDraft()
        draft.toggle(genre: "jazz")
        draft.say("shoegaze from the 80s")
        XCTAssertEqual(draft.form.genres, ["jazz", "shoegaze"])
        XCTAssertEqual(draft.form.years, 1980...1989)
        draft.say("chill blorp")
        XCTAssertEqual(draft.form.genres, ["jazz"])
        XCTAssertEqual(draft.form.moods, [.chill])
        XCTAssertNil(draft.form.years)
        XCTAssertEqual(draft.unknown, ["blorp"])
        draft.say("")
        XCTAssertEqual(draft.form.genres, ["jazz"])
        XCTAssertEqual(draft.form.moods, [])
    }
}
