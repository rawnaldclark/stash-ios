import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import StashKit

/// YouTube, answering as the test says: by app name for the player, "search" for a search, "file" for the sound's last byte.
private actor FakeYouTube {
    var answers: [String: (Int, String)] = [:]
    private(set) var asked: [String] = []
    private(set) var bodies: [JSON] = []
    func set(_ key: String, _ body: String) { answers[key] = (200, body) }
    func set(_ key: String, _ status: Int, _ body: String) { answers[key] = (status, body) }
    func clear() { asked = []; bodies = [] }

    func answer(_ r: URLRequest) throws -> (Data, HTTPURLResponse) {
        let body = r.httpBody.flatMap { JSON($0) }
        if let body { bodies.append(body) }
        let client = body?["context"]?["client"]
        let key = r.url!.path.hasSuffix("search") ? (body?["params"] == nil ? "search all" : "search")
            : r.url!.path.hasSuffix("player") ? (client?["clientName"]?.text ?? "") : "file"
        asked.append(key)
        guard let (status, text) = answers[key] else { throw URLError(.badServerResponse) }
        return (Data(text.utf8), HTTPURLResponse(url: r.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }
}

final class YouTubeSoundTests: XCTestCase {
    private let youtube = FakeYouTube()
    private func sound(now: @escaping @Sendable () -> Date = { Date() }) -> YouTubeSound { YouTubeSound(send: { [youtube] in try await youtube.answer($0) }, now: now) }

    /// A recorded piece of a search, put back where YouTube has it: a "Songs" shelf, or a section for each row.
    private func recorded(_ name: String) throws -> String {
        let text = try String(contentsOf: XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures")), encoding: .utf8)
        let sections = text.hasPrefix("[") ? text : #"[{"musicShelfRenderer":\#(text)}]"#
        return #"{"contents":{"tabbedSearchResultsRenderer":{"tabs":[{"tabRenderer":{"content":{"sectionListRenderer":{"contents":\#(sections)}}}}]}}}"#
    }
    private func wanted(_ title: String, _ artist: String, _ ms: Int = 0, service: String = "spotify", id: String = "s") -> SyncedSong {
        SyncedSong(id: 1, service: service, song: RemoteTrack(id: id, title: title, artists: [artist], durationMs: ms), trackID: nil)
    }
    private static func playable(_ url: String) -> String {
        """
        {"responseContext":{"visitorData":"V1"},"playabilityStatus":{"status":"OK"},"streamingData":{"adaptiveFormats":[
         {"mimeType":"audio/webm; codecs=\\"opus\\"","bitrate":160000,"url":"https://v.example/opus"},
         {"mimeType":"audio/mp4; codecs=\\"mp4a.40.5\\"","bitrate":50000,"url":"https://v.example/low"},
         {"mimeType":"audio/mp4; codecs=\\"mp4a.40.2\\"","bitrate":190000,"url":"https://v.example/drc","isDrc":true},
         {"mimeType":"audio/mp4; codecs=\\"mp4a.40.2\\"","bitrate":180000,"url":"https://v.example/dub","audioTrack":{"audioIsDefault":false}},
         {"mimeType":"audio/mp4; codecs=\\"mp4a.40.2\\"","bitrate":170000},
         {"mimeType":"audio/mp4; codecs=\\"mp4a.40.2\\"","bitrate":130000,"url":"\(url)","contentLength":"1000"}]}}
        """
    }
    private static func refused(_ status: String, _ why: String) -> String { #"{"playabilityStatus":{"status":"\#(status)","reason":"\#(why)"}}"# }

    func testRecordedSearchesAreRead() throws {
        func read(_ name: String) throws -> [RemoteTrack] { YouTubeSound.songs(try XCTUnwrap(JSON(Data(recorded(name).utf8)))) }
        let shelf = try read("search_songs_shelf_live")
        XCTAssertEqual(shelf.map(\.id), ["Ba1mzFtR_Zk", "jXX93PprOMQ", "-fKJLtBYCAo", "JRW5TbVApFw", "L3HuPWCaIrU"])
        XCTAssertEqual(shelf.map(\.artists), [["Insaneintherainmusic"], ["The Deku Trio", "GameChops", "Unplugged"], ["Nuovi Venti Saxophone Quartet"], ["JAŸ-Z"],
                                              ["Yeahman", "Hajna", "Mina Shankha"]])
        // "4:44" is an album there, not a length.
        XCTAssertEqual(shelf.map(\.album), ["Mii Channel Theme", "Mii Channel Jazz", "Nuovi Venti Saxophone Quartet", "4:44", "Ostriconi (Remixes)"])
        XCTAssertEqual(shelf.map(\.durationMs), [313_000, 163_000, 81_000, 232_000, 362_000])
        // Signed out, rows carry no length. A listener's upload and a podcast are left out.
        let flat = try read("search_flat_live_rows")
        XCTAssertEqual(flat.map(\.id), ["Ba1mzFtR_Zk", "jXX93PprOMQ"])
        XCTAssertEqual(flat.map(\.artists), [["Insaneintherainmusic"], ["The Deku Trio", "GameChops", "Unplugged"]])
        XCTAssertEqual(flat.map(\.durationMs), [0, 0])
    }

    func testASongIsFoundInARecordedSearch() async throws {
        let text = try recorded("search_songs_shelf_live"), listed = YouTubeSound.songs(try XCTUnwrap(JSON(Data(text.utf8))))
        await youtube.set("search", text)
        await youtube.set("search all", "{}")
        let sound = sound(), first = try XCTUnwrap(listed.first)
        let found = try await sound.video(of: wanted(first.title, first.artists[0], first.durationMs))
        XCTAssertTrue(listed.contains { $0.id == found })
        let body = await youtube.bodies[0]
        XCTAssertEqual(body["query"]?.text, "\(first.artists[0]) \(first.title)")
        XCTAssertNil(body["context"]?["client"]?["visitorData"])

        // Not there: everything is searched too, then it is said so.
        do { _ = try await sound.video(of: wanted("Not A Song Anyone Made", "Nobody")); XCTFail() } catch { XCTAssertEqual(error as? SoundProblem, .noMatch) }
        let asked = await youtube.asked
        XCTAssertEqual(asked, ["search", "search", "search all"])
    }

    /// An address that stopped working: the apps that gave nothing yet come first, those that did last.
    func testAskedAgainAnotherAppGivesTheFile() async throws {
        for (app, url) in [("IOS_PRODUCER", "p"), ("VISIONOS", "v"), ("ANDROID_VR", "a")] { await youtube.set(app, Self.playable("https://\(url).example/aac")) }
        await youtube.set("IOS", Self.refused("LOGIN_REQUIRED", "Sign in to confirm you’re not a bot"))
        await youtube.set("file", 206, "x")
        let sound = sound()
        var hosts: [String?] = []
        for again in [false, true, true, true, false] { hosts.append(try await sound.file(of: "dQw4w9WgXcQ", again: again).url.host) }
        XCTAssertEqual(hosts, ["p.example", "v.example", "a.example", "p.example", "p.example"])
        // Another song starts with the app that served last, and knows nothing of this one's.
        let other = try await sound.file(of: "aaaaaaaaaaa", again: true)
        XCTAssertEqual(other.url.host, "p.example")
    }

    /// One of YouTube's apps is told it of each file, another of the song (as both answered on 2026-12-31).
    func testHowLoudYouTubeSaysASongIs() throws {
        let plain = Self.playable("https://v.example/aac")
        func loudness(_ answer: String) throws -> Loudness? { YouTubeSound.best(try XCTUnwrap(JSON(Data(answer.utf8))))?.loudness }
        let ofTheSong = plain.replacingOccurrences(of: #""streamingData""#, with: #""playerConfig":{"audioConfig":{"loudnessDb":0.9899998,"perceptualLoudnessDb":-13.01}},"streamingData""#)
        XCTAssertEqual(try XCTUnwrap(loudness(ofTheSong)).lufs, -13.01, accuracy: 0.001)
        let ofTheFile = ofTheSong.replacingOccurrences(of: #""bitrate":130000"#, with: #""bitrate":130000,"loudnessDb":4.5"#)
        XCTAssertEqual(try XCTUnwrap(loudness(ofTheFile)).lufs, -9.5, "the file's own counts first")
        XCTAssertNil(try loudness(plain))
    }

    func testAYouTubeSongIsItsOwnVideo() async throws {
        let id = try await sound().video(of: wanted("T", "A", service: "youtubeMusic", id: "dQw4w9WgXcQ"))
        XCTAssertEqual(id, "dQw4w9WgXcQ")
        let asked = await youtube.asked
        XCTAssertEqual(asked, [])
    }

    func testTheBestPlainAACIsTakenAndTheAppThatGaveItIsAskedFirst() async throws {
        // The first app's file plays a megabyte and then refuses; the second's is fine.
        await youtube.set("IOS_PRODUCER", Self.refused("LOGIN_REQUIRED", "Sign in to confirm you’re not a bot"))
        await youtube.set("VISIONOS", Self.playable("https://v.example/aac"))
        await youtube.set("file", 206, "x")
        let sound = sound()
        let file = try await sound.file(of: "dQw4w9WgXcQ")
        XCTAssertEqual(file.url.absoluteString, "https://v.example/aac")
        XCTAssertEqual(file.request.value(forHTTPHeaderField: "Range"), "bytes=0-999")
        _ = try await sound.file(of: "dQw4w9WgXcQ")
        let asked = await youtube.asked, last = await youtube.bodies.last
        XCTAssertEqual(asked, ["IOS_PRODUCER", "VISIONOS", "file", "VISIONOS", "file"])
        XCTAssertEqual(last?["context"]?["client"]?["visitorData"]?.text, "V1")
    }

    func testAFileThatStopsPartwayIsPassedOver() async throws {
        for app in ["IOS_PRODUCER", "VISIONOS", "ANDROID_VR", "IOS"] { await youtube.set(app, Self.playable("https://v.example/aac")) }
        await youtube.set("file", 403, "")
        do { _ = try await sound().file(of: "dQw4w9WgXcQ"); XCTFail() } catch { XCTAssertEqual(error as? SoundProblem, .refused("")) }
        let asked = await youtube.asked
        XCTAssertEqual(asked.filter { $0 == "file" }.count, 4)
    }

    func testRefusals() async throws {
        // Gone: the other apps aren't asked.
        await youtube.set("IOS_PRODUCER", Self.refused("ERROR", "This video is unavailable"))
        do { _ = try await sound().file(of: "dQw4w9WgXcQ"); XCTFail() } catch { XCTAssertEqual(error as? SoundProblem, .refused("This video is unavailable")) }
        var asked = await youtube.asked
        XCTAssertEqual(asked, ["IOS_PRODUCER"])

        // Every app asks whether it's a bot: that is about this song, and the next one may play. After three in a row YouTube is left
        // alone for four minutes.
        func setBotChecks() async {
            for app in ["IOS_PRODUCER", "VISIONOS", "ANDROID_VR", "IOS"] { await youtube.set(app, Self.refused("LOGIN_REQUIRED", "Sign in to confirm you're not a bot")) }
        }
        let clock = Clock(), sound = sound(now: { clock.date })
        func ask(_ expected: SoundProblem) async {
            do { _ = try await sound.file(of: "dQw4w9WgXcQ"); XCTFail() } catch { XCTAssertEqual(error as? SoundProblem, expected) }
        }
        await youtube.clear()
        await setBotChecks()
        await ask(.botCheck)
        await ask(.botCheck)
        await youtube.set("IOS_PRODUCER", Self.playable("https://v.example/aac"))
        await youtube.set("file", 206, "x")
        _ = try await sound.file(of: "dQw4w9WgXcQ")
        await setBotChecks()
        for _ in 0..<3 { await ask(.botCheck) }
        asked = await youtube.asked
        XCTAssertEqual(asked.count, 2 * 4 + 2 + 3 * 4)
        await ask(.busy)
        clock.date += 200
        await ask(.busy)
        asked = await youtube.asked
        XCTAssertEqual(asked.count, 22, "YouTube isn't asked")
        clock.date += 60
        await ask(.botCheck)
        await youtube.set("IOS_PRODUCER", 429, "")
        await ask(.busy)
        asked = await youtube.asked
        XCTAssertEqual(asked.count, 27)
    }
}

private final class Clock: @unchecked Sendable { var date = Date(timeIntervalSince1970: 1_800_000_000) }

final class DownloadQueueTests: XCTestCase {
    private var store: LibraryStore!
    private var queue: DownloadQueue!

    override func setUpWithError() throws {
        let path = NSTemporaryDirectory() + "stash-\(UUID().uuidString).db"
        store = try LibraryStore(path: path)
        queue = try DownloadQueue(path: path)
        // Two playlists that share "b"; "q" isn't kept on the phone yet.
        try store.list(Remote(["p", "q"].map { RemotePlaylist(id: $0, name: $0.uppercased()) }, isComplete: true), kind: .playlist, of: "spotify", at: Date())
        for (n, ids) in [["a", "b", "a"], ["b", "c"]].enumerated() {
            let songs = ids.map { RemoteTrack(id: $0, title: "Song " + $0, artists: ["A"], durationMs: 200_000) }
            try store.fill(try store.playlists()[n], with: Remote(songs, isComplete: true), at: Date())
        }
    }

    private func turn(_ name: String, _ on: Bool) throws { try store.setOn(XCTUnwrap(store.playlists().first { $0.ref == name }).id, on) }
    private func waiting() async throws -> [String] { try await queue.waiting().map(\.song.song.id) }
    private func track(_ title: String, _ file: String) -> Track { Track(title: title, artist: "A", durationMs: 200_500, fileName: file, format: "AAC") }

    func testTheQueueIsWhatTheKeptPlaylistsMiss() async throws {
        var ids = try await waiting()
        XCTAssertEqual(ids, [])
        try turn("p", true)
        try turn("q", true)
        ids = try await waiting()
        XCTAssertEqual(ids, ["a", "b", "c"], "each once, in the playlists' order")
        let names = try await queue.waiting().map(\.playlist)
        XCTAssertEqual(names, ["P", "P", "Q"])

        let next = try await queue.next(), a = try XCTUnwrap(next)
        let second = try await queue.next(), b = try XCTUnwrap(second)
        XCTAssertEqual([a.song.song.id, b.song.song.id], ["a", "b"])
        ids = try await waiting()
        XCTAssertEqual(ids, ["c"])
        await queue.release(b.id)
        ids = try await waiting()
        XCTAssertEqual(ids, ["b", "c"])
        let added = try await queue.finish(a.id, with: track("Song a", "1.m4a"))
        XCTAssertNotNil(added)
        let again = try await queue.finish(a.id, with: track("Song a", "2.m4a"))
        XCTAssertNil(again, "it has its file already")
        XCTAssertEqual(try store.tracks().map(\.fileName), ["1.m4a"])
        XCTAssertEqual(try store.playlists()[0].onPhone, 2, "it is in the playlist twice")

        // Switched off: what waited no longer does, what is here stays.
        try turn("p", false)
        ids = try await waiting()
        XCTAssertEqual(ids, ["b", "c"])
        XCTAssertEqual(try store.tracks().count, 1)
    }

    func testFailuresWaitForARetryAndTheListenersOwnRemovalsForTheirPlaylist() async throws {
        try turn("p", true)
        try turn("q", true)
        let songs = try await queue.waiting().map(\.id)
        try await queue.fail(songs[0], because: "Not on YouTube Music")
        try await queue.cancel(songs[1])
        var ids = try await waiting()
        XCTAssertEqual(ids, ["c"])
        var counts = try await queue.counts()
        XCTAssertEqual([counts.waiting, counts.failed], [1, 1])
        let ended = try await queue.ended()
        XCTAssertEqual(ended.map(\.state), [.failed("Not on YouTube Music")])

        try await queue.retry()
        ids = try await waiting()
        XCTAssertEqual(ids, ["a", "c"], "what the listener took off stays off")
        try turn("q", true)
        ids = try await waiting()
        XCTAssertEqual(ids, ["a", "b", "c"])
        try await queue.cancelAll()
        counts = try await queue.counts()
        XCTAssertEqual([counts.waiting, counts.failed], [0, 0])
    }

    /// A song YouTube won't give now doesn't hold up the others: it is handed out again only in the next round, and after them.
    func testASongYouTubeRefusesGoesBehindTheOthers() async throws {
        try turn("p", true)
        try turn("q", true)
        func next() async throws -> Download {
            let found = try await queue.next()
            return try XCTUnwrap(found)
        }
        let a = try await next()
        XCTAssertEqual(a.song.song.id, "a")
        var times = await queue.setAside(a.id, refused: true)
        XCTAssertEqual(times, 1)
        let b = try await next()
        XCTAssertEqual(b.song.song.id, "b")
        // Waits for YouTube too, but YouTube hasn't refused it.
        times = await queue.setAside(b.id)
        XCTAssertEqual(times, 0)
        let c = try await next()
        XCTAssertEqual(c.song.song.id, "c")
        await queue.release(c.id)
        let again = try await next()
        XCTAssertEqual(again.id, c.id, "only what is set aside is passed over")
        var none = try await queue.next()
        XCTAssertNil(none)
        await queue.lookAgain(all: false)
        none = try await queue.next()
        XCTAssertNil(none, "their round isn't over")
        let ids = try await waiting()
        XCTAssertEqual(ids, ["b", "a"], "the page shows them in the order they come")

        await queue.lookAgain()
        await queue.release(c.id)
        for expected in ["b", "c", "a"] {
            let song = try await next()
            XCTAssertEqual(song.song.song.id, expected)
        }
        times = await queue.setAside(a.id, refused: true)
        XCTAssertEqual(times, 2)
        await queue.passOver([b.id, c.id])
        await queue.release(b.id)
        let passed = try await queue.next()
        XCTAssertNil(passed)
        // Failed and asked for again by the listener: like any other.
        try await queue.fail(a.id, because: "YouTube asked us to wait")
        try await queue.retry(a.id)
        let retried = try await next()
        XCTAssertEqual(retried.id, a.id)
    }

    /// The iPhone's backup has the list of songs but not the downloaded files: on a phone restored from it they come in again.
    func testDownloadedFilesThatAreGoneAreWantedAgainAndKeepWhatTheListenerMadeOfThem() async throws {
        let mine = try store.add(track("Song b", "mine.flac"))
        try turn("p", true)
        try turn("q", true)
        var added: [String: Track] = [:]
        for name in ["a", "c"] {
            let next = try await queue.next(), song = try XCTUnwrap(next)
            XCTAssertEqual(song.song.song.id, name, "b is the listener's own file")
            added[name] = try await queue.finish(song.id, with: track("Song " + name, name + ".m4a"))
        }
        XCTAssertEqual(try store.downloadedFiles(), ["a.m4a", "c.m4a"])
        let a = try XCTUnwrap(added["a"]), day = Date(timeIntervalSince1970: 1000)
        try store.setLiked(a.id, at: day)
        try store.countPlay(a.id)
        // "c" is no longer in a playlist that is kept, but it was on the phone.
        try turn("q", false)

        try store.wantAgain(["a.m4a", "c.m4a"])
        XCTAssertEqual(try store.tracks().map(\.id), [mine.id])
        XCTAssertEqual(try store.downloadedFiles(), [])
        await queue.lookAgain()
        let ids = try await waiting()
        XCTAssertEqual(ids, ["a", "c"])
        let next = try await queue.next(), song = try XCTUnwrap(next)
        let back = try await queue.finish(song.id, with: track("Song a", "new.m4a"))
        XCTAssertEqual(back?.likedAt, day)
        XCTAssertEqual(back?.playCount, 1)
        XCTAssertEqual(try XCTUnwrap(back).addedAt.timeIntervalSince1970, a.addedAt.timeIntervalSince1970, accuracy: 0.001)
        XCTAssertEqual(try store.tracks().first { $0.fileName == "new.m4a" }?.likedAt, day)
        XCTAssertEqual(try store.downloadedFiles(), ["new.m4a"])
    }

    /// A song that was downloaded and deleted, and then found in the listener's own files: theirs belongs in the backup.
    func testTheListenersOwnFileIsNotADownloadedOne() async throws {
        try turn("p", true)
        let next = try await queue.next(), a = try XCTUnwrap(next)
        let added = try await queue.finish(a.id, with: track("Song a", "1.m4a"))
        try store.remove(XCTUnwrap(added).id)
        _ = try store.add(track("Song a", "mine.flac"))
        try turn("p", true)
        await queue.lookAgain()
        _ = try await queue.next()
        XCTAssertNotNil(try store.songs(in: store.playlists()[0].id)[0].trackID, "it is the listener's file now")
        XCTAssertEqual(try store.downloadedFiles(), [])
    }

    func testADeletedSongIsNotDownloadedBack() async throws {
        try turn("p", true)
        let first = try await queue.next(), a = try XCTUnwrap(first)
        let added = try await queue.finish(a.id, with: track("Song a", "1.m4a"))
        try store.remove(XCTUnwrap(added).id)
        let ids = try await waiting(), ended = try await queue.ended()
        XCTAssertEqual(ids, ["b"])
        XCTAssertEqual(ended, [])
    }

    func testASongAlreadyHereIsLinkedNotDownloaded() async throws {
        let mine = try store.add(track("Song A (2011 Remaster)", "mine.flac"))
        _ = try store.add(track("Song b (Live)", "live.flac"))
        try turn("p", true)
        let next = try await queue.next()
        XCTAssertEqual(next?.song.song.id, "b", "a live take isn't the song")
        XCTAssertEqual(try store.songs(in: store.playlists()[0].id).map(\.trackID), [mine.id, nil, mine.id])
    }
}
