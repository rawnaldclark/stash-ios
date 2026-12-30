import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import StashKit

final class VersionsTests: XCTestCase {
    private func version(_ id: String, _ seconds: Int = 0, _ title: String = "Reckoner", isSong: Bool = true) -> SongVersion {
        SongVersion(song: RemoteTrack(id: id, title: title, artists: ["Radiohead"], durationMs: seconds * 1000), isSong: isSong)
    }

    func testOnlyVersionsOfTheSongStay() {
        let titles = ["Reckoner", "Reckoner (Live)", "Radiohead - Reckoner (Official Video)", "Reckoner - From The Basement", "Nude", "Codex", "The Reckoning", "RECKONER cover"]
        let found = titles.enumerated().map { version("v\($0)", 0, $1) }
        let kept = [0, 1, 2, 3, 7].map { found[$0] }
        for (title, artist) in [("Reckoner", "Radiohead"), ("Radiohead - Reckoner (Official Video)", "Radiohead"), ("Reckoner - 2011 Remaster", "Radiohead"), ("Reckoner (feat. Somebody)", "Radiohead")] {
            XCTAssertEqual(SongVersion.only(found, of: title, by: artist), kept, title)
        }
        // One title inside another counts only by whole words, and in one piece.
        XCTAssertEqual(SongVersion.only([version("a", 0, "All I Need Tonight"), version("b", 0, "All That I Need")], of: "All I Need", by: "Radiohead").map(\.id), ["a"])
        // Nothing to look for, and one that is found twice.
        XCTAssertEqual(SongVersion.only(found + [found[0]], of: "???", by: "Radiohead"), found)
    }

    func testTheRows() {
        let found = [version("a", 290), version("b", 297), version("c", 283), version("d", 400), version("e")]
        let rows = VersionRows(found, length: 290_000, now: "b", nowLength: 1)
        XCTAssertEqual(rows.playing?.id, "b")
        XCTAssertEqual(rows.playingOff, 7)
        XCTAssertEqual(rows.others.map(\.id), ["a", "c", "d", "e"])
        XCTAssertEqual(rows.others.map(\.off), [0, -7, 110, nil])
        XCTAssertFalse(rows.others.contains(where: \.isClosest), "one has the same length")
        // Without that one the nearest is marked, the first of two.
        XCTAssertEqual(VersionRows([version("c", 283), version("b", 297)], length: 290_000, now: nil).others.map(\.isClosest), [true, false])
        // But not one that is far off, nor any beside a song that plays at its own length.
        XCTAssertFalse(VersionRows([version("d", 301)], length: 290_000, now: nil).others[0].isClosest)
        XCTAssertFalse(VersionRows([version("b", 297)], length: 290_000, now: "x", nowLength: 291_000).others[0].isClosest)
        XCTAssertEqual(VersionRows([], length: 0, now: "x", nowLength: 5).playingOff, nil)
        XCTAssertEqual([2, -1, 7, -7].map { VersionRows.words($0) }, ["Same length", "Same length", "+7 s", "\u{2212}7 s"])
        XCTAssertNil(VersionRows.words(nil))
        XCTAssertEqual(version("a").line, "Song · Radiohead")
    }

    /// Uploads count among the videos, podcasts never do.
    func testTheTwoSearches() async throws {
        func row(_ id: String, _ kind: String, _ second: [String]) -> String {
            let runs = second.map { #"{"text":"\#($0)"}"# }.joined(separator: #",{"text":" • "},"#)
            return #"{"musicResponsiveListItemRenderer":{"playlistItemData":{"videoId":"\#(id)"},"overlay":{"watchEndpoint":{"videoId":"\#(id)","watchEndpointMusicSupportedConfigs":{"watchEndpointMusicConfig":{"musicVideoType":"MUSIC_VIDEO_TYPE_\#(kind)"}}}},"flexColumns":[{"musicResponsiveListItemFlexColumnRenderer":{"text":{"runs":[{"text":"Reckoner","navigationEndpoint":{"watchEndpoint":{"videoId":"\#(id)"}}}]}}},{"musicResponsiveListItemFlexColumnRenderer":{"text":{"runs":[\#(runs)]}}}]}}"#
        }
        let videos = [row("aaaaaaaaaaa", "OMV", ["Radiohead", "9.1M views", "4:51"]), row("bbbbbbbbbbb", "UGC", ["Somebody", "12K views", "5:02"]), row("ccccccccccc", "PODCAST_EPISODE", ["Someone", "1:02:03"])]
        let answer = #"{"contents":{"tabbedSearchResultsRenderer":{"tabs":[{"tabRenderer":{"content":{"sectionListRenderer":{"contents":[{"musicShelfRenderer":{"contents":[\#(videos.joined(separator: ","))]}}]}}}}]}}}"#
        let youtube = YouTubeSound(send: { request in (Data(answer.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!) })
        let found = try await youtube.videoVersions("Radiohead Reckoner")
        XCTAssertEqual(found.map(\.id), ["aaaaaaaaaaa", "bbbbbbbbbbb"])
        XCTAssertEqual(found.map(\.song.durationMs), [291_000, 302_000])
        XCTAssertEqual(found.map(\.isSong), [false, false])
        let songs = try await youtube.songVersions("Radiohead Reckoner")
        XCTAssertEqual(songs.map(\.id), ["aaaaaaaaaaa"])
        XCTAssertEqual(YouTubeSound.words(for: "Reckoner ", by: "Radiohead"), "Radiohead Reckoner")
    }
}
