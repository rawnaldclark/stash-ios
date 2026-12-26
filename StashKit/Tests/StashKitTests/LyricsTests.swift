import XCTest
@testable import StashKit

final class LyricsTests: XCTestCase {
    // MARK: LRC

    func testTimesOfEveryKindAndSeveralForOneLine() {
        let read = LRC.read("[ar:Somebody]\n[00:10.50]one\n[00:01.5]two\n[01:02:03]three\n[100:00]four\n[00:20.00][00:30.123]twice\nno time\n[xx:10]no\n")
        XCTAssertEqual(read.map(\.at), [1500, 10_500, 20_000, 30_123, 62_030, 6_000_000])
        XCTAssertEqual(read.map(\.text), ["two", "one", "twice", "twice", "three", "four"])
    }

    func testAnOffsetAndEmptyLines() {
        let read = LRC.read("[offset:+500]\n[00:00.20]a\n[00:05.00]b\n[00:05.00]\n[00:08.00]\n")
        XCTAssertEqual(read, [.init(at: 0, text: "a"), .init(at: 4500, text: "b"), .init(at: 7500, text: "")])
        XCTAssertEqual(LRC.read("[00:01.00]\n[00:02.00]  "), [], "nothing is sung")
    }

    func testLongRestsAreRowsAndBreathsAreNot() {
        let rows = LyricsRow.rows(of: LRC.read("[00:12.00]a\n[00:15.00]\n[00:16.00]b\n[00:20.00]\n[00:21.00]\n[00:40.00]c\n[00:45.00]"))
        XCTAssertEqual(rows.map(\.text), ["", "a", "b", "", "c", ""])
        XCTAssertEqual(rows.map(\.from), [0, 12_000, 16_000, 20_000, 40_000, 45_000])
        XCTAssertEqual(rows.map(\.isRest), [true, false, false, true, false, true])
        XCTAssertNil(rows[5].to)
        XCTAssertEqual(LyricsRow.current(in: rows, at: 15_500), 1, "a breath doesn't put the line out")
        XCTAssertEqual(LyricsRow.current(in: rows, at: 25_000), 3)
        XCTAssertEqual(rows[3].progress(at: 30_000), 0.5)
        XCTAssertNil(rows[5].progress(at: 50_000))
    }

    // MARK: TTML

    private func tt(_ body: String, timing: String = "Word") -> String {
        #"<tt xmlns="http://www.w3.org/ns/ttml" xmlns:itunes="http://music.apple.com/lyric-ttml-internal" xmlns:ttm="http://www.w3.org/ns/ttml#metadata" itunes:timing="\#(timing)"><body><div>\#(body)</div></body></tt>"#
    }

    func testWordsAndTheirParts() throws {
        let lines = try XCTUnwrap(TTML.read(tt(#"""
            <p begin="1.0" end="4.5" ttm:agent="v1"><span begin="1.0" end="1.4">Hel</span><span begin="1.4" end="2.0">lo</span> <span begin="2.0" end="2.5">you,</span><span begin="2.5" end="3">there</span><span ttm:role="x-bg" begin="3" end="5"><span begin="3" end="4">(oh</span> <span begin="4" end="5">oh)</span></span></p>
            <p begin="0:10" end="0:12" ttm:agent="v2"><span begin="0:10" end="0:12">Yes</span></p>
            """#)))
        XCTAssertEqual(lines[0].lead.text, "Hello you, there")
        XCTAssertEqual(lines[0].lead.syllables.map(\.isPart), [true, false, false, false], "a comma ends a word")
        XCTAssertEqual(lines[0].lead.syllables[1], .init("lo", 1400, 2000))
        XCTAssertEqual(lines[0].backing.map(\.text), ["oh oh"])
        XCTAssertEqual(lines[0].lead.to, 5000, "a line lasts as long as what is sung behind it")
        XCTAssertEqual(lines.map(\.isOpposite), [false, true])
        let rows = LyricsRow.rows(of: lines)
        XCTAssertEqual(rows.map(\.isRest), [false, true, false])
        XCTAssertEqual([rows[1].from, rows[1].to], [5000, 10_000])
        XCTAssertEqual(TTML.lrc(lines), "[00:01.00]Hello you, there\n[00:10.00]Yes")
    }

    func testAnUntimedWordSharesItsLinesTimeAndAnEchoIsSungBehindIt() throws {
        let line = try XCTUnwrap(TTML.read(tt(#"<p begin="10s" end="20s">ab abcdef (hey)</p>"#, timing: "Line"))?.first)
        XCTAssertEqual(line.lead.syllables, [.init("ab", 10_000, 12_500), .init("abcdef", 12_500, 20_000)])
        XCTAssertEqual(line.backing.map(\.text), ["hey"])
        XCTAssertFalse(TTML.isWordTimed(tt("", timing: "Line")))
        XCTAssertTrue(TTML.isWordTimed(tt("")))
    }

    func testWhatCannotBeReadIsNothing() {
        XCTAssertNil(TTML.read("<tt"))
        XCTAssertNil(TTML.read(tt("<p>words</p>", timing: "None")))
        XCTAssertNil(TTML.read(tt("")))
        XCTAssertNil(TTML.read(#"<!DOCTYPE x [<!ENTITY a SYSTEM "file:///etc/passwd">]>"# + tt(#"<p begin="1" end="2">&a;</p>"#)))
        XCTAssertEqual(["1:02.5", "62.5s", "62500ms", "1.5m", "00:01:02:10", "x", "-1"].map(TTML.time), [62_500, 62_500, 62_500, 90_000, 62_000, nil, nil])
    }

    // MARK: What is shown

    func testTheBestOfWhatThereIs() {
        var lyrics = Lyrics(plain: "a\n b \n\n\n\nc", lrc: "[00:01.00]a\n[00:05.00]\n[00:09.00]b", ttml: tt(#"<p begin="1" end="2">x</p>"#))
        guard case .words = lyrics.body else { return XCTFail() }
        lyrics.ttml = "<html>"
        guard case .lines(let rows) = lyrics.body else { return XCTFail() }
        XCTAssertEqual(rows.count, 3)
        XCTAssertEqual(lyrics.toCopy, "a\n\nb")
        lyrics.lrc = "words without times"
        XCTAssertEqual(lyrics.body, .plain(["a", "b", "", "", "", "c"]))
        XCTAssertEqual(lyrics.toCopy, "a\nb\n\nc")
        XCTAssertEqual(Lyrics(isInstrumental: true).body, .instrumental)
        XCTAssertEqual(Lyrics().body, .none)
        XCTAssertNil(Lyrics(isInstrumental: true).toCopy)
    }

    func testOffsetsHoldTheWordsBackAndATappedLineStartsAsItIsHeard() {
        XCTAssertEqual(Lyrics.clock(10, offsets: 300, 200), 9500)
        XCTAssertEqual(Lyrics.clock(0.1, offsets: 300), 0)
        XCTAssertEqual(Lyrics.seek(to: 9500, offsets: 300, 200), 10)
        XCTAssertEqual(Lyrics.clock(100, offsets: 59_000, 9000), 40_000)
    }
}
