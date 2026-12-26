import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import StashKit

final class LyricsFinderTests: XCTestCase {
    /// The sites. Each path's answer is a status and a text; what isn't there is "not found".
    private final class Sites: @unchecked Sendable {
        private let lock = NSLock()
        private var answers: [(String, Int, String)] = [], asked: [URL] = []
        var clock = Date(timeIntervalSince1970: 1_800_000_000)

        func answer(_ place: String, _ text: String, _ status: Int = 200) { lock.withLock { answers.removeAll { $0.0 == place }; answers.append((place, status, text)) } }
        var questions: [String] { lock.withLock { asked.map { ($0.host ?? "") + $0.path } } }
        func query(_ name: String, of place: String) -> String? {
            lock.withLock { asked.last { $0.absoluteString.contains(place) } }.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == name }?.value }
        }
        func forget() { lock.withLock { asked = [] } }

        var send: Send {
            { request in
                let url = request.url!
                let (status, text) = self.lock.withLock { () -> (Int, String) in
                    self.asked.append(url)
                    return self.answers.filter { url.absoluteString.contains($0.0) }.max { $0.0.count < $1.0.count }.map { ($0.1, $0.2) } ?? (404, "")
                }
                if status == 0 { throw URLError(.timedOut) }
                return (Data(text.utf8), HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!)
            }
        }
    }

    private var sites: Sites!
    private var path = ""
    private var store: LibraryStore!
    private var song: Track!
    private var video: String?
    private static let words = #"<tt xmlns:itunes="i" itunes:timing="Word"><body><div><p begin="1" end="3"><span begin="1" end="2">Two</span> <span begin="2" end="3">words</span></p></div></body></tt>"#
    private static let found = #"{"results":[{"trackId":11,"trackName":"Words (Live)","artistName":"Low","trackTimeMillis":300000},{"trackId":12,"trackName":"Words","artistName":"Low","trackTimeMillis":201000}]}"#

    override func setUpWithError() throws {
        sites = Sites()
        // KuGou has nothing, and says so.
        sites.answer("kugou.com", "{}")
        path = NSTemporaryDirectory() + UUID().uuidString + ".db"
        store = try LibraryStore(path: path)
        song = try store.add(Track(title: "Words", artist: "Low", durationMs: 200_400, fileName: "a"))
    }

    private func finder() throws -> LyricsFinder {
        let sites = sites!, video = video
        return try LyricsFinder(path: path, version: "1", send: sites.send, youTube: { _ in video }, now: { sites.clock })
    }

    private func lrclib(_ lrc: String) { sites.answer("lrclib.net/api/get", #"{"plainLyrics":"Two words","syncedLyrics":"\#(lrc)","instrumental":false}"#) }

    func testApplesComeFirstWithATimeForEachWord() async throws {
        sites.answer("itunes.apple.com", Self.found)
        sites.answer("apple-music/cache/12", Self.words)
        let finder = try finder(), lyrics = try await finder.find(song)
        XCTAssertEqual(lyrics.source, "apple-ttml")
        XCTAssertEqual(lyrics.plain, "Two words")
        XCTAssertEqual(lyrics.lrc, "[00:01.00]Two words")
        XCTAssertEqual(sites.query("term", of: "itunes"), "Words Low")
        XCTAssertFalse(sites.questions.contains { $0.contains("lrclib") })

        // Kept with the song, for the next start too.
        sites.forget()
        let next = try self.finder(), kept = await next.kept(for: song)
        XCTAssertEqual(kept, lyrics)
        XCTAssertEqual(sites.questions, [])
    }

    func testApplesInsideJSON() async throws {
        sites.answer("itunes.apple.com", Self.found)
        sites.answer("apple-music/lyrics", String(decoding: try JSONSerialization.data(withJSONObject: ["type": "TTML", "content": Self.words]), as: UTF8.self))
        let lyrics = try await finder().find(song)
        XCTAssertNotNil(lyrics.ttml)
    }

    func testLRCLIBIsNextAndTheSitesWithWordTimesAreAskedOnceMore() async throws {
        lrclib("[00:01.00]Two words")
        let finder = try finder(), lyrics = try await finder.find(song)
        XCTAssertEqual(lyrics.source, "lrclib")
        XCTAssertEqual(sites.query("duration", of: "api/get"), "200")

        sites.answer("lrc.red/api/v1", #"{"results":[{"timing_type":"line","isrc":"USAAA0000001","track_name":"Words","artist_name":"Low"},{"timing_type":"word","isrc":"usaaa0000002","track_name":"Words","artist_name":"Low","duration":201},{"timing_type":"word","isrc":"USAAA0000003","track_name":"Words","artist_name":"Low","duration":240}]}"#)
        sites.answer("lyrics-storage.binimum.org/USAAA0000002", Self.words)
        await finder.setOffset(300, of: song)
        let better = try await finder.withWordTimes(song)
        XCTAssertEqual(better?.source, "binimum")
        XCTAssertEqual(better?.offsetMs, 300, "the listener's own setting stays")
        let once = try await finder.withWordTimes(song), kept = await finder.kept(for: song)
        XCTAssertNil(once, "once a song")
        XCTAssertEqual(kept, better)
    }

    func testTheSearchTakesOnlyWhatIsAsLongAndNamedTheSame() async throws {
        sites.answer("lrclib.net/api/search", #"[{"trackName":"Words","artistName":"Low","duration":150.0,"plainLyrics":"another"},{"trackName":"Words","artistName":"Low","duration":203.5,"plainLyrics":"these"},{"trackName":"Swords","artistName":"Slow Dive","duration":200.0,"plainLyrics":"no"}]"#)
        let lyrics = try await finder().find(song)
        XCTAssertEqual(lyrics.plain, "these")
        XCTAssertEqual(LyricsSites.likeness("martha", "marhta"), 0.9611, accuracy: 0.0001)
        XCTAssertEqual(LyricsSites.likeness("low words", "x"), 0)
    }

    func testKuGou() async throws {
        sites.answer("kugou.com", "", 404)
        let sheet = "[00:00.10]作词 : 某人\n[00:01.00]Two words\n[00:05.00]She said: hello\n[00:09.00]More\n[00:12.00]Produced by : X"
        sites.answer("mobileservice.kugou.com", #"{"data":{"info":[{"hash":"h1","duration":200,"songname":"Other","singername":"Low"},{"hash":"h2","duration":203,"songname":"Words","singername":"Low"}]}}"#)
        sites.answer("lyrics.kugou.com/search", #"{"candidates":[{"id":"5","accesskey":"k","song":"Words","singer":"Low"},{"id":"6","accesskey":"o","product_from":"官方推荐歌词","song":"Words","singer":"Low"}]}"#)
        sites.answer("lyrics.kugou.com/download", #"{"content":"\#(Data(sheet.utf8).base64EncodedString())"}"#)
        let lyrics = try await finder().find(song)
        XCTAssertEqual(lyrics.source, "kugou")
        XCTAssertEqual(lyrics.plain, "Two words\nShe said: hello\nMore")
        XCTAssertEqual(sites.query("hash", of: "kugou.com/search"), "h2")
        XCTAssertEqual(sites.query("id", of: "download"), "6", "its own editors' first")
        XCTAssertTrue(LyricsSites.isSame(WordsWanted(Track(title: "Fearless", artist: "Jay Chou", durationMs: 0, fileName: "")), "Fearless", "周杰伦"))
        XCTAssertFalse(LyricsSites.isSame(WordsWanted(Track(title: "霍元甲", artist: "Jay Chou", durationMs: 0, fileName: "")), "Fearless", "周杰伦"))
    }

    func testAVideosWordsAndNoWordsAtAll() async throws {
        video = "Plain\nwords"
        let listed = try store.file([RemoteTrack(id: "vid", title: "Song", artists: ["A"], album: "", durationMs: 1000)], from: "youtubeMusic")[0], stream = Track(streaming: listed)
        let finder = try finder(), lyrics = try await finder.find(stream)
        XCTAssertEqual(lyrics.source, "innertube")
        // Its file has them too, once there is one.
        try store.db.run("UPDATE songs SET track_id = ? WHERE id = ?", [.int(song.id), .int(listed.id)])
        let kept = await finder.kept(for: song)
        XCTAssertEqual(kept?.plain, "Plain\nwords")
    }

    func testNoneIsKeptAndAskedAgainAMonthLater() async throws {
        let finder = try finder(), none = try await finder.find(song)
        XCTAssertEqual(none, Lyrics())
        let kept = await finder.kept(for: song)
        XCTAssertEqual(kept, Lyrics())
        sites.clock += 31 * 86_400
        let old = await finder.kept(for: song)
        XCTAssertNil(old)
    }

    func testASiteThatIsDownIsNotNoLyrics() async throws {
        sites.answer("lrclib.net", "", 503)
        let finder = try finder()
        do {
            _ = try await finder.find(song)
            XCTFail("nobody could say")
        } catch { XCTAssertEqual(error as? LyricsProblem, .refused(503)) }
        let kept = await finder.kept(for: song)
        XCTAssertNil(kept)
        // Another site's answer is one.
        video = "Words"
        sites.answer("itunes.apple.com", "", 0)
        sites.answer("lrclib.net", #"{"instrumental":true}"#)
        let lyrics = try await self.finder().find(song)
        XCTAssertEqual(lyrics.body, .instrumental)
    }

    func testASiteThatDoesNotAnswerIsLeftAloneForAWhile() async throws {
        sites.answer("itunes.apple.com", "", 0)
        sites.answer("lrc.red", "", 429)
        let finder = try finder()
        for _ in 0..<5 { _ = try? await finder.find(song) }
        XCTAssertEqual(sites.questions.filter { $0.contains("itunes") }.count, 3)
        XCTAssertEqual(sites.questions.filter { $0.contains("lrc.red") }.count, 1)
        sites.clock += 601
        _ = try? await finder.find(song)
        XCTAssertEqual(sites.questions.filter { $0.contains("itunes") }.count, 4)
    }

    func testAPlusInATitleArrivesAsOne() async throws {
        let plus = try store.add(Track(title: "1+1", artist: "A & B", durationMs: 1000, fileName: "p"))
        _ = try await finder().find(plus)
        XCTAssertEqual(sites.query("track_name", of: "api/get"), "1+1")
        XCTAssertEqual(sites.query("artist_name", of: "api/get"), "A & B")
    }
}
