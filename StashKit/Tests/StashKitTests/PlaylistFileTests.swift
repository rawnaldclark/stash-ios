import XCTest
@testable import StashKit

/// Android's PlaylistFileParserTest, PlaylistFileImportTest and PlaylistTextExportTest: files as the exporters people use write them.
final class PlaylistFileTests: XCTestCase {
    private func read(_ text: String, _ name: String?) -> PlaylistFile { PlaylistFile(Array(text.utf8), name: name) }
    private func song(_ title: String, _ artist: String, _ album: String = "", _ ms: Int = 0, spotify: String? = nil) -> RemoteTrack {
        PlaylistFile.song(title, by: artist, album: album, ms: ms, spotify: spotify)!
    }

    // MARK: Spreadsheets

    func testExportify() {
        let file = read("""
        "Track URI","Track Name","Artist URI(s)","Artist Name(s)","Album URI","Album Name","Disc Number","Track Number","Track Duration (ms)","ISRC","Added At"
        "spotify:track:6LgJvl0Xdtc73RJ1mmpotq","Paranoid Android","spotify:artist:4Z8W4fKeB5YxbusRsdQVPb","Radiohead","spotify:album:6dVIqQ8qmQ5GBnJ9shOYGE","OK Computer","1","2","387213","GBAYE9700097","2024"
        "spotify:track:2Foc5Q5nqNiosCNqttzHof","Get Lucky (feat. Pharrell Williams & Nile Rodgers) - Radio Edit","spotify:artist:4tZwfgrHOc3mvqYlEYSvVi","Daft Punk, Pharrell Williams, Nile Rodgers","x","Get Lucky","1","1","248413","USQX91300108","2024"
        "spotify:track:5ZBeML7Lf3FMEVviTyvi8l","September","spotify:artist:4QQgXkCYTt3BlENzhyNETg","Earth, Wind & Fire","x","The Best Of Earth, Wind & Fire Vol. 1","1","1","215093","USSM17800845","2024"
        """, "road_trip.csv")
        XCTAssertEqual(file.format, .csv)
        XCTAssertNil(file.title)
        XCTAssertFalse(file.isCut)
        XCTAssertEqual(file.songs, [
            song("Paranoid Android", "Radiohead", "OK Computer", 387_213, spotify: "6LgJvl0Xdtc73RJ1mmpotq"),
            song("Get Lucky (feat. Pharrell Williams & Nile Rodgers) - Radio Edit", "Daft Punk, Pharrell Williams, Nile Rodgers", "Get Lucky", 248_413, spotify: "2Foc5Q5nqNiosCNqttzHof"),
            song("September", "Earth, Wind & Fire", "The Best Of Earth, Wind & Fire Vol. 1", 215_093, spotify: "5ZBeML7Lf3FMEVviTyvi8l"),
        ])
    }

    func testExportifyAsItIsNowAndAsItWas() {
        XCTAssertEqual(read("""
        "Track URI","Track Name","Album Name","Artist Name(s)","Release Date","Duration (ms)","Popularity","Genres"
        "spotify:track:0DiWol3AO6WpXZgp0goxAV","One More Time","Discovery","Daft Punk","2001-03-12","320357","79","filter house,french house,electro"
        "spotify:local:Unknown:Unknown:My+Demo:180","My Demo","","Me","","180000","0",""
        """, "Daft.csv").songs, [song("One More Time", "Daft Punk", "Discovery", 320_357, spotify: "0DiWol3AO6WpXZgp0goxAV"), song("My Demo", "Me", "", 180_000)], "a local file's address is no Spotify track")
        XCTAssertEqual(read("Track Name,Artist Name(s),Album Name\nEARFQUAKE,\"Tyler\\, The Creator,Playboi Carti\",IGOR\n", "x.csv").songs.first?.artists, ["Tyler, The Creator, Playboi Carti"])
    }

    func testTuneMyMusicNamesItsPlaylistOnEveryRow() {
        let one = read("""
        Track name,Artist name,Album,Playlist name,Type,ISRC,Spotify - id
        One More Time,Daft Punk,Discovery,Road Trip,Playlist,GBDUW0000053,0DiWol3AO6WpXZgp0goxAV
        Creep,Radiohead,Pablo Honey,Road Trip,Playlist,GBAYE9200070,70LcF31zb1H0PyJoS1Sx1r
        """, "tunemymusic_export.csv")
        XCTAssertEqual(one.title, "Road Trip")
        XCTAssertEqual(one.songs, [song("One More Time", "Daft Punk", "Discovery", spotify: "0DiWol3AO6WpXZgp0goxAV"), song("Creep", "Radiohead", "Pablo Honey", spotify: "70LcF31zb1H0PyJoS1Sx1r")])
        let several = read("Track name,Artist name,Album,Playlist name\nCreep,Radiohead,Pablo Honey,Road Trip\nTeardrop,Massive Attack,Mezzanine,Rain\n", "all.csv")
        XCTAssertNil(several.title, "a file of several playlists is one list, named by the file")
        XCTAssertEqual(several.songs.map(\.title), ["Creep", "Teardrop"])
    }

    func testSeparatorsQuotesAndRowsWithoutAnArtist() {
        XCTAssertEqual(read("sep=;\r\nTitle;Artist;Album\r\nKarma Police;Radiohead;OK Computer\r\nIntro;;\r\n\r\nNo Surprises;Radiohead;OK Computer\r\n", "list.csv").songs,
                       [song("Karma Police", "Radiohead", "OK Computer"), song("No Surprises", "Radiohead", "OK Computer")])
        XCTAssertEqual(read("Title,Artist\n\"Say \"\"Hello\"\",\nGoodbye\",The Band\nNext,Other\n", "x.csv").songs, [song("Say \"Hello\", Goodbye", "The Band"), song("Next", "Other")])
        XCTAssertEqual(read("title,artist,album,isrc\n\"Around the World\",\"Daft Punk\",\"Homework\",\"GB-DUW-97-00012\"\n", "soundiiz.csv").songs, [song("Around the World", "Daft Punk", "Homework")])
    }

    func testASheetWithoutItsFirstRowIsArtistThenTitle() {
        let commas = read("Daft Punk,One More Time\n\"Earth, Wind & Fire\",September\n", "mine.csv")
        XCTAssertEqual(commas.format, .csv)
        XCTAssertEqual(commas.songs, [song("One More Time", "Daft Punk"), song("September", "Earth, Wind & Fire")])
        XCTAssertEqual(read("Earth, Wind & Fire;September\nDaft Punk;One More Time\n", "mine.csv").songs.map(\.artists), [["Earth, Wind & Fire"], ["Daft Punk"]], "every row has a semicolon, and one a comma")
        XCTAssertEqual(read("Tyler, The Creator\tEARFQUAKE\n", "mine.tsv").songs, [song("EARFQUAKE", "Tyler, The Creator")])
    }

    func testAppleMusicsText() {
        let text = ["Name\tArtist\tComposer\tAlbum\tGenre\tSize\tTime\tYear\tLocation", "Digital Love\tDaft Punk\tThomas Bangalter\tDiscovery\tElectronic\t9254420\t301\t2001\t", "Teardrop\tMassive Attack\t\tMezzanine\tTrip-Hop\t13254420\t330\t1998\t"]
            .joined(separator: "\r") + "\r"
        let file = PlaylistFile([0xFF, 0xFE] + text.utf16.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] }, name: "Chill.txt")
        XCTAssertEqual(file.format, .csv)
        XCTAssertEqual(file.songs, [song("Digital Love", "Daft Punk", "Discovery", 301_000), song("Teardrop", "Massive Attack", "Mezzanine", 330_000)])
    }

    func testALengthWithoutAUnit() {
        XCTAssertEqual(read("Title,Artist,Duration\nIntro,The xx,30000\nCrystalised,The xx,201000\n", "xx.csv").songs.map(\.durationMs), [30_000, 201_000], "one too big for seconds says it for the short one too")
        XCTAssertEqual(read("Title,Artist,Duration\nIntro,The xx,128\nCrystalised,The xx,3:21\n", "xx.csv").songs.map(\.durationMs), [128_000, 201_000])
    }

    // MARK: Players' lists

    func testM3U() {
        let file = read(#"""
        #EXTM3U
        #PLAYLIST:Late Night Drive
        #EXTINF:383,Radiohead - Paranoid Android
        D:\Music\Radiohead\OK Computer\02 Paranoid Android.mp3
        #EXTINF:-1,Daft Punk - One More Time
        https://stream.example.com/tracks/123
        #EXTINF:301,Digital Love
        /storage/emulated/0/Music/Daft Punk/Discovery/03 - Daft Punk - Digital Love.mp3
        /storage/emulated/0/Music/Daft Punk/Discovery/04 - Daft Punk - Harder, Better, Faster, Stronger.flac
        #EXTINF:240 tvg-id="x" tvg-name="Hello, World",Massive Attack - Teardrop
        http://example.com/teardrop.mp3
        /storage/emulated/0/Music/Unknown/05 Untitled.mp3
        """#, "late.m3u8")
        XCTAssertEqual(file.format, .m3u)
        XCTAssertEqual(file.title, "Late Night Drive")
        XCTAssertEqual(file.songs, [song("Paranoid Android", "Radiohead", "", 383_000), song("One More Time", "Daft Punk"), song("Digital Love", "Daft Punk", "", 301_000),
                                    song("Harder, Better, Faster, Stronger", "Daft Punk"), song("Teardrop", "Massive Attack", "", 240_000)])
        XCTAssertEqual(read("#EXTM3U\n#EXTALB:OK Computer\n#EXTART:Radiohead\n#EXTINF:383,Paranoid Android - Radiohead\n02.mp3\n#EXTINF:264,Karma Police\n06.mp3\n#EXTINF:229,Radiohead - No Surprises\n10.mp3", "ok.m3u").songs,
                       [song("Paranoid Android", "Radiohead", "OK Computer", 383_000), song("Karma Police", "Radiohead", "OK Computer", 264_000), song("No Surprises", "Radiohead", "OK Computer", 229_000)])
        XCTAssertEqual(read("Music/Radiohead - Creep.mp3\nMusic/Daft%20Punk/x.mp3\nhttp://example.com/a/Daft%20Punk%20-%20Around%20the%20World.mp3\n", "old.m3u").songs, [song("Creep", "Radiohead"), song("Around the World", "Daft Punk")])
    }

    func testPLS() {
        let file = read(#"""
        [playlist]
        NumberOfEntries=3
        File2=C:\Music\Daft Punk - One More Time.mp3
        Title2=One More Time
        Length2=-1
        File1=http://example.com/creep.mp3
        Title1=Radiohead - Creep
        Length1=238
        File3=C:\Music\untitled.mp3
        Version=2
        """#, "mix.pls")
        XCTAssertEqual(file.format, .pls)
        XCTAssertEqual(file.songs, [song("Creep", "Radiohead", "", 238_000), song("One More Time", "Daft Punk")])
    }

    private let xspf = """
    <?xml version="1.0" encoding="UTF-8"?>
    <playlist xmlns="http://xspf.org/ns/0/" xmlns:vlc="http://www.videolan.org/vlc/playlist/ns/0/" version="1">
    <!-- <title>Not this one</title> -->
    <title>Sunday &amp; Chill</title>
    <trackList>
    <track><location>file:///home/me/Music/Massive%20Attack/Mezzanine/03%20Teardrop.mp3</location><title>Teardrop</title><creator>Massive Attack</creator><album>Mezzanine</album><trackNum>3</trackNum><duration>330000</duration>
    <extension application="http://www.videolan.org/vlc/playlist/0"><vlc:id>0</vlc:id></extension></track>
    <track><title><![CDATA[Halo & Light]]></title><creator>Beyonc&#233;</creator><identifier>isrc:USSM10804556</identifier></track>
    <track><location>https://example.com/files/Daft%20Punk%20-%20Digital%20Love.mp3</location></track>
    <track><location>file:///music/untitled.mp3</location></track>
    <track><title>Karma Police</title><creator>Radiohead</creator><location>spotify:track:63OQupATfueTdZMWTxzD5T</location></track>
    </trackList></playlist>
    """

    func testXSPF() {
        let file = read(xspf, "vlc.xspf")
        XCTAssertEqual(file.format, .xspf)
        XCTAssertEqual(file.title, "Sunday & Chill")
        XCTAssertEqual(file.songs, [song("Teardrop", "Massive Attack", "Mezzanine", 330_000), song("Halo & Light", "Beyoncé"), song("Digital Love", "Daft Punk"), song("Karma Police", "Radiohead", spotify: "63OQupATfueTdZMWTxzD5T")])
        let cut = PlaylistFile(Array(xspf.prefix { _ in true }.utf8.prefix(xspf.utf8.count - 420)), name: "vlc.xspf", isCut: true)
        XCTAssertEqual(cut.songs.first?.title, "Teardrop")
        XCTAssertLessThan(cut.songs.count, 4)
        XCTAssertTrue(cut.isCut)
        XCTAssertEqual(read("""
        <?xml version="1.0"?>
        <!DOCTYPE playlist [<!ENTITY lol "lol"><!ENTITY lol2 "&lol;&lol;&lol;&lol;&lol;&lol;&lol;&lol;">]>
        <playlist xmlns="http://xspf.org/ns/0/"><trackList><track><title>&lol2; &amp;lt;</title><creator>Someone</creator></track></trackList></playlist>
        """, "x.xspf").songs, [song("&lol2; &lt;", "Someone")], "no document type is ever expanded, and nothing is decoded twice")
    }

    func testAPlainList() {
        let file = read("""
        My road trip

        1. Radiohead - Creep
        2) Daft Punk – One More Time
        Кино — Группа крови
        10cc - Dreadlock Holiday
        a note with no separator
        Massive Attack -Teardrop
        https://example.com/Radiohead%20-%20Karma%20Police.mp3
        Radiohead - Paranoid Android - Remastered 2017
        """, "road trip.txt")
        XCTAssertEqual(file.format, .text)
        XCTAssertEqual(file.songs, [song("Creep", "Radiohead"), song("One More Time", "Daft Punk"), song("Группа крови", "Кино"), song("Dreadlock Holiday", "10cc"), song("Karma Police", "Radiohead"),
                                    song("Paranoid Android - Remastered 2017", "Radiohead")])
    }

    func testWhatAFileHoldsSaysWhatItIs() {
        XCTAssertEqual(read("#EXTM3U\n#EXTINF:1,A - B\na.mp3\n", "list.txt").format, .m3u)
        XCTAssertEqual(read("Title,Artist\nB,A\n", "list.txt").format, .csv)
        XCTAssertEqual(read("<?xml version=\"1.0\"?><playlist><trackList></trackList></playlist>", "x.xml").format, .xspf)
        XCTAssertEqual(read("A - B\n", "list.m3u").format, .m3u)
        XCTAssertEqual(read("A - B\n", nil).format, .text)
        XCTAssertEqual(read("hello\nworld\n", "notes.txt").songs, [])
        XCTAssertEqual(read("", "empty.csv").songs, [])
        XCTAssertEqual(PlaylistFile((0..<64).map { UInt8(truncatingIfNeeded: $0 * 7) }, name: "song.mp3").songs, [])
    }

    // MARK: Encodings and limits

    func testOldCodePages() {
        // "Beyoncé - Halo" and "Sigur Rós - Hoppípolla" in Windows-1252, "Кино - Группа крови" in Windows-1251.
        func bytes(_ parts: Any...) -> [UInt8] { parts.flatMap { ($0 as? String).map { Array($0.utf8) } ?? ($0 as? [Int] ?? []).map { UInt8($0) } } }
        let western = bytes("#EXTM3U\r\n#EXTINF:261,Beyonc", [0xE9], " - Halo\r\nhalo.mp3\r\n#EXTINF:271,Sigur R", [0xF3], "s - Hopp", [0xED], "polla\r\nh.mp3\r\n")
        XCTAssertEqual(PlaylistFile(western, name: "a.m3u").songs.flatMap(\.artists), ["Beyoncé", "Sigur Rós"])
        let russian = bytes("#EXTM3U\r\n#EXTINF:285,", [0xCA, 0xE8, 0xED, 0xEE], " - ", [0xC3, 0xF0, 0xF3, 0xEF, 0xEF, 0xE0, 0x20, 0xEA, 0xF0, 0xEE, 0xE2, 0xE8], "\r\nk.mp3\r\n")
        XCTAssertEqual(PlaylistFile(russian, name: "b.m3u").songs, [song("Группа крови", "Кино", "", 285_000)])
        // A list in UTF-8, with one byte typed in a code page.
        let mixed = bytes("Björk - Jóga\nBeyonc", [0xE9], " - Halo\n")
        XCTAssertEqual(PlaylistFile(mixed, name: "mix.txt").songs.flatMap(\.artists), ["Björk", "Beyoncé"])
        XCTAssertEqual(PlaylistFile(mixed, name: "mix.m3u8").songs.map(\.title), ["Jóga", "Halo"])
    }

    func testUTF16WithAndWithoutItsMark() {
        let text = Array("Name\tArtist\tTime\nJóga\tBjörk\t305\n".utf16), little = text.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] }, big = text.flatMap { [UInt8($0 >> 8), UInt8($0 & 0xFF)] }
        for bytes in [little, big, [0xFE, 0xFF] + big, [0xFF, 0xFE] + little] { XCTAssertEqual(PlaylistFile(bytes, name: "a.txt").songs, [song("Jóga", "Björk", "", 305_000)]) }
    }

    func testOnlySoMuch() {
        let big = read((1...2_500).map { "Artist \($0) - Song \($0)" }.joined(separator: "\n"), "big.txt")
        XCTAssertEqual(big.songs.count, 2_000)
        XCTAssertEqual(big.songs.last, song("Song 2000", "Artist 2000"))
        XCTAssertTrue(big.isCut)
        XCTAssertFalse(read((1...2_000).map { "A \($0) - S \($0)" }.joined(separator: "\n"), "exact.txt").isCut)
        // Cut between the two bytes of the second line's "ó".
        let whole = Array("Sigur Rós - Hoppípolla\nSigur Rós - Glósóli\n".utf8), cut = PlaylistFile(Array(whole.prefix(whole.count - Array("sóli\n".utf8).count + 2)), name: "x.txt", isCut: true)
        XCTAssertEqual(cut.songs, [song("Hoppípolla", "Sigur Rós")], "half a line is no song")
        XCTAssertTrue(cut.isCut)
        let words = read("Title,Artist\n\"  Teardrop\u{200B}  \",\" Massive\u{0007}Attack \"\n\(String(repeating: "x", count: 400)),Someone\n", "x.csv")
        XCTAssertEqual(words.songs[0], song("Teardrop", "Massive Attack"))
        XCTAssertEqual(words.songs[1].title.count, 300)
    }

    func testAListOfLinks() throws {
        let one = read("https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M?si=abc\nhttps://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M?si=def\n", "links.txt")
        XCTAssertEqual(one.links.count, 1)
        XCTAssertEqual(try PlaylistFile.found(one, in: "links.txt"), .link(one.links[0]))
        let several = read("https://open.spotify.com/track/4uLU6hMCjMI75M1A2tKUQC\nhttps://music.youtube.com/watch?v=dQw4w9WgXcQ\n", "s.m3u")
        XCTAssertEqual(several.links.count, 2)
        XCTAssertThrowsError(try PlaylistFile.found(several, in: nil)) { XCTAssertEqual($0 as? LinkTrouble, .fileHasLinks) }
        XCTAssertEqual(read("Daft Punk - One More Time\nhttps://open.spotify.com/track/4uLU6hMCjMI75M1A2tKUQC\n", "x.txt").links, [])
        XCTAssertThrowsError(try PlaylistFile.found(read("hello", nil), in: nil)) { XCTAssertEqual($0 as? LinkTrouble, .fileSaysNothing) }
    }

    func testFilesOnThePhone() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        func open(_ bytes: [UInt8], _ name: String) throws -> PlaylistFile.Found {
            let file = folder.appendingPathComponent(name)
            try Data(bytes).write(to: file)
            return try PlaylistFile.open(file)
        }
        XCTAssertEqual(try open(Array("Radiohead - Creep\n".utf8), "road_trip (1).txt"),
                       .songs(FoundLink(kind: .playlist, name: "Road trip", by: "From a file", service: "", songs: [song("Creep", "Radiohead")], files: "list", ref: "link:file:road trip")))
        for media: [UInt8] in [Array("ID3\u{4}\0".utf8), [0, 0, 0, 0x20] + Array("ftypisom".utf8), Array("RIFF$\0\0\0WAVE".utf8), Array("OggS\0".utf8), Array("fLaC\0".utf8), Array("%PDF-1.7".utf8), [0x50, 0x4B, 3, 4],
                               [0x89, 0x50, 0x4E, 0x47, 13, 10], [0xFF, 0xD8, 0xFF, 0xE0]] {
            XCTAssertThrowsError(try open(media, "x.m3u")) { XCTAssertEqual($0 as? LinkTrouble, .fileSaysNothing) }
        }
        XCTAssertThrowsError(try PlaylistFile.open(folder.appendingPathComponent("gone.csv"))) { XCTAssertEqual($0 as? LinkTrouble, .cantOpenFile) }
        // A file of five megabytes is read as far as counts, and quickly.
        let line = Array("Someone With A Long Name - A Song With A Long Name That Goes On And On\n".utf8)
        let started = Date()
        guard case .songs(let big) = try open(Array(repeating: line, count: 5_000_000 / line.count).flatMap { $0 }, "big.txt") else { return XCTFail() }
        XCTAssertEqual(big.songs.count, 2_000)
        XCTAssertTrue(big.isPartial)
        XCTAssertLessThan(Date().timeIntervalSince(started), 20)
    }

    // MARK: What it is called, and where it goes

    func testNames() {
        XCTAssertEqual(PlaylistFile.name(ofFile: "Late Night Drive.m3u8"), "Late Night Drive")
        XCTAssertEqual(PlaylistFile.name(ofFile: "road_trip.csv"), "Road trip")
        XCTAssertEqual(PlaylistFile.name(ofFile: "road_trip (1).csv"), "Road trip")
        XCTAssertEqual(PlaylistFile.name(ofFile: "Mix Vol. 2.txt"), "Mix Vol. 2")
        XCTAssertNil(PlaylistFile.name(ofFile: ".csv"))
        for name in ["road_trip", "ROAD TRIP!"] { XCTAssertEqual(PlaylistFile.ref(name), PlaylistFile.ref("Road Trip")) }
        XCTAssertNotEqual(PlaylistFile.ref("Road Trip 2"), PlaylistFile.ref("Road Trip"))
        XCTAssertNotEqual(PlaylistFile.ref("🔥"), PlaylistFile.ref("✨"), "a name of symbols alone is still a name")

        func named(_ title: String?, _ file: String?) -> String {
            var list = read("A - B", nil)
            list.title = title
            return list.name(in: file)
        }
        XCTAssertEqual(named("Playlist", "Gym.xspf"), "Gym")
        XCTAssertEqual(named("Liste de lecture", "Sommeil.xspf"), "Sommeil")
        XCTAssertEqual(named("Untitled playlist 2", "Drive.m3u"), "Drive")
        XCTAssertEqual(named("Road Trip", "export.csv"), "Road Trip")
        XCTAssertEqual(named("Playlist", nil), "Playlist", "still the best name there is")
        XCTAssertEqual(named(nil, nil), "Imported playlist")
        XCTAssertTrue(PlaylistFile.isAnyName("Плейлист"))
        XCTAssertTrue(PlaylistFile.isAnyName("プレイリスト"))
        XCTAssertFalse(PlaylistFile.isAnyName("Playlist for Sunday"))
    }

    func testTwoFilesOfOneNameAreTwoPlaylists() throws {
        let store = try LibraryStore(path: ":memory:"), day = Date(timeIntervalSince1970: 1_798_000_000)
        func file(_ songs: [(String, String)]) throws -> FoundLink {
            guard case .songs(let found) = try PlaylistFile.found(read(songs.map { "\($0.0) - \($0.1)" }.joined(separator: "\n"), nil), in: "playlist.txt") else { throw LinkTrouble.empty }
            return found
        }
        let gym = [("Daft Punk", "Harder, Better, Faster, Stronger"), ("Kanye West", "Stronger")], sleep = [("Brian Eno", "An Ending (Ascent)"), ("Nils Frahm", "Says")]
        XCTAssertNil(try store.playlist(of: file(gym)))
        let first = try store.add(file(gym), at: day), second = try store.add(file(sleep), at: day)
        XCTAssertEqual([first.songs, second.songs], [2, 2])
        XCTAssertNotEqual(first.playlist, second.playlist, "they share a name, and their songs keep them apart")
        // Each finds its own again, a newer one that grew too, and gains only what is new.
        let grown = try store.add(file(gym + (1...6).map { ("Artist \($0)", "Song \($0)") }), at: day)
        XCTAssertEqual(grown, LinkAdded(playlist: first.playlist, songs: 6))
        XCTAssertEqual(try store.add(file(sleep), at: day), LinkAdded(playlist: second.playlist, songs: 0))
        XCTAssertEqual(try store.playlist(of: file(sleep)), second.playlist)
    }

    func testASongWithASpotifyTrackIsThatService() throws {
        let store = try LibraryStore(path: ":memory:"), day = Date(timeIntervalSince1970: 1_798_000_000)
        guard case .songs(let found) = try PlaylistFile.found(read("Track URI,Track Name,Artist Name(s)\nspotify:track:0DiWol3AO6WpXZgp0goxAV,One More Time,Daft Punk\n,Creep,Radiohead\n", nil), in: "a.csv") else { return XCTFail() }
        XCTAssertEqual(try store.add(found, at: day).songs, 2)
        XCTAssertEqual(try store.db.query("SELECT service || ' ' || ref FROM songs ORDER BY id") { $0.text(0) }, ["spotify 0DiWol3AO6WpXZgp0goxAV", "list radiohead|creep"])
    }

    // MARK: Saving one as text

    private func track(_ artist: String, _ title: String) -> Track { Track(id: 1, title: title, artist: artist, album: "", durationMs: 0, fileName: "", addedAt: Date()) }

    func testTheTextOfAPlaylist() {
        XCTAssertEqual(PlaylistExport.of([track("Radiohead", "Paranoid Android"), track("Daft Punk, Pharrell Williams", "Get Lucky - Radio Edit")]), "Radiohead - Paranoid Android\nDaft Punk, Pharrell Williams - Get Lucky - Radio Edit\n")
        XCTAssertEqual(PlaylistExport.of([track("The\tBand ", "Up on\r\nCripple   Creek"), track("", "Voice memo"), track("Someone", "  ")]), "The Band - Up on Cripple Creek\nVoice memo\n")
        XCTAssertEqual(PlaylistExport.of([]), "")
        XCTAssertEqual(["Road trip", "AC/DC: best of *live*?", "  ...  ", "", String(repeating: "x", count: 300)].map(PlaylistExport.fileName),
                       ["Road trip.txt", "AC DC best of live.txt", "Playlist.txt", "Playlist.txt", String(repeating: "x", count: 100) + ".txt"])
    }

    func testStashReadsItsOwnBack() {
        let songs = [("Radiohead", "Paranoid Android"), ("Daft Punk", "Digital Love - 2001 Remaster"), ("Earth, Wind & Fire", "September"), ("10cc", "I'm Not in Love"), ("Земфира", "Хочешь?")]
        let file = read(PlaylistExport.of(songs.map { track($0.0, $0.1) }), PlaylistExport.fileName("Road trip"))
        XCTAssertEqual(file.format, .text)
        XCTAssertEqual(file.songs, songs.map { song($0.1, $0.0) })
    }
}
