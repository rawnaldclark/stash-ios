@testable import Stash
import StashKit
import XCTest

/// Sharing a playlist by link and following somebody else's, as far as the app has to do with it. The rest is StashKit's.
@MainActor
final class SharingTests: XCTestCase {
    private struct NoSignIns: SignInStore {
        func read(_ name: String) -> Data? { nil }
        func save(_ data: Data, as name: String) {}
        func remove(_ name: String) {}
    }

    /// One mix, kept as the real server keeps it.
    private final class Site: @unchecked Sendable {
        private let lock = NSLock()
        private var doc: [String: Any] = [:], version = 0, isGone = false, isDown = false

        var songs: Int { lock.withLock { (doc["tracks"] as? [Any])?.count ?? 0 } }
        var name: String? { lock.withLock { doc["name"] as? String } }
        var by: String? { lock.withLock { doc["sharedBy"] as? String } }
        var wasTakenDown: Bool { lock.withLock { isGone } }
        func set(down: Bool) { lock.withLock { isDown = down } }

        func answer(_ request: URLRequest) throws -> (Data, HTTPURLResponse) {
            try lock.withLock {
                guard !isDown else { throw URLError(.timedOut) }
                var fields: [String: Any] = [:], code = 200
                let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
                switch request.httpMethod ?? "GET" {
                case _ where isGone: code = 410
                case "POST", "PUT":
                    doc = body["doc"] as? [String: Any] ?? [:]
                    version += 1
                    fields = ["id": "Mix00001", "version": version]
                case "DELETE": isGone = true
                default: fields = request.url?.lastPathComponent == "version" ? ["version": version] : doc.merging(["version": version]) { a, _ in a }
                }
                return (try JSONSerialization.data(withJSONObject: fields), HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil, headerFields: nil)!)
            }
        }
    }

    @MainActor private final class Covers { var asked = 0 }

    private struct Phone {
        let covers: Covers, library: Library, sync: SyncModel, sharing: Sharing, defaults: UserDefaults

        @MainActor init(_ name: String, _ site: Site) throws {
            let library = Library(folder: .temporaryDirectory.appending(path: UUID().uuidString)), defaults = try XCTUnwrap(UserDefaults(suiteName: name))
            defaults.removePersistentDomain(forName: name)
            let sync = SyncModel(folder: library.folder, accounts: Accounts(store: NoSignIns(), isFresh: false) { _, _ in fatalError("nobody signs in here") }, defaults: defaults, client: { _ in nil })
            let sharing = Sharing(library: library, defaults: defaults, calm: 0.05) { try SharedMixes(path: $0, send: { try site.answer($0) }) }
            sharing.onChange = { [weak sync] in await sync?.followedChanged() }
            sync.onChange = { [weak sharing] in sharing?.changed() }
            let covers = Covers()
            sharing.findCovers = { covers.asked += 1 }
            (self.covers, self.library, self.defaults, self.sync, self.sharing) = (covers, library, defaults, sync, sharing)
        }
        @MainActor func songs(_ names: String...) -> [Track] { library.file(names.enumerated().map { RemoteTrack(id: "video00000\($0)", title: $1, artists: ["Ines Okoro"], album: "Low", durationMs: 200_000) }) }
        @MainActor func clear() { try? FileManager.default.removeItem(at: library.folder) }
    }

    private func until(_ what: String, _ isSo: () -> Bool) async throws {
        for _ in 0..<200 where !isSo() { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(isSo(), what)
    }

    /// A link is made once, follows its playlist, and goes with it.
    func testASharedPlaylistKeepsUp() async throws {
        let site = Site(), phone = try Phone("sharing-owner", site)
        defer { phone.clear() }
        let made = await phone.sync.make("Late Drives", with: phone.songs("Low Tide")), playlist = try XCTUnwrap(made)
        let opening = Sharing.Opening(playlist)
        XCTAssertEqual(opening.count, 1)
        site.set(down: true)
        var trouble = await phone.sharing.share(opening, as: "", by: " Ines ", keepsUpdated: true)
        XCTAssertEqual(trouble, "Couldn't create the link.")
        XCTAssertEqual(phone.sharing.links, [:])
        site.set(down: false)
        trouble = await phone.sharing.share(opening, as: "", by: " Ines ", keepsUpdated: true)
        XCTAssertNil(trouble)
        XCTAssertEqual(phone.sharing.links[.playlist(playlist.id)]?.address, "https://stashfm.app/m/Mix00001")
        XCTAssertEqual(site.name, "Late Drives", "left empty it keeps its own")
        XCTAssertEqual(site.by, "Ines")
        XCTAssertEqual(phone.sharing.name, "Ines", "asked for only once")
        XCTAssertTrue(phone.sharing.place(of: "Mix00001").isMine)

        _ = await phone.sync.save(phone.songs("Low Tide", "Tin Roof"), to: playlist)
        try await until("the change is sent by itself") { site.songs == 2 }
        _ = await phone.sync.rename(playlist, to: "Night Drives")
        try await until("and so is a new name") { site.name == "Night Drives" }
        _ = await phone.sync.remove(playlist)
        try await until("its link goes with it") { site.wasTakenDown }
        XCTAssertEqual(phone.sharing.links, [:])
    }

    /// Somebody else's: it opens, is followed, keeps up, and stays as the listener's own when its owner stops.
    func testAFollowedMix() async throws {
        let site = Site(), owner = try Phone("sharing-owner", site), friend = try Phone("sharing-friend", site)
        defer { owner.clear(); friend.clear() }
        let made = await owner.sync.make("Late Drives", with: owner.songs("Low Tide", "Tin Roof")), playlist = try XCTUnwrap(made)
        _ = await owner.sharing.share(.init(playlist), as: "Late Drives", by: "Ines", keepsUpdated: true)

        let mix = try await friend.sharing.read("Mix00001")
        let played = await friend.sharing.songs(of: mix)
        XCTAssertEqual(played.map(\.title), ["Low Tide", "Tin Roof"])
        XCTAssertEqual(friend.sync.shown, [], "played, it isn't in the library yet")
        let id = await friend.sharing.follow(mix), followed = try XCTUnwrap(friend.sync.followed.first)
        XCTAssertEqual(followed.id, id)
        XCTAssertEqual(friend.sync.shown, [followed], "it is there Offline too")
        XCTAssertEqual(friend.sync.own, [], "and nothing can be saved to it")
        try await until("its covers are looked for") { friend.covers.asked == 1 }
        XCTAssertEqual(friend.sharing.place(of: "Mix00001").playlist, id)
        XCTAssertEqual(friend.sharing.links[.playlist(followed.id)]?.by, "Ines")

        _ = await owner.sync.save(owner.songs("Low Tide", "Tin Roof", "Sundial"), to: playlist)
        try await until("the owner's change is sent") { site.songs == 3 }
        await friend.sharing.catchUp()
        XCTAssertEqual(friend.sync.current(followed).count, 2, "looked at just now")
        await friend.sharing.catchUp(all: true)
        XCTAssertEqual(friend.sync.current(followed).count, 3)
        XCTAssertEqual(friend.covers.asked, 3, "and those of what came since")

        var trouble = await owner.sharing.stop(.playlist(playlist.id))
        XCTAssertNil(trouble)
        await friend.sharing.catchUp(all: true)
        let now = friend.sync.current(followed)
        XCTAssertTrue(now.isOwn)
        XCTAssertEqual(friend.sync.followed, [])
        let news = await friend.sharing.news(of: now.id)
        XCTAssertEqual(news, "Ines stopped sharing this mix. You keep your copy.")
        do {
            _ = try await friend.sharing.read("Mix00001")
            XCTFail("nobody shares it now")
        } catch { trouble = (error as? ShareTrouble)?.text }
        XCTAssertEqual(trouble, "This mix is no longer shared.")
    }

    /// It becomes a playlist there, says what it couldn't find, and doesn't come back with a sync.
    func testAPlaylistGoesToYouTubeMusic() async throws {
        struct Tube: PlaylistMaker {
            func make(_ name: String, with videos: [String]) async -> PlaylistEdit { videos == ["video000000", "video999999"] ? .done("PLcopy") : .failed }
            func add(_ videos: [String], to playlist: String) async -> PlaylistEdit { .done(playlist) }
        }
        let phone = try Phone("sharing-owner", Site())
        defer { phone.clear() }
        let songs = phone.songs("Low Tide") + phone.library.file([RemoteTrack(id: "0000000000000000000001", title: "Tin Roof", artists: ["Ada Voss"], durationMs: 180_000),
                                                                  RemoteTrack(id: "0000000000000000000002", title: "Sundial", artists: ["Ada Voss"], durationMs: 180_000)], from: "spotify")
        let made = await phone.sync.make("Late Drives", with: songs), playlist = try XCTUnwrap(made), what = Shareable.playlist(playlist.id)
        let defaults = phone.defaults
        let toYouTube = ToYouTube(sync: phone.sync, library: phone.library, maker: { defaults.bool(forKey: "isSignedIn") ? Tube() : nil }) { asked in
            if asked.song.title == "Sundial" { throw SoundProblem.noMatch }
            return "video999999"
        }
        toYouTube.start(what, as: playlist.name) { songs }
        XCTAssertEqual(toYouTube.runs[what]?.text, "Sign in to YouTube in Stash's settings to add playlists there.")
        defaults.set(true, forKey: "isSignedIn")
        toYouTube.start(what, as: playlist.name) { songs }
        XCTAssertEqual(toYouTube.runs[what]?.isWorking, true)
        try await until("it is there") { toYouTube.runs[what]?.isWorking == false }
        let run = try XCTUnwrap(toYouTube.runs[what])
        XCTAssertEqual(run.text, "Added 2 songs to a private playlist on YouTube Music.")
        XCTAssertEqual(run.address?.absoluteString, "https://music.youtube.com/playlist?list=PLcopy")
        XCTAssertEqual(run.missingTitle, "Not found on YouTube Music")
        XCTAssertEqual(run.missing, ["Ada Voss - Sundial"])
        XCTAssertFalse(run.isError)
    }

    func testLeavingOneAndKeepingACopy() async throws {
        let site = Site(), owner = try Phone("sharing-owner", site), friend = try Phone("sharing-friend", site)
        defer { owner.clear(); friend.clear() }
        let made = await owner.sync.make("Late Drives", with: owner.songs("Low Tide")), playlist = try XCTUnwrap(made)
        _ = await owner.sharing.share(.init(playlist), as: "Late Drives", by: "", keepsUpdated: true)
        let mix = try await friend.sharing.read("Mix00001"), copied = await friend.sharing.copy(mix), copy = try XCTUnwrap(friend.sync.own.first)
        XCTAssertEqual(copy.id, copied)
        XCTAssertNil(friend.sharing.place(of: "Mix00001").playlist)
        let followed = await friend.sharing.follow(mix), id = try XCTUnwrap(followed)
        XCTAssertEqual(friend.sync.shown.count, 2)
        let isGone = await friend.sharing.unfollow(id)
        XCTAssertTrue(isGone)
        XCTAssertEqual(friend.sync.shown, [copy])
        XCTAssertFalse(site.wasTakenDown)
    }
}
