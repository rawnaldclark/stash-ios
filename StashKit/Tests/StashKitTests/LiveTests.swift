import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import StashKit
import XCTest

/// Test only, never merged: the parts that need no account, against the real services. It prints counts and public names, never an address or a key.
final class LiveTests: XCTestCase {
    static let send: Send = { request in
        for n in 0..<3 {
            do {
                let (data, response) = try await URLSession(configuration: .ephemeral).data(for: request)
                let answer = response as! HTTPURLResponse
                // Only of the services that everybody knows: Stash's own addresses stay out of the log.
                if answer.statusCode != 200, let host = request.url?.host, ["musicbrainz.org", "coverartarchive.org", "music.youtube.com", "open.spotify.com"].contains(host) { print("LIVE   (\(host) answered \(answer.statusCode))") }
                return (data, answer)
            } catch where n < 2 { try await Task.sleep(for: .seconds(2)) }
        }
        throw URLError(.notConnectedToInternet)
    }
    let youTube = YouTubeSound(send: LiveTests.send)
    func say(_ words: String) { print("LIVE " + words) }
    var folder: URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    // 28, 29, 30
    func testMoods() async throws {
        let grids = try await youTube.moods()
        say("moods: \(grids.moods.count) moods, \(grids.genres.count) genres, colours \((grids.moods + grids.genres).filter { $0.color != nil }.count), first \(grids.moods.first?.title ?? "none")")
        XCTAssertGreaterThan(grids.moods.count, 5); XCTAssertGreaterThan(grids.genres.count, 10)
        for tile in [grids.moods[0], grids.moods[grids.moods.count / 2], grids.genres[0], grids.genres[grids.genres.count - 1]] {
            let page = try await youTube.mood(tile), cards = page.shelves.flatMap(\.cards), songs = page.shelves.flatMap(\.songs)
            say("mood \(tile.title): \(page.shelves.count) shelves, \(cards.count) cards, \(songs.count) songs, covers \(page.covers(4).count)")
            XCTAssertFalse(cards.isEmpty && songs.isEmpty, tile.title)
            guard let card = cards.first(where: { !$0.id.hasPrefix("MPRE") }) else { continue }
            let list = try await youTube.playlist(card.id)
            say("  its playlist \(card.title): \(list.songs.count) songs, with a length \(list.songs.filter { $0.durationMs > 0 }.count), with an artist \(list.songs.filter { !$0.artists.isEmpty }.count)")
            XCTAssertGreaterThan(list.songs.count, 3)
        }
    }
    func testRelated() async throws {
        for (title, artist) in [("Midnight City", "M83"), ("Hallucinate", "Dua Lipa"), ("Jóga", "Björk"), ("Hyperballad", "Björk"), ("Für Hildegard von Bingen", "Devendra Banhart"), ("Hoppípolla", "Sigur Rós"), ("Déjà vu", "Beyoncé"), ("Mañana", "Tainy")] {
            guard let song = try await youTube.song(artist, title) else {
                for v in try await youTube.songVersions(YouTubeSound.words(for: title, by: artist)).prefix(6) { say("  \(title) isn't among: \(v.song.title) by \(v.song.artists.joined(separator: " + ")), \(v.song.durationMs / 1000) s") }
                XCTFail(title); continue
            }
            let related = try await youTube.related(to: song.id)
            say("because you like \(title): found by \(song.artists.first ?? "nobody"), \(related.count) songs, by others \(related.filter { !$0.artists.contains(artist) }.count)")
            XCTAssertGreaterThan(related.count, 5)
        }
    }
    func testNewFromArtists() async throws {
        let year = Calendar.current.component(.year, from: Date())
        for name in ["Taylor Swift", "Radiohead", "Björk", "King Gizzard & the Lizard Wizard"] {
            guard let (artist, isExact) = try await youTube.lookUp(artist: name) else { XCTFail(name); continue }
            let page = try await youTube.artist(artist.id)
            let recent = (page.albums + page.singles).filter { Int($0.year ?? "") ?? 0 >= year - 1 }.count
            say("new from \(name): exact \(isExact), \(page.songs.count) songs, \(page.albums.count) albums, \(page.singles.count) singles, with a year \((page.albums + page.singles).filter { $0.year != nil }.count), since last year \(recent)")
            XCTAssertTrue(isExact); XCTAssertFalse(page.albums.isEmpty)
        }
    }

    // 22
    func testArtistAndAlbumOfASong() async throws {
        for (title, artist, album) in [("Karma Police", "Radiohead", "OK Computer"), ("Blinding Lights", "The Weeknd", ""), ("Hyperballad", "Björk", "Post"), ("Shape of You", "Ed Sheeran", "÷ (Deluxe)")] {
            let song = PageSong(title, by: artist, album: album), act = await youTube.artist(of: song), found = await youTube.album(of: song)
            var songs = 0
            if let found { songs = try await youTube.album(found.id).songs.count }
            say("pages of \(title): artist \(act?.name ?? "NONE"), album \(found?.title ?? "NONE") with \(songs) songs")
            XCTAssertNotNil(act); XCTAssertNotNil(found); XCTAssertGreaterThan(songs, album.isEmpty ? 0 : 3)
        }
    }

    // 43, 44
    func testVersions() async throws {
        for (title, artist) in [("Running Up That Hill", "Kate Bush"), ("Creep", "Radiohead")] {
            let words = YouTubeSound.words(for: title, by: artist), songs = try await youTube.songVersions(words), videos = try await youTube.videoVersions(words)
            say("versions of \(title): \(songs.count) songs of which \(SongVersion.only(songs, of: title, by: artist).count) fit, \(videos.count) videos of which \(SongVersion.only(videos, of: title, by: artist).count) fit, lengths on \((songs + videos).filter { $0.song.durationMs > 0 }.count)")
            XCTAssertGreaterThan(SongVersion.only(songs, of: title, by: artist).count, 2); XCTAssertGreaterThan(SongVersion.only(videos, of: title, by: artist).count, 2)
        }
        let same = await youTube.versions(onAlbumOf: PageSong("Karma Police", by: "Radiohead", album: "OK Computer"))
        say("versions on its album: \(same.count)")
        XCTAssertGreaterThan(same.count, 5)
    }

    // 34
    private func read(_ what: String, _ link: String) async {
        guard let found = MusicLink.find(in: link) else { return XCTFail("not a link: \(what)") }
        do {
            let page = try await LinkReader(send: Self.send, youTube: youTube).read(found)
            say("link \(what): \(page.kind) from \(page.service), \"\(page.name)\" by \(page.by ?? "nobody"), \(page.songs.count) songs, lengths \(page.songs.filter { $0.durationMs > 0 }.count), cover \(page.cover != nil), only some \(page.isPartial)")
        } catch {
            say("link \(what): FAILED \(error)")
            XCTFail("\(what): \(error)")
        }
    }
    func testSpotifyLinks() async throws {
        await read("Spotify song", "https://open.spotify.com/track/11dFghVXANMlKmJXsNCbNl?si=abc")
        await read("Spotify album", "https://open.spotify.com/album/4aawyAB9vmqN3uQ7FjRGTy")
        await read("Spotify playlist", "https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M")
        await read("Spotify playlist, long", "https://open.spotify.com/playlist/37i9dQZF1DX4UtSsGT1Sbe")
    }
    func testDeezerLinks() async throws {
        await read("Deezer song", "https://www.deezer.com/track/3135556")
        await read("Deezer album", "https://www.deezer.com/en/album/302127")
        await read("Deezer playlist", "https://www.deezer.com/playlist/908622995")
    }
    func testYouTubeLinks() async throws {
        await read("YouTube song", "https://music.youtube.com/watch?v=dQw4w9WgXcQ")
        await read("YouTube video", "https://youtu.be/dQw4w9WgXcQ")
        await read("YouTube playlist", "https://www.youtube.com/playlist?list=PLMC9KNkIncKtPzgY-5rmhvj7fax8fdxoj")
        guard let album = await youTube.album(of: PageSong("Karma Police", by: "Radiohead", album: "OK Computer")) else { return XCTFail("no album") }
        await read("YouTube Music album", "https://music.youtube.com/browse/\(album.id)")
    }
    func testListenBrainzLinks() async throws {
        for part in ["createdfor", ""] {
            let (data, _) = try await Self.send(URLRequest(url: URL(string: "https://api.listenbrainz.org/1/user/rob/playlists\(part.isEmpty ? "" : "/" + part)")!))
            guard let address = JSON(data)?["playlists"]?.array?.compactMap({ $0["playlist"]?["identifier"]?.text }).first else { say("ListenBrainz: no playlist to try (\(part))"); continue }
            await read("ListenBrainz \(part.isEmpty ? "own" : "made for a listener")", address)
        }
    }

    // 61
    func testAlbumBacks() async throws {
        let backs = try AlbumBacks(path: folder.appendingPathComponent("library.db").path, brain: MusicBrainz(send: Self.send), send: Self.send)
        var with = 0
        for (artist, title) in [("Pink Floyd", "The Dark Side of the Moon"), ("Radiohead", "OK Computer"), ("Daft Punk", "Discovery")] {
            let start = Date(), found = await backs.find(BackAlbum(artist: artist, title: title)!)
            say("back of \(title): \(found == nil ? "NO ANSWER" : found?.back != nil ? "a back" : "none"), \(found?.inside.count ?? 0) pages inside, \(Int(Date().timeIntervalSince(start))) s")
            if let back = found?.back, let url = URL(string: back) {
                with += 1
                let (data, response) = try await Self.send(URLRequest(url: url))
                say("  its picture: status \(response.statusCode), \(data.count / 1024) KB")
                XCTAssertEqual(response.statusCode, 200)
            }
        }
        XCTAssertGreaterThan(with, 1)
    }

    // 20
    func testRadio() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let keys = LastFmKeys(key: environment["LASTFM_API_KEY"] ?? "", secret: environment["LASTFM_API_SECRET"] ?? "", server: environment["LASTFM_PROXY_URL"] ?? "", version: "0.2.0") else { return say("radio: not tried, this run was given no keys") }
        for reach in RadioReach.allCases {
            let radio = try Radio(path: folder.appendingPathComponent("library.db").path, keys: keys, send: Self.send, youTube: Self.send), start = Date()
            let seed = RadioSeed(songs: [.init("Midnight City", by: "M83")])
            let preview = try await radio.preview(seed, reach), took = Int(Date().timeIntervalSince(start))
            let (station, first) = try await radio.start(seed, reach), more = await radio.more(of: station)
            say("radio, \(reach.rawValue): sheet after \(took) s, leans on \(preview.leans.joined(separator: ", ")); \(first.count) songs, then \(more.count); artists \(Set((first + more).compactMap(\.artists.first)).count); twice \(first.count + more.count - Set((first + more).map(\.id)).count)")
            XCTAssertGreaterThan(first.count, 7); XCTAssertGreaterThan(more.count, 5)
        }
        let radio = try Radio(path: folder.appendingPathComponent("library.db").path, keys: keys, send: Self.send, youTube: Self.send)
        let (_, songs) = try await radio.start(RadioSeed(artists: ["Ali Farka Touré"]), .mixed)
        say("radio of an artist: \(songs.count) songs")
        XCTAssertGreaterThan(songs.count, 5)
    }

    // 48: a followed mix as Android sends it, names and no covers. Made here: nobody's mix is read, and nothing is told to Stash's own site.
    func testCoversOfAFollowedMix() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let keys = LastFmKeys(key: environment["LASTFM_API_KEY"] ?? "", secret: environment["LASTFM_API_SECRET"] ?? "", server: environment["LASTFM_PROXY_URL"] ?? "", version: "0.2.0") else { return say("covers: not tried, this run was given no keys") }
        let names = [("Radiohead", "Karma Police"), ("Daft Punk, Pharrell Williams, Nile Rodgers", "Get Lucky (feat. Pharrell Williams and Nile Rodgers)"), ("Björk", "Hyperballad"), ("The Killers", "Somebody Told Me"),
                     ("Tyler, The Creator", "EARFQUAKE"), ("Earth, Wind & Fire", "September"), ("Billie Eilish", "BIRDS OF A FEATHER"), ("Kendrick Lamar, SZA", "luther"), ("Fleetwood Mac", "Dreams - 2004 Remaster"),
                     ("M83", "Midnight City"), ("Ali Farka Touré, Ry Cooder", "Ai Du"), ("Tame Impala", "The Less I Know The Better"), ("Sigur Rós", "Hoppípolla"), ("Arctic Monkeys", "505"), ("Bad Bunny", "Tití Me Preguntó"),
                     ("Nirvana", "Smells Like Teen Spirit"), ("Dua Lipa, DaBaby", "Levitating (feat. DaBaby)"), ("Miles Davis", "So What (feat. John Coltrane, Cannonball Adderley & Bill Evans)"), ("Cocteau Twins", "Heaven or Las Vegas"),
                     ("椎名林檎", "丸ノ内サディスティック"), ("The Weeknd", "Blinding Lights"), ("Fred again.., Baby Keem", "leavemealone"), ("Queen", "Bohemian Rhapsody - Remastered 2011"), ("Burna Boy", "Last Last")]
        let path = folder.appendingPathComponent("library.db").path, store = try LibraryStore(path: path), start = Date()
        let songs = names.enumerated().compactMap { n, name in SharedSong(title: name.1, artist: name.0, durationMs: 200_000, spotify: String(format: "%022d", n)) }
        let list = try store.follow(SharedMix(id: "Mix00001", version: 1, name: "Live", by: nil, covers: [], songs: songs), at: Date())
        XCTAssertEqual(try store.songs(in: list).filter { $0.song.artURL != nil }.count, 0)
        final class Shown: @unchecked Sendable { var after: [Double] = [] }
        let shown = Shown()
        await (try MixMaker(path: path, keys: keys, send: Self.send, isOnline: { true })).coverPlaylists { shown.after.append(Date().timeIntervalSince(start)) }
        let found = try store.songs(in: list).map(\.song)
        say("covers: \(found.filter { $0.artURL != nil }.count) of \(found.count) found in \(Int(Date().timeIntervalSince(start))) s; shown after \(shown.after.map { String(format: "%.1f", $0) }.joined(separator: ", ")) s")
        for song in found where song.artURL == nil { say("covers: none for \(song.title) by \(song.artists.joined(separator: ", "))") }
        var whole = 0
        for address in found.compactMap(\.artURL) {
            guard let url = URL(string: address), let (data, answer) = try? await Self.send(URLRequest(url: url)) else { continue }
            if answer.statusCode == 200, data.count > 2_000, data.starts(with: [0xFF, 0xD8]) || data.starts(with: [0x89, 0x50]) || data.prefix(12).suffix(4) == Data("WEBP".utf8) { whole += 1 } else { say("covers: an address answered \(answer.statusCode) with \(data.count) bytes") }
        }
        say("covers: \(whole) of them are whole pictures")
        XCTAssertGreaterThan(whole, names.count * 3 / 4)
    }

    // 47: only the search, no sound: that would count against the day's songs.
    func testFindInFlac() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let config = StashConfig.address(environment["STASH_CONFIG_URL"] ?? ""), let key = environment["STASH_CONFIG_KEY"], !key.isEmpty else { return say("FLAC: not tried, this run was given no address") }
        let install = StashTidal.newInstall(), kept = Kept()
        let tidal = StashTidal(config: config, key: key, install: { install }, agent: "Stash/0.2.0 (iPhone)",
                               tools: .init(send: Self.send, verify: { _, _, _ in true }, kept: { nil }, keep: { _ in }, keptPass: { kept.pass }, keepPass: { kept.pass = $0 }))
        for (artist, title, length) in [("Radiohead", "Karma Police", 264_000), ("Daft Punk", "One More Time", 320_000), ("Björk", "Hyperballad", 321_000)] {
            do {
                let found = try await tidal.find(RemoteTrack(id: "", title: title, artists: [artist], durationMs: length))
                say("FLAC of \(title): \(found.map { "\($0.song.title) by \($0.song.artists.joined(separator: ", ")), lossless \($0.isLossless), \($0.song.durationMs / 1000) s" } ?? "NOT FOUND")")
                XCTAssertNotNil(found)
            } catch { say("FLAC of \(title): FAILED, \((error as? TidalProblem).map { "\($0)" } ?? "\(type(of: error)) \((error as NSError).code)")"); XCTFail("\(title)") }
        }
        let page = await tidal.checkPage()
        say("Tidal's quick check: \(page == nil ? "not offered" : "offered")")
    }
    private final class Kept: @unchecked Sendable { var pass: Data? }

    /// Where the sound of a found song is: YouTube may ask a Mac or a server at GitHub whether it is a bot, which says nothing about a phone at home.
    func testWhereTheSoundIs() async throws {
        guard let song = try await youTube.song("M83", "Midnight City") else { return XCTFail("not found") }
        do {
            let file = try await youTube.file(of: song.id)
            say("sound: \(file.length ?? 0) bytes")
        } catch { say("sound: \(error)") }
    }
}
