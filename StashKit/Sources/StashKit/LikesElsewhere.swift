import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A service that takes the listener's likes. A song is meant by its own id there.
public protocol LikeTaker: Sendable {
    /// Whether the listener likes it there. Nil when that can't be told.
    func isLiked(_ song: String) async -> Bool?
    func setLiked(_ song: String, _ isLiked: Bool) async throws
    /// The same song there, or nil when nothing is surely it. Throws when it couldn't be looked for.
    func find(_ song: RemoteTrack) async throws -> String?
}

extension YouTubeMusicClient: LikeTaker {
    /// Read from what the web app gets when a song opens. Signed in, that has the profile's own like button.
    public func isLiked(_ song: String) async -> Bool? {
        let actions = try? await post("next", ["videoId": song])["playerOverlays"]?["playerOverlayRenderer"]?["actions"]?.array
        switch actions?.lazy.compactMap({ $0["likeButtonRenderer"]?["likeStatus"]?.text }).first {
        case "LIKE": return true
        case "INDIFFERENT", "DISLIKE": return false
        default: return nil
        }
    }
    public func setLiked(_ song: String, _ isLiked: Bool) async throws { _ = try await post(isLiked ? "like/like" : "like/removelike", ["target": ["videoId": song]]) }
    /// The app's own search finds it, by the rule that the downloads go by.
    public func find(_ song: RemoteTrack) async throws -> String? { nil }
}

extension SpotifyClient: LikeTaker {
    /// What the web player asks before it draws a song's tick.
    public func isLiked(_ song: String) async -> Bool? {
        guard let answer = try? await query(.areEntitiesInLibrary, variables: Self.variables(["uris": ["spotify:track:" + song]])) else { return nil }
        return Self.isSaved(answer)
    }
    static func isSaved(_ json: JSON) -> Bool? {
        // Half an answer is none: what is missing in it could read as "no".
        guard json["errors"] == nil, case .bool(let isSaved)? = json["data"]?["lookup"]?.array?.first?["data"]?["saved"] else { return nil }
        return isSaved
    }
    public func setLiked(_ song: String, _ isLiked: Bool) async throws {
        let answer = try await query(isLiked ? .addToLibrary : .removeFromLibrary, variables: Self.variables(["libraryItemUris": ["spotify:track:" + song]]), isChange: true)
        if answer["errors"] != nil { throw ServiceProblem.unreadable }
    }
    public func find(_ song: RemoteTrack) async throws -> String? {
        let answer = try await query(.searchDesktop, variables: Self.variables(["searchTerm": SongMatch.query(song), "offset": 0, "limit": 20, "numberOfTopResults": 5,
                                                                                "includeAudiobooks": false, "includePreReleases": false]))
        guard let found = Self.searchedSongs(answer) else { throw ServiceProblem.unreadable }
        return SongMatch.pick(song, from: found)?.id
    }
    /// The songs among a search's results. Which of the two shapes comes goes by the query's hash: today's has the first (Android's `parseSearchDesktop`).
    /// Nil when it is neither: that says nothing about whether the song is there.
    static func searchedSongs(_ json: JSON) -> [RemoteTrack]? {
        guard let items = json["data"]?["search"]?["tracks"]?["items"]?.array ?? json["data"]?["searchV2"]?["tracksV2"]?["items"]?.array else { return nil }
        let found = items.compactMap { item in
            let data = item["track"] ?? item["item"]?["data"] ?? item["data"]
            return track(data, uri: data?["uri"]?.text)
        }
        return found.isEmpty && !items.isEmpty ? nil : found
    }
}

/// Hearts on their way to Spotify and YouTube Music (Android's LikeCoordinator and LikeOutbox): only those given from when it is switched on, and only the last word about a
/// song. A like that the service had already stays the listener's own: only what Stash liked there is ever taken back.
public actor LikesElsewhere {
    public enum End: Equatable, Sendable { case sent(Int), held(Int), signedOut }
    public struct State: Equatable, Sendable {
        public enum Why: Equatable, Sendable { case upToDate, waiting, offline, retrying, signedOut, needsYou }
        public var why = Why.upToDate
        public var waiting = 0
        /// The last song hearted that the service was asked for and doesn't surely have.
        public var missing: String?
        public init(_ why: Why = .upToDate, waiting: Int = 0, missing: String? = nil) { self.why = why; self.waiting = waiting; self.missing = missing }
    }
    static let mostTries = 10, atOnce = 20

    private let store: LibraryStore
    private let now: @Sendable () -> Date
    private let rest: @Sendable (Double) async -> Void
    /// Two never send the same heart.
    private var last: Task<End, Never>?
    private var offline: Set<String> = [], out: Set<String> = [], missing: [String: String] = [:]

    public init(path: String, now: @escaping @Sendable () -> Date = { Date() }, rest: @escaping @Sendable (Double) async -> Void = { try? await Task.sleep(for: .seconds($0)) }) throws {
        store = try LibraryStore(path: path)
        (self.now, self.rest) = (now, rest)
    }

    /// A song was hearted, or no longer is. [known]: its ids by service, where the listener or its file says so.
    public func want(_ isLiked: Bool, _ track: Track, on services: [String], known: [String: String] = [:]) {
        for service in services { missing[service] = nil }
        try? store.wantLiked(isLiked, track, on: services, known: known, at: now())
    }
    /// Switched off: what waited for it goes nowhere.
    public func forget(_ service: String) {
        missing[service] = nil
        try? store.forgetWantedLikes(on: service)
    }
    public func state(_ service: String) -> State {
        let rows = (try? store.wantedLikes(on: service)) ?? []
        if rows.isEmpty { return State(missing: missing[service]) }
        if out.contains(service) { return State(.signedOut, waiting: rows.count) }
        if rows.contains(where: { $0.tries >= Self.mostTries }) { return State(.needsYou, waiting: rows.count) }
        return State(offline.contains(service) ? .offline : rows.contains { $0.tries > 0 } ? .retrying : .waiting, waiting: rows.count)
    }

    /// Sends what waits, a few at a time so that a long list isn't one burst. [find]: looks for a song that [service] isn't known to have. [byHand]: "tap to retry".
    public func send(to service: String, _ taker: any LikeTaker, byHand: Bool = false, find: (@Sendable (RemoteTrack) async throws -> String?)? = nil) async -> End {
        let before = last, work = Task { () -> End in
            _ = await before?.value
            return await self.pass(service, taker, byHand, find ?? { try await taker.find($0) })
        }
        last = work
        return await work.value
    }

    private func pass(_ service: String, _ taker: any LikeTaker, _ byHand: Bool, _ find: @Sendable (RemoteTrack) async throws -> String?) async -> End {
        if byHand { try? store.tryLikesAgain(on: service) }
        (offline, out) = (offline.subtracting([service]), out.subtracting([service]))
        var sent = 0
        for heart in (try? store.wantedLikes(on: service)) ?? [] where heart.tries < Self.mostTries {
            // Nothing to do: Stash has liked it before, or never has.
            if heart.isWanted == heart.isOurs { try? store.settle(heart, isOurs: heart.isOurs); continue }
            if sent >= Self.atOnce { return .held(sent) }
            if sent > 0 { await rest(1.5) }
            do {
                var id = heart.ref
                if id == nil { id = try await find(heart.song) }
                // It isn't there.
                guard let id else {
                    if heart.isWanted { missing[service] = heart.song.title }
                    try? store.settle(heart, isOurs: false)
                    continue
                }
                try? store.found(id, for: heart)
                var was: Bool?
                if heart.isWanted {
                    // The service knows best. Its Liked list as it was synced is only a copy, for when it doesn't say.
                    was = await taker.isLiked(id)
                    if was == nil { was = try? store.isInLiked(id, of: service, at: now()) }
                    if was == true { try? store.settle(heart, isOurs: false); continue }
                }
                try await taker.setLiked(id, heart.isWanted)
                // Where it couldn't be told whether it was the listener's own, it is taken for theirs.
                try? store.settle(heart, isOurs: heart.isWanted && was == false)
                sent += 1
            } catch ServiceProblem.signedOut {
                out.insert(service)
                return .signedOut
            } catch {
                if error is URLError { offline.insert(service) } else { try? store.likesFailed(heart) }
                return .held(sent)
            }
        }
        return .sent(sent)
    }
}

extension LibraryStore {
    static let likesElsewhereSchema = [
        // [ref]: the song's id there, once known. [wanted]: what the service is still to be told, if anything. [is_ours]: the like there was given by Stash.
        """
        CREATE TABLE service_likes (service TEXT NOT NULL, key TEXT NOT NULL, title TEXT NOT NULL, artist TEXT NOT NULL, album TEXT NOT NULL, duration_ms INTEGER NOT NULL, ref TEXT,
            wanted INTEGER, is_ours INTEGER NOT NULL DEFAULT 0, tries INTEGER NOT NULL DEFAULT 0, at REAL NOT NULL, PRIMARY KEY (service, key)) WITHOUT ROWID
        """,
        // When all of a playlist was read last: only then is a song that isn't in it surely not there.
        "ALTER TABLE playlists ADD COLUMN whole_at REAL",
    ]
    struct Heart: Equatable { let service, key: String; let song: RemoteTrack; let ref: String?; let isWanted, isOurs: Bool; let tries: Int; let at: Date }

    func wantLiked(_ isLiked: Bool, _ track: Track, on services: [String], known: [String: String] = [:], at date: Date) throws {
        // Looked for there, and known here again, by names that an edit doesn't change.
        let track = track.lookedUp
        for service in services {
            let ref = try known[service] ?? db.query("SELECT ref FROM songs WHERE service = ? AND \(track.id < 0 ? "id" : "track_id") = ? ORDER BY id LIMIT 1", [.text(service), .int(abs(track.id))]) { $0.text(0) }.first ?? nil
            try db.run("""
                INSERT INTO service_likes (service, key, title, artist, album, duration_ms, ref, wanted, at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT (service, key) DO UPDATE SET ref = COALESCE(ref, excluded.ref), wanted = excluded.wanted, tries = 0, at = excluded.at
                """, [.text(service), .text(SongWords.key(track.artist, track.title)), .text(track.title), .text(track.artist), .text(track.album), .int(Int64(track.durationMs)),
                      ref.map { .text($0) } ?? .null, .int(isLiked ? 1 : 0), .real(date.timeIntervalSince1970)])
        }
    }

    /// The least tried first: a song that a service keeps refusing never stands before a new heart.
    func wantedLikes(on service: String) throws -> [Heart] {
        try db.query("SELECT key, title, artist, album, duration_ms, ref, wanted, is_ours, tries, at FROM service_likes WHERE service = ? AND wanted IS NOT NULL ORDER BY tries, at", [.text(service)]) { r in
            Heart(service: service, key: r.text(0) ?? "",
                  song: RemoteTrack(id: "", title: r.text(1) ?? "", artists: (r.text(2) ?? "").components(separatedBy: ", ").filter { !$0.isEmpty }, album: r.text(3) ?? "", durationMs: Int(r.int(4))),
                  ref: r.text(5), isWanted: r.int(6) == 1, isOurs: r.int(7) == 1, tries: Int(r.int(8)), at: Date(timeIntervalSince1970: r.real(9) ?? 0))
        }
    }

    /// The service knows. Unless the listener has changed their mind meanwhile: then that still waits.
    func settle(_ heart: Heart, isOurs: Bool) throws {
        try db.run("UPDATE service_likes SET is_ours = ?, wanted = CASE WHEN wanted = ? AND at = ? THEN NULL ELSE wanted END WHERE service = ? AND key = ?",
                   [.int(isOurs ? 1 : 0), .int(heart.isWanted ? 1 : 0), .real(heart.at.timeIntervalSince1970), .text(heart.service), .text(heart.key)])
        try db.run("DELETE FROM service_likes WHERE wanted IS NULL AND is_ours = 0")
    }
    func found(_ ref: String, for heart: Heart) throws { try db.run("UPDATE service_likes SET ref = ? WHERE service = ? AND key = ?", [.text(ref), .text(heart.service), .text(heart.key)]) }
    func likesFailed(_ heart: Heart) throws { try db.run("UPDATE service_likes SET tries = tries + 1 WHERE service = ? AND key = ?", [.text(heart.service), .text(heart.key)]) }
    func tryLikesAgain(on service: String) throws { try db.run("UPDATE service_likes SET tries = 0 WHERE service = ?", [.text(service)]) }
    func forgetWantedLikes(on service: String) throws {
        try db.run("UPDATE service_likes SET wanted = NULL WHERE service = ?", [.text(service)])
        try db.run("DELETE FROM service_likes WHERE wanted IS NULL AND is_ours = 0")
    }

    /// What the service's Liked list, as it was synced, says about [ref]. In it: liked there, while the copy is under a week old and what leaves it there leaves it here too. Not in it:
    /// not liked there, when all of it was read within the hour. Nil: it can't be told.
    func isInLiked(_ ref: String, of service: String, at date: Date) throws -> Bool? {
        let list = try db.query("""
            SELECT synced_at, whole_at, stacks, EXISTS (SELECT 1 FROM playlist_songs l JOIN songs s ON s.id = l.song_id WHERE l.playlist_id = p.id AND s.service = p.service AND s.ref = ?)
            FROM playlists p WHERE p.service = ? AND p.kind = 'liked' AND p.is_gone = 0 LIMIT 1
            """, [.text(ref), .text(service)]) { (synced: $0.real(0), whole: $0.real(1), stacks: $0.int(2) == 1, has: $0.int(3) == 1) }.first
        guard let list else { return nil }
        func isWithin(_ seconds: Double, _ at: Double?) -> Bool { at.map { (0...seconds).contains(date.timeIntervalSince1970 - $0) } ?? false }
        if list.has { return !list.stacks && isWithin(7 * 86_400, list.synced) ? true : nil }
        return isWithin(3_600, list.whole) ? false : nil
    }
}
