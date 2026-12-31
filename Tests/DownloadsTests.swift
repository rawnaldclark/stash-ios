import AVFoundation
import StashKit
import XCTest
@testable import Stash

/// Hands out a file cut in fragments as YouTube's are, and goes wrong as the test says.
private actor PretendNet {
    let file: URL
    private(set) var asked: [String] = []
    /// Those that were asked for because their file broke off.
    private(set) var again: [String] = []
    /// Songs whose first address gives only the front of the file.
    private var short: Set<String> = []
    private var problems: [String: [any Error]] = [:]
    private var waits = false
    private(set) var most = 0
    private var running = 0

    init(_ file: URL) { self.file = file }
    func set(waits: Bool) { self.waits = waits }
    func fail(_ ref: String, _ errors: [any Error]) { problems[ref] = errors }
    func cut(_ ref: String) { short.insert(ref) }

    func sound(_ song: SyncedSong, _ again: Bool) throws -> SoundFile {
        asked.append(song.song.id)
        if again { self.again.append(song.song.id) }
        if let first = problems[song.song.id]?.first {
            problems[song.song.id]?.removeFirst()
            throw first
        }
        let length = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize
        return SoundFile(url: URL(string: "https://stash.invalid/\(song.song.id)")!, length: !again && short.contains(song.song.id) ? length.map { $0 + 1 } : length)
    }

    func fetch(_ progress: @Sendable (Double) async -> Void) async throws -> URL {
        running += 1
        most = max(most, running)
        defer { running -= 1 }
        await progress(0.5)
        try await Task.sleep(for: .milliseconds(20))
        while waits { try await Task.sleep(for: .milliseconds(10)) }
        let copy = URL.temporaryDirectory.appending(path: UUID().uuidString + ".m4a")
        try FileManager.default.copyItem(at: file, to: copy)
        return copy
    }
}

@MainActor
final class DownloadsTests: XCTestCase {
    private var library: Library!
    private var net: PretendNet!
    private var syncer: Syncer!
    private var defaults: UserDefaults!

    override func setUp() async throws {
        library = Library(folder: .temporaryDirectory.appending(path: UUID().uuidString))
        net = PretendNet(try XCTUnwrap(Bundle(for: Self.self).url(forResource: "fragments.m4a", withExtension: nil)))
        syncer = try Syncer(path: library.folder.appending(path: "library.db").path(percentEncoded: false))
        defaults = UserDefaults(suiteName: "download-tests")
        defaults.removePersistentDomain(forName: "download-tests")
    }

    private struct Songs: MusicService {
        let ids: [String]
        func profile() -> AccountProfile { AccountProfile(id: "a", name: "A") }
        func playlists() -> Remote<RemotePlaylist> { Remote([RemotePlaylist(id: "p", name: "P")], isComplete: true) }
        func mixes() -> Remote<RemotePlaylist> { Remote([], isComplete: true) }
        func likedSongs() -> Remote<RemoteTrack> { Remote([], isComplete: true) }
        func tracks(of playlist: String) -> Remote<RemoteTrack> {
            Remote(ids.map { RemoteTrack(id: $0, title: "Song " + $0, artists: ["Ann", "Bob"], album: "Record", artURL: Self.art, durationMs: 12_000) }, isComplete: true)
        }
        static let art = "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=="
    }

    private func keep(_ ids: [String]) async throws {
        _ = try await syncer.sync(Songs(ids: ids), named: "spotify")
        let playlists = try await syncer.playlists()
        try await syncer.setOn(playlists.filter { $0.ref == "p" }.map(\.id), true)
        _ = try await syncer.readNew(Songs(ids: ids), named: "spotify")
    }

    private func downloads() -> Downloads {
        let net = net!
        return Downloads(library: library, defaults: defaults, sound: { try await net.sound($0, $1) }, fetch: { try await net.fetch($1) }, watchesNetwork: false)
    }

    private func wait(for what: String, _ met: () async -> Bool) async throws {
        let end = Date().addingTimeInterval(8)
        while !(await met()) {
            guard Date() < end else { return XCTFail("Waited 8 s for: \(what)") }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    private func files(_ folder: String) -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: library.folder.appending(path: folder).path(percentEncoded: false))) ?? []
    }

    func testSongsComeInTaggedAndPlayable() async throws {
        try await keep(["a", "b", "c", "d", "e"])
        let downloads = downloads()
        downloads.start()
        await downloads.finish()
        XCTAssertNil(library.message)
        XCTAssertEqual(Set(library.tracks.map(\.title)), ["Song a", "Song b", "Song c", "Song d", "Song e"])
        XCTAssertEqual(downloads.waitingCount, 0)
        XCTAssertEqual(downloads.ended.count, 5, "\(downloads.ended.map(\.state))")
        XCTAssertEqual(downloads.summary, "None running")
        let most = await net.most
        XCTAssertEqual(most, 3, "three at a time")
        let playlists = try await syncer.playlists()
        XCTAssertEqual(playlists.first { $0.ref == "p" }?.onPhone, 5)

        // The file says what it is, whole and in one piece.
        let track = try XCTUnwrap(library.tracks.first), url = library.fileURL(track)
        XCTAssertEqual(track.artist, "Ann, Bob")
        XCTAssertEqual(track.format, "AAC")
        XCTAssertEqual(Double(track.durationMs), 12_000, accuracy: 150)
        XCTAssertEqual(files("Covers").count, 1)
        let audio = try AVAudioFile(forReading: url)
        audio.framePosition = audio.length - 4096
        let end = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: 4096))
        try audio.read(into: end)
        XCTAssertGreaterThan(end.frameLength, 3000)
        let copy = Library(folder: .temporaryDirectory.appending(path: UUID().uuidString))
        await copy.add([url])
        let read = try XCTUnwrap(copy.tracks.first)
        XCTAssertEqual([read.title, read.artist, read.album], [track.title, "Ann, Bob", "Record"])
        XCTAssertNotNil(read.artName)

        // It plays, through the app's own player.
        let player = Player(library: library)
        player.play([track], from: 0)
        player.seek(to: 10)
        try await wait(for: "the song to play") { player.position > 10.3 }
        player.pause()
        XCTAssertEqual(Library(folder: library.folder).tracks.count, 5)
    }

    func testWhatGoesWrongIsSaidAndCanBeRetried() async throws {
        try await keep(["a", "b", "c", "d"])
        await net.fail("a", [SoundProblem.noMatch])
        await net.fail("b", [SoundProblem.refused("This video is unavailable")])
        await net.fail("c", [URLError(.timedOut)])
        let downloads = downloads()
        downloads.start()
        await downloads.finish()
        XCTAssertEqual(Set(library.tracks.map(\.title)), ["Song c", "Song d"], "one that broke off is tried again")
        XCTAssertEqual(downloads.failedCount, 2)
        let reasons = downloads.ended.compactMap { if case .failed(let why) = $0.state { why } else { nil } }
        XCTAssertEqual(Set(reasons), ["Not found on YouTube Music", "YouTube won't play this song: This video is unavailable"])
        downloads.retry()
        try await wait(for: "both to come in") { library.tracks.count == 4 }
        await downloads.finish()
        XCTAssertEqual(downloads.failedCount, 0)
    }

    /// stash-desktop #93: an address that gives only the front of a song. The next try asks for another one.
    func testAFileThatEndsEarlyIsAskedForElsewhere() async throws {
        await net.cut("a")
        try await keep(["a"])
        let downloads = downloads()
        downloads.start()
        try await wait(for: "the song") { !library.tracks.isEmpty }
        let again = await net.again
        XCTAssertEqual(again, ["a"])
        XCTAssertEqual(downloads.failedCount, 0)
    }

    func testPauseSurvivesARestartAndLosesNothing() async throws {
        try await keep(["a", "b", "c", "d"])
        await net.set(waits: true)
        var downloads = downloads()
        downloads.start()
        try await wait(for: "three under way") { downloads.active.filter { $0.progress == 0.5 }.count == 3 }
        XCTAssertEqual(downloads.summary, "3 downloading · 1 waiting")
        XCTAssertEqual(downloads.waiting.map(\.song.song.id), ["d"], "those under way aren't next as well")
        downloads.pause()
        await downloads.finish()
        XCTAssertEqual(downloads.summary, "4 waiting · Paused")
        XCTAssertEqual(files("Music"), [])
        await net.set(waits: false)
        downloads = self.downloads()
        downloads.start()
        await downloads.finish()
        XCTAssertEqual(library.tracks.count, 0, "still paused")
        downloads.resume()
        await downloads.finish()
        XCTAssertEqual(library.tracks.count, 4)
        XCTAssertNil(downloads.hold)
    }

    func testACancelledSongStaysOff() async throws {
        try await keep(["a", "b"])
        await net.set(waits: true)
        let downloads = downloads()
        downloads.start()
        try await wait(for: "both under way") { downloads.active.count == 2 }
        let a = try XCTUnwrap(downloads.active.first { $0.item.song.song.id == "a" })
        downloads.cancel(a.id)
        try await wait(for: "it to stop") { downloads.active.count == 1 }
        await net.set(waits: false)
        await downloads.finish()
        try await wait(for: "the rest") { !downloads.isRunning && downloads.waitingCount == 0 }
        XCTAssertEqual(library.tracks.map(\.title), ["Song b"])
        let asked = await net.asked
        XCTAssertEqual(asked.filter { $0 == "a" }.count, 1)
    }

    func testADownloadThatNoPlaylistHoldsGoesWithItsFile() async throws {
        try await keep(["a", "b"])
        let downloads = downloads()
        downloads.start()
        await downloads.finish()
        XCTAssertEqual(library.tracks.count, 2)
        let b = try XCTUnwrap(library.tracks.first { $0.title == "Song b" }), file = library.folder.appending(path: "Music").appending(path: b.fileName).path(percentEncoded: false)
        library.clearLeft(sparing: [])
        XCTAssertEqual(library.tracks.count, 2, "both are in the playlist")
        _ = try await syncer.sync(Songs(ids: ["a"]), named: "spotify")
        // It plays now: its turn comes later.
        library.clearLeft(sparing: [b.id])
        XCTAssertEqual(library.tracks.count, 2)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file))
        library.clearLeft(sparing: [])
        XCTAssertEqual(library.tracks.map(\.title), ["Song a"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: file))
        XCTAssertNil(library.message)
    }

    func testTheNetworkHoldsTheQueueBack() async throws {
        try await keep(["a"])
        let downloads = downloads()
        downloads.changed(to: .metered)
        downloads.start()
        await downloads.finish()
        XCTAssertEqual(downloads.hold, .wifi)
        XCTAssertEqual(downloads.summary, "1 waiting · Waiting for Wi-Fi")
        downloads.changed(to: .none)
        downloads.changed(to: .free)
        await downloads.finish()
        XCTAssertEqual(library.tracks.count, 1)

        // "Download now" uses mobile data.
        try await keep(["a", "b"])
        _ = try await syncer.sync(Songs(ids: ["a", "b"]), named: "spotify")
        downloads.changed(to: .metered)
        downloads.start()
        await downloads.finish()
        XCTAssertEqual(downloads.hold, .wifi)
        downloads.resume()
        await downloads.finish()
        XCTAssertEqual(library.tracks.count, 2)
    }

    /// What was downloaded can come in again: the iPhone's backup leaves it out, or it fills the listener's iCloud. What only the listener
    /// has stays in it.
    func testOnlyDownloadedSongsStayOutOfTheIPhonesBackup() async throws {
        func isLeftOut(_ url: URL) throws -> Bool { try URL(filePath: url.path(percentEncoded: false)).resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true }
        try await keep(["a"])
        let downloads = downloads()
        downloads.start()
        await downloads.finish()
        await library.add([net.file])
        let song = try XCTUnwrap(library.tracks.first { $0.title == "Song a" }), own = try XCTUnwrap(library.tracks.first { $0.title != "Song a" })
        XCTAssertTrue(try isLeftOut(library.fileURL(song)))
        XCTAssertFalse(try isLeftOut(library.fileURL(own)))
        XCTAssertFalse(try isLeftOut(library.folder.appending(path: "library.db")))

        // One that was downloaded before Stash did this is marked when the app opens.
        var file = library.fileURL(song), before = URLResourceValues()
        before.isExcludedFromBackup = false
        try file.setResourceValues(before)
        XCTAssertFalse(try isLeftOut(library.fileURL(song)))
        library = Library(folder: library.folder)
        try await wait(for: "the file to be marked") { (try? isLeftOut(library.fileURL(song))) == true }
        XCTAssertFalse(try isLeftOut(library.fileURL(own)))

        // A phone restored from its backup has the list of songs, but not this file: the song comes in again, and is still liked.
        library.toggleLike(song)
        try FileManager.default.removeItem(at: library.fileURL(song))
        library = Library(folder: library.folder)
        XCTAssertNil(library.message)
        XCTAssertEqual(library.tracks.map(\.id), [own.id])
        let again = self.downloads()
        again.start()
        await again.finish()
        let back = try XCTUnwrap(library.tracks.first { $0.title == "Song a" })
        XCTAssertTrue(back.isLiked)
        XCTAssertNoThrow(try AVAudioFile(forReading: library.fileURL(back)))
    }

    /// The real downloader, with a file for the network.
    func testTheFetcherBringsFilesAndLetsGo() async throws {
        let fetcher = Fetcher(.ephemeral), source = net.file
        let file = try await fetcher.fetch(URLRequest(url: source)) { _ in }
        XCTAssertEqual(try Data(contentsOf: file), try Data(contentsOf: source))
        do {
            _ = try await fetcher.fetch(URLRequest(url: source.appending(path: "nothing"))) { _ in }
            XCTFail("a file that isn't there came in")
        } catch {}
        let stopped = Task { try await fetcher.fetch(URLRequest(url: URL(string: "https://10.255.255.1/")!)) { _ in } }
        stopped.cancel()
        do { _ = try await stopped.value; XCTFail("a cancelled download came in") } catch {}
    }

    // MARK: Songs to review

    /// YouTube with one version of each song asked for: "right" where the title is the song's, and only its videos have Song b.
    private func review(_ downloads: Downloads) -> Review {
        let streams = Streams(source: nil, defaults: defaults, watchesNetwork: false)
        let source = VersionSource(songs: { words in
            words.contains("Song b") ? [] : [SongVersion(song: RemoteTrack(id: "right", title: "Song a", artists: ["Ann"], durationMs: 12_500), isSong: true)]
        }, videos: { _ in [SongVersion(song: RemoteTrack(id: "video", title: "Bob - Song b (live)", artists: ["Bob"], durationMs: 13_000), isSong: false)] },
        album: { song in song.album.isEmpty ? [] : [SongVersion(song: RemoteTrack(id: "on " + song.album, title: song.title, artists: [song.artist]), isSong: true)] })
        return Review(source: source, player: Player(library: library, streams: streams), library: library, streams: streams, downloads: downloads)
    }

    func testASongThatWasntFoundComesInAsTheVersionThatIsPicked() async throws {
        try await keep(["a", "b"])
        await net.fail("a", [SoundProblem.noMatch])
        await net.fail("b", [SoundProblem.noMatch])
        let downloads = downloads(), review = review(downloads)
        downloads.start()
        try await wait(for: "both to fail") { library.unmatched.count == 2 }
        review.resync()
        try await wait(for: "the search") { !review.isResyncing }
        let ids = Dictionary(uniqueKeysWithValues: review.unmatched.map { ($0.title, $0) })
        let a = try XCTUnwrap(ids["Song a"]), b = try XCTUnwrap(ids["Song b"])
        XCTAssertEqual(review.offers.mapValues(\.id), [a.id: "right", b.id: "video"])
        XCTAssertEqual(library.message, "Found 2 replacements.")
        // One by hand, the other is given up.
        review.toggle(a)
        XCTAssertEqual(review.open, a.id)
        try await wait(for: "its own search") { review.search.looking == .no }
        XCTAssertEqual(review.search.found.map(\.id), ["right", "video"], "whatever the words find")
        review.use(review.search.found[0], for: a)
        XCTAssertNil(review.open)
        try await wait(for: "the download") { library.tracks.map(\.title) == ["Song a"] }
        let asked = await net.asked
        XCTAssertEqual(asked.last, "right")
        XCTAssertEqual(library.tracks.first?.artist, "Ann, Bob", "the song keeps its names")
        review.dismiss(b)
        try await wait(for: "the list to be empty") { review.all.isEmpty }
        XCTAssertEqual(downloads.failedCount, 0)
        XCTAssertEqual(downloads.waitingCount, 0)
    }

    func testAFlaggedDownloadGetsAnotherFileAndKeepsItsPlace() async throws {
        try await keep(["a"])
        let downloads = downloads(), review = review(downloads)
        downloads.start()
        try await wait(for: "the download") { !library.tracks.isEmpty }
        let track = library.tracks[0], version = SongVersion(song: RemoteTrack(id: "right", title: "Song a", artists: ["Ann"]), isSong: true)
        XCTAssertTrue(library.isDownload(track))
        library.toggleLike(track)
        library.flag(track)
        XCTAssertEqual(review.flagged.map(\.title), ["Song a"])
        review.resync()
        try await wait(for: "the search") { !review.isResyncing }
        XCTAssertEqual(review.offers.values.map(\.id), [track.album.isEmpty ? "right" : "on " + track.album], "its own album is looked at first")
        // It can't be had: the old file stays, and the song stays on the list.
        await net.fail("right", [SoundProblem.botCheck])
        await downloads.swap(track, for: version)
        XCTAssertEqual(library.message, "Couldn't download 'Song a'. It's back in the list to try again.")
        XCTAssertEqual(library.tracks.map(\.fileName), [track.fileName])
        XCTAssertEqual(review.flagged.count, 1)
        await downloads.swap(track, for: version)
        XCTAssertEqual(review.flagged, [])
        let now = try XCTUnwrap(library.tracks.first)
        XCTAssertEqual(library.tracks.count, 1)
        XCTAssertEqual(now.id, track.id)
        XCTAssertNotEqual(now.fileName, track.fileName)
        XCTAssertTrue(now.isLiked)
        XCTAssertEqual(files("Music"), [now.fileName], "the wrong file is gone")
        XCTAssertEqual(library.video(of: now), "right")
        // Flagged and taken back.
        library.flag(now)
        review.dismiss(review.flagged[0])
        XCTAssertEqual(review.flagged, [])
    }
}
