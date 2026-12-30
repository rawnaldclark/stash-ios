import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: Last.fm, for one listener

extension LastFm {
    /// A listener's own account. Last.fm's keys don't run out by themselves: one ends when the listener takes it back there.
    public struct Session: Codable, Equatable, Sendable {
        public let name, key: String
        public init(name: String, key: String) { self.name = name; self.key = key }
    }

    /// The first step of connecting: a word that the listener then approves on Last.fm's own page.
    public func token() async throws -> String {
        guard let token = try await signed(["method": "auth.getToken"])["token"]?.text else { throw ServiceProblem.unreadable }
        return token
    }

    /// That page.
    public nonisolated func approval(of token: String) -> URL {
        URL(string: "https://www.last.fm/api/auth/?" + Self.form(["api_key": keys.key, "token": token]))!
    }

    /// The last step. Throws `LastFmProblem.said(14)` for as long as the listener hasn't approved.
    public func session(for token: String) async throws -> Session {
        let answer = try await signed(["method": "auth.getSession", "token": token])["session"]
        guard let name = answer?["name"]?.text, let key = answer?["key"]?.text else { throw ServiceProblem.unreadable }
        return Session(name: name, key: key)
    }

    func scrobble(_ play: Play, by artist: String, as session: Session) async throws {
        var fields = ["method": "track.scrobble", "sk": session.key, "artist": artist, "track": play.title, "timestamp": "\(Int(play.startedAt.timeIntervalSince1970))"]
        if !play.album.isEmpty { fields["album"] = play.album }
        _ = try await signed(fields, isWrite: true)
    }

    func nowPlaying(_ track: Track, by artist: String, as session: Session) async throws {
        var fields = ["method": "track.updateNowPlaying", "sk": session.key, "artist": artist, "track": track.title]
        if !track.album.isEmpty { fields["album"] = track.album }
        _ = try await signed(fields, isWrite: true)
    }

    func setLoved(_ isLoved: Bool, _ title: String, by artist: String, as session: Session) async throws {
        _ = try await signed(["method": isLoved ? "track.love" : "track.unlove", "sk": session.key, "artist": artist, "track": title], isWrite: true)
    }

    /// Whether the listener loves it there already. Nil when that can't be told.
    func isLoved(_ title: String, by artist: String, as session: Session) async -> Bool? {
        (try? await signed(["method": "track.getInfo", "artist": artist, "track": title, "username": session.name]))?["track"]?["userloved"]?.amount.map { $0 > 0 }
    }
}

// MARK: ListenBrainz

/// ListenBrainz, where a listener's plays go with a token that they copy from their own page there.
public struct ListenBrainz: Sendable {
    public struct Account: Codable, Equatable, Sendable {
        public let token: String
        /// When it was connected: only what was played since then is sent.
        public let since: Date
        public init(token: String, since: Date) { self.token = token; self.since = since }
    }

    /// What became of plays that were sent. When the service is away, or says that something is wrong with the account, they are fine and wait.
    enum Answer: Equatable { case taken, refused, held }

    let send: Send
    private static let api = "https://api.listenbrainz.org/1/"
    public init(send: @escaping Send) { self.send = send }

    /// Whether a token is somebody's. ListenBrainz answers that in its words: the status is a good one for any token.
    public func isValid(_ token: String) async throws -> Bool {
        let (data, response) = try await send(request("validate-token", token))
        guard response.statusCode == 200 else {
            if (400..<500).contains(response.statusCode), ![408, 429].contains(response.statusCode) { return false }
            throw ServiceProblem.refused(response.statusCode)
        }
        return JSON(data)?["valid"] == .bool(true)
    }

    func submit(_ plays: [Play], with token: String) async -> Answer {
        await post(plays.count == 1 ? "single" : "import", plays.map { play in
            var row = Self.row(play.title, play.artist, play.album, play.durationMs)
            // In seconds. It would take milliseconds too, and put the play thousands of years from now.
            row["listened_at"] = Int(play.startedAt.timeIntervalSince1970)
            return row
        }, token)
    }

    func nowPlaying(_ track: Track, _ durationMs: Int, with token: String) async { _ = await post("playing_now", [Self.row(track.title, track.artist, track.album, durationMs)], token) }

    private static func row(_ title: String, _ artist: String, _ album: String, _ durationMs: Int) -> [String: Any] {
        var about: [String: Any] = ["media_player": "Stash", "submission_client": "Stash"], song: [String: Any] = ["artist_name": artist, "track_name": title]
        if durationMs > 0 { about["duration_ms"] = durationMs }
        if !album.isEmpty { song["release_name"] = album }
        song["additional_info"] = about
        return ["track_metadata": song]
    }

    private func request(_ path: String, _ token: String) -> URLRequest {
        var request = URLRequest(url: URL(string: Self.api + path)!, timeoutInterval: 20)
        request.setValue("Token \(token)", forHTTPHeaderField: "Authorization")
        return request
    }

    private func post(_ kind: String, _ rows: [[String: Any]], _ token: String) async -> Answer {
        var request = request("submit-listens", token)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["listen_type": kind, "payload": rows], options: .sortedKeys)
        guard let (_, response) = try? await send(request) else { return .held }
        switch response.statusCode {
        case 200..<300: return .taken
        // A slow or busy service, or an account whose mail address isn't confirmed yet, says nothing about the plays.
        case 401, 408, 429: return .held
        case 400..<500: return .refused
        default: return .held
        }
    }
}

// MARK: What waits to be sent

/// Sends plays, and hearts, to the listener's accounts (Android's LastFmScrobbler, ListenSinkDrainer and LikeCoordinator). The plays in the library are the queue: each knows
/// where it has been, so nothing is lost while the phone is offline and nothing goes twice.
public actor Scrobbler {
    public enum End: Equatable, Sendable {
        /// Everything that waited has gone: that many.
        case sent(Int)
        /// It stopped at something that would stop the next one too. The rest waits.
        case held(Int)
        /// Last.fm no longer takes the account's key.
        case signedOut
    }

    /// Hearts on their way to Last.fm.
    public struct Loves: Equatable, Sendable {
        public enum State: Equatable, Sendable { case upToDate, waiting, offline, retrying, needsYou }
        public var state = State.upToDate
        public var waiting = 0
        public init(_ state: State = .upToDate, waiting: Int = 0) { self.state = state; self.waiting = waiting }
    }

    private let store: LibraryStore
    private let lastFm: LastFm?
    private let listenBrainz: ListenBrainz
    private let now: @Sendable () -> Date
    private let rest: @Sendable (Double) async -> Void
    /// The last pass of each kind: the next one waits for it, so that two never send the same play.
    private var passes: [String: Task<End, Never>] = [:]
    /// Until when plays aren't sent to Last.fm by themselves after it couldn't be reached, and how often in a row it couldn't.
    private var held: (until: Date, times: Int) = (.distantPast, 0)
    private var lovesAreOffline = false

    /// How often ListenBrainz may turn one play away before it is given up, and Last.fm one heart.
    static let mostTries = 5

    public init(path: String, lastFm: LastFm?, listenBrainz: ListenBrainz, now: @escaping @Sendable () -> Date = { Date() },
                rest: @escaping @Sendable (Double) async -> Void = { try? await Task.sleep(nanoseconds: UInt64($0 * 1e9)) }) throws {
        store = try LibraryStore(path: path)
        self.lastFm = lastFm; self.listenBrainz = listenBrainz; self.now = now; self.rest = rest
    }

    /// How many plays wait for each. For ListenBrainz only those [since] it was connected.
    public func waiting(since: Date?) -> (lastFm: Int, listenBrainz: Int) {
        ((try? store.countForLastFm()) ?? 0, since.flatMap { try? store.countForListenBrainz(since: $0) } ?? 0)
    }

    private func inTurn(_ kind: String, _ pass: @escaping @Sendable () async -> End) async -> End {
        let before = passes[kind], next = Task { () -> End in
            _ = await before?.value
            return await pass()
        }
        passes[kind] = next
        return await next.value
    }

    // MARK: Last.fm

    /// Sends what waits for Last.fm, the oldest first and at most a hundred. [byHand]: the listener has asked for it, so it goes out even shortly after a failure.
    public func toLastFm(_ session: LastFm.Session, firstArtistOnly: Bool, byHand: Bool = false) async -> End {
        await inTurn("lastfm") { await self.passToLastFm(session, firstArtistOnly, byHand) }
    }

    private func passToLastFm(_ session: LastFm.Session, _ firstArtistOnly: Bool, _ byHand: Bool) async -> End {
        guard let lastFm, byHand || now() >= held.until, let plays = try? store.playsForLastFm(100) else { return .held(0) }
        var sent = 0
        for play in plays {
            do {
                try await lastFm.scrobble(play, by: firstArtistOnly ? play.artist.firstArtist : play.artist, as: session)
                sent += 1
            } catch let problem as LastFmProblem where problem.isNothing {
                // It is this play that Last.fm won't have. Left in the queue it would hold up every later one.
            } catch LastFmProblem.said(9) { return .signedOut } catch {
                held = (now().addingTimeInterval(min(60 * pow(2, Double(held.times)), 3600)), held.times + 1)
                return .held(sent)
            }
            try? store.setSentToLastFm(play.id)
        }
        held = (.distantPast, 0)
        return .sent(sent)
    }

    /// Tells both what plays now, where it is wanted. That is worth nothing a minute later, so it is tried once.
    public func started(_ track: Track, durationMs: Int, lastFm session: LastFm.Session?, firstArtistOnly: Bool, listenBrainz account: ListenBrainz.Account?) async {
        if let session { try? await lastFm?.nowPlaying(track, by: firstArtistOnly ? track.artist.firstArtist : track.artist, as: session) }
        if let account { await listenBrainz.nowPlaying(track, durationMs, with: account.token) }
    }

    // MARK: ListenBrainz

    /// Sends what waits for ListenBrainz, fifty at a time.
    public func toListenBrainz(_ account: ListenBrainz.Account) async -> End { await inTurn("listenbrainz") { await self.passToListenBrainz(account) } }

    private func passToListenBrainz(_ account: ListenBrainz.Account) async -> End {
        var sent = 0
        for _ in 0..<20 {
            guard let plays = try? store.playsForListenBrainz(since: account.since, 50), !plays.isEmpty else { return .sent(sent) }
            switch await listenBrainz.submit(plays, with: account.token) {
            case .taken:
                for play in plays { try? store.setSentToListenBrainz(play.id) }
                sent += plays.count
            case .held: return .held(sent)
            case .refused:
                // One bad play spoils the whole batch, so they go one by one, and only that one pays for it.
                for play in plays {
                    switch plays.count == 1 ? .refused : await listenBrainz.submit([play], with: account.token) {
                    case .taken:
                        try? store.setSentToListenBrainz(play.id)
                        sent += 1
                    case .refused: try? store.refusedByListenBrainz(play.id)
                    case .held: return .held(sent)
                    }
                }
                // What was refused waits for the next time.
                return .sent(sent)
            }
        }
        return .sent(sent)
    }

    // MARK: Hearts

    /// A song was hearted, or no longer is. Only the last word about a song goes out.
    public func want(_ isLoved: Bool, _ track: Track) { try? store.wantLoved(isLoved, track.title, by: track.artist, at: now()) }
    /// Nothing is to go to Last.fm any more.
    public func forgetLoves() { try? store.forgetWantedLoves() }

    public func loves() -> Loves {
        let rows = (try? store.wantedLoves()) ?? []
        if rows.isEmpty { return Loves() }
        if rows.contains(where: { $0.tries >= Self.mostTries }) { return Loves(.needsYou, waiting: rows.count) }
        return Loves(lovesAreOffline ? .offline : rows.contains { $0.tries > 0 } ? .retrying : .waiting, waiting: rows.count)
    }

    /// Sends the hearts that wait. A song that the listener loves there already is left as it is, and only a love that Stash gave is ever taken back. [byHand]: all of them again.
    public func sendLoves(_ session: LastFm.Session, firstArtistOnly: Bool, byHand: Bool = false) async -> End {
        await inTurn("loves") { await self.passLoves(session, firstArtistOnly, byHand) }
    }

    private func passLoves(_ session: LastFm.Session, _ firstArtistOnly: Bool, _ byHand: Bool) async -> End {
        guard let lastFm else { return .held(0) }
        if byHand { try? store.tryLovesAgain() }
        lovesAreOffline = false
        var sent = 0
        for love in (try? store.wantedLoves()) ?? [] where love.tries < Self.mostTries {
            let artist = firstArtistOnly ? love.artist.firstArtist : love.artist
            // Nothing to do: Stash has loved it before, or never has.
            if love.isWanted == love.isOurs { try? store.settle(love, isOurs: love.isOurs); continue }
            if sent > 0 { await rest(1.5) }
            do {
                let was = love.isWanted ? await lastFm.isLoved(love.title, by: artist, as: session) : nil
                if love.isWanted, was == true { try? store.settle(love, isOurs: false); continue }
                try await lastFm.setLoved(love.isWanted, love.title, by: artist, as: session)
                // Where it couldn't be told whether it was the listener's own, it is taken for theirs.
                try? store.settle(love, isOurs: love.isWanted && was == false)
                sent += 1
            } catch let problem as LastFmProblem where problem.isNothing { try? store.settle(love, isOurs: love.isOurs) } catch LastFmProblem.said(9) { return .signedOut } catch {
                if error is URLError { lovesAreOffline = true } else { try? store.lovesFailed(love) }
                return .held(sent)
            }
        }
        return .sent(sent)
    }
}

extension String {
    /// Names with a comma of their own.
    private static let oneAct = ["earth, wind & fire", "tyler, the creator", "blood, sweat & tears"]

    /// The first artist of a credit (Android's primaryArtist). Only ", " parts them, which is how Stash itself joins names.
    var firstArtist: String {
        let whole = trimmingCharacters(in: .whitespaces)
        if whole.isEmpty { return self }
        if let act = Self.oneAct.first(where: { whole.lowercased() == $0 || whole.lowercased().hasPrefix($0 + ", ") }) { return String(whole.prefix(act.count)) }
        let first = whole.components(separatedBy: ", ")[0].trimmingCharacters(in: .whitespaces)
        return first.isEmpty ? whole : first
    }

    /// Everyone a credit names, in its order (Android's splitArtistCredits).
    var artistCredits: [String] {
        var rest = trimmingCharacters(in: .whitespaces), names: [String] = []
        while !rest.isEmpty {
            let name = rest.firstArtist
            names.append(name)
            guard let cut = rest.range(of: ", ", range: rest.index(rest.startIndex, offsetBy: name.count)..<rest.endIndex) else { break }
            rest = String(rest[cut.upperBound...]).trimmingCharacters(in: .whitespaces)
        }
        return names
    }
}

// MARK: In the library

extension LibraryStore {
    static let scrobblesSchema = [
        // 0: it waits. Below zero: how often it was turned away. 1: it is there.
        "ALTER TABLE plays ADD COLUMN to_listenbrainz INTEGER NOT NULL DEFAULT 0",
        // [wanted] is what Last.fm is still to be told, if anything. [is_ours]: the love there was given by Stash.
        "CREATE TABLE loves (key TEXT PRIMARY KEY, title TEXT NOT NULL, artist TEXT NOT NULL, wanted INTEGER, is_ours INTEGER NOT NULL DEFAULT 0, tries INTEGER NOT NULL DEFAULT 0, at REAL NOT NULL) WITHOUT ROWID",
    ]

    struct Love: Equatable { let key, title, artist: String; let isWanted, isOurs: Bool; let tries: Int; let at: Date }

    private func waiting(_ condition: String, _ values: [Database.Value], _ limit: Int) throws -> [Play] {
        try db.query("SELECT id, title, artist, album, duration_ms, started_at, heard_ms FROM plays WHERE \(condition) ORDER BY started_at, id LIMIT ?", values + [.int(Int64(limit))]) { r in
            Play(id: r.int(0), title: r.text(1) ?? "", artist: r.text(2) ?? "", album: r.text(3) ?? "", durationMs: Int(r.int(4)), startedAt: Date(timeIntervalSince1970: r.real(5) ?? 0),
                 heardMs: r.real(6).map { Int($0) }, track: nil)
        }
    }

    private func count(_ condition: String, _ values: [Database.Value] = []) throws -> Int { try db.query("SELECT COUNT(*) FROM plays WHERE \(condition)", values) { Int($0.int(0)) }.first ?? 0 }

    func playsForLastFm(_ limit: Int) throws -> [Play] { try waiting("to_lastfm = 0", [], limit) }
    func countForLastFm() throws -> Int { try count("to_lastfm = 0") }
    func setSentToLastFm(_ play: Int64) throws { try db.run("UPDATE plays SET to_lastfm = 1 WHERE id = ?", [.int(play)]) }

    func playsForListenBrainz(since date: Date, _ limit: Int) throws -> [Play] {
        try waiting(Self.forListenBrainz, [.int(Int64(-Scrobbler.mostTries)), .real(date.timeIntervalSince1970)], limit)
    }
    func countForListenBrainz(since date: Date) throws -> Int { try count(Self.forListenBrainz, [.int(Int64(-Scrobbler.mostTries)), .real(date.timeIntervalSince1970)]) }
    private static let forListenBrainz = "to_listenbrainz <= 0 AND to_listenbrainz > ? AND started_at >= ?"
    func setSentToListenBrainz(_ play: Int64) throws { try db.run("UPDATE plays SET to_listenbrainz = 1 WHERE id = ?", [.int(play)]) }
    func refusedByListenBrainz(_ play: Int64) throws { try db.run("UPDATE plays SET to_listenbrainz = to_listenbrainz - 1 WHERE id = ?", [.int(play)]) }

    func wantLoved(_ isLoved: Bool, _ title: String, by artist: String, at date: Date) throws {
        try db.run("INSERT INTO loves (key, title, artist, wanted, at) VALUES (?, ?, ?, ?, ?) ON CONFLICT (key) DO UPDATE SET wanted = excluded.wanted, tries = 0, at = excluded.at",
                   [.text(SongWords.key(artist, title)), .text(title), .text(artist), .int(isLoved ? 1 : 0), .real(date.timeIntervalSince1970)])
    }

    /// The least tried first: a song that Last.fm keeps refusing never stands before a new heart.
    func wantedLoves() throws -> [Love] {
        try db.query("SELECT key, title, artist, wanted, is_ours, tries, at FROM loves WHERE wanted IS NOT NULL ORDER BY tries, at") { r in
            Love(key: r.text(0) ?? "", title: r.text(1) ?? "", artist: r.text(2) ?? "", isWanted: r.int(3) == 1, isOurs: r.int(4) == 1, tries: Int(r.int(5)), at: Date(timeIntervalSince1970: r.real(6) ?? 0))
        }
    }

    /// Last.fm knows. Unless the listener has changed their mind meanwhile: then that still waits.
    func settle(_ love: Love, isOurs: Bool) throws {
        try db.run("UPDATE loves SET is_ours = ?, wanted = CASE WHEN wanted = ? AND at = ? THEN NULL ELSE wanted END WHERE key = ?",
                   [.int(isOurs ? 1 : 0), .int(love.isWanted ? 1 : 0), .real(love.at.timeIntervalSince1970), .text(love.key)])
        try db.run("DELETE FROM loves WHERE wanted IS NULL AND is_ours = 0")
    }
    func lovesFailed(_ love: Love) throws { try db.run("UPDATE loves SET tries = tries + 1 WHERE key = ?", [.text(love.key)]) }
    func tryLovesAgain() throws { try db.run("UPDATE loves SET tries = 0") }
    func forgetWantedLoves() throws {
        try db.run("UPDATE loves SET wanted = NULL")
        try db.run("DELETE FROM loves WHERE is_ours = 0")
    }
}
