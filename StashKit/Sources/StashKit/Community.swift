import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A song or a playlist that a listener posted to Community (Android's CommunityPost). A list has it without its songs; opened, it has them.
public struct CommunityPost: Identifiable, Equatable, Sendable {
    public enum Kind: String, Sendable {
        case playlist, mix, song
        public var name: String { self == .song ? "Song" : self == .mix ? "Mix" : "Playlist" }
    }
    public let id: String
    public let kind: Kind
    public let title: String
    /// Who posted it, as they want to be called.
    public let by: String
    /// A song's.
    public let artist: String?
    public let count: Int
    public let covers: [String]
    public let postedAt: Date
    public internal(set) var up, down: Int
    /// 1, -1, or 0 for none.
    public internal(set) var myVote: Int
    /// Played for long enough on this phone to be voted on.
    public internal(set) var isHeard: Bool
    public let isMine: Bool
    /// Of the listener's own: enough others voted against it, or when it leaves by itself.
    public let isHidden: Bool
    public let leavesAt: Date?
    public let songs: [SharedSong]

    static let mostSongs = 500, longestTitle = 100

    init(id: String, kind: Kind, title: String, by: String, artist: String? = nil, count: Int = 1, covers: [String] = [], postedAt: Date, up: Int = 0, down: Int = 0, myVote: Int = 0,
         isHeard: Bool = false, isMine: Bool = false, isHidden: Bool = false, leavesAt: Date? = nil, songs: [SharedSong] = []) {
        self.id = id; self.kind = kind; self.title = title; self.by = by; self.artist = artist; self.count = count; self.covers = covers; self.postedAt = postedAt; self.up = up; self.down = down
        self.myVote = myVote; self.isHeard = isHeard; self.isMine = isMine; self.isHidden = isHidden; self.leavesAt = leavesAt; self.songs = songs
    }

    /// Anybody can have made it: only addresses of known picture hosts are kept, and nothing longer than Stash lets it be.
    init?(_ answer: JSON) {
        guard let id = answer["id"]?.text, StashLinks.isID(id), let kind = answer["kind"]?.text.flatMap(Kind.init), let title = answer["title"]?.text?.cut(Self.longestTitle),
              let by = answer["name"]?.text?.cut(SharedMix.longestBy), let posted = answer["createdAt"]?.number else { return nil }
        func whole(_ name: String) -> Int { answer[name]?.number.flatMap { abs($0) < 1e9 ? Int($0) : nil } ?? 0 }
        let pictures = kind == .song ? [answer["art"]].compactMap(\.self) : answer["covers"]?.array ?? []
        let songs = kind == .song ? [answer["track"]].compactMap(\.self) : answer["tracks"]?.array ?? []
        self.init(id: id, kind: kind, title: title, by: by, artist: answer["artist"]?.text?.cut(SharedSong.longest), count: max(1, whole("count")),
                  covers: Array(pictures.compactMap(\.text).filter { SharedSong.isKnown(cover: $0) }.prefix(4)), postedAt: Date(timeIntervalSince1970: posted / 1000), up: max(0, whole("up")),
                  down: max(0, whole("down")), myVote: whole("myVote").signum(), isHeard: answer["heard"]?.isTrue == true, isMine: answer["mine"]?.isTrue == true,
                  isHidden: answer["hidden"]?.isTrue == true, leavesAt: answer["expiresAt"]?.number.map { Date(timeIntervalSince1970: $0 / 1000) },
                  songs: songs.prefix(Self.mostSongs).compactMap(SharedSong.init))
    }

    public var score: Int { up - down }
    public var durationMs: Int { songs.reduce(0) { $0 + ($1.durationMs ?? 0) } }

    /// As if [vote] were the listener's now.
    public func voted(_ vote: Int) -> CommunityPost {
        var post = self
        post.up += (vote == 1 ? 1 : 0) - (myVote == 1 ? 1 : 0)
        post.down += (vote == -1 ? 1 : 0) - (myVote == -1 ? 1 : 0)
        post.myVote = vote
        return post
    }
    /// With the server's own count.
    public func counted(up: Int, down: Int, mine: Int) -> CommunityPost {
        var post = self
        (post.up, post.down, post.myVote) = (up, down, mine)
        return post
    }
    /// What a tap on an arrow makes of the vote: the same one again takes it back.
    public func next(_ tapped: Int) -> Int { myVote == tapped ? 0 : tapped }
    /// The tap would cast a vote on something that wasn't listened to. One can always be taken back.
    public func needsListening(_ tapped: Int) -> Bool { !isHeard && next(tapped) != 0 }
    public func heard(_ on: Bool = true) -> CommunityPost {
        var post = self
        post.isHeard = on
        return post
    }

    /// As a shared mix, to file its songs or to keep it as a playlist.
    var mix: SharedMix { SharedMix(id: id, name: title, by: by, covers: covers, songs: songs) }
}

/// How many posts the listener can still make.
public struct CommunityRoom: Equatable, Sendable {
    public let leftToday, free: Int
    public let isBlocked: Bool
    static let aDay = 3, most = 20
}

/// What posting would send.
public struct CommunityDraft: Equatable, Sendable {
    public let kind: CommunityPost.Kind
    public let title: String
    public let covers: [String]
    public let songs: [SharedSong]

    /// "Playlist · 24 songs", "Song · Slowdive".
    public var facts: String { "\(kind.name) · \(kind == .song ? songs.first?.artist ?? "" : "\(songs.count) song\(songs.count == 1 ? "" : "s")")" }
    /// What the listener agrees to by posting it, in Android's words.
    public var promise: String {
        let stays = "It stays up for 90 days, and you can take it down any time."
        if kind == .song { return "Everyone with Community turned on will see this song. \(stays)" }
        let what = songs.count == 1 ? "this song exactly as it is" : "these \(songs.count) songs exactly as they are"
        return "Everyone with Community turned on will see \(what) now. Later changes to your \(kind == .mix ? "mix" : "playlist") won't show. \(stays)"
    }
}

/// Why something in Community didn't go through, in Android's words.
public enum CommunityTrouble: Error, Equatable, Sendable {
    /// Turned off: nothing was asked.
    case off
    /// No answer, or none that can be read.
    case away
    /// The server's word for it.
    case refused(String)
    /// It has to be played before it can be voted on.
    case listenFirst
    /// The vote wasn't sent: the server couldn't be told of the listening. Nothing is lost.
    case notNow
    case noSongs, tooManySongs

    public var text: String {
        switch self {
        case .off: "Community is turned off."
        case .away: "Couldn't reach Community. Try again."
        case .listenFirst: "Play it for 30 seconds to vote."
        case .notNow: "Couldn't vote right now. Try again."
        case .noSongs: "This playlist is empty."
        case .tooManySongs: "Too many songs to post (\(CommunityPost.mostSongs) at most)."
        case .refused(let word):
            switch word {
            case "daily_limit": "You've posted 3 times today. Try again tomorrow."
            case "live_limit": "You have 20 posts up. Take one down to post again."
            case "network_limit": "Too many posts from your internet connection today. Try again tomorrow."
            case "blocked": "You can't post or vote in Community."
            case "rate_limited": "Slow down a moment."
            case "too_large": "This playlist is too big to post."
            case "gone": "This post is no longer available."
            case "own_post": "You can't vote on your own post."
            case "sessions_off": "Sessions isn't available right now."
            case "have_station": "You already have a station."
            case "too_many": "You follow 200 stations. Unfollow one to follow another."
            case "own_station": "That's your own station."
            default: "Something went wrong. Try again."
            }
        }
    }
    public var isGone: Bool { self == .refused("gone") }
}

/// Where the phone's Community key is kept. Whoever has it can change and take down the listener's posts, so it is never in the library's file or a backup.
public struct CommunityKey: Sendable {
    let read: @Sendable () throws -> String?
    let save: @Sendable (String) throws -> Void
    public init(read: @escaping @Sendable () throws -> String?, save: @escaping @Sendable (String) throws -> Void) { self.read = read; self.save = save }
}

extension LibraryStore {
    static let communitySchema = [
        // The posts that were played for long enough to be voted on, and whether the server still has to be told.
        "CREATE TABLE heard_posts (post_id TEXT PRIMARY KEY, at REAL NOT NULL, is_waiting INTEGER NOT NULL DEFAULT 1) WITHOUT ROWID",
    ]
    /// A post stays up for 90 days, and one that was taken down is known for a day more: nothing is needed after that.
    static let heardPostsStay = 91.0 * 86_400

    func heardPosts(waiting: Bool = false) throws -> [String] {
        try db.query("SELECT post_id FROM heard_posts\(waiting ? " WHERE is_waiting = 1" : "") ORDER BY at, post_id") { $0.text(0) ?? "" }
    }
    /// False when it was there already.
    func hear(_ post: String, at date: Date) throws -> Bool {
        try db.run("DELETE FROM heard_posts WHERE at < ?", [.real(date.timeIntervalSince1970 - Self.heardPostsStay)])
        return try !db.query("INSERT INTO heard_posts (post_id, at) VALUES (?, ?) ON CONFLICT DO NOTHING RETURNING 1", [.text(post), .real(date.timeIntervalSince1970)], { $0.int(0) }).isEmpty
    }

    /// Whether one of [songs] was listened to since [date], from wherever in Stash: by a service's id, else by its names, as the same version.
    func hasPlayed(_ songs: [SharedSong], since date: Date) throws -> Bool {
        guard !songs.isEmpty else { return false }
        let plays = try db.query("SELECT title, artist, album, duration_ms, track_id, song_id FROM plays WHERE started_at >= ?", [.real(date.timeIntervalSince1970)]) { r in
            (song: RemoteTrack(id: "", title: r.text(0) ?? "", artists: [r.text(1) ?? ""], album: r.text(2) ?? "", durationMs: Int(r.int(3))), track: r.real(4).map { Int64($0) }, row: r.real(5).map { Int64($0) })
        }
        guard !plays.isEmpty else { return false }
        let tracks = Set(plays.compactMap(\.track)), rows = Set(plays.compactMap(\.row))
        for song in songs {
            for case let (service, id?) in [("spotify", song.spotify), ("youtubeMusic", song.youTube)] {
                let found = try db.query("SELECT id, track_id FROM songs WHERE service = ? AND ref = ?", [.text(service), .text(id)]) { ($0.int(0), $0.real(1).map { Int64($0) }) }
                if found.contains(where: { row, track in rows.contains(row) || track.map(tracks.contains) == true }) { return true }
            }
            let named = song.filed.song
            if plays.contains(where: { SongMatch.same(named, $0.song)?.isNamed == false }) { return true }
        }
        return false
    }
}

/// Community: what listeners post, their votes, and the listener's own posts (Android's CommunityRepository, CommunityApiClient and CommunityHeard). It is off until the listener turns it on,
/// and until then nothing is asked. Reading makes no key; the first vote or post does.
public actor Community {
    let store: LibraryStore
    let site: StashSite
    private let keep: CommunityKey
    let now: @Sendable () -> Date
    private(set) var isOn = false
    /// Whether the server has sessions; nil until it has said so.
    public internal(set) var hasSessions: Bool?
    /// What tells it of the stations that were heard.
    var stationRound: Task<Void, Never>?
    /// The one that couldn't be saved, for as long as Stash runs.
    private var unsaved: String?
    /// What tells the server of a post that was heard, each once at a time.
    private var telling: [String: Task<Told, Never>] = [:]
    /// The round that tells it of all that wait.
    private(set) var round: Task<Void, Never>?

    /// The most that a list has.
    public static let most = 100

    public init(path: String, key: CommunityKey, send: @escaping Send, now: @escaping @Sendable () -> Date = { Date() }) throws {
        (store, site, keep, self.now) = (try LibraryStore(path: path), StashSite(send: send), key, now)
    }

    public func turn(on: Bool) { isOn = on }

    // MARK: Asking

    func key() -> String? { (try? keep.read()) ?? unsaved }
    /// Made when there is none. While the phone can't say whether there is one, nothing is made: it would be somebody else to the server.
    func madeKey() throws -> String {
        do { if let key = try keep.read() ?? unsaved { return key } } catch { throw CommunityTrouble.away }
        let key = SharedMixes.newKey()
        do { try keep.save(key) } catch { unsaved = key }
        return key
    }

    func ask(_ path: String, _ method: String = "GET", key: String?, _ fields: [String: Any]? = nil) async throws -> JSON {
        guard let (code, data) = await site.reach("/v1/community/" + path, method, key: key.map { ("X-Stash-Community-Key", $0) }, fields) else { throw CommunityTrouble.away }
        let answer = JSON(data)
        switch code {
        case 200..<300: return answer ?? .null
        case 503 where answer?["error"]?.text == "sessions_off": throw CommunityTrouble.refused("sessions_off")
        // A page that isn't the server's own has no word in it.
        case 400..<500: throw CommunityTrouble.refused(answer?["error"]?.text ?? (code == 429 ? "rate_limited" : "unknown"))
        default: throw CommunityTrouble.away
        }
    }
    func asOn() throws { if !isOn { throw CommunityTrouble.off } }
    private static func posts(_ answer: JSON) throws -> [CommunityPost] {
        guard let posts = answer["posts"]?.array else { throw CommunityTrouble.away }
        return posts.compactMap(CommunityPost.init).unique(\.id)
    }
    private func marked(_ posts: [CommunityPost]) -> [CommunityPost] {
        let heard = Set((try? store.heardPosts()) ?? [])
        return posts.map { heard.contains($0.id) ? $0.heard() : $0 }
    }

    /// What is up, in the server's own order.
    public func feed() async throws -> [CommunityPost] {
        try asOn()
        tell()
        return marked(try Self.posts(try await ask("feed?limit=\(Self.most)", key: key())))
    }

    /// The listener's own. Without a key there can't be any.
    public func mine() async throws -> [CommunityPost] {
        try asOn()
        guard let key = key() else { return [] }
        return try Self.posts(try await ask("mine", key: key))
    }

    public func open(_ id: String) async throws -> CommunityPost {
        try asOn()
        tell()
        guard let post = try await ask("posts/\(id)", key: key())["post"].flatMap(CommunityPost.init) else { throw CommunityTrouble.away }
        return marked([post])[0]
    }

    // MARK: Voting

    /// 1, -1, or 0 to take it back. The server is told of the listening first when it doesn't know yet.
    public func vote(_ id: String, _ vote: Int) async throws -> (up: Int, down: Int, mine: Int) {
        try asOn()
        let key = try madeKey()
        if vote != 0, isWaiting(id), await told(id, key) == .notNow { throw CommunityTrouble.notNow }
        do {
            let answer = try await ask("posts/\(id)/vote", "PUT", key: key, ["value": vote])
            guard let up = answer["up"]?.number, let down = answer["down"]?.number, let mine = answer["myVote"]?.number else { throw CommunityTrouble.away }
            return (Int(up), Int(down), Int(mine))
        } catch CommunityTrouble.refused("listen_first") {
            // One that the server never heard of is still true, and waits. One that it should know isn't.
            if isWaiting(id) { throw CommunityTrouble.notNow }
            try? store.db.run("DELETE FROM heard_posts WHERE post_id = ?", [.text(id)])
            throw CommunityTrouble.listenFirst
        }
    }

    public func heard() -> Set<String> { Set((try? store.heardPosts()) ?? []) }

    /// The listener played it for long enough.
    public func hear(_ id: String) { if (try? store.hear(id, at: now())) == true { tell() } }

    /// Whether one of its songs was listened to since it was posted, from anywhere in Stash. A list has no songs in it: a song is known by its names there, a playlist is opened.
    public func wasHeard(_ post: CommunityPost) async -> Bool {
        guard isOn, !post.isMine else { return false }
        func played(_ songs: [SharedSong]) -> Bool { (try? store.hasPlayed(songs, since: post.postedAt)) ?? false }
        let named = post.kind == .song ? [SharedSong(title: post.title, artist: post.artist)].compactMap(\.self) : []
        var isHeard = played(post.songs.isEmpty ? named : post.songs)
        if !isHeard, post.songs.isEmpty, let opened = try? await open(post.id) { isHeard = played(opened.songs) }
        if isHeard { hear(post.id) }
        return isHeard
    }

    enum Told { case yes, no, notNow, unknown }
    private func isWaiting(_ id: String) -> Bool { ((try? store.heardPosts(waiting: true)) ?? []).contains(id) }

    /// Tells the server of those it doesn't know of. Listening makes no key: without one they wait for the first vote.
    private func tell() {
        guard isOn, round == nil, let key = key(), let waiting = try? store.heardPosts(waiting: true), !waiting.isEmpty else { return }
        round = Task {
            var tried = Set<String>()
            while isOn, let id = ((try? store.heardPosts(waiting: true)) ?? []).first(where: { !tried.contains($0) }) {
                tried.insert(id)
                // Away, or a server that doesn't know what this is yet: the others would fare the same.
                let answer = await told(id, key)
                if answer == .notNow || answer == .unknown { break }
            }
            round = nil
        }
    }

    /// What the server makes of it.
    func tellHeard(_ path: String, _ key: String) async -> Told {
        guard let (code, data) = await site.reach("/v1/community/\(path)/heard", "PUT", key: ("X-Stash-Community-Key", key), [:]) else { return .notNow }
        switch (code, JSON(data)?["error"]?.text) {
        case (200..<300, _): return .yes
        // Its own refusal. A page of anything in between has no word in it, and it's tried again.
        case (403, .some), (404, "gone"): return .no
        case (404, "not_found"): return .unknown
        default: return .notNow
        }
    }

    private func told(_ id: String, _ key: String) async -> Told {
        if let going = telling[id] { return await going.value }
        guard isWaiting(id) else { return .yes }
        let task = Task { () -> Told in
            let told = await tellHeard("posts/\(id)", key)
            if told == .yes || told == .no { try? store.db.run("UPDATE heard_posts SET is_waiting = 0 WHERE post_id = ?", [.text(id)]) }
            telling[id] = nil
            return told
        }
        telling[id] = task
        return await task.value
    }

    // MARK: Playing and keeping

    /// The post's songs, or the first [most] of them, filed in the library, to play from there: `Track` ids.
    public func songs(of post: CommunityPost, most: Int = .max) throws -> [Int64] { try store.db.transaction { try store.file(Array(post.songs.prefix(most)), at: now()) } }
    /// A playlist of the listener's own with its songs.
    public func copy(_ post: CommunityPost) throws -> Int64? { try store.copy(post.mix, at: now()) }

    // MARK: The listener's own

    /// How many can still be posted. Whoever never posted can post as many as anyone, and nothing is asked for that.
    public func room() async throws -> CommunityRoom {
        try asOn()
        guard let key = key() else { return CommunityRoom(leftToday: CommunityRoom.aDay, free: CommunityRoom.most, isBlocked: false) }
        let answer = try await ask("me", key: key)
        guard let left = answer["postsLeftToday"]?.number, let free = answer["spotsFree"]?.number else { throw CommunityTrouble.away }
        return CommunityRoom(leftToday: Int(left), free: Int(free), isBlocked: answer["blocked"]?.isTrue == true)
    }

    /// A playlist or a mix as it would be posted. [isMix]: one that Stash or a service made.
    public func draft(_ what: Shareable, as name: String, isMix: Bool) throws -> CommunityDraft {
        let mix = try store.document(of: what, as: name, by: nil)
        if mix.songs.isEmpty { throw CommunityTrouble.noSongs }
        if mix.songs.count > CommunityPost.mostSongs { throw CommunityTrouble.tooManySongs }
        return CommunityDraft(kind: isMix ? .mix : .playlist, title: mix.name.cut(CommunityPost.longestTitle), covers: mix.covers, songs: mix.songs)
    }
    public func draft(_ track: Track) throws -> CommunityDraft {
        let known = try store.ids(of: track), song = SharedSong(track, ids: known.ids, cover: track.stream?.artURL ?? known.cover)
        return CommunityDraft(kind: .song, title: song.title.cut(CommunityPost.longestTitle), covers: [song.picture].compactMap(\.self), songs: [song])
    }

    /// Puts it up for everyone, under [name]. Returns its id.
    public func post(_ draft: CommunityDraft, as name: String) async throws -> String {
        try asOn()
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines).cut(SharedMix.longestBy)
        guard !name.isEmpty, let first = draft.songs.first else { throw CommunityTrouble.refused("bad_request") }
        let body: [String: Any] = draft.kind == .song ? ["track": first.fieldsWithCover] : ["covers": draft.covers, "tracks": draft.songs.map(\.fieldsWithCover)]
        guard let id = try await ask("posts", "POST", key: try madeKey(), ["kind": draft.kind.rawValue, "name": name, "title": draft.title, "body": body])["id"]?.text else { throw CommunityTrouble.away }
        return id
    }

    /// One that is gone already is what the listener wanted.
    public func takeDown(_ id: String) async throws {
        try asOn()
        do { _ = try await ask("posts/\(id)", "DELETE", key: try madeKey()) } catch CommunityTrouble.refused("gone") {}
    }
}
