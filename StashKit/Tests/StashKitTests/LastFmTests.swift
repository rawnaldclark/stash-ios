import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import StashKit

/// Last.fm (behind Stash's server, and itself) and MusicBrainz, as a test needs them: what they list, and what was asked. A thing nobody put here is "not
/// found". Its clock only moves when a test or a wait moves it.
final class MusicWorld: @unchecked Sendable {
    typealias Song = LastFm.Song
    private let lock = NSLock()
    private var answers: [String: String] = [:], asked: [URLRequest] = [], at = Date(timeIntervalSince1970: 1_796_500_000)
    /// The statuses the server gives before it answers.
    private var trouble: [Int] = []
    private var recordings: [(match: (String) -> Bool, answers: [[(String, String, String)]?])] = []
    private(set) var waited = 0.0

    var now: Date { lock.withLock { at } }
    func pass(_ seconds: Double) { lock.withLock { at += seconds } }
    /// Every question passes this much time.
    var takes = 0.0
    var questions: [URLRequest] { lock.withLock { asked } }
    func count(_ method: String, of host: String? = nil) -> Int {
        questions.filter { q in (host == nil || q.url!.host == host) && Self.fields(q)["method"]?.lowercased() == method.lowercased() }.count
    }
    static func fields(_ r: URLRequest) -> [String: String] {
        let form = r.httpBody.map { String(decoding: $0, as: UTF8.self) } ?? URLComponents(url: r.url!, resolvingAgainstBaseURL: false)?.percentEncodedQuery ?? ""
        return Dictionary(form.split(separator: "&").map { pair in
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            return (String(parts[0]), String(parts.last ?? "").removingPercentEncoding ?? "")
        }) { a, _ in a }
    }

    private func set(_ method: String, _ about: [String], _ answer: String) { lock.withLock { answers[([method] + about).joined(separator: "|").lowercased()] = answer } }
    private static func rows(_ songs: [Song]) -> String {
        songs.map { #"{"name":"\#($0.title)","playcount":"\#($0.plays)","match":\#($0.match),"artist":{"name":"\#($0.artist)"}}"# }.joined(separator: ",")
    }
    private static func tags(_ t: [String: Double]) -> String {
        #"{"toptags":{"tag":[\#(t.sorted { $0.value > $1.value }.map { #"{"name":"\#($0.key)","count":\#(Int($0.value * 100))}"# }.joined(separator: ","))]}}"#
    }

    func songs(tagged tag: String, _ songs: [Song]) { set("tag.gettoptracks", [tag], #"{"tracks":{"track":[\#(Self.rows(songs))]}}"#) }
    func artists(tagged tag: String, _ names: String...) { set("tag.gettopartists", [tag], #"{"topartists":{"artist":[\#(names.map { #"{"name":"\#($0)"}"# }.joined(separator: ","))]}}"#) }
    func songs(of artist: String, _ songs: [Song]) { set("artist.gettoptracks", [artist], #"{"toptracks":{"track":[\#(Self.rows(songs))]}}"#) }
    func songs(like song: Song, _ songs: [Song]) { set("track.getsimilar", [song.artist, song.title], #"{"similartracks":{"track":[\#(Self.rows(songs))]}}"#) }
    func artists(like artist: String, _ names: String...) { set("artist.getsimilar", [artist], #"{"similarartists":{"artist":[\#(names.map { #"{"name":"\#($0)","match":"0.9"}"# }.joined(separator: ","))]}}"#) }
    func tags(of song: Song, _ t: [String: Double]) { set("track.gettoptags", [song.artist, song.title], Self.tags(t)) }
    func tags(ofArtist artist: String, _ t: [String: Double]) { set("artist.gettoptags", [artist], Self.tags(t)) }
    func about(_ song: Song, art: String, ms: Int) {
        set("track.getinfo", [song.artist, song.title], ##"{"track":{"name":"\##(song.title)","duration":"\##(ms)","album":{"image":[{"#text":"\##(art)","size":"extralarge"},{"#text":"","size":"mega"}]}}}"##)
    }
    func artists(of user: String, _ names: String...) { set("user.gettopartists", [user], #"{"topartists":{"artist":[\#(names.map { #"{"name":"\#($0)"}"# }.joined(separator: ","))]}}"#) }
    /// Who is like an artist, the nearest first.
    func artists(like artist: String, all names: [String]) {
        set("artist.getsimilar", [artist], #"{"similarartists":{"artist":[\#(names.enumerated().map { #"{"name":"\#($1)","match":"\#(max(0.05, 1 - Double($0) * 0.01))"}"# }.joined(separator: ","))]}}"#)
    }
    func say(_ method: String, _ answer: String) { set(method, [], answer) }
    func fail(_ statuses: Int...) { lock.withLock { trouble = statuses } }

    /// An artist on MusicBrainz, and whom they are also: name, kind of relation, and whether that is a person.
    func people(_ artist: String, id: String, isPerson: Bool = true, _ related: [(name: String, id: String, relation: String, isPerson: Bool)]) {
        let rows = related.map { #"{"type":"\#($0.relation)","artist":{"id":"\#($0.id)","name":"\#($0.name)","type":"\#($0.isPerson ? "Person" : "Group")"}}"# }.joined(separator: ",")
        lock.withLock {
            answers["people|" + artist.lowercased()] = #"{"artists":[{"id":"\#(id)","score":100,"name":"\#(artist)","type":"\#(isPerson ? "Person" : "Group")"}]}"#
            answers["people|" + id] = #"{"id":"\#(id)","name":"\#(artist)","relations":[\#(rows)]}"#
        }
    }

    /// What MusicBrainz says to a question like this, the newest rule first: artist, title, date. Nil is "busy"; several are given in turn.
    func recordings(where match: @escaping (String) -> Bool, _ answers: [(String, String, String)]?...) { lock.withLock { recordings.insert((match, answers), at: 0) } }

    private func answer(_ r: URLRequest) throws -> (Data, HTTPURLResponse) {
        try lock.withLock {
            asked.append(r)
            at += takes
            func give(_ status: Int, _ body: String) -> (Data, HTTPURLResponse) { (Data(body.utf8), HTTPURLResponse(url: r.url!, statusCode: status, httpVersion: nil, headerFields: nil)!) }
            let f = Self.fields(r)
            if r.url!.host == "musicbrainz.org" {
                if r.url!.path.contains("/artist") {
                    let about = f["query"].map { String($0.dropFirst(8).dropLast()).lowercased() } ?? r.url!.lastPathComponent
                    return give(200, answers["people|" + about] ?? #"{"artists":[]}"#)
                }
                guard let n = recordings.firstIndex(where: { $0.match(f["query"] ?? "") }) else { return give(200, #"{"count":0,"recordings":[]}"#) }
                let list = recordings[n].answers.count > 1 ? recordings[n].answers.removeFirst() : recordings[n].answers.first ?? nil
                guard let list else { return give(503, "busy") }
                let rows = list.map { #"{"score":100,"title":"\#($0.1)","first-release-date":"\#($0.2)","artist-credit":[{"name":"\#($0.0)"}]}"# }
                return give(200, #"{"count":\#(rows.count),"recordings":[\#(rows.joined(separator: ","))]}"#)
            }
            if !trouble.isEmpty { return give(trouble.removeFirst(), #"{"error":"upstream_error"}"#) }
            let method = f["method"] ?? ""
            // Only a tag's first page has songs, unless a test says otherwise.
            if f["page"] != nil { return give(200, #"{"tracks":{"track":[]}}"#) }
            let about = [f["tag"], f["artist"], f["track"], f["user"]].compactMap { $0 }
            return answers[([method] + about).joined(separator: "|").lowercased()].map { give(200, $0) } ?? answers[method.lowercased()].map { give(200, $0) }
                ?? give(404, #"{"error":6,"message":"not found"}"#)
        }
    }

    func lastFm(key: String = "k", secret: String = "s", server: String = "https://server.test/lastfm", path: String? = nil) -> LastFm {
        LastFm(LastFmKeys(key: key, secret: secret, server: server, version: "0.2")!, path: path, send: { try self.answer($0) }, now: { self.now }, rest: { self.wait($0) })
    }
    var musicBrainz: MusicBrainz { MusicBrainz(send: { try self.answer($0) }, now: { self.now }, rest: { self.wait($0) }) }
    private func wait(_ seconds: Double) { lock.withLock { at += seconds; waited += seconds } }
}

final class LastFmTests: XCTestCase {
    func testQuestionsGoToStashsServerAndAnswersAreKeptForAWeek() async throws {
        let world = MusicWorld(), path = NSTemporaryDirectory() + UUID().uuidString
        world.songs(of: "Sigur Rós", [.init("Sigur Rós", "Hoppípolla", plays: 12)])
        let first = try await world.lastFm(path: path).topSongs(of: "Sigur Rós", 5)
        XCTAssertEqual(first, [.init("Sigur Rós", "Hoppípolla", plays: 12)])
        let asked = try XCTUnwrap(world.questions.first)
        XCTAssertEqual(asked.url?.host, "server.test")
        XCTAssertNil(MusicWorld.fields(asked)["api_key"], "the server has its own")
        XCTAssertEqual(asked.value(forHTTPHeaderField: "X-Stash-Version"), "0.2")

        let again = world.lastFm(path: path), kept = try await again.topSongs(of: "Sigur Rós", 5)
        XCTAssertEqual(kept, first)
        XCTAssertEqual(world.questions.count, 1)
        world.pass(8 * 86_400)
        _ = try await again.topSongs(of: "Sigur Rós", 5)
        XCTAssertEqual(world.questions.count, 2)
    }

    func testNothingFoundIsRememberedAndNotAskedElsewhere() async throws {
        let world = MusicWorld(), lastFm = world.lastFm(path: NSTemporaryDirectory() + UUID().uuidString)
        for _ in 0..<2 {
            do { _ = try await lastFm.tags(of: .init("Nobody", "Nothing")); XCTFail("found something") } catch { XCTAssertEqual(error as? LastFmProblem, .said(6)) }
        }
        XCTAssertEqual(world.questions.count, 1)
    }

    func testWhenTheServerIsDownLastFmItselfIsAsked() async throws {
        let world = MusicWorld(), lastFm = world.lastFm()
        world.artists(like: "Low", "Codeine")
        world.fail(502)
        let found = try await lastFm.artists(like: "Low", 5)
        XCTAssertEqual(found, ["Codeine"])
        XCTAssertEqual(world.questions.map { $0.url!.host }, ["server.test", "ws.audioscrobbler.com"])
        XCTAssertEqual(MusicWorld.fields(world.questions[1])["api_key"], "k")
    }

    func testASourceThatSaysToSlowDownIsLeftAlone() async throws {
        let world = MusicWorld(), lastFm = world.lastFm(key: "", secret: "")
        world.fail(429)
        for _ in 0..<3 { do { _ = try await lastFm.artists(like: "Low", 5); XCTFail("answered") } catch { XCTAssertEqual(error as? LastFmProblem, .slowDown) } }
        XCTAssertEqual(world.questions.count, 1)
        world.pass(61)
        world.artists(like: "Low", "Codeine")
        let found = try await lastFm.artists(like: "Low", 5)
        XCTAssertEqual(found, ["Codeine"])
    }

    func testTagsAreMeasuredAgainstTheMostUsedOneAndACoverIsTheSharpOne() async throws {
        let world = MusicWorld(), lastFm = world.lastFm(), song = LastFm.Song("Low", "Words")
        world.tags(of: song, ["Slowcore": 0.5, "sad": 0.1])
        world.about(song, art: "https://lastfm.freetls.fastly.net/i/u/300x300/abc123.png", ms: 345_000)
        let tags = try await lastFm.tags(of: song), about = try await lastFm.about(.init("Low - Topic", "Words (Official Video)"))
        XCTAssertEqual(tags, [SongTag("slowcore", 1), SongTag("sad", 0.2)])
        XCTAssertEqual(about.art, "https://lastfm.freetls.fastly.net/i/u/770x0/abc123.jpg")
        XCTAssertEqual(about.durationMs, 345_000)
        world.about(.init("Low", "None"), art: "https://lastfm.freetls.fastly.net/i/u/300x300/2a96cbd8b46e442fc41c2b86b821562f.png", ms: 0)
        let none = try await lastFm.about(.init("Low", "None"))
        XCTAssertNil(none.art)
        XCTAssertNil(none.durationMs)
    }

    func testABuildWithNothingToAskWith() {
        XCTAssertNil(LastFmKeys(key: "", secret: "", server: "", version: "1"))
        XCTAssertEqual(LastFmKeys(key: "", secret: "", server: "https://server.test/lastfm", version: "1")?.canConnect, false)
        XCTAssertEqual(LastFmKeys(key: "a", secret: "b", server: "", version: "1")?.canConnect, true)
    }
}
