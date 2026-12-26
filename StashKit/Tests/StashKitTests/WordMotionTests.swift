import XCTest
@testable import StashKit

final class WordMotionTests: XCTestCase {
    private let word = Lyrics.Syllable("word", 1000, 1600), held = Lyrics.Syllable("love", 1000, 3250)

    func testTheLightRunsThroughAWordWithoutAJump() {
        XCTAssertEqual(WordLook.of(word, at: 999), WordLook())
        XCTAssertEqual(WordLook.of(word, at: 1600), WordLook(light: 1, scale: 1, drop: 0, glow: 0))
        let looks = stride(from: 990, through: 1610, by: 5).map { WordLook.of(word, at: $0) }
        for (a, b) in zip(looks, looks.dropFirst()) {
            XCTAssertGreaterThanOrEqual(b.light, a.light)
            XCTAssertEqual(a.scale, b.scale, accuracy: 0.004)
            XCTAssertEqual(a.drop, b.drop, accuracy: 0.003)
            XCTAssertTrue((0...1).contains(b.glow))
        }
        XCTAssertGreaterThan(looks.map(\.scale).max()!, 1.04)
        XCTAssertLessThan(WordLook.of(Lyrics.Syllable("a", 0, 100), at: 70).scale, 1.01, "a short word doesn't swell")
        XCTAssertEqual(WordLook.still(word, at: 1001).light, 1)
    }

    func testAHeldWordGoesLetterByLetter() {
        XCTAssertTrue(WordLook.isHeld(held))
        XCTAssertFalse(WordLook.isHeld(word))
        XCTAssertFalse(WordLook.isHeld(Lyrics.Syllable("حبيبي", 0, 5000)))
        // Four letters share two seconds.
        let second = WordLook.letters(held, at: 1750)
        XCTAssertEqual(second.map { $0.light > 0.99 }, [true, false, false, false])
        XCTAssertTrue(second[1].light > 0 && second[1].light < 1)
        XCTAssertGreaterThan(second[1].scale, second[0].scale)
        XCTAssertEqual(second[3], WordLook())
        XCTAssertTrue(WordLook.letters(held, at: 3100).allSatisfy { $0.light == 1 })
        XCTAssertEqual(WordLook.letters(held, at: 3250), [WordLook](repeating: WordLook(light: 1, scale: 1, drop: 0, glow: 0), count: 4))
    }

    func testTheDotsComeUpOneByOne() {
        XCTAssertEqual(WordLook.dots(from: 0, to: 6550, at: 3000), [1, 0.5, 0])
        XCTAssertEqual(WordLook.dots(from: 0, to: 6550, at: 6100), [1, 1, 1])
    }

    func testTheLineOverTheCoverLightsUpWordByWord() {
        let rows = Lyrics(lrc: "[00:00.00]one two three four\n[00:05.00]then this\n[00:30.00]\n[00:40.00]last").body.rows
        XCTAssertEqual(rows[0].lit(at: 0).map(\.light), [0.38, 0.38, 0.38, 0.38])
        // Four words share 4.3 of its 5 seconds.
        let half = rows[0].lit(at: 2150)
        XCTAssertEqual(half.map(\.text), ["one", "two", "three", "four"])
        XCTAssertEqual(half.map(\.light), [1, 1, 0.38, 0.38])
        XCTAssertEqual(rows[0].lit(at: 4400).map(\.light), [1, 1, 1, 1])
        // A long line is sung in its first eight seconds at the latest.
        XCTAssertEqual(rows[1].lit(at: 5000 + 6880).map(\.light), [1, 1])
        XCTAssertEqual(rows[2].lit(at: 31_000), [])
        let sung = Lyrics(ttml: #"<tt><body><div><p begin="1s" end="3s"><span begin="1s" end="2s">for</span><span begin="2s" end="3s">ward</span></p></div></body></tt>"#).body.rows
        XCTAssertEqual(sung[0].lit(at: 1500), [.init(text: "for", isPart: true, light: 0.69), .init(text: "ward", isPart: false, light: 0.38)])
    }

    func testTheDirectionComesFromTheLinesOwnLetters() {
        let rows = Lyrics(lrc: "[00:00.00](x) hello\n[00:01.00]- حبيبي hey\n[00:02.00]123").body.rows
        XCTAssertEqual(rows.map(\.isRightToLeft), [false, true, false])
    }

    func testALineBreaksBetweenWordsAndBetweenCharactersThatStandAlone() {
        func words(_ s: [Lyrics.Syllable]) -> [String] { Lyrics.Voice(syllables: s, from: 0, to: 9).words.map { $0.syllables.map(\.text).joined(separator: "-") + ($0.isJoined ? "+" : "") } }
        XCTAssertEqual(words([.init("to", isPart: true, 0, 1), .init("day", 1, 2), .init("then", 2, 3)]), ["to-day", "then"])
        XCTAssertEqual(words([.init("夜", isPart: true, 0, 1), .init("に", isPart: true, 1, 2), .init("駆", 2, 3), .init("last", isPart: true, 3, 4)]), ["夜+", "に+", "駆", "last"])
    }
}
