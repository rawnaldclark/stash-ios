import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import StashKit

/// Links that are pasted, what they have and what they become: from Android's MusicLinksTest, DeezerLinkClientTest, ListenBrainzPlaylistsTest and LinkImporterTest.
final class MusicLinkTests: XCTestCase {
    private let spotify = "37i9dQZF1DXcBWIGoYBM5M", mbid = "6b7d8e6a-0a7d-4a7d-9f4e-1c2b3a4d5e6f"
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    // MARK: The link alone

    func testSpotifyLinks() {
        XCTAssertEqual(MusicLink.find(in: "https://open.spotify.com/playlist/\(spotify)?si=abc"), .spotify(.playlist, spotify))
        XCTAssertEqual(MusicLink.find(in: "https://open.spotify.com/intl-de/album/\(spotify)"), .spotify(.album, spotify))
        XCTAssertEqual(MusicLink.find(in: "https://open.spotify.com/embed/track/\(spotify)"), .spotify(.song, spotify))
        XCTAssertEqual(MusicLink.find(in: "spotify:track:\(spotify)"), .spotify(.song, spotify))
        XCTAssertEqual(MusicLink.find(in: "Check out this playlist on Spotify! https://open.spotify.com/playlist/\(spotify)?si=x."), .spotify(.playlist, spotify))
        XCTAssertEqual(MusicLink.find(in: "https://spotify.link/AbCdEf?x=1"), .spotifyShort("https://spotify.link/AbCdEf"))
        for no in ["https://open.spotify.com/artist/\(spotify)", "https://open.spotify.com/playlist/short", "spotify:artist:\(spotify)", "https://open.spotify.com/song/\(spotify)"] { XCTAssertNil(MusicLink.find(in: no), no) }
    }

    func testTheLinkIsFoundAsItIsWrittenPastThoseThatAreNoMusic() {
        XCTAssertEqual(MusicLink.address(in: "see https://example.com/x and https://youtu.be/dQw4w9WgXcQ?si=z!"), "https://youtu.be/dQw4w9WgXcQ?si=z")
        XCTAssertEqual(MusicLink.address(in: "<a href=\"https://youtu.be/dQw4w9WgXcQ\">"), "https://youtu.be/dQw4w9WgXcQ")
        for no in ["", "just some words", "see https://example.com/x", "https://example.com/playlist?list=PLabcdefghij", "https://www.youtube.com/channel/UCabc"] { XCTAssertNil(MusicLink.find(in: no), no) }
    }

    func testYouTubeLinks() {
        XCTAssertEqual(MusicLink.find(in: "https://music.youtube.com/playlist?list=PLabcdefghij&si=q"), .youTubePlaylist("PLabcdefghij"))
        XCTAssertEqual(MusicLink.find(in: "https://www.youtube.com/playlist?list=OLAK5uy_abc"), .youTubePlaylist("OLAK5uy_abc"))
        XCTAssertEqual(MusicLink.find(in: "https://music.youtube.com/browse/MPREb_abcdef"), .youTubeAlbum("MPREb_abcdef"))
        XCTAssertEqual(MusicLink.find(in: "https://music.youtube.com/browse/VLPLabcdefghij"), .youTubePlaylist("PLabcdefghij"))
        XCTAssertEqual(MusicLink.find(in: "https://youtu.be/dQw4w9WgXcQ?si=z"), .youTubeSong("dQw4w9WgXcQ", from: nil))
        XCTAssertEqual(MusicLink.find(in: "https://m.youtube.com/shorts/dQw4w9WgXcQ"), .youTubeSong("dQw4w9WgXcQ", from: nil))
        // Opened from a playlist it names that; a radio is none to add.
        XCTAssertEqual(MusicLink.find(in: "https://music.youtube.com/watch?v=dQw4w9WgXcQ&list=PLabcdefghij"), .youTubeSong("dQw4w9WgXcQ", from: "PLabcdefghij"))
        XCTAssertEqual(MusicLink.find(in: "https://www.youtube.com/watch?v=dQw4w9WgXcQ&list=RDdQw4w9WgXcQ&start_radio=1"), .youTubeSong("dQw4w9WgXcQ", from: nil))
    }

    func testDeezerLinks() {
        XCTAssertEqual(MusicLink.find(in: "https://www.deezer.com/us/playlist/2255104706?utm_campaign=x"), .deezer(.playlist, "2255104706"))
        XCTAssertEqual(MusicLink.find(in: "https://deezer.com/playlist/2255104706"), .deezer(.playlist, "2255104706"))
        XCTAssertEqual(MusicLink.find(in: "https://www.deezer.com/en/album/104660202"), .deezer(.album, "104660202"))
        XCTAssertEqual(MusicLink.find(in: "https://www.deezer.com/track/717273852"), .deezer(.song, "717273852"))
        XCTAssertEqual(MusicLink.find(in: "Listen to Ivy by Frank Ocean on Deezer https://link.deezer.com/s/30aBcD?x=1"), .deezerShort("https://link.deezer.com/s/30aBcD"))
        for no in ["https://www.deezer.com/us/artist/1350335", "https://www.deezer.com/us/playlist/not-a-number", "https://notdeezer.com/playlist/2255104706"] { XCTAssertNil(MusicLink.find(in: no), no) }
    }

    func testListenBrainzLinks() {
        XCTAssertEqual(MusicLink.find(in: "https://listenbrainz.org/playlist/\(mbid)/"), .listenBrainz(mbid))
        XCTAssertEqual(MusicLink.find(in: "Weekly Jams! https://beta.listenbrainz.org/playlist/\(mbid)"), .listenBrainz(mbid))
        XCTAssertEqual(MusicLink.find(in: "https://www.listenbrainz.org/playlist/\(mbid.uppercased())/"), .listenBrainz(mbid))
        for no in ["http://listenbrainz.org/playlist/\(mbid)/", "https://listenbrainz.org/user/rob/playlists/", "https://listenbrainz.org/playlist/not-an-mbid/", "https://listenbrainz.org/playlist/\(mbid)/extra",
                   "https://listenbrainz.org.evil.example/playlist/\(mbid)/"] { XCTAssertNil(MusicLink.find(in: no), no) }
    }

    // MARK: What it has

    /// Answers by a part of the address, and notes what was asked.
    private final class Net: @unchecked Sendable {
        private let lock = NSLock()
        private var answers: [(part: String, status: Int, text: String, lands: String?)] = []
        private var seen: [String] = []
        func answer(_ part: String, _ text: String, _ status: Int = 200, lands: String? = nil) { lock.withLock { answers.append((part, status, text, lands)) } }
        /// From now on the same address gets something else.
        func forget() { lock.withLock { answers = [] } }
        var asked: [String] { lock.withLock { seen } }
        var send: Send {
            { request in
                let address = request.url!.absoluteString, body = request.httpBody.map { String(decoding: $0, as: UTF8.self) } ?? ""
                let found = self.lock.withLock { () -> (Int, String, String?)? in
                    self.seen.append(address)
                    return self.answers.first { address.contains($0.part) || body.contains($0.part) }.map { ($0.status, $0.text, $0.lands) }
                }
                guard let (status, text, lands) = found else { throw URLError(.notConnectedToInternet) }
                return (Data(text.utf8), HTTPURLResponse(url: lands.flatMap(URL.init(string:)) ?? request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
            }
        }
    }
    private func reader(_ net: Net, spotify: @escaping @Sendable (String) async -> Remote<RemoteTrack>? = { _ in nil }) -> LinkReader {
        LinkReader(send: net.send, youTube: YouTubeSound(send: net.send), spotify: spotify, token: { "secret" }, sleep: { _ in })
    }
    private func trouble(_ link: MusicLink, _ reader: LinkReader) async -> LinkTrouble? { do { _ = try await reader.read(link); return nil } catch { return error as? LinkTrouble } }

    private func embed(_ entity: String) -> String { "<html><script id=\"__NEXT_DATA__\" type=\"application/json\">{\"props\":{\"pageProps\":{\"state\":{\"data\":{\"entity\":\(entity)}}}}}</script></html>" }
    private func row(_ n: Int) -> String { "{\"uri\":\"spotify:track:\(String(format: "%022d", n))\",\"title\":\"Song \(n)\",\"subtitle\":\"Artist \(n),\u{A0}Guest\",\"duration\":\(n * 1000),\"entityType\":\"track\",\"isExplicit\":\(n == 2)}" }

    func testASpotifyPlaylistFromItsEmbedPage() async throws {
        let net = Net()
        net.answer("embed/playlist/\(spotify)", embed("""
            {"type":"playlist","name":"Road trip","subtitle":"Some\u{A0}body","coverArt":{"sources":[{"url":"small","width":64},{"url":"big","width":640}]},
             "trackList":[\(row(1)),\(row(2)),{"uri":"spotify:episode:x","title":"A podcast","subtitle":"Host","entityType":"episode"},{"uri":"spotify:local:a","title":"My file","subtitle":"Me","entityType":"track"}]}
            """))
        let found = try await reader(net).read(.spotify(.playlist, spotify))
        XCTAssertEqual([found.name, found.by, found.cover, found.service, found.ref], ["Road trip", "Some body", "big", "Spotify", "link:spotify:\(spotify)"])
        XCTAssertEqual(found.songs.map(\.title), ["Song 1", "Song 2", "My file"])
        XCTAssertEqual(found.songs[0].artists, ["Artist 1", "Guest"])
        XCTAssertEqual(found.songs[0].id, String(format: "%022d", 1))
        XCTAssertEqual(found.songs[2].id, "me/my file")
        XCTAssertEqual(found.songs.map(\.explicit), [false, true, nil])
        XCTAssertNil(found.songs[0].artURL, "a playlist's cover isn't its songs'")
        XCTAssertFalse(found.isPartial)
    }

    func testALongSpotifyPlaylistNeedsAnAccount() async throws {
        let net = Net(), list = Spotify100.rows
        net.answer("embed/playlist/", embed("{\"type\":\"playlist\",\"name\":\"Long\",\"trackList\":[\(list)]}"))
        let first = try await reader(net).read(.spotify(.playlist, spotify))
        XCTAssertEqual(first.songs.count, 100)
        XCTAssertTrue(first.isPartial)
        let all = (0..<250).map { RemoteTrack(id: "\($0)", title: "Song \($0)", artists: ["A"]) }
        let whole = try await reader(net) { _ in Remote(all, isComplete: true) }.read(.spotify(.playlist, spotify))
        XCTAssertEqual(whole.songs.count, 250)
        XCTAssertFalse(whole.isPartial)
        XCTAssertEqual(whole.name, "Long")
    }
    private enum Spotify100 { static let rows = (0..<100).map { "{\"uri\":\"spotify:track:\($0)\",\"title\":\"Song \($0)\",\"subtitle\":\"A\"}" }.joined(separator: ",") }

    func testASpotifySongAndAnAlbum() async throws {
        let net = Net()
        net.answer("embed/track/", embed("{\"type\":\"track\",\"name\":\"Ivy\",\"uri\":\"spotify:track:\(spotify)\",\"artists\":[{\"name\":\"Frank Ocean\"},{\"name\":\"Another\"}],\"duration\":249000,\"visualIdentity\":{\"image\":[{\"url\":\"c\",\"maxWidth\":300}]}}"))
        net.answer("embed/album/", embed("{\"type\":\"album\",\"name\":\"Blonde\",\"subtitle\":\"Frank Ocean\",\"trackList\":[\(row(1))],\"visualIdentity\":{\"image\":[{\"url\":\"c\",\"maxWidth\":300}]}}"))
        let song = try await reader(net).read(.spotify(.song, spotify))
        XCTAssertEqual([song.name, song.by, song.cover, song.ref], ["Ivy", "Frank Ocean, Another", "c", FoundLink.songsRef])
        XCTAssertEqual(song.songs, [RemoteTrack(id: spotify, title: "Ivy", artists: ["Frank Ocean", "Another"], artURL: "c", durationMs: 249_000)])
        let album = try await reader(net).read(.spotify(.album, spotify))
        XCTAssertEqual([album.name, album.by, album.ref, album.songs[0].album, album.songs[0].artURL], ["Blonde", "Frank Ocean", "album:spotify:\(spotify)", "Blonde", "c"])
    }

    func testShortLinksAreFollowed() async throws {
        let net = Net()
        net.answer("embed/playlist/", embed("{\"type\":\"playlist\",\"name\":\"Found\",\"trackList\":[\(row(1))]}"))
        net.answer("spotify.link/one", "", lands: "https://open.spotify.com/playlist/\(spotify)?x=1")
        net.answer("spotify.link/two", "<a href='https://open.spotify.com/'>Home</a> <a href='https://open.spotify.com/playlist/\(spotify)'>")
        net.answer("spotify.link/three", "nothing", lands: "https://open.spotify.com/artist/\(spotify)")
        for short in ["one", "two"] {
            let name = try await reader(net).read(.spotifyShort("https://spotify.link/\(short)")).name
            XCTAssertEqual(name, "Found")
        }
        let nothing = await trouble(.spotifyShort("https://spotify.link/three"), reader(net)), away = await trouble(.spotifyShort("https://spotify.link/four"), reader(net))
        XCTAssertEqual(nothing, .notMusic)
        XCTAssertEqual(away, .cantOpen)
    }

    func testWhatCannotBeOpened() async throws {
        let net = Net()
        net.answer("embed/playlist/", "a page without it")
        net.answer("embed/album/", embed("{\"type\":\"album\",\"name\":\"Podcasts\",\"trackList\":[]}"))
        let hidden = await trouble(.spotify(.playlist, spotify), reader(net)), empty = await trouble(.spotify(.album, spotify), reader(net)), away = await trouble(.spotify(.song, spotify), reader(net))
        XCTAssertEqual([hidden, empty, away], [.isPrivate, .empty, .cantOpen])
        XCTAssertEqual([LinkTrouble.isPrivate, .empty, .cantOpen, .notMusic].map(\.isPassing), [false, false, true, false])
    }

    func testADeezerPlaylistIsReadToItsEnd() async throws {
        let net = Net()
        func song(_ n: Int) -> String { "{\"id\":\(n),\"title\":\"Song \(n)\",\"duration\":200,\"explicit_lyrics\":false,\"artist\":{\"name\":\"Someone\"},\"album\":{\"title\":\"Album\",\"cover_xl\":\"https://c/\(n)\"}}" }
        net.answer("/tracks?limit=100&index=0", "{\"data\":[\((1...100).map(song).joined(separator: ","))],\"total\":102,\"next\":\"x\"}")
        net.answer("/tracks?limit=100&index=100", "{\"data\":[\(song(101)),{\"id\":5}],\"total\":102}")
        net.answer("api.deezer.com/playlist/9", "{\"title\":\"Mine\",\"creator\":{\"name\":\"Me\"},\"picture_big\":\"https://p\"}")
        let found = try await reader(net).read(.deezer(.playlist, "9"))
        XCTAssertEqual([found.name, found.by, found.cover, found.service, found.ref], ["Mine", "Me", "https://p", "Deezer", "link:deezer:9"])
        XCTAssertEqual(found.songs.count, 101)
        XCTAssertEqual(found.songs[0], RemoteTrack(id: "1", title: "Song 1", artists: ["Someone"], album: "Album", artURL: "https://c/1", durationMs: 200_000, explicit: false))
        XCTAssertFalse(found.isPartial)
    }

    func testDeezersRefusals() async throws {
        let net = Net()
        net.answer("playlist/1", "{\"error\":{\"type\":\"DataException\",\"message\":\"no data\",\"code\":800}}")
        net.answer("track/1", "{\"error\":{\"code\":800}}")
        net.answer("album/2/tracks?limit=100&index=1", "{\"error\":{\"code\":800}}")
        net.answer("album/2/tracks", "{\"data\":[{\"id\":1,\"title\":\"One\",\"artist\":{\"name\":\"A\"}}],\"total\":2}")
        net.answer("album/2", "{\"title\":\"Half\",\"artist\":{\"name\":\"A\"}}")
        net.answer("album/3", "{\"error\":{\"code\":4}}")
        let gone = await trouble(.deezer(.playlist, "1"), reader(net)), song = await trouble(.deezer(.song, "1"), reader(net)), busy = await trouble(.deezer(.album, "3"), reader(net))
        XCTAssertEqual([gone, song, busy], [.isPrivate, .cantOpen, .cantOpen])
        XCTAssertEqual(net.asked.filter { $0.contains("album/3") }.count, 4, "it was asked too often: again, a few times")
        let half = try await reader(net).read(.deezer(.album, "2"))
        XCTAssertTrue(half.isPartial)
        XCTAssertEqual(half.songs.map(\.album), ["Half"])
    }

    func testADeezerSongNamesEveryoneOnIt() async throws {
        let net = Net()
        net.answer("track/7", "{\"id\":7,\"title\":\"Both\",\"artist\":{\"name\":\"A\"},\"contributors\":[{\"name\":\"A\"},{\"name\":\"B\"},{\"name\":\"A\"}]}")
        let found = try await reader(net).read(.deezer(.song, "7"))
        XCTAssertEqual([found.by, found.ref], ["A, B", FoundLink.songsRef])
    }

    // MARK: ListenBrainz

    private func made(_ title: String, _ id: String, _ patch: String?, _ date: String, tracks: String = "") -> String {
        let about = patch.map { "\"extension\":{\"https://musicbrainz.org/doc/jspf#playlist\":{\"additional_metadata\":{\"algorithm_metadata\":{\"source_patch\":\"\($0)\"}}}}," } ?? ""
        return "{\"playlist\":{\"title\":\"\(title)\",\"creator\":\"troi-bot\",\"identifier\":\"https://listenbrainz.org/playlist/\(id)\",\(about)\"date\":\"\(date)\",\"track\":[\(tracks)]}}"
    }
    private func id(_ n: Int) -> String { String(format: "00000000-0000-4000-8000-%012d", n) }

    func testTheNewestOfEachWeeklyPlaylist() async throws {
        let net = Net()
        net.answer("validate-token", "{\"valid\":true,\"user_name\":\"a b\"}")
        net.answer("user/a%20b/playlists/createdfor?count=25", """
            {"playlists":[\(made("Weekly Exploration for ab", id(1), "weekly-exploration", "2026-12-21T00:00:00+00:00")),\(made("Top Discoveries of 2025", id(2), "top-discoveries-for-year", "2026-12-28")),
             \(made("Weekly Jams for ab, week of 2026-12-14 Mon", id(3), "weekly-jams", "2026-12-14")),\(made("weekly jams for ab, week of 2026-12-21 Mon", id(4), nil, "2026-12-21")),
             \(made("Weekly Jams, or so", id(5), "something-new", "2026-12-29")),{"playlist":{"title":"Weekly Jams"}}]}
            """)
        let weekly = await ListenBrainz(send: net.send).weekly("secret")
        XCTAssertEqual(weekly?.map(\.kind), [.jams, .exploration])
        XCTAssertEqual(weekly?.map(\.link), [.listenBrainz(id(4)), .listenBrainz(id(1))])
    }

    func testNoneYetIsNotTheSameAsNoAnswer() async {
        func weekly(_ set: (Net) -> Void) async -> [WeeklyPlaylist]? { let net = Net(); set(net); return await ListenBrainz(send: net.send).weekly("t") }
        let valid = "{\"valid\":true,\"user_name\":\"ab\"}"
        let none = await weekly { $0.answer("validate", valid); $0.answer("createdfor", "{\"playlists\":[]}") }, unknown = await weekly { $0.answer("validate", valid); $0.answer("createdfor", "{}", 404) }
        XCTAssertEqual(none, [])
        XCTAssertEqual(unknown, [])
        let busy = await weekly { $0.answer("validate", valid); $0.answer("createdfor", "{}", 429) }, check = await weekly { $0.answer("validate", valid); $0.answer("createdfor", "<html>") }
        let refused = await weekly { $0.answer("validate", "{\"valid\":false}") }, offline = await weekly { _ in }
        XCTAssertNil(busy)
        XCTAssertNil(check, "a browser check isn't an answer")
        XCTAssertNil(refused)
        XCTAssertNil(offline)
    }

    func testAListenBrainzPlaylist() async throws {
        let net = Net()
        net.answer("playlist/\(mbid)", made("Weekly Jams for ab", mbid, "weekly-jams", "2026-12-21", tracks: """
            {"title":"One","creator":"Act feat. Guest","album":"First","duration":201000,"identifier":["https://musicbrainz.org/recording/\(id(9))"],
             "extension":{"https://musicbrainz.org/doc/jspf#track":{"additional_metadata":{"caa_release_mbid":"\(id(8))"}}}},{"title":"Two","creator":"Act"},{"title":"No one's"}
            """))
        let found = try await reader(net).read(.listenBrainz(mbid))
        XCTAssertEqual([found.name, found.by, found.service, found.ref], ["Weekly Jams for ab", "troi-bot", "ListenBrainz", "link:listenbrainz:\(mbid)"])
        XCTAssertEqual(found.songs, [RemoteTrack(id: id(9), title: "One", artists: ["Act feat. Guest"], album: "First", artURL: "https://coverartarchive.org/release/\(id(8))/front-250", durationMs: 201_000),
                                     RemoteTrack(id: "act/two", title: "Two", artists: ["Act"])])
        net.forget()
        net.answer("playlist/", "{}", 401)
        let hidden = await trouble(.listenBrainz(mbid), reader(net))
        XCTAssertEqual(hidden, .isPrivate)
    }

    // MARK: Into the library

    private func song(_ n: Int, _ artist: String? = nil) -> RemoteTrack { RemoteTrack(id: String(format: "vid%08d", n), title: "Song \(n)", artists: [artist ?? "Artist \(n)"], durationMs: 200_000) }
    private func playlist(_ n: [Int]) -> FoundLink {
        FoundLink(kind: .playlist, name: "Road trip", cover: "https://i.ytimg.com/c.jpg", service: "YouTube Music", songs: n.map { song($0) }, files: "youtubeMusic", ref: "link:youtube:PLroad")
    }
    private func library() throws -> LibraryStore { try LibraryStore(path: folder.appendingPathComponent("\(UUID().uuidString).db").path) }
    private let day = Date(timeIntervalSince1970: 1_798_000_000)

    func testAddedAgainItGainsOnlyWhatItLacks() throws {
        let store = try library()
        let first = try store.add(playlist([1, 2, 3, 2]), at: day), again = try store.add(playlist([2, 3, 4, 5]), at: day)
        XCTAssertEqual(first.playlist, again.playlist)
        XCTAssertEqual([first.songs, again.songs], [3, 2])
        XCTAssertEqual(try store.songs(in: first.playlist).map(\.song.title), ["Song 1", "Song 2", "Song 3", "Song 4", "Song 5"])
        let shown = try store.playlists()
        XCTAssertEqual(shown.map(\.name), ["Road trip"])
        XCTAssertTrue(shown[0].isOwn)
        XCTAssertEqual(shown[0].artURL, "https://i.ytimg.com/c.jpg")
        XCTAssertEqual(try store.playlist(of: playlist([])), first.playlist)
        try store.removePlaylist(first.playlist)
        XCTAssertNil(try store.playlist(of: playlist([])), "taken out, it can come again")
    }

    func testASongThatIsHereAlreadyIsThatSong() throws {
        let store = try library()
        let file = try store.add(Track(title: "Song 1", artist: "Artist 1", durationMs: 201_000, fileName: "one.flac"))
        let liked = try store.file([RemoteTrack(id: "sp2", title: "Song 2 - Remastered 2011", artists: ["Artist 2"], durationMs: 200_000)], from: "spotify")[0]
        try store.setLiked(song: liked.id, at: day)
        let added = try store.add(playlist([1, 2, 3]), at: day), there = try store.songs(in: added.playlist)
        XCTAssertEqual(added.songs, 3)
        XCTAssertEqual(there.map(\.trackID), [file.id, nil, nil])
        XCTAssertEqual(there[1].id, liked.id)
        XCTAssertEqual(there[2].service, "youtubeMusic")
        XCTAssertEqual(try store.add(playlist([1, 2, 3]), at: day).songs, 0)
    }

    func testSongsComeIntoOnePlaylist() throws {
        let store = try library()
        func one(_ n: Int, _ service: String) -> FoundLink { FoundLink(kind: .song, name: "Song \(n)", cover: "c", service: "", songs: [song(n)], files: service, ref: FoundLink.songsRef) }
        let first = try store.add(one(1, "youtubeMusic"), at: day)
        XCTAssertEqual(try store.add(one(2, "deezer"), at: day), LinkAdded(playlist: first.playlist, songs: 1))
        XCTAssertEqual(try store.add(one(2, "youtubeMusic"), at: day).songs, 0, "the same song from another service")
        XCTAssertEqual(try store.playlists().map(\.name), ["Songs from links"])
        XCTAssertNil(try store.playlists()[0].artURL, "it wears no song's cover of its own")
    }

    func testAnAlbumIsNeverHereTwice() throws {
        let store = try library(), songs = ["15 Step", "Bodysnatchers", "Nude", "Weird Fishes/Arpeggi", "All I Need", "Reckoner"]
        func album(_ service: String, _ titles: [String], by: String = "Radiohead") -> FoundLink {
            FoundLink(kind: .album, name: "In Rainbows", by: by, service: "", songs: titles.enumerated().map { RemoteTrack(id: "\(service)\($0.offset)\($0.element)", title: $0.element, artists: [by]) }, files: service, ref: "album:\(service):x")
        }
        let first = try store.add(album("youtubeMusic", songs), at: day)
        XCTAssertEqual(try store.playlist(of: album("spotify", songs)), first.playlist)
        XCTAssertEqual(try store.add(album("spotify", songs), at: day), LinkAdded(playlist: first.playlist, songs: 0))
        XCTAssertNil(try store.playlist(of: album("deezer", ["MK 1", "Down Is the New Up", "Go Slowly", "MK 2"])), "another album of that name")
        XCTAssertNil(try store.playlist(of: album("deezer", songs, by: "A Cover Band")))
    }
}
