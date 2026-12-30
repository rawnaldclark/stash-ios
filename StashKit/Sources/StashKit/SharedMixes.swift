import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A playlist or a mix as its link has it (Android's SharedMixDocument).
public struct SharedMix: Equatable, Sendable {
    public let id: String
    public var version = 0
    public var updatedAt: Date?
    public let name: String
    /// Who shares it, as they want to be called.
    public let by: String?
    public let covers: [String]
    public let songs: [SharedSong]

    public var durationMs: Int { songs.reduce(0) { $0 + ($1.durationMs ?? 0) } }
    static let mostSongs = 2_000, longestBy = 40

    init(id: String = "", version: Int = 0, updatedAt: Date? = nil, name: String, by: String?, covers: [String], songs: [SharedSong]) {
        self.id = id; self.version = version; self.updatedAt = updatedAt; self.name = name; self.by = by; self.covers = covers; self.songs = songs
    }

    /// Anybody can have made it: only addresses of known picture hosts are kept, and no name longer than Stash lets one be.
    init?(_ answer: JSON, id: String) {
        guard let name = answer["name"]?.text?.cut(Playlist.longestName) else { return nil }
        self.init(id: id, version: Int(answer["version"]?.number ?? 0), updatedAt: answer["updatedAt"]?.number.flatMap { $0 > 0 ? Date(timeIntervalSince1970: $0) : nil }, name: name,
                  by: answer["sharedBy"]?.text?.cut(Self.longestBy), covers: Array((answer["covers"]?.array ?? []).compactMap(\.text).filter { SharedSong.isKnown(cover: $0) }.unique(\.self).prefix(4)),
                  songs: (answer["tracks"]?.array ?? []).prefix(Self.mostSongs).compactMap(SharedSong.init))
    }

    var fields: [String: Any] {
        var fields: [String: Any] = ["v": 1, "name": name, "covers": covers, "tracks": songs.map(\.fields)]
        fields["sharedBy"] = by
        return fields
    }
    /// What followers see, in short: whether there is anything to send.
    var words: String { MD5.hex((try? JSONSerialization.data(withJSONObject: fields, options: .sortedKeys)) ?? Data()) }
}

/// What can be shared by link.
public enum Shareable: Hashable, Sendable { case playlist(Int64), mix(Int64) }

/// The link of a playlist or a mix: the listener's own, or one that is followed.
public struct MixLink: Equatable, Sendable {
    public let id: String
    public let isMine: Bool
    public let name: String
    public let by: String?
    /// Followers get what changes.
    public let keepsUpdated: Bool
    /// Its owner stopped sharing it, and the listener hasn't been told.
    let isOver: Bool
    public var address: String { "\(StashLinks.site)/m/\(id)" }
}

public enum ShareTrouble: Error, Equatable, Sendable {
    case noSongs, busy, notMade, notStopped
    /// Opening one: nobody shares it any more, it never was one, it is of a newer Stash, or there was no answer.
    case over, isNone, isNewer, away

    public var text: String {
        switch self {
        case .noSongs: "This playlist has no songs to share."
        case .busy: "That's a lot of links at once. Try again in a while."
        case .notMade: "Couldn't create the link."
        case .notStopped: "Couldn't stop sharing. Check your connection."
        case .over: "This mix is no longer shared."
        case .isNone: "This link doesn't point to a mix."
        case .isNewer: "Update Stash to open this mix."
        case .away: "Couldn't load this mix. Check your connection."
        }
    }
    public var isPassing: Bool { self == .away }
}

/// Stash's own server for links.
struct StashSite: Sendable {
    enum Answer: Equatable { case came(Data), missing, over, forbidden, refused, busy, away }
    let send: Send

    /// What it said, whatever that is; nil without an answer. The old address is tried only when this never got through to the new one: some networks don't know new names for weeks. Never
    /// after that, so nothing is made twice.
    func reach(_ path: String, _ method: String = "GET", key: (header: String, value: String)? = nil, _ fields: [String: Any]? = nil) async -> (code: Int, data: Data)? {
        let body = fields.flatMap { try? JSONSerialization.data(withJSONObject: $0, options: .sortedKeys) }
        for site in [StashLinks.site, StashLinks.oldSite] {
            guard let url = URL(string: site + path) else { return nil }
            var request = URLRequest(url: url, timeoutInterval: 20)
            request.httpMethod = method
            request.cachePolicy = .reloadIgnoringLocalCacheData
            if let key { request.setValue(key.value, forHTTPHeaderField: key.header) }
            if let body {
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.httpBody = body
            }
            do {
                let (data, answer) = try await send(request)
                return (answer.statusCode, data)
            } catch let error as URLError where [.cannotFindHost, .dnsLookupFailed, .cannotConnectToHost, .secureConnectionFailed, .serverCertificateUntrusted].contains(error.code) { continue } catch { return nil }
        }
        return nil
    }

    func ask(_ path: String, _ method: String = "GET", key: String? = nil, _ fields: [String: Any]? = nil) async -> Answer {
        guard let (code, data) = await reach(path, method, key: key.map { ("X-Stash-Edit-Key", $0) }, fields) else { return .away }
        switch code {
        case 200..<300: return .came(data)
        case 403: return .forbidden
        case 404: return .missing
        case 410: return .over
        case 429: return .busy
        case 400..<500: return .refused
        default: return .away
        }
    }
}

extension LibraryStore {
    static let sharesSchema = [
        // One link for each playlist or mix. The key is what a change of the listener's own link is allowed with.
        """
        CREATE TABLE shared_mixes (share_id TEXT PRIMARY KEY, playlist_id INTEGER UNIQUE REFERENCES playlists (id) ON DELETE CASCADE, mix_id INTEGER UNIQUE REFERENCES mixes (id) ON DELETE CASCADE,
            is_mine INTEGER NOT NULL, edit_key TEXT, name TEXT NOT NULL, shared_by TEXT, version INTEGER NOT NULL DEFAULT 0, words TEXT NOT NULL DEFAULT '', keeps_updated INTEGER NOT NULL DEFAULT 1,
            is_over INTEGER NOT NULL DEFAULT 0, checked_at REAL, CHECK ((playlist_id IS NULL) <> (mix_id IS NULL))) WITHOUT ROWID
        """,
        // Links whose playlist is gone here and that are still up there.
        "CREATE TABLE unshares (share_id TEXT PRIMARY KEY, edit_key TEXT NOT NULL) WITHOUT ROWID",
        """
        CREATE TRIGGER shared_mix_gone AFTER DELETE ON shared_mixes WHEN OLD.is_mine = 1 AND OLD.edit_key IS NOT NULL
        BEGIN INSERT OR IGNORE INTO unshares (share_id, edit_key) VALUES (OLD.share_id, OLD.edit_key); END
        """,
    ]

    struct ShareRow { let what: Shareable, link: MixLink, key: String?, version: Int, words: String, checkedAt: Double? }

    func shares() throws -> [ShareRow] {
        try db.query("SELECT share_id, playlist_id, mix_id, is_mine, edit_key, name, shared_by, version, words, keeps_updated, is_over, checked_at FROM shared_mixes ORDER BY share_id") { r in
            let what: Shareable = if let playlist = r.real(1) { .playlist(Int64(playlist)) } else { .mix(r.int(2)) }
            return ShareRow(what: what, link: MixLink(id: r.text(0) ?? "", isMine: r.int(3) == 1, name: r.text(5) ?? "", by: r.text(6), keepsUpdated: r.int(9) == 1, isOver: r.int(10) == 1),
                            key: r.text(4), version: Int(r.int(7)), words: r.text(8) ?? "", checkedAt: r.real(11))
        }
    }

    /// Lets go of a link without taking it down.
    func forgetLink(_ id: String) throws {
        try db.run("UPDATE shared_mixes SET is_mine = 0 WHERE share_id = ?", [.text(id)])
        try db.run("DELETE FROM shared_mixes WHERE share_id = ?", [.text(id)])
    }

    private static func ids(_ what: Shareable) -> [Database.Value] { switch what { case .playlist(let id): [.int(id), .null]; case .mix(let id): [.null, .int(id)] } }

    func keep(_ mix: SharedMix, _ id: String, of what: Shareable, key: String, version: Int, keepsUpdated: Bool) throws {
        try db.transaction {
            for old in try shares() where old.what == what { try forgetLink(old.link.id) }
            try db.run("INSERT INTO shared_mixes (playlist_id, mix_id, share_id, is_mine, edit_key, name, shared_by, version, words, keeps_updated) VALUES (?, ?, ?, 1, ?, ?, ?, ?, ?, ?)",
                       Self.ids(what) + [.text(id), .text(key), .text(mix.name), mix.by.map { .text($0) } ?? .null, .int(Int64(version)), .text(mix.words), .int(keepsUpdated ? 1 : 0)])
        }
    }

    /// A link from a backup, with what it takes to change it. What has a link here keeps that one.
    func bring(_ row: ShareRow, to what: Shareable) throws {
        let link = row.link
        guard try !shares().contains(where: { $0.what == what || $0.link.id == link.id }) else { return }
        try db.run("""
            INSERT INTO shared_mixes (playlist_id, mix_id, share_id, is_mine, edit_key, name, shared_by, version, words, keeps_updated, is_over) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """, Self.ids(what) + [.text(link.id), .int(link.isMine ? 1 : 0), row.key.map { .text($0) } ?? .null, .text(link.name), link.by.map { .text($0) } ?? .null, .int(Int64(row.version)),
                                   .text(row.words), .int(link.keepsUpdated ? 1 : 0), .int(link.isOver ? 1 : 0)])
    }

    /// A playlist or a mix as others get it: its songs in the listener's order, by their names and the services' ids. Nothing of this phone goes along.
    func document(of what: Shareable, as name: String, by: String?) throws -> SharedMix {
        let ids: [Int64] = switch what {
        case .playlist(let id): try songs(in: id).map { $0.trackID ?? -$0.id }
        case .mix(let id): try mixes().first { $0.id == id }?.songs ?? []
        }
        let here = Dictionary(try tracks().map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }), streaming = Dictionary(try streams(ids.filter { $0 < 0 }.map { -$0 }).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var songs: [SharedSong] = [], covers: [String] = []
        for id in ids.unique(\.self) {
            guard songs.count < SharedMix.mostSongs, let track = here[id] ?? streaming[id] else { continue }
            let known = try self.ids(of: track), song = SharedSong(track, ids: known.ids, cover: track.stream?.artURL ?? known.cover)
            if covers.count < 4, let cover = song.cover, cover.utf16.count <= 1_000, !covers.contains(cover) { covers.append(cover) }
            songs.append(song)
        }
        func clean(_ s: String?, _ most: Int) -> String? { s.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).cut(most).nilIfEmpty } }
        return SharedMix(name: clean(name, Playlist.longestName) ?? "Playlist", by: clean(by, SharedMix.longestBy), covers: covers, songs: songs)
    }

    // MARK: Somebody else's

    /// The songs' rows in the library, as `Track` ids: those that are here already, by a service's id or by their names, and new ones for the rest. Inside the caller's transaction.
    func file(_ songs: [SharedSong], at date: Date) throws -> [Int64] {
        var known = SongsHere(try tracks())
        for song in try streams() { known.add(song) }
        let blocks = try blocks()
        var rows: [Int64] = []
        for song in songs {
            let (service, remote) = song.filed
            guard !blocks.has(remote) else { continue }
            let names = [("spotify", song.spotify), ("youtubeMusic", song.youTube), (service, remote.id)]
            var row: Int64?
            for case let (service, id?) in names where row == nil {
                row = try db.query("SELECT COALESCE(track_id, -id) FROM songs WHERE service = ? AND ref = ?", [.text(service), .text(id)]) { $0.int(0) }.first
            }
            if let here = row ?? known.find(remote) { rows.append(here); continue }
            let new = -(try file(remote, of: service))
            known.add(Track(id: new, title: remote.title, artist: song.artist, album: remote.album, durationMs: remote.durationMs, fileName: "", addedAt: date))
            rows.append(new)
        }
        return rows.unique(\.self)
    }

    /// Makes the followed playlist what [mix] is.
    private func fill(_ playlist: Int64, with mix: SharedMix, at date: Date) throws {
        let at = date.timeIntervalSince1970
        var since: [Int64: Double] = [:]
        for (song, at) in try db.query("SELECT song_id, added_at FROM playlist_songs WHERE playlist_id = ?", [.int(playlist)], { ($0.int(0), $0.real(1)) }) { since[song] = at }
        let songs = try file(mix.songs, at: date).compactMap { try song(of: $0) }.unique(\.self)
        try db.run("DELETE FROM playlist_songs WHERE playlist_id = ?", [.int(playlist)])
        for (n, song) in songs.enumerated() {
            try db.run("INSERT INTO playlist_songs (playlist_id, position, song_id, added_at) VALUES (?, ?, ?, ?)", [.int(playlist), .int(Int64(n)), .int(song), .real(since[song] ?? at)])
        }
        try db.run("UPDATE playlists SET name = ?, art_url = ?, synced_at = ? WHERE id = ?", [.text(mix.name), mix.covers.first.map { .text($0) } ?? .null, .real(at), .int(playlist)])
        try db.run("UPDATE shared_mixes SET name = ?, shared_by = ?, version = ?, checked_at = ? WHERE playlist_id = ?",
                   [.text(mix.name), mix.by.map { .text($0) } ?? .null, .int(Int64(mix.version)), .real(at), .int(playlist)])
    }

    /// Once for each link: followed again it is the same playlist.
    func follow(_ mix: SharedMix, at date: Date) throws -> Int64 {
        try db.transaction {
            if case .playlist(let here)? = try shares().first(where: { $0.link.id == mix.id })?.what { return here }
            let at = Database.Value.real(date.timeIntervalSince1970)
            guard let playlist = try db.query("""
                INSERT INTO playlists (service, ref, name, kind, added_at, synced_at) VALUES (?, ?, ?, 'playlist', ?, ?) ON CONFLICT (service, ref) DO UPDATE SET is_gone = 0 RETURNING id
                """, [.text(Playlist.sharedService), .text(mix.id), .text(mix.name), at, at], { $0.int(0) }).first else { throw DatabaseError(description: "No playlist was made.") }
            try db.run("INSERT INTO shared_mixes (playlist_id, share_id, is_mine, name) VALUES (?, ?, 0, ?)", [.int(playlist), .text(mix.id), .text(mix.name)])
            try fill(playlist, with: mix, at: date)
            return playlist
        }
    }

    /// A playlist of the listener's own with these songs, and no way back to the link.
    func copy(_ mix: SharedMix, at date: Date) throws -> Int64? {
        let songs = try db.transaction { try file(mix.songs, at: date) }
        guard let playlist = try makePlaylist(mix.name, with: songs, at: date) else { return nil }
        if let cover = mix.covers.first { try db.run("UPDATE playlists SET art_url = ? WHERE id = ?", [.text(cover), .int(playlist)]) }
        return playlist
    }

    /// The playlist goes; its songs that are on this phone stay, as with any other.
    func unfollow(_ playlist: Int64) throws {
        try db.transaction {
            try db.run("DELETE FROM playlists WHERE id = ? AND service = ?", [.int(playlist), .text(Playlist.sharedService)])
            try dropLooseFinds()
        }
    }

    func update(_ playlist: Int64, to mix: SharedMix, at date: Date) throws {
        try db.transaction {
            // It may have been unfollowed since it was asked for.
            guard try !db.query("SELECT 1 FROM playlists WHERE id = ? AND service = ?", [.int(playlist), .text(Playlist.sharedService)], { $0.int(0) }).isEmpty else { return }
            try fill(playlist, with: mix, at: date)
        }
    }

    /// Its owner stopped sharing it: what is here is the listener's own from now on.
    func keepAsOwn(_ playlist: Int64) throws {
        try db.transaction {
            try db.run("UPDATE playlists SET service = ?, ref = ? WHERE id = ? AND service = ?", [.text(Playlist.ownService), .text(UUID().uuidString), .int(playlist), .text(Playlist.sharedService)])
            try db.run("UPDATE shared_mixes SET is_over = 1 WHERE playlist_id = ?", [.int(playlist)])
        }
    }
}

/// Sharing a playlist or a mix by link, and following somebody else's (Android's SharedMixRepository). The link is on Stash's server, where whoever has it can see the songs; the listener makes
/// it and takes it down. Nothing else is told.
public actor SharedMixes {
    private let store: LibraryStore
    private let site: StashSite
    private let now: @Sendable () -> Date
    /// How long a followed mix isn't asked for again.
    static let patience = 6.0 * 3600

    public init(path: String, send: @escaping Send, now: @escaping @Sendable () -> Date = { Date() }) throws { (store, site, self.now) = (try LibraryStore(path: path), StashSite(send: send), now) }

    public func links() throws -> [Shareable: MixLink] { Dictionary(try store.shares().filter { !$0.link.isOver }.map { ($0.what, $0.link) }, uniquingKeysWith: { a, _ in a }) }
    private func row(_ what: Shareable) throws -> LibraryStore.ShareRow? { try store.shares().first { $0.what == what } }

    // MARK: The listener's own

    public func share(_ what: Shareable, as name: String, by: String?, keepsUpdated: Bool) async throws -> MixLink {
        if let link = try row(what)?.link, !link.isOver { return link }
        let mix = try store.document(of: what, as: name, by: by), key = Self.newKey()
        guard !mix.songs.isEmpty else { throw ShareTrouble.noSongs }
        switch await site.ask("/v1/mixes", "POST", ["doc": mix.fields, "editKey": key]) {
        case .came(let data):
            guard let answer = JSON(data), let id = answer["id"]?.text, StashLinks.isID(id) else { throw ShareTrouble.notMade }
            try store.keep(mix, id, of: what, key: key, version: Int(answer["version"]?.number ?? 1), keepsUpdated: keepsUpdated)
        case .busy: throw ShareTrouble.busy
        default: throw ShareTrouble.notMade
        }
        guard let link = try row(what)?.link else { throw ShareTrouble.notMade }
        return link
    }

    public func setUpdated(_ what: Shareable, _ on: Bool) throws { if let id = try row(what)?.link.id { try store.db.run("UPDATE shared_mixes SET keeps_updated = ? WHERE share_id = ?", [.int(on ? 1 : 0), .text(id)]) } }

    public func stop(_ what: Shareable) async throws {
        guard let row = try row(what), row.link.isMine else { return }
        switch await site.ask("/v1/mixes/\(row.link.id)", "DELETE", key: row.key) {
        case .away, .busy: throw ShareTrouble.notStopped
        default: try store.forgetLink(row.link.id)
        }
    }

    /// Sends what changed in the shared ones to their followers. False when some of it has to be tried again.
    @discardableResult
    public func publish() async -> Bool {
        var isDone = true
        for row in (try? store.shares()) ?? [] where row.link.isMine && row.link.keepsUpdated {
            // One without a song is left as it was for them.
            guard let mix = try? store.document(of: row.what, as: row.link.name, by: row.link.by), !mix.songs.isEmpty, mix.words != row.words, let key = row.key else { continue }
            switch await site.ask("/v1/mixes/\(row.link.id)", "PUT", key: key, ["doc": mix.fields, "baseVersion": row.version]) {
            case .came(let data):
                let version = JSON(data)?["version"]?.number.map { Int($0) } ?? row.version + 1
                try? store.db.run("UPDATE shared_mixes SET version = ?, words = ? WHERE share_id = ?", [.int(Int64(version)), .text(mix.words), .text(row.link.id)])
            // Taken down elsewhere.
            case .over: try? store.forgetLink(row.link.id)
            // The server can take a moment to know a new link: only a plain "gone" means that.
            case .missing, .busy, .away: isDone = false
            // It would say the same each time.
            case .forbidden, .refused: break
            }
        }
        return isDone
    }

    /// Takes the links down whose playlists were removed here.
    public func tidy() async {
        for (id, key) in (try? store.db.query("SELECT share_id, edit_key FROM unshares", [], { ($0.text(0) ?? "", $0.text(1) ?? "") })) ?? [] {
            switch await site.ask("/v1/mixes/\(id)", "DELETE", key: key) {
            case .away, .busy: continue
            default: try? store.db.run("DELETE FROM unshares WHERE share_id = ?", [.text(id)])
            }
        }
    }

    /// 32 random bytes, as the server wants them.
    static func newKey() -> String {
        var source = SystemRandomNumberGenerator()
        return Data((0..<32).map { _ in UInt8.random(in: .min ... .max, using: &source) }).base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    // MARK: Somebody else's

    /// What a link has now.
    public func open(_ id: String) async throws -> SharedMix {
        switch await site.ask("/v1/mixes/\(id)") {
        case .came(let data):
            guard let answer = JSON(data) else { throw ShareTrouble.away }
            guard (answer["v"]?.number ?? 1) <= 1 else { throw ShareTrouble.isNewer }
            guard let mix = SharedMix(answer, id: id) else { throw ShareTrouble.isNone }
            return mix
        case .over: throw ShareTrouble.over
        case .missing: throw ShareTrouble.isNone
        default: throw ShareTrouble.away
        }
    }

    /// The playlist this link is here: the listener's own that they share, or the one it is followed in.
    public func place(of id: String) throws -> (what: Shareable, isMine: Bool)? { try store.shares().first { $0.link.id == id && !$0.link.isOver }.map { ($0.what, $0.link.isMine) } }
    public func follow(_ mix: SharedMix) throws -> Int64 { try store.follow(mix, at: now()) }
    public func copy(_ mix: SharedMix) throws -> Int64? { try store.copy(mix, at: now()) }
    public func unfollow(_ playlist: Int64) throws { try store.unfollow(playlist) }
    /// The songs filed in the library, to play from there: `Track` ids.
    public func songs(of mix: SharedMix) throws -> [Int64] { try store.db.transaction { try store.file(mix.songs, at: now()) } }

    /// Looks for new versions of what is followed, of each one every six hours at most unless [all] are to be asked for. True when something is different.
    public func look(all: Bool = false) async -> Bool {
        var isNew = false
        for row in (try? store.shares()) ?? [] where !row.link.isMine && !row.link.isOver {
            guard case .playlist(let playlist) = row.what, all || row.checkedAt.map({ now().timeIntervalSince1970 - $0 >= Self.patience }) ?? true else { continue }
            func checked() { try? store.db.run("UPDATE shared_mixes SET checked_at = ? WHERE share_id = ?", [.real(now().timeIntervalSince1970), .text(row.link.id)]) }
            func over() { if (try? store.keepAsOwn(playlist)) != nil { isNew = true } }
            switch await site.ask("/v1/mixes/\(row.link.id)/version") {
            case .came(let data):
                guard let version = JSON(data)?["version"]?.number, Int(version) > row.version else { checked(); continue }
                do {
                    try store.update(playlist, to: try await open(row.link.id), at: now())
                    isNew = true
                } catch ShareTrouble.over { over() } catch {}
            // Nothing else means that it isn't shared any more: a lost answer leaves things as they are.
            case .over: over()
            case .missing: checked()
            case .forbidden, .refused, .busy, .away: continue
            }
        }
        return isNew
    }

    /// Said once, on the playlist's page: its owner stopped sharing it.
    public func news(of playlist: Int64) throws -> String? {
        guard let link = try row(.playlist(playlist))?.link, link.isOver else { return nil }
        try store.forgetLink(link.id)
        return "\(link.by ?? "The owner") stopped sharing this mix. You keep your copy."
    }
}
