import XCTest
@testable import StashKit

/// A backup and what comes back from it: from Android's DatabaseBackupMergeTest, DatabaseBackupExportScopeTest and DatabaseBackupIntegrityTest, as far as the iPhone's library has the same.
final class BackupTests: XCTestCase {
    private var folder: URL!
    private let day = Date(timeIntervalSince1970: 1_798_000_000)

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private func path(_ name: String) -> String { folder.appendingPathComponent(name).path }
    private func remote(_ n: Int, _ by: String = "Act") -> RemoteTrack { RemoteTrack(id: "id\(n)", title: "Song \(n)", artists: [by], album: "Album", artURL: "https://c/\(n)", durationMs: 200_000) }
    private func text(_ store: LibraryStore, _ sql: String) throws -> [String] { try store.db.query(sql) { $0.text(0) ?? "-" } }
    private func number(_ store: LibraryStore, _ sql: String) throws -> Int { Int(try store.db.query(sql) { $0.int(0) }.first ?? -1) }

    /// A library with a bit of everything: a synced playlist that is kept, songs 1 to 3 with 1 downloaded; one of the listener's own with 2 and a file of theirs; plays; a mix.
    @discardableResult
    private func fill(_ name: String) throws -> LibraryStore {
        let store = try LibraryStore(path: path(name))
        try store.list(Remote([RemotePlaylist(id: "p", name: "Road", count: 3)], isComplete: true), kind: .playlist, of: "spotify", at: day)
        let road = try store.playlists()[0]
        try store.fill(road, with: Remote([remote(1), remote(2), remote(3)], isComplete: true, revision: "r"), at: day)
        try store.setOn(road.id, true)
        let songs = try store.songs(in: road.id)
        let one = try XCTUnwrap(try store.finish(songs[0].id, with: Track(title: "Song 1", artist: "Act", album: "Album", durationMs: 200_000, fileName: "one.flac", addedAt: day), at: day))
        try store.setLiked(one.id, at: day)
        let mine = try store.add(Track(title: "Demo", artist: "Me", durationMs: 90_000, fileName: "demo.mp3", addedAt: day))
        try store.add(Track(title: "Loose", artist: "Me", durationMs: 91_000, fileName: "loose.mp3", addedAt: day))
        _ = try store.makePlaylist("Mine", with: [mine.id, -songs[1].id], at: day)
        try store.setLiked(song: songs[1].id, at: day.addingTimeInterval(5))
        for (n, track) in [one, one, mine, Track(streaming: songs[2])].enumerated() {
            var listen = Listen(track, length: 200, at: day.addingTimeInterval(Double(n) * 300))
            XCTAssertTrue(listen.sounded(150))
            _ = try store.add(listen)
        }
        var form = MixForm()
        form.genres = ["dub"]
        _ = try store.addMix(form, at: day)
        _ = try store.addMix(MixForm(), isDaily: true, at: day)
        try store.signedIn("someone", to: "spotify")
        return store
    }

    private func backup(_ part: Backup.Part = .everything, of name: String = "old.db", settings: String = "<plist/>") throws -> URL {
        let file = folder.appendingPathComponent("\(part).stashbackup")
        try Backup.write(part, of: path(name), settings: Data(settings.utf8), to: file, at: day)
        return file
    }

    func testABackupIsOneFileWithTheLibraryAndTheSettingsAndNoAccount() throws {
        try fill("old.db")
        let file = try backup()
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasPrefix("everything") }, ["everything.stashbackup"], "nothing beside it")
        let opened = try Backup.Opened(file, in: folder)
        XCTAssertEqual(opened.about, .init(part: .everything, madeAt: day, songs: 5, playlists: 2))
        XCTAssertEqual(opened.settings, Data("<plist/>".utf8))
        XCTAssertTrue(Backup.Way.allCases.allSatisfy(opened.about.allows))
        XCTAssertEqual(try number(opened.store, "SELECT COUNT(*) FROM accounts"), 0)
        XCTAssertFalse(String(decoding: try Data(contentsOf: file), as: UTF8.self).contains("someone"), "not even where it was deleted")
        // The library it was made from is as it was.
        XCTAssertEqual(try number(try LibraryStore(path: path("old.db")), "SELECT COUNT(*) FROM accounts"), 1)
    }

    func testOntoANewPhone() throws {
        try fill("old.db")
        let opened = try Backup.Opened(try backup(), in: folder), brought = try opened.bring(into: path("new.db"), replacing: false), new = try LibraryStore(path: path("new.db"))
        XCTAssertEqual([brought.songs, brought.playlists, brought.likes, brought.plays, brought.mixes, brought.ownFiles], [4, 2, 2, 4, 1, 2])
        let lists = try new.playlists()
        XCTAssertEqual(Set(lists.map(\.name)), ["Road", "Mine"])
        let road = try XCTUnwrap(lists.first { $0.name == "Road" }), mine = try XCTUnwrap(lists.first { $0.name == "Mine" })
        XCTAssertTrue(road.isOn, "it goes on being kept, so its songs download again")
        XCTAssertEqual(try new.songs(in: road.id).map(\.song.title), ["Song 1", "Song 2", "Song 3"])
        XCTAssertEqual(try new.songs(in: mine.id).map(\.song.title), ["Demo", "Song 2"])
        XCTAssertTrue(mine.isOwn)
        XCTAssertEqual(try new.tracks(), [], "no file came along")
        XCTAssertEqual(try text(new, "SELECT title FROM songs WHERE liked_at IS NOT NULL ORDER BY title"), ["Song 1", "Song 2"])
        XCTAssertEqual(try text(new, "SELECT title || play_count FROM songs WHERE play_count > 0 ORDER BY title"), ["Demo1", "Song 12", "Song 31"])
        XCTAssertEqual(try new.plays().map(\.title), ["Song 3", "Demo", "Song 1", "Song 1"])
        XCTAssertTrue(try new.plays().allSatisfy { $0.track != nil })
        XCTAssertEqual(try number(new, "SELECT COUNT(*) FROM plays WHERE to_lastfm <> 1 OR to_listenbrainz <> 1"), 0, "no play is sent twice")
        XCTAssertEqual(try new.mixes().map(\.isDaily), [true, false])
        // Song 1 comes again with its heart, its plays and its place among those added last.
        let song = try XCTUnwrap(try new.songs(in: road.id).first)
        let again = try XCTUnwrap(try new.finish(song.id, with: Track(title: "Song 1", artist: "Act", durationMs: 200_000, fileName: "new.flac"), at: Date()))
        XCTAssertEqual(again.addedAt, day)
        XCTAssertEqual(again.likedAt, day)
        XCTAssertEqual(again.playCount, 2)
    }

    func testAddedTwiceItAddsNothing() throws {
        try fill("old.db")
        let opened = try Backup.Opened(try backup(), in: folder)
        _ = try opened.bring(into: path("new.db"), replacing: false)
        func all() throws -> [String] {
            let new = try LibraryStore(path: path("new.db"))
            return try ["SELECT service || ref || title || COALESCE(liked_at, 0) || play_count FROM songs ORDER BY id", "SELECT playlist_id || '.' || position || '.' || song_id FROM playlist_songs", "SELECT name FROM playlists",
                        "SELECT started_at || title || COALESCE(song_id, 0) FROM plays ORDER BY id", "SELECT form FROM mixes"].flatMap { try text(new, $0) }
        }
        let before = try all()
        var brought = try opened.bring(into: path("new.db"), replacing: false)
        XCTAssertEqual(try all(), before)
        brought.ownFiles = 0
        XCTAssertEqual(brought, .init())
        // Nor into the library that it was made from.
        brought = try opened.bring(into: path("old.db"), replacing: false)
        XCTAssertEqual(brought, .init())
        XCTAssertEqual(try LibraryStore(path: path("old.db")).tracks().first { $0.title == "Song 1" }?.playCount, 2)
    }

    func testMergingKeepsWhatIsHere() throws {
        let old = try fill("old.db"), file = try backup()
        // Since then: another song first in the listener's playlist, a heart taken back, and a playlist of today.
        let mine = try XCTUnwrap(try old.playlists().first(where: \.isOwn)), demo = try XCTUnwrap(try old.tracks().first { $0.title == "Demo" })
        try old.take(try old.songs(in: mine.id)[1].id, from: mine.id)
        try old.setLiked(try XCTUnwrap(try old.tracks().first { $0.title == "Song 1" }).id, at: nil)
        try old.setLiked(demo.id, at: day.addingTimeInterval(900))
        _ = try old.makePlaylist("Today", with: [demo.id], at: day)
        try old.rename(mine.id, to: "Renamed")
        let brought = try Backup.Opened(file, in: folder).bring(into: path("old.db"), replacing: false)
        XCTAssertEqual(Set(try old.playlists().map(\.name)), ["Road", "Renamed", "Today"])
        XCTAssertEqual(try old.songs(in: mine.id).map(\.song.title), ["Demo", "Song 2"])
        XCTAssertEqual(try old.tracks().filter(\.isLiked).map(\.title).sorted(), ["Demo", "Song 1"])
        XCTAssertEqual([brought.songs, brought.playlists, brought.likes, brought.plays, brought.ownFiles], [0, 0, 1, 0, 0])
        XCTAssertEqual(try old.tracks().count, 3)
    }

    func testReplacingPutsTheLibraryBackAndKeepsEveryFile() throws {
        let old = try fill("old.db"), file = try backup()
        let since = try old.add(Track(title: "Since", artist: "New", durationMs: 1, fileName: "since.mp3"))
        try old.setLiked(since.id, at: day)
        _ = try old.makePlaylist("Today", with: [since.id], at: day)
        var listen = Listen(since, length: 100, at: day.addingTimeInterval(9_000))
        XCTAssertTrue(listen.sounded(100))
        _ = try old.add(listen)
        let one = try XCTUnwrap(try old.tracks().first { $0.title == "Song 1" })
        _ = try Backup.Opened(file, in: folder).bring(into: path("old.db"), replacing: true)
        XCTAssertEqual(Set(try old.playlists().map(\.name)), ["Road", "Mine"])
        XCTAssertEqual(Set(try old.tracks().map(\.fileName)), ["one.flac", "demo.mp3", "loose.mp3", "since.mp3"], "no file on this phone is lost")
        XCTAssertEqual(try old.tracks().filter(\.isLiked).map(\.id), [one.id])
        XCTAssertEqual(try old.tracks().first { $0.id == one.id }?.playCount, 2)
        XCTAssertEqual(try old.plays().count, 4)
        let road = try XCTUnwrap(try old.playlists().first { $0.name == "Road" })
        XCTAssertEqual(try old.songs(in: road.id).map(\.trackID), [one.id, nil, nil])
        XCTAssertEqual(try old.downloadedFiles(), ["one.flac"])
        XCTAssertEqual(try number(old, "SELECT COUNT(*) FROM accounts"), 1, "who is signed in here stays")
    }

    func testTheSameSongInAnotherFileIsThatSong() throws {
        try fill("old.db")
        let new = try LibraryStore(path: path("new.db")), here = try new.add(Track(title: "Song 1 (Remastered)", artist: "Act", durationMs: 201_000, fileName: "other.m4a"))
        let brought = try Backup.Opened(try backup(), in: folder).bring(into: path("new.db"), replacing: false)
        XCTAssertEqual(brought.songs, 4)
        let road = try XCTUnwrap(try new.playlists().first { $0.name == "Road" })
        XCTAssertEqual(try new.songs(in: road.id).map(\.trackID), [here.id, nil, nil])
        XCTAssertEqual(try new.tracks()[0].likedAt, day)
        XCTAssertEqual(try new.downloadedFiles(), [], "it wasn't downloaded for it")
    }

    func testASongTakenOffThePhoneStaysOff() throws {
        let old = try fill("old.db")
        try old.remove(try XCTUnwrap(try old.tracks().first { $0.title == "Song 1" }).id)
        _ = try Backup.Opened(try backup(), in: folder).bring(into: path("new.db"), replacing: false)
        XCTAssertEqual(try text(try LibraryStore(path: path("new.db")), "SELECT s.title FROM left_out o JOIN songs s ON s.id = o.song_id"), ["Song 1"])
    }

    func testAPickedSongAndOneWhoseListIsGoneAreWantedAgain() throws {
        let old = try LibraryStore(path: path("old.db"))
        try old.pick([remote(7)], at: day)
        try old.list(Remote([RemotePlaylist(id: "p", name: "Off", count: 1)], isComplete: true), kind: .playlist, of: "spotify", at: day)
        let list = try XCTUnwrap(try old.playlists().first)
        try old.fill(list, with: Remote([remote(8)], isComplete: true), at: day)
        _ = try old.finish(try old.songs(in: list.id)[0].id, with: Track(title: "Song 8", artist: "Act", durationMs: 200_000, fileName: "eight.flac"), at: day)
        _ = try Backup.Opened(try backup(), in: folder).bring(into: path("new.db"), replacing: false)
        let wanted = "SELECT s.title FROM playlist_songs l JOIN playlists p ON p.id = l.playlist_id JOIN songs s ON s.id = l.song_id WHERE p.service = 'stash' AND p.is_on = 1 ORDER BY s.title"
        XCTAssertEqual(try text(try LibraryStore(path: path("new.db")), wanted), ["Song 7", "Song 8"])
    }

    func testTheLikesAlone() throws {
        try fill("old.db")
        let opened = try Backup.Opened(try backup(.likes), in: folder)
        XCTAssertNil(opened.settings)
        XCTAssertEqual(Backup.Way.allCases.filter(opened.about.allows), [.merge])
        XCTAssertEqual(opened.about.songs, 2)
        let brought = try opened.bring(into: path("new.db"), replacing: false), new = try LibraryStore(path: path("new.db"))
        XCTAssertEqual([brought.songs, brought.playlists, brought.likes, brought.plays, brought.mixes], [2, 0, 2, 0, 0])
        XCTAssertEqual(try text(new, "SELECT title FROM songs WHERE liked_at IS NOT NULL ORDER BY title"), ["Song 1", "Song 2"])
    }

    func testTheSettingsAlone() throws {
        try fill("old.db")
        let opened = try Backup.Opened(try backup(.settings, settings: "abc"), in: folder)
        XCTAssertEqual(opened.settings, Data("abc".utf8))
        XCTAssertEqual(opened.about.songs, 0)
        XCTAssertEqual(Backup.Way.allCases.filter(opened.about.allows), [.settings])
        let library = try Backup.Opened(try backup(.library), in: folder)
        XCTAssertNil(library.settings)
        XCTAssertEqual(Backup.Way.allCases.filter(library.about.allows), [.merge, .library])
    }

    func testWhatIsNoBackupChangesNothing() throws {
        let old = try fill("old.db"), before = try old.tracks()
        func trouble(_ file: URL) -> Backup.Trouble? { do { _ = try Backup.Opened(file, in: folder); return nil } catch { return error as? Backup.Trouble } }
        let words = folder.appendingPathComponent("words.zip")
        try Data("PK not a backup at all".utf8).write(to: words)
        XCTAssertEqual(trouble(words), .isNone)
        XCTAssertEqual(trouble(folder.appendingPathComponent("nothing")), .isNone)
        XCTAssertEqual(trouble(URL(fileURLWithPath: path("old.db"))), .isNone, "a library that isn't a backup")
        let good = try backup()
        var bytes = try Data(contentsOf: good)
        for i in stride(from: 4_096, to: bytes.count, by: 97) { bytes[i] = 0x5A }
        let broken = folder.appendingPathComponent("broken.stashbackup")
        try bytes.write(to: broken)
        XCTAssertEqual(trouble(broken), .isBroken)
        try Data(contentsOf: good).prefix(9_000).write(to: broken)
        XCTAssertEqual(trouble(broken), .isBroken, "half of one")
        let newer = folder.appendingPathComponent("newer.stashbackup")
        try FileManager.default.copyItem(at: good, to: newer)
        do { let db = try Database(path: newer.path); try db.run("PRAGMA user_version = 999"); try db.run("PRAGMA journal_mode = DELETE") }
        XCTAssertEqual(trouble(newer), .isNewer)
        XCTAssertEqual(try old.tracks(), before)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasPrefix("backup-") }, [], "no copy is left behind")
    }

    /// One made by a Stash of before is brought up to date first.
    func testABackupOfAnOlderStash() throws {
        let file = folder.appendingPathComponent("older.stashbackup")
        do {
            let db = try Database(path: file.path)
            for step in 0..<7 { for sql in LibraryStore.schema[step] { try db.run(sql) } }
            try db.run("PRAGMA user_version = 7")
            try db.run("INSERT INTO tracks (title, artist, album, duration_ms, file_name, format, added_at, liked_at, play_count) VALUES ('Then', 'Act', '', 1000, 'then.mp3', 'MP3', 1, 2, 3)")
            try db.run("CREATE TABLE backup (key TEXT PRIMARY KEY, value TEXT NOT NULL) WITHOUT ROWID")
            try db.run("INSERT INTO backup VALUES ('part', 'library'), ('madeAt', '5')")
            try db.run("PRAGMA journal_mode = DELETE")
        }
        let brought = try Backup.Opened(file, in: folder).bring(into: path("new.db"), replacing: false)
        XCTAssertEqual([brought.songs, brought.likes, brought.ownFiles], [1, 1, 1])
        XCTAssertEqual(try text(try LibraryStore(path: path("new.db")), "SELECT title || play_count FROM songs"), ["Then3"])
    }

    func testALargeLibraryComesBackQuickly() throws {
        let old = try LibraryStore(path: path("old.db"))
        try old.list(Remote([RemotePlaylist(id: "p", name: "All", count: 10_000)], isComplete: true), kind: .playlist, of: "spotify", at: day)
        try old.fill(try old.playlists()[0], with: Remote((0..<10_000).map { remote($0, "Act \($0 % 400)") }, isComplete: true), at: day)
        try old.db.transaction {
            for n in 0..<20_000 {
                try old.db.run("INSERT INTO plays (title, artist, album, duration_ms, song_id, started_at, local_day, local_minute) VALUES (?, 'Act', '', 1000, ?, ?, 1, 1)", [.text("Song \(n % 10_000)"), .int(Int64(n % 10_000 + 1)), .real(Double(n) * 60)])
            }
        }
        let start = Date(), brought = try Backup.Opened(try backup(), in: folder).bring(into: path("new.db"), replacing: false)
        XCTAssertEqual([brought.songs, brought.plays], [10_000, 20_000])
        XCTAssertLessThan(Date().timeIntervalSince(start), 60)
        print("a backup of 10,000 songs and 20,000 plays: \(Date().timeIntervalSince(start)) s")
    }
}
