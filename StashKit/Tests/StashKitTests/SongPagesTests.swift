import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import StashKit

/// View Artist, View Album and Share.
final class SongPagesTests: XCTestCase {
    private func recorded(_ name: String) throws -> JSON {
        let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"))
        return try XCTUnwrap(JSON(try Data(contentsOf: url)))
    }

    /// The player's queue for one video: who made it and its album, each with its page.
    private func queue(_ video: String, _ title: String, by artists: [(String, String?)], album: (String, String)? = nil) -> String {
        func run(_ text: String, _ page: String?) -> String {
            page.map { #"{"text":"\#(text)","navigationEndpoint":{"browseEndpoint":{"browseId":"\#($0)"}}}"# } ?? #"{"text":"\#(text)"}"#
        }
        let by = artists.map { run($0.0, $0.1) }.joined(separator: #",{"text":" & "},"#) + #",{"text":" • "},"# + (album.map { run($0.0, $0.1) } ?? run("5M views", nil))
        let row = #"{"playlistPanelVideoRenderer":{"videoId":"\#(video)","title":{"runs":[{"text":"\#(title)"}]},"longBylineText":{"runs":[\#(by)]},"lengthText":{"runs":[{"text":"3:59"}]},"thumbnail":{"thumbnails":[{"url":"https://lh3.googleusercontent.com/a=w60-h60","width":60}]}}}"#
        return #"{"contents":{"singleColumnMusicWatchNextResultsRenderer":{"tabbedRenderer":{"watchNextTabbedResultsRenderer":{"tabs":[{"tabRenderer":{"content":{"musicQueueRenderer":{"content":{"playlistPanelRenderer":{"contents":[\#(row)]}}}}}}]}}}}}"#
    }

    /// A YouTube with recorded searches, and these answers for videos. It counts what it is asked.
    private final class Tube: @unchecked Sendable {
        let lock = NSLock()
        var asked: [String] = []
        let searches: [String: Data], videos: [String: String]
        init(_ searches: [String: Data], _ videos: [String: String]) { self.searches = searches; self.videos = videos }
        var sound: YouTubeSound {
            YouTubeSound(send: { r in
                let body = JSON(r.httpBody ?? Data()), isVideo = r.url!.path.hasSuffix("next")
                let key = isVideo ? body?["videoId"]?.text ?? "" : body?["params"]?.text ?? body?["browseId"]?.text ?? "plain"
                self.lock.withLock { self.asked.append(key) }
                guard let data = isVideo ? self.videos[key].map({ Data($0.utf8) }) : self.searches[key] else { throw URLError(.badServerResponse) }
                return (data, HTTPURLResponse(url: r.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            })
        }
    }

    private func tube(_ videos: [String: String] = [:], without missing: String? = nil) throws -> Tube {
        var searches: [String: Data] = [:]
        for (key, name) in ["plain": "catalog_search_plain", YouTubeSound.songsFilter: "catalog_search_songs", YouTubeSound.albumsFilter: "catalog_search_albums",
                            YouTubeSound.artistsFilter: "catalog_search_artists", "MPREb_8nfkkpxSV9M": "catalog_album"] where key != missing {
            searches[key] = try Data(contentsOf: XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures")))
        }
        return Tube(searches, videos)
    }

    // MARK: The artist

    func testTheSongItselfSaysWhichOfTwoActsMadeIt() async throws {
        // YouTube's list has a Glass Animals too, but this song is another act's of that name.
        let tube = try tube(["aaaaaaaaaaa": queue("aaaaaaaaaaa", "Pools", by: [("Someone", "UCother"), ("Glass Animals", "UCthe-other-one")], album: ("Zaba", "MPREb_z"))])
        let found = await tube.sound.artist(of: PageSong("Pools", by: "Glass Animals, Someone", video: "aaaaaaaaaaa"))
        XCTAssertEqual(found?.id, "UCthe-other-one")
        XCTAssertEqual(tube.asked, ["aaaaaaaaaaa"])
    }

    func testAPlainUploadsArtistIsFoundByName() async throws {
        let tube = try tube(["aaaaaaaaaaa": queue("aaaaaaaaaaa", "Heat Waves", by: [("SomeChannel", nil)])])
        let found = await tube.sound.artist(of: PageSong("Heat Waves", by: "glass animals", video: "aaaaaaaaaaa"))
        XCTAssertEqual(found?.id, "UCfeJiV0Xu-C4z4DApRcznig")
        XCTAssertNotNil(found?.picture)
    }

    func testASongWithoutAVideoIsFoundFirst() async throws {
        let tube = try tube(["XDjB9E3YtUE": queue("XDjB9E3YtUE", "Heat Waves", by: [("Glass Animals", "UCof-the-song")], album: ("Dreamland", "MPREb_d"))])
        let found = await tube.sound.artist(of: PageSong("Heat Waves", by: "Glass Animals"))
        XCTAssertEqual(found?.id, "UCof-the-song")
        // An answer for another video says nothing about this one: then the name decides.
        let wrong = try self.tube(["XDjB9E3YtUE": queue("bbbbbbbbbbb", "Heat Waves", by: [("Glass Animals", "UCof-the-song")])])
        let byName = await wrong.sound.artist(of: PageSong("Heat Waves", by: "Glass Animals"))
        XCTAssertEqual(byName?.id, "UCfeJiV0Xu-C4z4DApRcznig")
    }

    func testAnotherActsPageIsNeverOpened() async throws {
        let tube = try tube()
        for name in ["Sigur Rós", "", "Unknown artist"] {
            let found = await tube.sound.artist(of: PageSong("", by: name))
            XCTAssertNil(found, name)
        }
        let offline = await Tube([:], [:]).sound.artist(of: PageSong("Heat Waves", by: "Glass Animals"))
        XCTAssertNil(offline)
    }

    func testNames() {
        let found = ["Bon", "Beyoncé", "AC/DC", "Simon & Garfunkel", "Paul Simon"].map { FoundArtist(id: "UC" + $0, name: $0) }
        func named(_ name: String, loosely: Bool = false) -> String? { YouTubeSound.named(name, in: found, loosely: loosely)?.name }
        XCTAssertEqual(named("BEYONCE"), "Beyoncé")
        XCTAssertEqual(named("AC DC"), "AC/DC")
        XCTAssertEqual(named("simon & garfunkel"), "Simon & Garfunkel")
        XCTAssertEqual(named("Jay-Z & Beyoncé"), "Beyoncé")
        XCTAssertEqual(named("Someone feat. Beyoncé"), "Beyoncé")
        XCTAssertNil(named("Bon Iver"))
        XCTAssertEqual(named("Bon Iver", loosely: true), "Bon")
        XCTAssertNil(named("Q", loosely: true))
    }

    // MARK: The album

    func testAnAlbumIsItsOwnActs() async throws {
        let tube = try tube()
        let found = await tube.sound.album(of: PageSong("Heat Waves", by: "Glass Animals", album: "Dreamland"))
        XCTAssertEqual(found?.id, "MPREb_8nfkkpxSV9M")
        let zaba = await tube.sound.album(of: PageSong("Pools", by: "Glass Animals", album: "Zaba"))
        XCTAssertEqual(zaba?.title, "ZABA")
        // The filtered search always offers something: nothing by this act or of this name is no page.
        let none = await tube.sound.album(of: PageSong("Hoppípolla", by: "Sigur Rós", album: "Takk..."))
        XCTAssertNil(none)
    }

    /// Where a flagged song is looked for first.
    func testASongOnItsOwnAlbum() async throws {
        let tube = try tube()
        let found = await tube.sound.versions(onAlbumOf: PageSong("Heat Waves", by: "Glass Animals", album: "Dreamland"))
        let best = try XCTUnwrap(SongVersion.best(found, of: "Heat Waves", by: "Glass Animals", length: 0, but: "thewrongone"))
        XCTAssertEqual(best.song.title, "Heat Waves")
        XCTAssertTrue(best.isSong)
        XCTAssertNil(SongVersion.best(found, of: "Heat Waves", by: "Glass Animals", length: 0, but: best.id), "never the one that it has")
        // ZABA has no page here, and an album without a name isn't looked for.
        for album in ["Zaba", ""] {
            let none = await tube.sound.versions(onAlbumOf: PageSong("Pools", by: "Glass Animals", album: album))
            XCTAssertEqual(none, [])
        }
    }

    func testTheAlbumRatherThanTheSingleOfItsName() {
        let single = FoundAlbum(id: "s", title: "Lover", artist: "Taylor Swift", kind: "Single"), album = FoundAlbum(id: "a", title: "Lover", artist: "Taylor Swift", kind: "Album")
        let another = FoundAlbum(id: "x", title: "Lover", artist: "Someone", kind: "Album"), live = FoundAlbum(id: "l", title: "Lover (Live)", artist: "Taylor Swift", kind: "Album")
        XCTAssertEqual(YouTubeSound.pick("Lover", by: "Taylor Swift", top: single, from: [another, live, album])?.id, "a")
        XCTAssertEqual(YouTubeSound.pick("Lover", by: "Taylor Swift", top: single, from: [another, live])?.id, "s")
        XCTAssertEqual(YouTubeSound.pick("Lover", by: "Taylor Swift", top: album, from: [another])?.id, "a")
        // A card that names nobody, or somebody else, doesn't count.
        XCTAssertEqual(YouTubeSound.pick("Lover", by: "Taylor Swift", top: FoundAlbum(id: "n", title: "Lover", artist: ""), from: [another, live, album])?.id, "a")
        XCTAssertEqual(YouTubeSound.pick("Lover", by: "Taylor Swift", top: nil, from: [another])?.id, "x")
        XCTAssertNil(YouTubeSound.pick("Lover", by: "Taylor Swift", top: nil, from: [FoundAlbum(id: "o", title: "Other", artist: "Someone")]))
    }

    func testASongWithoutItsAlbumsNameStillFindsIt() async throws {
        let song = queue("XDjB9E3YtUE", "Heat Waves", by: [("Glass Animals", "UCg")], album: ("Dreamland", "MPREb_d"))
        // Its own video names the album.
        let own = try tube(["XDjB9E3YtUE": song])
        let found = await own.sound.album(of: PageSong("Heat Waves", by: "Glass Animals", video: "XDjB9E3YtUE"))
        XCTAssertEqual(found, FoundAlbum(id: "MPREb_d", title: "Dreamland", artist: "Glass Animals", cover: found?.cover))
        XCTAssertEqual(own.asked, ["XDjB9E3YtUE"])
        // A plain upload names none: the same song in the catalogue does.
        let upload = try tube(["aaaaaaaaaaa": queue("aaaaaaaaaaa", "Heat Waves", by: [("SomeChannel", nil)]), "XDjB9E3YtUE": song])
        let other = await upload.sound.album(of: PageSong("Heat Waves", by: "Glass Animals", video: "aaaaaaaaaaa"))
        XCTAssertEqual(other?.id, "MPREb_d")
        XCTAssertTrue(PageSong("Heat Waves", by: "Glass Animals").hasAlbum(looksUp: true))
        XCTAssertFalse(PageSong("Heat Waves", by: "Glass Animals").hasAlbum(looksUp: false))
        XCTAssertFalse(PageSong("Heat Waves", by: "Unknown artist").hasAlbum(looksUp: true))
        XCTAssertTrue(PageSong("Heat Waves", by: "", album: "Dreamland").hasAlbum(looksUp: false))
    }

    func testTheLibrarysOwnPages() {
        func song(_ id: Int64, _ title: String, _ artist: String, _ album: String) -> Track { Track(id: id, title: title, artist: artist, album: album, durationMs: 1, fileName: "\(id)") }
        let songs = [song(1, "One", "Beyoncé, Shakira", "B'Day"), song(2, "Two", "beyonce", "B'Day"), song(3, "Three", "Shakira", "B'Day"), song(4, "Four", "Beyoncé", "")]
        let artist = songs.page(ofArtist: PageSong("Four", by: "Beyoncé"))
        XCTAssertEqual(artist?.tracks.map(\.id), [1, 2, 4])
        XCTAssertNil(artist?.artist)
        // One act's album is one page, whoever else sings along.
        XCTAssertEqual(songs.page(ofAlbum: PageSong("One", by: "Beyoncé, Shakira", album: "b'day"))?.tracks.map(\.id), [1, 2])
        XCTAssertNil(songs.page(ofAlbum: PageSong("Four", by: "Beyoncé")))
        XCTAssertNil(songs.page(ofArtist: PageSong("x", by: "Nobody")))
    }

    // MARK: Share

    private let track = Track(id: 7, title: "Señorita & Co?", artist: "Ana, Bo", album: "Ré/mi", durationMs: 61_000, fileName: "a.flac")

    func testWhatShareSends() throws {
        let song = SharedSong(track, ids: ["spotify": "4abc", "youtubeMusic": "aaaaaaaaaaa", "file": "a.flac"], cover: "https://i.scdn.co/image/1")
        XCTAssertEqual(song.words, "Ana, Bo — Señorita & Co?")
        XCTAssertEqual(song.words(with: "https://x.test"), "Ana, Bo — Señorita & Co?\nhttps://x.test")
        XCTAssertEqual(song.spotifyLink, "https://open.spotify.com/track/4abc")
        XCTAssertEqual(song.youTubeLink, "https://music.youtube.com/watch?v=aaaaaaaaaaa")
        XCTAssertEqual(song.longLink, "https://stashfm.app/t?t=Se%C3%B1orita%20%26%20Co%3F&a=Ana%2C%20Bo&al=R%C3%A9%2Fmi&d=61000&sp=4abc&yt=aaaaaaaaaaa")
        XCTAssertEqual(JSON(song.body), .object(["t": .string("Señorita & Co?"), "a": .string("Ana, Bo"), "al": .string("Ré/mi"), "d": .number(61_000), "sp": .string("4abc"),
                                                 "yt": .string("aaaaaaaaaaa"), "art": .string("https://i.scdn.co/image/1")]))
        // Only what is known, and never a cover from elsewhere.
        let bare = SharedSong(Track(title: " ", artist: "", durationMs: 0, fileName: "b"), cover: "https://i.scdn.co.evil.test/1")
        XCTAssertEqual(JSON(bare.body), .object(["t": .string("Unknown title"), "a": .string("Unknown artist")]))
        XCTAssertNil(bare.spotifyLink)
        for cover in ["http://i.scdn.co/1", "file:///private/a.jpg", "https://192.168.1.4/a.jpg", ""] { XCTAssertFalse(SharedSong.isKnown(cover: cover), cover) }
        XCTAssertTrue(SharedSong.isKnown(cover: "https://a.c.saavncdn.com/1"))
    }

    func testTheShortLinkOrTheLongOne() async throws {
        let song = SharedSong(track)
        func link(_ answer: @escaping @Sendable (URLRequest) async throws -> (Int, String)) async -> String {
            await StashLinks(send: { r in
                let (status, body) = try await answer(r)
                return (Data(body.utf8), HTTPURLResponse(url: r.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
            }).link(for: song)
        }
        let body = song.body
        let short = await link { r in
            XCTAssertEqual(r.url?.absoluteString, "https://stashfm.app/v1/tracks")
            XCTAssertEqual(r.httpMethod, "POST")
            XCTAssertEqual(r.httpBody, body)
            return (201, #"{"id":"aB3dE6gH"}"#)
        }
        XCTAssertEqual(short, "https://stashfm.app/t/aB3dE6gH")
        let refused = await link { _ in (429, #"{"id":"aB3dE6gH"}"#) }, odd = await link { _ in (200, #"{"id":"../../evil"}"#) }, offline = await link { _ in throw URLError(.notConnectedToInternet) }
        XCTAssertEqual([refused, odd, offline], Array(repeating: song.longLink, count: 3))
    }

    func testWhatTakesTooLongIsLeft() async {
        let started = Date()
        let late: Int? = await soon(0.1) { try? await Task.sleep(nanoseconds: 5_000_000_000); return 1 }
        XCTAssertNil(late)
        XCTAssertLessThan(Date().timeIntervalSince(started), 3)
        let quick: Int? = await soon(5) { 2 }
        XCTAssertEqual(quick, 2)
    }

    func testWhatTheServicesCallASong() throws {
        let path = NSTemporaryDirectory() + "stash-\(UUID().uuidString).db", store = try LibraryStore(path: path)
        let db = try Database(path: path)
        let here = try store.add(Track(title: "One", artist: "Ana", durationMs: 1, fileName: "1.flac"))
        try db.run("INSERT INTO songs (service, ref, title, artists, album, art_url, duration_ms, track_id) VALUES ('spotify', 'sp1', 'One', 'Ana', '', 'https://i.scdn.co/1', 1, \(here.id))")
        try db.run("INSERT INTO songs (service, ref, title, artists, album, duration_ms, track_id) VALUES ('youtubeMusic', 'yt1', 'One', 'Ana', '', 1, \(here.id))")
        try db.run("INSERT INTO songs (service, ref, title, artists, album, duration_ms) VALUES ('youtubeMusic', 'yt2', 'Two', 'Ana', '', 1)")
        let one = try store.ids(of: here)
        XCTAssertEqual(one.ids, ["spotify": "sp1", "youtubeMusic": "yt1"])
        XCTAssertEqual(one.cover, "https://i.scdn.co/1")
        let two = try store.ids(of: Track(id: -3, title: "Two", artist: "Ana", durationMs: 1, fileName: ""))
        XCTAssertEqual(two.ids, ["youtubeMusic": "yt2"])
        XCTAssertNil(two.cover)
    }
}
