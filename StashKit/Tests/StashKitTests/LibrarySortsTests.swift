import XCTest
@testable import StashKit

/// The Library's sorts and filters: from Android's LibrarySortingTest, GenreGroupingTest and FlacRatesTest.
final class LibrarySortsTests: XCTestCase {
    private let day = Date(timeIntervalSince1970: 1_798_000_000)
    private func song(_ id: Int64, _ title: String, _ artist: String = "A", album: String = "", ms: Int = 1000, format: String = "FLAC", plays: Int = 0, added: Double = 0) -> Track {
        Track(id: id, title: title, artist: artist, album: album, durationMs: ms, fileName: "\(id)", format: format, addedAt: day.addingTimeInterval(added), playCount: plays)
    }

    func testEachListOffersOnlyWhatItsRowsHave() {
        for list in LibraryList.allCases {
            XCTAssertTrue(list.sorts.contains(list.standard))
            XCTAssertEqual(Set(list.sorts.map(list.name)).count, list.sorts.count, "\(list) has two sorts of one name")
        }
        XCTAssertEqual(LibraryList.liked.name(of: .recentlyAdded), "Recently liked")
        XCTAssertEqual(LibraryList.artists.name(of: .title), "A – Z")
        XCTAssertEqual(LibraryList.songs.name(of: .title), "Title")
        XCTAssertEqual(LibraryList.artists.name(of: .duration), "Total length")
        XCTAssertFalse(LibraryList.liked.sorts.contains(.genre))
        XCTAssertEqual(LibraryList.songs.key, "library.sort", "what was picked before every list had its own")
    }

    func testANumberLeavesTiesAsTheyCameAndNoNameComesLast() {
        let songs = [song(3, "c", plays: 1), song(1, "a", "", plays: 4), song(2, "b", "Zed", album: "Y", plays: 1), song(4, "d", "Abe")]
        XCTAssertEqual(songs.sorted(by: .mostPlayed).map(\.id), [1, 3, 2, 4])
        XCTAssertEqual(songs.sorted(by: .artist).map(\.id), [3, 4, 2, 1])
        XCTAssertEqual(songs.sorted(by: .album).map(\.id), [2, 1, 3, 4])
        var facts = SongFacts()
        facts.lastPlayed = [4: day, 2: day.addingTimeInterval(60)]
        facts.sizes = ["2": 10, "3": 30]
        XCTAssertEqual(songs.sorted(by: .recentlyPlayed, facts).map(\.id), [2, 4, 3, 1])
        XCTAssertEqual(songs.sorted(by: .fileSize, facts).map(\.id), [3, 2, 1, 4])
    }

    func testArtistsAlbumsAndPlaylists() {
        let songs = [song(1, "a", "Ann", album: "Late", ms: 9000, added: 5), song(2, "b", "Bob", album: "Early", plays: 3, added: 9), song(3, "c", "Bob", album: "Early", added: 1), song(4, "d", "Élan", album: "Early", plays: 1, added: 7)]
        let artists = songs.byArtist()
        func names(_ sort: SongSort, _ facts: SongFacts = SongFacts()) -> [String] { artists.sorted(by: sort, facts).map(\.name) }
        XCTAssertEqual(names(.mostSongs), ["Bob", "Ann", "Élan"])
        XCTAssertEqual(names(.title), ["Ann", "Bob", "Élan"])
        XCTAssertEqual(names(.recentlyAdded), ["Bob", "Élan", "Ann"])
        XCTAssertEqual(names(.mostPlayed), ["Bob", "Élan", "Ann"])
        XCTAssertEqual(names(.duration), ["Ann", "Bob", "Élan"])
        var facts = SongFacts()
        facts.lastPlayed = [4: day]
        XCTAssertEqual(names(.recentlyPlayed, facts), ["Élan", "Ann", "Bob"])
        XCTAssertEqual(songs.byAlbum().sorted(by: .artist).map(\.artist), ["Ann", "Bob", "Élan"])
        XCTAssertEqual(songs.byAlbum().sorted(by: .title).map { $0.name + " " + ($0.artist ?? "") }, ["Early Bob", "Early Élan", "Late Ann"])

        func list(_ id: Int64, _ name: String, _ count: Int, _ at: Double) -> Playlist { Playlist(id: id, service: "own", ref: "\(id)", name: name, kind: .playlist, count: count, addedAt: day.addingTimeInterval(at)) }
        let lists = [list(1, "Road", 3, 1), list(2, "Bath", 9, 0), list(3, "Zen", 3, 2)]
        XCTAssertEqual(lists.sorted(by: .recentlyAdded).map(\.id), [3, 1, 2])
        XCTAssertEqual(lists.sorted(by: .title).map(\.id), [2, 1, 3])
        XCTAssertEqual(lists.sorted(by: .mostSongs).map(\.id), [2, 1, 3])
    }

    func testAPlaylistsPageByLastPlayAndSize() {
        let tracks = [song(7, "a"), song(8, "b"), song(9, "c")]
        let listed = tracks.enumerated().map { SyncedSong(id: Int64($0.offset + 1), service: "spotify", song: RemoteTrack(id: "\($0.offset)", title: $0.element.title, artists: ["A"], durationMs: 1000), trackID: $0.element.id) }
        var facts = SongFacts()
        facts.lastPlayed = [9: day, 8: day.addingTimeInterval(1)]
        facts.sizes = ["7": 5, "9": 6]
        XCTAssertEqual(ListedSong.of(listed, in: tracks, isOnline: false, by: .recentlyPlayed, facts).map(\.shown.id), [8, 9, 7])
        XCTAssertEqual(ListedSong.of(listed, in: tracks, isOnline: false, by: .fileSize, facts).map(\.shown.id), [9, 7, 8])
    }

    // MARK: Filters

    func testFilters() {
        let streamed = Track(streaming: SyncedSong(id: 5, service: "spotify", song: RemoteTrack(id: "s", title: "S", artists: ["A"], durationMs: 1000), trackID: nil))
        let songs = [song(1, "a"), song(2, "b", format: "AAC"), song(3, "c", format: "ALAC"), song(4, "d"), streamed]
        var facts = SongFacts()
        facts.services = [1: ["spotify", "youtubeMusic"], 2: ["youtubeMusic"], 3: ["list"], streamed.id: ["spotify"]]
        facts.rates = ["1": 96_000, "3": 44_100]
        func ids(_ filter: SongFilter, _ rate: Int? = nil) -> [Int64] { songs.only(filter, facts, rate: rate).map(\.id) }
        XCTAssertEqual(ids(.all), [1, 2, 3, 4, streamed.id])
        XCTAssertEqual(ids(.spotify), [1, streamed.id])
        XCTAssertEqual(ids(.youTube), [2])
        XCTAssertEqual(ids(.flac), [1, 3, 4])
        XCTAssertEqual(ids(.nonFlac), [2])
        XCTAssertEqual(ids(.downloaded), [1, 2, 3, 4])
        XCTAssertEqual(ids(.notDownloaded), [streamed.id])
        XCTAssertEqual(songs.rates(facts), [44_100, 96_000, SongFilter.unknownRate])
        XCTAssertEqual(ids(.flac, 96_000), [1])
        XCTAssertEqual(ids(.flac, SongFilter.unknownRate), [4], "every FLAC is under one of the rates")
        XCTAssertFalse(SongFilter.offered(isOnline: false).contains(.downloaded))
        XCTAssertEqual(SongFilter.offered(isOnline: true), SongFilter.allCases)
    }

    func testWhatTheyAreCalled() {
        XCTAssertEqual([44_100, 48_000, 88_200, 192_000, 22_050, 11_025, 0].map(SongFilter.rateName), ["44.1 kHz", "48 kHz", "88.2 kHz", "192 kHz", "22.05 kHz", "11.03 kHz", "Unknown"])
        XCTAssertNil(SongFilter.all.said(rate: nil))
        XCTAssertEqual(SongFilter.flac.said(rate: nil), "Showing FLAC only")
        XCTAssertEqual(SongFilter.flac.said(rate: 96_000), "Showing 96 kHz FLAC only")
        XCTAssertEqual(SongFilter.flac.said(rate: SongFilter.unknownRate), "Showing FLAC with no known sample rate")
        XCTAssertEqual(SongFilter.notDownloaded.said(rate: nil), "Showing songs that aren't downloaded")
        XCTAssertEqual(SongFilter.nonFlac.nothing(rate: nil, matching: ""), "No Non-FLAC songs in your library")
        XCTAssertEqual(SongFilter.flac.nothing(rate: 48_000, matching: " ann "), "No 48 kHz FLAC songs match “ann”")
        XCTAssertNil(SongFilter.all.nothing(rate: nil, matching: "ann"))
    }

    func testTheRateOfAFlacFile() throws {
        var head = [UInt8]("fLaC".utf8) + [0x80, 0, 0, 34] + [UInt8](repeating: 0, count: 34)
        head[8] = 0x10; head[10] = 0x10
        (head[18], head[19], head[20], head[21]) = (0x17, 0x70, 0x03, 0x70)
        XCTAssertEqual(SoundRate.flac(Data(head)), 96_000)
        XCTAssertNil(SoundRate.flac(Data(head.prefix(40))))
        XCTAssertNil(SoundRate.flac(Data("ID3".utf8) + Data(head)))
    }

    // MARK: Genres

    func testASongIsUnderItsArtistsStrongestGenre() {
        var facts = SongFacts()
        facts.genres = ["ann": [SongTag("rock", 0.4), SongTag("hip-hop", 0.9)], "bob": [SongTag("ambient", 0.5), SongTag("jazz", 0.5)]]
        facts.asked = ["ann", "bob", "channel"]
        let songs = [song(1, "z", "Ann"), song(2, "b", "Ann feat. Bob"), song(3, "c", "Bob, Ann"), song(4, "d", "Channel"), song(5, "e", "Never Asked"), song(6, "f", "Someone New"), song(7, "a", "ann")]
        let sections = GenreSection.of(songs, facts)
        XCTAssertEqual(sections.map(\.name), ["Ambient", "Hip-Hop", "No genre yet"])
        XCTAssertEqual(sections[1].tracks.map(\.id), [7, 2, 1])
        XCTAssertEqual(sections[2].tracks.map(\.id), [4, 5, 6])
        XCTAssertEqual(sections[1].notes, [])
        XCTAssertEqual(sections[2].notes.count, 2)
        XCTAssertEqual(sections[2].notes[0], "Still looking up genres for 2 artists. They move into place as they arrive.")
        facts.asked.formUnion(["never asked", "someone new"])
        XCTAssertEqual(GenreSection.of(songs, facts).last?.notes.count, 1)
        XCTAssertTrue(GenreSection.of([], facts).isEmpty)
    }

    // MARK: From the library

    func testTheLibraryKnowsPlaysServicesAndGenres() async throws {
        let path = NSTemporaryDirectory() + UUID().uuidString + ".db"
        defer { try? FileManager.default.removeItem(atPath: path) }
        let store = try LibraryStore(path: path)
        _ = try store.list(Remote([RemotePlaylist(id: "p", name: "Road", count: 2)], isComplete: true), kind: .playlist, of: "spotify", at: day)
        let list = try store.playlists()[0]
        XCTAssertEqual(list.addedAt, day)
        try store.fill(list, with: Remote([RemoteTrack(id: "1", title: "One", artists: ["Ann"], durationMs: 200_000), RemoteTrack(id: "2", title: "Two", artists: ["Bob"], durationMs: 200_000)], isComplete: true), at: day)
        let songs = try store.songs(in: list.id)
        func play(_ track: Track, _ at: Double) throws {
            var listen = Listen(track, length: 200, at: day.addingTimeInterval(at))
            XCTAssertTrue(listen.sounded(150))
            _ = try store.add(listen)
        }
        // It streamed first, and has a file now.
        try play(Track(streaming: songs[0]), 0)
        let one = try XCTUnwrap(try store.finish(songs[0].id, with: Track(title: "One", artist: "Ann", durationMs: 200_000, fileName: "one.flac"), at: day))
        try play(Track(streaming: songs[1]), 60)
        let mine = try store.add(Track(title: "Mine", artist: "Cy", durationMs: 200_000, fileName: "mine.flac", addedAt: day))
        try store.setGenres([SongTag("rock", 1)], of: "Ann", at: day)
        try store.setGenres([], of: "Cy", at: day)

        let reader = try ListeningReader(path: path), facts = try await reader.facts(plays: true, services: true, genres: true)
        XCTAssertEqual(facts.lastPlayed, [one.id: day, -songs[1].id: day.addingTimeInterval(60)])
        XCTAssertEqual(facts.services, [one.id: ["spotify"], -songs[1].id: ["spotify"]])
        XCTAssertNil(facts.services[mine.id])
        XCTAssertEqual(facts.genres.keys.sorted(), ["ann"])
        XCTAssertEqual(facts.asked, ["ann", "cy"])
        XCTAssertEqual(try store.libraryActsWithoutGenres(at: day), ["Bob"])
        let none = try await reader.facts(plays: false, services: false, genres: false)
        XCTAssertEqual(none, SongFacts())
    }
}
