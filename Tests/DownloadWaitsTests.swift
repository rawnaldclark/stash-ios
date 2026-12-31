import StashKit
import XCTest
@testable import Stash

/// Stash's Tidal, YouTube and the files' own servers, by song: each says its problems in turn, and then gives what it was asked for.
private actor Pretend {
    enum Place: String { case find, sound, youtube, file }
    private var problems: [String: [any Error]] = [:]
    private var forGood: [Place: any Error] = [:]
    private var lacks = Set<String>()
    private var waits = false, takes = 0.0
    private(set) var asked: [String] = []

    func fail(_ place: Place, _ song: String, _ errors: [any Error]) { problems["\(place) \(song)"] = errors }
    func fail(_ place: Place, forGood error: (any Error)?) { forGood[place] = error }
    /// Tidal doesn't have it.
    func lack(_ song: String) { lacks.insert(song) }
    func set(waits: Bool) { self.waits = waits }
    /// How long each file takes to come in, in seconds.
    func set(takes: Double) { self.takes = takes }
    func count(_ place: Place, _ song: String? = nil) -> Int {
        let key = "\(place) \(song ?? "")"
        return asked.filter { song == nil ? $0.hasPrefix(key) : $0 == key }.count
    }

    private func ask(_ place: Place, _ song: String) throws {
        let key = "\(place) \(song)"
        asked.append(key)
        if let error = forGood[place] { throw error }
        if let first = problems[key]?.first {
            problems[key]?.removeFirst()
            throw first
        }
    }

    func find(_ song: RemoteTrack) throws -> TidalTrack? {
        try ask(.find, song.id)
        return lacks.contains(song.id) ? nil : TidalTrack(id: "td:" + song.id, song: song, best: "lossless")
    }

    func sound(_ track: String) throws -> TidalSound {
        let song = String(track.dropFirst(3))
        try ask(.sound, song)
        return TidalSound(url: URL(string: "https://stash.invalid/hires.flac?\(song)")!, inPieces: false, codec: "flac")
    }

    func youtube(_ song: SyncedSong) throws -> SoundFile {
        try ask(.youtube, song.song.id)
        return SoundFile(url: URL(string: "https://stash.invalid/fragments.m4a?\(song.song.id)")!, length: nil)
    }

    func file(_ request: URLRequest, _ progress: @Sendable (Double) async -> Void) async throws -> URL {
        let url = request.url!
        // Only Tidal's files break off: YouTube's come from somewhere else.
        if url.lastPathComponent == "hires.flac" { try ask(.file, url.query ?? "") }
        await progress(0.5)
        let end = Date().addingTimeInterval(takes)
        while waits || Date() < end {
            try await Task.sleep(for: .milliseconds(10))
            await progress(0.5)
        }
        let copy = URL.temporaryDirectory.appending(path: "\(UUID().uuidString).\(url.pathExtension)")
        try FileManager.default.copyItem(at: DownloadWaitsTests.sample(url.lastPathComponent), to: copy)
        return copy
    }
}

/// What the downloads do while YouTube asks to wait, Stash's server can't be reached, or the phone is on mobile data.
@MainActor
final class DownloadWaitsTests: XCTestCase {
    private var library: Library!
    private var defaults: UserDefaults!
    private var pretend: Pretend!

    nonisolated static func sample(_ name: String) throws -> URL { try XCTUnwrap(Bundle(for: DownloadWaitsTests.self).url(forResource: name, withExtension: nil)) }

    override func setUp() async throws {
        library = Library(folder: .temporaryDirectory.appending(path: UUID().uuidString))
        defaults = UserDefaults(suiteName: "download-waits-tests")
        defaults.removePersistentDomain(forName: "download-waits-tests")
        pretend = Pretend()
    }

    /// Without [tidal]: a listener who chose YouTube, or a build without Stash's Tidal.
    private func downloads(tidal: Bool = true, fallback: Bool = true, patience: TimeInterval = 300) -> Downloads {
        let pretend = pretend!
        let source = Lossless(find: { try await pretend.find($0) }, sound: { track, _ in try await pretend.sound(track) }, pieces: { _ in "" }, allowance: { _ in nil })
        let settings = DownloadSettings(source: tidal ? source : nil, defaults: defaults)
        settings.choice.youtubeFallback = fallback
        return Downloads(library: library, defaults: defaults, settings: settings, sound: { song, _ in try await pretend.youtube(song) },
                         fetch: { try await pretend.file($0, $1) }, watchesNetwork: false, patience: patience)
    }

    private func songs(_ ids: [String]) -> [RemoteTrack] {
        ids.map { RemoteTrack(id: $0, title: "Song " + $0, artists: ["Ann"], album: "Record", durationMs: 3_000) }
    }

    private func wait(_ seconds: Double = 30, for what: String, _ met: () async -> Bool) async throws {
        let end = Date().addingTimeInterval(seconds)
        while !(await met()) {
            guard Date() < end else { return XCTFail("Waited \(seconds) s for: \(what)") }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    /// Picks the songs, and waits until nothing more comes in now.
    private func pick(_ ids: [String], _ downloads: Downloads) async throws {
        let before = downloads.changes
        downloads.pick(songs(ids))
        try await wait(for: "the songs to be in the queue") { downloads.changes > before }
        // The queue starts right after that.
        try await Task.sleep(for: .milliseconds(50))
        await downloads.finish()
    }

    private var here: [String: String] { Dictionary(library.tracks.map { ($0.title, $0.format) }, uniquingKeysWith: { a, _ in a }) }
    private func reasons(_ downloads: Downloads) -> [String] { downloads.ended.compactMap { if case .failed(let why) = $0.state { why } else { nil } } }
    private func isWaitingForTidal(_ downloads: Downloads) -> Bool { if case .busy = downloads.hold { true } else { false } }
    private func isWaitingForYouTube(_ downloads: Downloads) -> Bool { if case .youtube = downloads.hold { true } else { false } }

    // MARK: YouTube

    func testASongYouTubeRefusesHoldsUpNoOtherAndFailsInTheEnd() async throws {
        await pretend.fail(.youtube, "a", [SoundProblem.botCheck, SoundProblem.botCheck, SoundProblem.botCheck])
        await pretend.set(waits: true)
        let downloads = downloads(tidal: false)
        downloads.pick(songs(["a", "b", "c", "d"]))
        // "a" was refused, and the other three are under way all the same.
        try await wait(for: "the others to be under way") { downloads.active.filter { $0.progress == 0.5 }.map(\.item.song.song.id).sorted() == ["b", "c", "d"] }
        XCTAssertNil(downloads.hold)
        await pretend.set(waits: false)
        await downloads.finish()
        XCTAssertEqual(here, ["Song b": "AAC", "Song c": "AAC", "Song d": "AAC"])
        XCTAssertTrue(isWaitingForYouTube(downloads), "\(String(describing: downloads.hold))")
        XCTAssertTrue(downloads.summary.hasPrefix("1 waiting · YouTube asked us to wait · Trying again at "), downloads.summary)
        XCTAssertEqual(downloads.failedCount, 0)
        var asked = await pretend.asked
        XCTAssertEqual(asked.sorted(), ["youtube a", "youtube b", "youtube c", "youtube d"], "nothing was stopped and started over")

        // Opening the app doesn't ask again before its time, and a new song doesn't wait for this one.
        downloads.start()
        await downloads.finish()
        try await pick(["e"], downloads)
        XCTAssertEqual(here["Song e"], "AAC")
        XCTAssertTrue(isWaitingForYouTube(downloads))
        asked = await pretend.asked
        XCTAssertEqual(asked.filter { $0 == "youtube a" }.count, 1)

        downloads.resume()
        await downloads.finish()
        XCTAssertTrue(isWaitingForYouTube(downloads))
        downloads.resume()
        await downloads.finish()
        XCTAssertEqual(reasons(downloads), ["YouTube asked us to wait. Try again later."])
        XCTAssertNil(downloads.hold)
        XCTAssertEqual(downloads.waitingCount, 0)

        downloads.retry()
        try await wait(for: "the song to come in after all") { library.tracks.count == 5 }
    }

    func testSongsTidalHasGoOnWhileYouTubeAsksToWait() async throws {
        await pretend.lack("a")
        await pretend.lack("c")
        await pretend.fail(.youtube, forGood: SoundProblem.busy)
        let downloads = downloads()
        try await pick(["a", "b", "c", "d", "e"], downloads)
        XCTAssertEqual(here, ["Song b": "FLAC", "Song d": "FLAC", "Song e": "FLAC"])
        XCTAssertTrue(isWaitingForYouTube(downloads))
        XCTAssertEqual(downloads.waitingCount, 2)

        // However often that is, a song isn't given up that YouTube wasn't really asked for; and Tidal isn't asked for it again.
        for _ in 0..<4 {
            downloads.resume()
            await downloads.finish()
        }
        XCTAssertEqual(downloads.failedCount, 0)
        let found = await pretend.count(.find, "a")
        XCTAssertEqual(found, 1)
        await pretend.fail(.youtube, forGood: nil)
        downloads.resume()
        await downloads.finish()
        XCTAssertEqual(here["Song a"], "AAC")
        XCTAssertEqual(here["Song c"], "AAC")
        XCTAssertNil(downloads.hold)
    }

    /// With nothing but YouTube to ask, a long queue isn't gone through for nothing.
    func testAllWaitWhenOnlyYouTubeCouldGiveThem() async throws {
        await pretend.fail(.youtube, forGood: SoundProblem.busy)
        let downloads = downloads(tidal: false)
        try await pick((1...40).map { "s\($0)" }, downloads)
        XCTAssertTrue(isWaitingForYouTube(downloads))
        XCTAssertEqual(downloads.waitingCount, 40)
        let asked = await pretend.count(.youtube)
        XCTAssertLessThanOrEqual(asked, 3)
    }

    // MARK: Stash's server

    func testAShortBreakOfStashsServerStillEndsInLossless() async throws {
        await pretend.fail(.find, "a", [URLError(.cannotConnectToHost)])
        await pretend.fail(.sound, "a", [ServiceProblem.refused(500)])
        let downloads = downloads()
        try await pick(["a"], downloads)
        XCTAssertEqual(here, ["Song a": "FLAC"])
        let asked = await pretend.count(.youtube)
        XCTAssertEqual(asked, 0)
    }

    func testWhileStashsServerIsAwaySongsComeFromYouTube() async throws {
        await pretend.fail(.find, forGood: URLError(.cannotFindHost))
        let downloads = downloads(patience: 3)
        try await pick(["a", "b"], downloads)
        XCTAssertEqual(here, ["Song a": "AAC", "Song b": "AAC"], "\(reasons(downloads))")
        var asked = await pretend.count(.find, "a")
        XCTAssertGreaterThan(asked, 1, "not at the first hiccup")

        // It has been away for a while now, and is left alone.
        try await pick(["c"], downloads)
        XCTAssertEqual(here["Song c"], "AAC")
        asked = await pretend.count(.find, "c")
        XCTAssertEqual(asked, 0)
        // But not for good, so songs are lossless again once it is back.
        await pretend.fail(.find, forGood: nil)
        try await Task.sleep(for: .seconds(3.2))
        try await pick(["d"], downloads)
        XCTAssertEqual(here["Song d"], "FLAC")
        XCTAssertEqual(downloads.failedCount, 0)
    }

    func testStashsServerInTroubleEndsInYouTubeToo() async throws {
        await pretend.fail(.sound, forGood: ServiceProblem.refused(520))
        let downloads = downloads()
        try await pick(["a"], downloads)
        XCTAssertEqual(here, ["Song a": "AAC"], "\(reasons(downloads))")
    }

    /// Each time Tidal says where a song's sound is, the day's allowance is one less.
    func testADownloadThatKeepsBreakingOffCountsLittleAndEndsInYouTube() async throws {
        await pretend.fail(.file, forGood: URLError(.networkConnectionLost))
        let downloads = downloads()
        try await pick(["a"], downloads)
        XCTAssertEqual(here, ["Song a": "AAC"], "\(reasons(downloads))")
        let (tries, counted) = (await pretend.count(.file), await pretend.count(.sound))
        XCTAssertEqual(tries, 4)
        XCTAssertEqual(counted, 2)
    }

    /// A song asked for again on Tidal after it went wrong once: from Search too, and after it was taken off the queue.
    func testASongTheListenerAsksForAgainStartsAfresh() async throws {
        await pretend.fail(.sound, "a", [TidalProblem.refused])
        await pretend.fail(.youtube, "a", [SoundProblem.noMatch])
        await pretend.fail(.sound, "b", [TidalProblem.refused])
        await pretend.fail(.youtube, "b", [SoundProblem.botCheck])
        let downloads = downloads()
        try await pick(["a", "b"], downloads)
        XCTAssertEqual(reasons(downloads), ["Not found on YouTube Music"])
        try await pick(["a"], downloads)
        XCTAssertEqual(here, ["Song a": "FLAC"])
        let b = try XCTUnwrap(downloads.waiting.first)
        downloads.cancel(b.id)
        try await wait(for: "it to be off the queue") { downloads.waitingCount == 0 }
        await downloads.finish()
        try await pick(["b"], downloads)
        XCTAssertEqual(here["Song b"], "FLAC")
    }

    /// Stash's server says so when it has too much to do, and while Tidal is paused.
    func testATidalThatStaysBusyIsWaitedForAndThenYouTubeStandsIn() async throws {
        await pretend.fail(.find, forGood: TidalProblem.busy(seconds: 1))
        let downloads = downloads(patience: 9)
        try await pick(["a"], downloads)
        XCTAssertTrue(isWaitingForTidal(downloads), "\(String(describing: downloads.hold))")
        try await pick(["b"], downloads)
        XCTAssertTrue(downloads.held?.hasPrefix("Waiting for Tidal · Trying again at ") == true, "\(downloads.held ?? "")")
        XCTAssertEqual(library.message, "\(downloads.held ?? ""). See Downloads in the Sync tab.")
        let asked = await pretend.count(.youtube)
        XCTAssertEqual(asked, 0, "not at the first busy answer")
        try await wait(for: "both to come in") { library.tracks.count == 2 }
        await downloads.finish()
        XCTAssertEqual(here, ["Song a": "AAC", "Song b": "AAC"])
        XCTAssertNil(downloads.hold)

        // It is left alone for as long as it asked for, and songs are lossless again once it has time.
        await pretend.fail(.find, forGood: nil)
        try await pick(["c"], downloads)
        XCTAssertEqual(here["Song c"], "AAC")
        try await Task.sleep(for: .seconds(5.2))
        try await pick(["d"], downloads)
        XCTAssertEqual(here["Song d"], "FLAC")
    }

    /// Stash's server says so when it is paused, or has given all it gives in a day: then every phone hears it, for every song it has.
    func testATidalThatSaysItIsBusyForLongIsLeftAlone() async throws {
        await pretend.fail(.find, forGood: TidalProblem.busy(seconds: 600))
        let downloads = downloads()
        try await pick((1...100).map { "s\($0)" }, downloads)
        XCTAssertEqual(library.tracks.count, 100)
        XCTAssertEqual(Set(here.values), ["AAC"])
        XCTAssertNil(downloads.hold)
        let asked = await pretend.count(.find)
        XCTAssertLessThanOrEqual(asked, 3, "those under way when it said so")
    }

    func testOneSongAsksABusyTidalFirstWhenItsTimeIsOver() async throws {
        // Long enough for five songs to come in meanwhile, on a Mac that is slow today too.
        await pretend.fail(.find, forGood: TidalProblem.busy(seconds: 20))
        let downloads = downloads(patience: 4)
        try await pick(["a"], downloads)
        try await pick(["b", "c", "d", "e"], downloads)
        var asked = await pretend.count(.find)
        XCTAssertEqual(asked, 1, "its time isn't over")
        try await Task.sleep(for: .seconds(20.2))
        try await pick(["f", "g", "h", "i"], downloads)
        asked = await pretend.count(.find)
        XCTAssertEqual(asked, 2, "the others heard it from the first")
        XCTAssertEqual(Set(here.values), ["AAC"])
        XCTAssertEqual(library.tracks.count, 9)
        // An answer about the one song is an answer too.
        await pretend.fail(.find, forGood: nil)
        await pretend.lack("j")
        try await Task.sleep(for: .seconds(20.2))
        try await pick(["j", "k", "l", "m"], downloads)
        XCTAssertEqual(["j", "k", "l", "m"].map { here["Song " + $0] }, ["AAC", "FLAC", "FLAC", "FLAC"])
        XCTAssertNil(downloads.hold)
    }

    /// The same for a phone that left the app, or its Wi-Fi: Stash asked nobody meanwhile.
    func testAPauseIsNoWaitingForTidal() async throws {
        await pretend.fail(.find, "a", [TidalProblem.busy(seconds: 1), TidalProblem.busy(seconds: 1)])
        let downloads = downloads(patience: 6)
        try await pick(["a"], downloads)
        XCTAssertTrue(isWaitingForTidal(downloads))
        downloads.pause()
        try await Task.sleep(for: .seconds(9))
        downloads.resume()
        await downloads.finish()
        XCTAssertTrue(isWaitingForTidal(downloads), "it was busy for a moment, twice")
        try await wait(for: "it to come in") { library.tracks.count == 1 }
        XCTAssertEqual(here, ["Song a": "FLAC"])
    }

    /// Always too busy for one song only: that one doesn't hold up the others for good.
    func testABusyTidalForOneSongIsThatSongsOwnFault() async throws {
        await pretend.fail(.find, "a", Array(repeating: TidalProblem.busy(seconds: 1), count: 100))
        let downloads = downloads(fallback: false, patience: 8)
        try await pick((["a"] + (1...12).map { "s\($0)" }), downloads)
        XCTAssertTrue(isWaitingForTidal(downloads))
        try await wait(for: "the song to be given up, and the others to come in") { downloads.failedCount == 1 && library.tracks.count == 12 }
        XCTAssertEqual(reasons(downloads), ["Tidal didn't give a file for this song"])
        await downloads.finish()
        XCTAssertNil(downloads.hold)
    }

    /// Nor when the others' files take longer than the wait: Stash is at work all that time.
    func testABusyTidalForOneSongIsNoticedWhileLongFilesComeIn() async throws {
        await pretend.fail(.find, "a", Array(repeating: TidalProblem.busy(seconds: 1), count: 100))
        // Stash starts again a second after a wait, and a quarter of the patience later it would call that late. Two seconds leave room.
        await pretend.set(takes: 9)
        let downloads = downloads(fallback: false, patience: 8)
        downloads.pick(songs(["a"] + (1...12).map { "s\($0)" }))
        try await wait(60, for: "the song to be given up") { downloads.failedCount == 1 }
        XCTAssertLessThan(library.tracks.count, 12, "while the others still come in")
        downloads.pause()
        await downloads.finish()
    }

    func testWhatTidalGaveIsStillUsedWhileItIsOut() async throws {
        // Asked for again after two seconds, when the others have their sound: one given later would mean that Tidal answers again.
        await pretend.fail(.find, "c", [URLError(.cannotConnectToHost), TidalProblem.busy(seconds: 600)])
        await pretend.set(waits: true)
        let downloads = downloads()
        downloads.pick(songs(["a", "b", "c"]))
        try await wait(for: "all to be under way") { downloads.active.filter { $0.progress == 0.5 }.count == 3 }
        downloads.pause()
        await downloads.finish()
        await pretend.set(waits: false)
        downloads.resume()
        await downloads.finish()
        XCTAssertEqual(here, ["Song a": "FLAC", "Song b": "FLAC", "Song c": "AAC"])
        let counted = await pretend.count(.sound)
        XCTAssertEqual(counted, 2)
    }

    /// The server may be back long before the time it gave is over.
    func testASongTriedAgainByHandAsksATidalThatWasOut() async throws {
        await pretend.fail(.find, "a", [TidalProblem.busy(seconds: 600)])
        await pretend.fail(.youtube, "b", [SoundProblem.noMatch, SoundProblem.noMatch])
        let downloads = downloads()
        try await pick(["a"], downloads)
        try await pick(["b"], downloads)
        XCTAssertEqual(here, ["Song a": "AAC"])
        XCTAssertEqual(reasons(downloads), ["Not found on YouTube Music, and Tidal was busy. Try again later."])
        downloads.retry()
        try await wait(for: "it to come in") { library.tracks.count == 2 }
        XCTAssertEqual(here["Song b"], "FLAC")
    }

    /// The server's hour is for a network that has used up its share, not for the phone.
    func testOnAnotherNetworkTidalIsAskedAgain() async throws {
        await pretend.fail(.find, "a", [TidalProblem.busy(seconds: 3600)])
        let downloads = downloads()
        try await pick(["a"], downloads)
        XCTAssertEqual(here, ["Song a": "AAC"])
        downloads.changed(to: .none)
        downloads.changed(to: .free)
        try await pick(["b", "c"], downloads)
        XCTAssertEqual(here, ["Song a": "AAC", "Song b": "FLAC", "Song c": "FLAC"])
    }

    func testWithoutYouTubeTheQueueWaitsForStashsServer() async throws {
        await pretend.fail(.find, forGood: URLError(.cannotConnectToHost))
        // One that Stash's server has trouble with even when it is back.
        await pretend.fail(.find, "a", Array(repeating: ServiceProblem.refused(500), count: 100))
        let downloads = downloads(fallback: false, patience: 2)
        let songs = ["a"] + (1...8).map { "s\($0)" }
        try await pick(songs, downloads)
        XCTAssertEqual(reasons(downloads), [])
        XCTAssertEqual(downloads.waitingCount, 9)
        XCTAssertTrue(isWaitingForTidal(downloads), "\(String(describing: downloads.hold))")
        await pretend.fail(.find, forGood: nil)
        try await wait(for: "the others to come in by themselves") { library.tracks.count == 8 }
        try await wait(for: "the one to fail") { downloads.failedCount == 1 }
        XCTAssertEqual(reasons(downloads), ["Tidal didn't give a file for this song"])
        XCTAssertEqual(Set(here.values), ["FLAC"])
        let asked = await pretend.count(.youtube)
        XCTAssertEqual(asked, 0)
    }

    func testOfflineIsNotStashsServerBeingAway() async throws {
        await pretend.fail(.find, forGood: URLError(.notConnectedToInternet))
        let downloads = downloads()
        try await pick(["a"], downloads)
        XCTAssertEqual(downloads.hold, .connection)
        XCTAssertEqual(downloads.waitingCount, 1)
        let asked = await pretend.count(.youtube)
        XCTAssertEqual(asked, 0)
    }

    /// More was asked for just before iOS took its time back: that waits for the next start too.
    func testWhatIOSStoppedDoesntStartOverByItself() async throws {
        await pretend.set(waits: true)
        let downloads = downloads()
        downloads.pick(songs(["a", "b", "c", "d"]))
        try await wait(for: "three to be under way") { downloads.active.filter { $0.progress == 0.5 }.count == 3 }
        downloads.start()
        downloads.suspend()
        try await wait(for: "them to stop") { !downloads.isRunning }
        await pretend.set(waits: false)
        XCTAssertEqual(downloads.waitingCount, 4)
        downloads.start()
        await downloads.finish()
        XCTAssertEqual(library.tracks.count, 4)
    }

    // MARK: Mobile data

    func testASongPickedOnMobileDataSaysWhyItWaitsAndCanComeInNow() async throws {
        let downloads = downloads()
        XCTAssertFalse(downloads.hasAny)
        downloads.changed(to: .metered)
        try await pick(["a", "b"], downloads)
        XCTAssertEqual(library.message, "Waiting for Wi-Fi. To download now, open Downloads in the Sync tab.")
        XCTAssertTrue(downloads.hasAny, "the Sync tab shows the way there, with or without an account")
        XCTAssertEqual(downloads.held, "Waiting for Wi-Fi", "what an album's button says")
        XCTAssertEqual(library.tracks.count, 0)
        downloads.resume()
        await downloads.finish()
        XCTAssertEqual(library.tracks.count, 2)
        XCTAssertNil(downloads.held)

        library.message = nil
        downloads.changed(to: .free)
        try await pick(["c"], downloads)
        XCTAssertNil(library.message, "nothing to explain")
        downloads.pause()
        downloads.pick(songs(["d"]))
        try await wait(for: "the notice") { library.message != nil }
        XCTAssertEqual(library.message, "Paused. See Downloads in the Sync tab.")
    }

    /// Only the listener who was told that songs wait for Wi-Fi says yes to mobile data, and only until Wi-Fi is back.
    func testDownloadNowMeansMobileDataOnlyWhileWaitingForWiFi() async throws {
        await pretend.fail(.find, "a", [TidalProblem.busy(seconds: 60)])
        let downloads = downloads()
        try await pick(["a"], downloads)
        XCTAssertTrue(isWaitingForTidal(downloads))
        await pretend.set(waits: true)
        downloads.resume()
        try await wait(for: "it to be under way") { downloads.active.first?.progress == 0.5 }
        downloads.changed(to: .metered)
        try await wait(for: "it to stop, not to go on over mobile data") { downloads.hold == .wifi && !downloads.isRunning }

        await pretend.set(waits: false)
        downloads.resume()
        await downloads.finish()
        XCTAssertEqual(library.tracks.count, 1)

        // Yes for the songs of this bus ride; back at home, more are asked for, and the listener leaves again.
        try await pick(["b"], downloads)
        XCTAssertEqual(downloads.hold, .wifi)
        await pretend.set(waits: true)
        downloads.resume()
        try await wait(for: "it to come over mobile data") { downloads.active.first?.progress == 0.5 }
        downloads.changed(to: .free)
        downloads.changed(to: .metered)
        try await wait(for: "it to stop again") { downloads.hold == .wifi && !downloads.isRunning }
        XCTAssertEqual(library.tracks.count, 1)
    }
}
