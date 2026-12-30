import XCTest
@testable import StashKit

final class LibraryTests: XCTestCase {
    private func path() -> String { NSTemporaryDirectory() + "stash-\(UUID().uuidString).db" }

    func testSongsSurviveReopening() throws {
        let p = path()
        let added = try LibraryStore(path: p).add(Track(title: "Señorita 'quoted'", artist: "Ábc", album: "X", durationMs: 1234, fileName: "a.flac", artName: "a.jpg", format: "FLAC", addedAt: Date(timeIntervalSince1970: 100.5)))
        let store = try LibraryStore(path: p)
        XCTAssertEqual(try store.tracks(), [added])
        try store.setLiked(added.id, at: Date(timeIntervalSince1970: 7))
        try store.countPlay(added.id)
        let t = try XCTUnwrap(store.tracks().first)
        XCTAssertEqual(t.likedAt, Date(timeIntervalSince1970: 7)); XCTAssertEqual(t.playCount, 1)
        try store.setLiked(added.id, at: nil)
        XCTAssertFalse(try XCTUnwrap(store.tracks().first).isLiked)
        XCTAssertThrowsError(try store.add(added), "one row a file")
        try store.remove(added.id)
        XCTAssertEqual(try store.tracks(), [])
    }

    func testALibraryFromANewerAppIsRefused() throws {
        let p = path()
        _ = try LibraryStore(path: p)
        try Database(path: p).run("PRAGMA user_version = 99")
        XCTAssertThrowsError(try LibraryStore(path: p))
    }

    func testSearchAndSorts() {
        let songs = [song(1, artist: "Beyoncé", album: "B", plays: 2), song(2, artist: "abba", album: "A", plays: 9), song(3, artist: "Zed", album: "B")]
        XCTAssertEqual(songs.matching("beyonce SONG").map(\.id), [1])
        XCTAssertEqual(songs.matching("  ").count, 3)
        XCTAssertEqual(songs.sorted(by: .recentlyAdded).map(\.id), [3, 2, 1])
        XCTAssertEqual(songs.sorted(by: .artist).map(\.id), [2, 1, 3])
        XCTAssertEqual(songs.sorted(by: .mostPlayed).map(\.id), [2, 1, 3])
        XCTAssertEqual(songs.byArtist().map(\.name), ["abba", "Beyoncé", "Zed"])
        XCTAssertEqual(songs.byAlbum().map(\.name), ["A", "B", "B"])
    }

    func testAnArtistsPageHasWhatTheyAreCreditedOn() {
        let songs = [song(1, artist: "Drake", album: "A"), song(2, artist: "drake, Future", album: "B"), song(3, artist: "Metro Boomin, Drake", album: "C"),
                     song(4, artist: "Earth, Wind & Fire, Chicago", album: "D"), song(5, artist: "", album: "E")]
        let artists = songs.byArtist()
        XCTAssertEqual(artists.map(\.name), ["Drake", "Earth, Wind & Fire", "Metro Boomin"], "Future and Chicago are only guests here")
        XCTAssertEqual(artists.map { $0.tracks.map(\.id) }, [[1, 2, 3], [4], [3]])
        XCTAssertEqual(songs.songs(of: "Drake, 21 Savage"), artists[0])
        XCTAssertEqual(songs.songs(of: "Future")?.tracks.map(\.id), [2])
        XCTAssertNil(songs.songs(of: "Nobody"))
        XCTAssertNil(songs.songs(of: ""))
        XCTAssertEqual("Earth, Wind & Fire, Chicago , Someone".artistCredits, ["Earth, Wind & Fire", "Chicago", "Someone"])
        XCTAssertEqual(", odd".artistCredits, [", odd"])
    }

    func testLikedSongsAreThoseLikedHereThenTheServices() throws {
        let store = try LibraryStore(path: path())
        var ids: [String: Int64] = [:]
        for name in ["a", "b", "c", "d"] {
            ids[name] = try store.add(Track(title: name, artist: "A", durationMs: 200_000, fileName: name + ".flac", format: "FLAC")).id
        }
        try store.list(Remote([RemotePlaylist(id: "liked", name: "Liked Songs")], isComplete: true), kind: .liked, of: "spotify", at: Date())
        try store.list(Remote([RemotePlaylist(id: "p", name: "P")], isComplete: true), kind: .playlist, of: "spotify", at: Date())
        for (playlist, names) in zip(try store.playlists(), [["c", "x", "b", "a"], ["d"]]) {
            try store.fill(playlist, with: Remote(names.map { RemoteTrack(id: $0, title: $0, artists: ["A"], durationMs: 200_000) }, isComplete: true), at: Date())
            for song in try store.songs(in: playlist.id) { if let track = ids[song.song.id] { try store.link(song.id, to: track) } }
        }
        try store.setLiked(XCTUnwrap(ids["b"]), at: Date(timeIntervalSince1970: 1))
        try store.setLiked(XCTUnwrap(ids["d"]), at: Date(timeIntervalSince1970: 2))
        func liked() throws -> [String] { try store.tracks().liked(and: store.serviceLikes()).map(\.title) }
        XCTAssertEqual(try liked(), ["d", "b"], "the service's aren't kept on this phone")
        try store.setOn(XCTUnwrap(store.playlists().first).id, true)
        XCTAssertEqual(try liked(), ["d", "b", "c", "a"], "each once, and none that isn't here yet")
    }

    /// The largest library anyone has reported on Android. Prints its times; fails only when something is far off.
    func testALibraryOf66703Songs() throws {
        func time<T>(_ what: String, _ work: () throws -> T) rethrows -> T {
            let start = Date()
            let result = try work()
            let seconds = Date().timeIntervalSince(start)
            print("66,703 songs, \(what): \(Int(seconds * 1000)) ms")
            XCTAssertLessThan(seconds, 15, what)
            return result
        }
        let store = try LibraryStore(path: path())
        try store.addAll((0..<66_703).map { i in
            Track(title: "Song \(i * 7919 % 66_703)", artist: "Artist \(i % 4001)", album: "Album \(i % 9001)", durationMs: 1000 + i, fileName: "\(i).mp3", addedAt: Date(timeIntervalSince1970: Double(i)))
        })
        let songs = try time("read") { try store.tracks() }
        XCTAssertEqual(songs.count, 66_703)
        for sort in SongSort.allCases { XCTAssertEqual(time("sort \(sort)") { songs.sorted(by: sort) }.count, 66_703) }
        XCTAssertEqual(time("artists") { songs.byArtist() }.count, 4001)
        XCTAssertGreaterThan(time("albums") { songs.byAlbum() }.count, 9000)
        XCTAssertEqual(time("search") { songs.matching("song 41234") }.count, 1)
        var queue = PlayQueue(), rng = Seeded(state: 1)
        queue.play(songs, from: 500, using: &rng)
        time("shuffle") { queue.setShuffled(true, using: &rng) }
        let saved = try time("save the queue") { try JSONEncoder().encode(queue.saved) }
        print("66,703 songs, saved queue: \(saved.count / 1024) KB")
        XCTAssertNotNil(try time("restore the queue") { PlayQueue.restored(try JSONDecoder().decode(SavedQueue.self, from: saved), from: songs) })
    }

    func testClock() {
        let cases: [(Double, String)] = [(0, "0:00"), (7.9, "0:07"), (187, "3:07"), (3765, "1:02:45"), (-1, "0:00"), (Double.nan, "0:00")]
        for (seconds, text) in cases { XCTAssertEqual(clock(seconds), text) }
    }

    func testFileNames() {
        XCTAssertTrue(tagsFromFileName("Radiohead - Nude - Live.flac") == ("Nude - Live", "Radiohead"))
        XCTAssertTrue(tagsFromFileName("track01.mp3") == ("track01", "Unknown artist"))
    }

    private func little(_ n: Int) -> [UInt8] { [UInt8(n & 0xFF), UInt8(n >> 8 & 0xFF), UInt8(n >> 16 & 0xFF), UInt8(n >> 24 & 0xFF)] }
    private func big(_ n: Int) -> [UInt8] { Array(little(n).reversed()) }
    private func block(_ kind: UInt8, _ body: [UInt8], last: Bool = false) -> [UInt8] {
        var out: [UInt8] = [last ? kind | 0x80 : kind]
        out += big(body.count)[1...]
        out += body
        return out
    }

    func testFlacTags() throws {
        let comments = ["title=Nude", "ARTIST=Radiohead", "ARTIST=Guest", "ALBUM=In=Rainbows", "junk"]
        var tags = little(3)
        tags += Array("lib".utf8)
        tags += little(comments.count)
        for c in comments { tags += little(c.utf8.count); tags += Array(c.utf8) }
        var picture = big(3)
        picture += big(9)
        picture += Array("image/png".utf8)
        picture += big(0)
        picture += [UInt8](repeating: 0, count: 16)
        picture += big(3)
        picture += [1, 2, 3]
        var file = Array("fLaC".utf8)
        file += block(0, [UInt8](repeating: 0, count: 34))
        file += block(4, tags)
        file += block(6, picture, last: true)
        file += [9, 9]
        let t = try XCTUnwrap(FlacTags(Data(file)))
        XCTAssertEqual(t.title, "Nude"); XCTAssertEqual(t.artist, "Radiohead, Guest"); XCTAssertEqual(t.album, "In=Rainbows"); XCTAssertEqual(t.cover, Data([1, 2, 3]))
        XCTAssertNil(FlacTags(Data("ID3 something".utf8)))
        for n in 9..<file.count { _ = FlacTags(Data(file[0..<n])) } // cut anywhere: no crash
        var lying = Array("fLaC".utf8)
        lying += block(4, [0xFF, 0xFF, 0xFF, 0xFF], last: true)
        XCTAssertNil(try XCTUnwrap(FlacTags(Data(lying))).title)
    }
}
