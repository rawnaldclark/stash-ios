import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import StashKit

/// Add to YouTube Music, against a made-up YouTube: from Android's YouTubeMusicPlaylistExportTest and ExportedYouTubePlaylistSyncTest.
final class AddToYouTubeTests: XCTestCase {
    /// Takes videos as YouTube does: a list with one it doesn't like is refused whole.
    private final class Tube: PlaylistMaker, @unchecked Sendable {
        private let lock = NSLock()
        private var lists: [(name: String, videos: [String])] = [], calls = 0
        var bad: Set<String> = [], isDown = false, fails: Set<Int> = []

        var made: [(name: String, videos: [String])] { lock.withLock { lists } }
        var asked: Int { lock.withLock { calls } }

        private func answer(_ videos: [String]) -> PlaylistEdit? {
            calls += 1
            return isDown || fails.contains(calls) ? .failed : bad.isDisjoint(with: videos) ? nil : .refused
        }
        func make(_ name: String, with videos: [String]) async -> PlaylistEdit {
            lock.withLock {
                if let no = answer(videos) { return no }
                lists.append((name, videos))
                return .done("PL\(lists.count)")
            }
        }
        func add(_ videos: [String], to playlist: String) async -> PlaylistEdit {
            lock.withLock {
                if let no = answer(videos) { return no }
                lists[Int(playlist.dropFirst(2))! - 1].videos += videos.filter { !lists[Int(playlist.dropFirst(2))! - 1].videos.contains($0) }
                return .done(playlist)
            }
        }
    }

    private func video(_ n: Int) -> String { String(format: "video%06d", n) }
    private func song(_ n: Int, known: Bool = true) -> AddToYouTube.Song {
        AddToYouTube.Song(Track(title: "Song \(n)", artist: "Act \(n)", durationMs: 200_000, fileName: ""), video: known ? video(n) : nil)
    }
    private let nobody: @Sendable (SyncedSong) async throws -> String = { _ in throw SoundProblem.noMatch }

    func testALongListGoesInPartsAndInOrder() async {
        let tube = Tube(), copy = AddToYouTube(tube, find: nobody), told = Told()
        let outcome = await copy.add((1...130).map { song($0) } + [song(7)], as: " Late <3 Drives ", made: { await told.add($0) }, progress: { _ in await told.count() })
        XCTAssertEqual(outcome, .made(playlist: "PL1", added: 130, missing: []))
        XCTAssertEqual(outcome.address, "https://music.youtube.com/playlist?list=PL1")
        XCTAssertEqual(outcome.text, "Added 130 songs to a private playlist on YouTube Music.")
        XCTAssertEqual(tube.made[0].name, "Late ‹3 Drives")
        XCTAssertEqual(tube.made[0].videos, (1...130).map(video), "the one that is in it twice stands there once")
        XCTAssertEqual(tube.asked, 3)
        let (names, looked) = await (told.names, told.looked)
        XCTAssertEqual(names, ["PL1"])
        XCTAssertEqual(looked, 131)
    }
    private actor Told {
        var names: [String] = [], looked = 0
        func add(_ name: String) { names.append(name) }
        func count() { looked += 1 }
    }

    func testOthersAreLookedForAndNeverGuessed() async {
        let tube = Tube(), wanted = video(2)
        let copy = AddToYouTube(tube) { asked in
            XCTAssertEqual(asked.song.durationMs, 200_000)
            switch asked.song.title {
            case "Song 2": return wanted
            case "Song 3": throw URLError(.timedOut)
            default: throw SoundProblem.noMatch
            }
        }
        let outcome = await copy.add([song(1), song(2, known: false), song(3, known: false), song(4, known: false)], as: "Mine")
        XCTAssertEqual(tube.made[0].videos, [video(1), video(2)])
        XCTAssertEqual(outcome.missing.map(\.why), [.failed, .notFound])
        XCTAssertEqual(outcome.missing.map(\.song.words), ["Act 3 - Song 3", "Act 4 - Song 4"])
        XCTAssertEqual(outcome.text, "Added 2 songs to a private playlist on YouTube Music. 1 song couldn't be looked up or added just now.")
        XCTAssertEqual(outcome.missingTitle, "Not added")
    }

    /// One deleted video keeps no other out, neither among the first ones nor later.
    func testARefusedVideoIsFound() async {
        let tube = Tube(), copy = AddToYouTube(tube, find: nobody)
        tube.bad = [video(3), video(77)]
        let outcome = await copy.add((1...120).map { song($0) }, as: "Mine")
        XCTAssertEqual(tube.made.count, 1)
        XCTAssertEqual(tube.made[0].videos, (1...120).filter { $0 != 3 && $0 != 77 }.map(video))
        guard case .made(_, let added, let missing) = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(added, 118)
        XCTAssertEqual(missing.map(\.why), [.refused, .refused])
        XCTAssertLessThan(tube.asked, 32)
        XCTAssertEqual(outcome.text, "Added 118 songs to a private playlist on YouTube Music. YouTube Music didn't take 2 other songs.")

        // A list that is full of them doesn't make for hundreds of requests.
        let full = Tube()
        full.bad = Set((1...400).map(video))
        let none = await AddToYouTube(full, find: nobody).add((1...400).map { song($0) }, as: "Mine")
        XCTAssertLessThanOrEqual(full.asked, 2 + 8 + 100)
        XCTAssertEqual(none.missing.count, 400)
    }

    func testWhatGoesWrongIsSaid() async {
        let tube = Tube()
        let none = await AddToYouTube(tube, find: nobody).add([song(1, known: false)], as: "Mine")
        XCTAssertEqual(none.text, "None of these songs were found on YouTube Music, so no playlist was made.")
        XCTAssertEqual(none.missingTitle, "Not found on YouTube Music")
        XCTAssertTrue(none.isError)
        let away = await AddToYouTube(tube, find: { _ in throw URLError(.notConnectedToInternet) }).add([song(1, known: false)], as: "Mine")
        XCTAssertEqual(away.text, "Couldn't reach YouTube Music. Check your connection and try again.")
        XCTAssertEqual(tube.asked, 0, "and no empty playlist is made")
        tube.isDown = true
        let down = await AddToYouTube(tube, find: nobody).add([song(1)], as: "Mine")
        XCTAssertEqual(down, .failed)
        XCTAssertNil(down.address)
        tube.isDown = false
        // The second part got lost on the way: what is there stays, and the rest is named.
        tube.fails = [3]
        let half = await AddToYouTube(tube, find: nobody).add((1...60).map { song($0) }, as: "Mine")
        XCTAssertEqual(half.missing.count, 10)
        XCTAssertEqual(half.missing.first?.why, .failed)
    }

    func testAPlaylistThereHoldsFiveThousand() async {
        let outcome = await AddToYouTube(Tube(), find: nobody).add((1...5_002).map { song($0) }, as: "")
        guard case .made(_, let added, let missing) = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(added, 5_000)
        XCTAssertEqual(missing.map(\.why), [.tooMany, .tooMany])
    }

    /// The very requests, as YouTube Music's own page makes them.
    func testWhatYouTubeIsAsked() async throws {
        final class Net: @unchecked Sendable { var asked: [(path: String, body: [String: Any])] = [], code = 200, answer = "{}" }
        let net = Net()
        let client = YouTubeMusicClient(cookies: try XCTUnwrap(YouTubeCookies("SAPISID=pretend; SID=x")), send: { request in
            let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
            net.asked.append((request.url!.path, body))
            return (Data(net.answer.utf8), HTTPURLResponse(url: request.url!, statusCode: net.code, httpVersion: nil, headerFields: nil)!)
        })
        net.answer = #"{"playlistId":"PLnew"}"#
        var edit = await client.make("Mine", with: ["a", "b"])
        XCTAssertEqual(edit, .done("PLnew"))
        XCTAssertEqual(net.asked[0].path, "/youtubei/v1/playlist/create")
        XCTAssertEqual(net.asked[0].body["privacyStatus"] as? String, "PRIVATE")
        XCTAssertEqual(net.asked[0].body["videoIds"] as? [String], ["a", "b"])
        _ = await client.make("Mine", with: [])
        XCTAssertNil(net.asked[1].body["videoIds"])
        net.answer = #"{"status":"STATUS_SUCCEEDED"}"#
        edit = await client.add(["c"], to: "VLPLnew")
        XCTAssertEqual(edit, .done("VLPLnew"))
        XCTAssertEqual(net.asked[2].path, "/youtubei/v1/browse/edit_playlist")
        XCTAssertEqual(net.asked[2].body["playlistId"] as? String, "PLnew")
        XCTAssertEqual((net.asked[2].body["actions"] as? [[String: String]])?.first, ["action": "ACTION_ADD_VIDEO", "addedVideoId": "c", "dedupeOption": "DEDUPE_OPTION_SKIP"])
        net.answer = #"{"status":"STATUS_FAILED"}"#
        edit = await client.add(["c"], to: "PLnew")
        XCTAssertEqual(edit, .failed)
        for (code, expected) in [(400, PlaylistEdit.refused), (401, .failed), (429, .failed), (500, .failed)] {
            net.code = code
            edit = await client.add(["c"], to: "PLnew")
            XCTAssertEqual(edit, expected)
        }
        XCTAssertEqual(net.asked.count, 8, "none of them is sent twice")
    }

    /// A sync leaves the copy out while its original is here, and brings it once that is gone.
    func testTheCopyDoesNotComeBackBesideItsOriginal() throws {
        let store = try LibraryStore(path: ":memory:"), day = Date(timeIntervalSince1970: 1_797_500_000)
        let mine = try XCTUnwrap(try store.makePlaylist("Late Drives", with: [], at: day)), mix = try store.addMix(MixForm(), at: day)
        try store.keep(copy: "VLPLcopy", of: .playlist(mine))
        try store.keep(copy: "PLmix", of: .mix(mix))
        let listed = Remote([RemotePlaylist(id: "PLcopy", name: "Late Drives", count: 3), RemotePlaylist(id: "PLmix", name: "Rainy", count: 3), RemotePlaylist(id: "PLother", name: "Other", count: 3)], isComplete: true)
        func names() throws -> [String] { try store.playlists().filter { $0.service == "youtubeMusic" }.map(\.name) }
        XCTAssertEqual(try store.list(listed, kind: .playlist, of: "youtubeMusic", at: day), 1)
        XCTAssertEqual(try names(), ["Other"])
        try store.removePlaylist(mine)
        try store.deleteMix(mix)
        XCTAssertEqual(try store.list(listed, kind: .playlist, of: "youtubeMusic", at: day), 2)
        XCTAssertEqual(Set(try names()), ["Late Drives", "Rainy", "Other"])
    }
}
