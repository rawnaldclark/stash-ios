import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// What Stash has to ask Last.fm with. The key and its secret, and the address of Stash's own server for the questions everybody asks (what
/// is like an artist, what a genre's songs are), are given when the app is built. A build without them has no mixes of its own.
public struct LastFmKeys: Sendable {
    public var key, secret: String
    public var server: URL?
    /// Stash's version, which only Stash's own server is told.
    public var version: String

    /// Nil when there is nothing to ask with.
    public init?(key: String, secret: String, server: String, version: String) {
        self.key = key.trimmingCharacters(in: .whitespaces); self.secret = secret.trimmingCharacters(in: .whitespaces)
        self.server = StashConfig.address(server); self.version = version
        if self.key.isEmpty && self.server == nil { return nil }
    }

    /// Whether listeners can connect their own account: that is signed with the secret.
    public var canConnect: Bool { !key.isEmpty && !secret.isEmpty }
}

public enum LastFmProblem: Error, Equatable, Sendable {
    /// Last.fm's own answer, by its number: 6 and 7 are that it has no such song or artist, 9 that the session is no longer good.
    case said(Int)
    /// Too many questions.
    case slowDown
    case refused(Int)

    /// Last.fm has nothing there, and won't have it a minute later either.
    public var isNothing: Bool { self == .said(6) || self == .said(7) }
}

/// How much a word is used for a song or an artist, next to its most used one: 0 to 1.
public struct SongTag: Equatable, Sendable {
    public var name: String
    public var weight: Double
    public init(_ name: String, _ weight: Double) { self.name = name; self.weight = weight }
}

/// Last.fm, as far as Stash reads it (Android's LastFmApiClient). The questions that are the same for everybody go to Stash's own server, which
/// keeps the answers, and to Last.fm itself when that is down. Answers are kept here for a week, and "there is no such song" for two.
public actor LastFm {
    public struct Song: Equatable, Sendable {
        public var artist, title: String
        public var plays = 0
        /// How near it is to the one it was asked beside, 0 to 1.
        public var match = 0.0
        public init(_ artist: String, _ title: String, plays: Int = 0, match: Double = 0) { self.artist = artist; self.title = title; self.plays = plays; self.match = match }
    }

    /// How a question is put. A listener who waits is answered as fast as it goes; what nobody waits for leaves room for that.
    enum Pace { case now, patient }

    let keys: LastFmKeys
    let send: Send
    let now: @Sendable () -> Date
    private let rest: @Sendable (Double) async throws -> Void
    private let kept: Database?
    private var asking: [String: Task<JSON, any Error>] = [:]
    /// Until when a source is left alone after it said to slow down, and how often in a row it has.
    private var outUntil: [String: (until: Date, times: Int)] = [:]
    /// When the new questions of the last minute were asked.
    private var recent: [Date] = []

    private static let api = URL(string: "https://ws.audioscrobbler.com/2.0/")!
    private static let week = 7 * 86_400.0
    /// Stash's server lets one network ask 120 new things a minute: patient questions keep to this many, those in a hurry counted too.
    static let perMinute = 45

    /// [path]: where the answers are kept; nil keeps none.
    public init(_ keys: LastFmKeys, path: String?, send: @escaping Send, now: @escaping @Sendable () -> Date = { Date() },
                rest: @escaping @Sendable (Double) async throws -> Void = { try await Task.sleep(nanoseconds: UInt64($0 * 1e9)) }) {
        self.keys = keys; self.send = send; self.now = now; self.rest = rest
        kept = path.flatMap { try? Database(path: $0) }
        try? kept?.run("CREATE TABLE IF NOT EXISTS answers (question TEXT PRIMARY KEY, answer TEXT NOT NULL, at REAL NOT NULL) WITHOUT ROWID")
        try? kept?.run("DELETE FROM answers WHERE at < ?", [.real(now().timeIntervalSince1970 - 2 * Self.week)])
    }

    // MARK: What everybody asks

    func artists(like artist: String, _ limit: Int, _ pace: Pace = .now) async throws -> [String] { try await near(artist, limit, pace).map(\.name) }

    /// Who is like an artist, the nearest first, and how near, 0 to 1.
    func near(_ artist: String, _ limit: Int, _ pace: Pace = .now) async throws -> [(name: String, match: Double)] {
        try await shared("artist.getSimilar", ["artist": artist, "autocorrect": "1", "limit": "\(limit)"], pace)["similarartists"]?["artist"].items
            .compactMap { row in row["name"]?.text.map { ($0, row["match"]?.amount ?? 0) } } ?? []
    }

    func songs(like song: Song, _ limit: Int, _ pace: Pace = .now) async throws -> [Song] {
        try await shared("track.getSimilar", ["artist": song.artist, "track": song.title, "limit": "\(limit)", "autocorrect": "1"], pace)["similartracks"]?["track"].items
            .compactMap(Self.song) ?? []
    }

    func topSongs(of artist: String, _ limit: Int, _ pace: Pace = .now) async throws -> [Song] {
        try await shared("artist.getTopTracks", ["artist": artist, "autocorrect": "1", "limit": "\(limit)"], pace)["toptracks"]?["track"].items.compactMap(Self.song) ?? []
    }

    func topSongs(tagged tag: String, _ limit: Int, page: Int = 1, _ pace: Pace = .now) async throws -> [Song] {
        try await shared("tag.getTopTracks", ["tag": tag, "limit": "\(limit)", "page": page > 1 ? "\(page)" : nil], pace)["tracks"]?["track"].items.compactMap(Self.song) ?? []
    }

    func topArtists(tagged tag: String, _ limit: Int, _ pace: Pace = .now) async throws -> [String] {
        try await shared("tag.getTopArtists", ["tag": tag, "limit": "\(limit)"], pace)["topartists"]?["artist"].items.compactMap { $0["name"]?.text } ?? []
    }

    func tags(of song: Song, _ pace: Pace = .now) async throws -> [SongTag] {
        try await Self.tags(shared("track.getTopTags", ["artist": song.artist, "track": song.title, "autocorrect": "1"], pace)["toptags"])
    }

    func tags(ofArtist artist: String, _ pace: Pace = .now) async throws -> [SongTag] {
        try await Self.tags(shared("artist.getTopTags", ["artist": artist, "autocorrect": "1"], pace)["toptags"])
    }

    /// The address of a song's cover, and how long the song is in milliseconds, as far as Last.fm knows.
    func about(_ song: Song, _ pace: Pace = .patient) async throws -> (art: String?, durationMs: Int?) {
        let track = try await shared("track.getInfo", ["artist": Self.plain(artist: song.artist), "track": Self.plain(title: song.title), "autocorrect": "1"], pace)["track"]
        return (Self.picture(track?["album"]?["image"].items ?? []), track?["duration"]?.amount.map { Int($0) }.flatMap { $0 > 0 ? $0 : nil })
    }

    /// The address of the largest of an album's pictures.
    static func picture(_ images: [JSON]) -> String? {
        // The grey star Last.fm gives where it has no cover isn't one.
        let art = ["mega", "extralarge", "large", "medium", "small"].lazy.compactMap { size in
            images.first { $0["size"]?.string == size && $0["#text"]?.text?.contains("2a96cbd8b46e442fc41c2b86b821562f") == false }?["#text"]?.text
        }.first
        // Last.fm gives a small picture, and has a sharper one that takes less data.
        return art?.replacing(#"(/i/u/)[^/]+/([0-9a-f]+)\.[A-Za-z]+"#, "/i/u/770x0/$2.jpg")
    }

    // MARK: One listener's

    public enum Period: String, Sendable { case month = "1month", overall }

    /// The artists a listener has played most, by their public profile.
    func topArtists(of user: String, in period: Period, _ limit: Int) async throws -> [String] {
        try await ask(["method": "user.getTopArtists", "user": user, "period": period.rawValue, "limit": "\(limit)"], at: nil)["topartists"]?["artist"].items.compactMap { $0["name"]?.text } ?? []
    }

    // MARK: Reading the answers

    private static func song(_ row: JSON) -> Song? {
        guard let title = row["name"]?.text, let artist = row["artist"]?["name"]?.text ?? row["artist"]?.text else { return nil }
        return Song(artist, title, plays: row["playcount"]?.amount.map { Int($0) } ?? 0, match: row["match"]?.amount ?? 0)
    }

    /// How often a tag is used is counted differently for each song, so it is put next to the most used one.
    private static func tags(_ list: JSON?) -> [SongTag] {
        let all = (list?["tag"].items ?? []).compactMap { row -> SongTag? in
            guard let name = row["name"]?.text, let count = row["count"]?.amount, count > 0 else { return nil }
            return SongTag(name.lowercased(), count)
        }
        guard let most = all.map(\.weight).max() else { return [] }
        return all.map { SongTag($0.name, $0.weight / most) }
    }

    /// YouTube's words around a title, which Last.fm doesn't list a song under.
    static func plain(title: String) -> String {
        let plain = title.replacing(#"(?i)\s*[(\[]\s*(?:official\s+)?(?:hd\s+|4k\s+)?(?:music\s+video|lyrics?\s+video|lyric\s+visuali[sz]er|visuali[sz]er|video|audio|lyrics?)(?:\s+(?:hd|4k))?\s*[)\]]"#, "")
            .replacing(#"\s{2,}"#, " ").trimmingCharacters(in: .whitespaces)
        return plain.isEmpty ? title : plain
    }
    static func plain(artist: String) -> String {
        let plain = artist.replacing(#"(?i)\s+-\s+topic$"#, "")
        return plain.isEmpty ? artist : plain
    }

    // MARK: Asking

    /// A question with the same answer for everybody. Two who ask it at once share one.
    private func shared(_ method: String, _ about: [String: String?], _ pace: Pace) async throws -> JSON {
        let params = about.compactMapValues { $0 }.merging(["method": method]) { a, _ in a }
        let question = params.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "&")
        if let answer = try answer(to: question) { return answer }
        if let other = asking[question] { return try await other.value }
        let task = Task { try await fetch(params, question, pace) }
        asking[question] = task
        defer { asking[question] = nil }
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    private func answer(to question: String) throws -> JSON? {
        guard let (text, at) = try? kept?.query("SELECT answer, at FROM answers WHERE question = ?", [.text(question)], { ($0.text(0) ?? "", $0.real(1) ?? 0) }).first else { return nil }
        let age = now().timeIntervalSince1970 - at
        if let nothing = Int(text) { if age < 2 * Self.week { throw LastFmProblem.said(nothing) } else { return nil } }
        return age < Self.week ? JSON(Data(text.utf8)) : nil
    }

    private func keep(_ answer: String, to question: String) {
        try? kept?.run("INSERT INTO answers (question, answer, at) VALUES (?, ?, ?) ON CONFLICT (question) DO UPDATE SET answer = excluded.answer, at = excluded.at",
                       [.text(question), .text(answer), .real(now().timeIntervalSince1970)])
    }

    private func fetch(_ params: [String: String], _ question: String, _ pace: Pace) async throws -> JSON {
        try await waitForRoom(pace)
        do {
            let answer: JSON
            if let server = keys.server, !isOut("server") {
                do { answer = try await ask(params, at: server) } catch let problem as LastFmProblem where !problem.isNothing && !keys.key.isEmpty {
                    answer = try await ask(params, at: nil)
                } catch let error as URLError where error.code != .notConnectedToInternet && error.code != .cancelled && !keys.key.isEmpty { answer = try await ask(params, at: nil) }
            } else {
                guard !keys.key.isEmpty else { throw LastFmProblem.slowDown }
                answer = try await ask(params, at: nil)
            }
            if let text = try? String(decoding: JSONEncoder().encode(answer), as: UTF8.self) { keep(text, to: question) }
            return answer
        } catch LastFmProblem.said(let number) where LastFmProblem.said(number).isNothing {
            keep("\(number)", to: question)
            throw LastFmProblem.said(number)
        }
    }

    /// Books a turn, and waits for it where nobody is in a hurry and this minute's room is used up.
    private func waitForRoom(_ pace: Pace) async throws {
        let at = now()
        recent.removeAll { at.timeIntervalSince($0) >= 60 }
        var wait = 0.0
        if pace == .patient, recent.count >= Self.perMinute { wait = max(0, 60 - at.timeIntervalSince(recent.sorted()[recent.count - Self.perMinute])) }
        recent.append(at.addingTimeInterval(wait))
        if wait > 0 { try await rest(wait) }
    }

    /// How many seconds Last.fm itself is still left alone for.
    func waitForLastFm() -> Double { outUntil["last.fm"].map { max(0, $0.until.timeIntervalSince(now())) } ?? 0 }

    private func isOut(_ source: String) -> Bool { outUntil[source].map { $0.until > now() } ?? false }

    /// One question, to Stash's server or, without one, to Last.fm itself.
    func ask(_ params: [String: String], at server: URL?) async throws -> JSON {
        let source = server == nil ? "last.fm" : "server"
        if isOut(source) { throw LastFmProblem.slowDown }
        var url = URLComponents(url: server ?? Self.api, resolvingAgainstBaseURL: false)!
        var fields = params
        fields["format"] = "json"
        if server == nil { fields["api_key"] = keys.key }
        url.percentEncodedQuery = Self.form(fields)
        var request = URLRequest(url: url.url!, timeoutInterval: 20)
        if server != nil { request.setValue(keys.version, forHTTPHeaderField: "X-Stash-Version") }
        let (data, response) = try await send(request)
        return try read(data, response, from: source)
    }

    /// A question that is signed with the secret, as those about one listener's account have to be. It always goes to Last.fm itself.
    func signed(_ params: [String: String], isWrite: Bool = false) async throws -> JSON {
        var fields = params
        fields["api_key"] = keys.key
        fields["api_sig"] = Self.signature(fields, secret: keys.secret)
        fields["format"] = "json"
        var request = URLRequest(url: Self.api, timeoutInterval: 20)
        if isWrite {
            request.httpMethod = "POST"
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            request.httpBody = Data(Self.form(fields).utf8)
        } else {
            var url = URLComponents(url: Self.api, resolvingAgainstBaseURL: false)!
            url.percentEncodedQuery = Self.form(fields)
            request.url = url.url
        }
        let (data, response) = try await send(request)
        return try read(data, response, from: "last.fm")
    }

    /// Every field's name and value one after another, by name, then the secret.
    static func signature(_ fields: [String: String], secret: String) -> String {
        MD5.hex(Data((fields.sorted { $0.key.utf8.lexicographicallyPrecedes($1.key.utf8) }.map { $0.key + $0.value }.joined() + secret).utf8))
    }

    /// Reads an answer. Last.fm says what went wrong in the answer itself, now with a bad status and now with a good one.
    func read(_ data: Data, _ response: HTTPURLResponse, from source: String) throws -> JSON {
        let answer = JSON(data), number = answer?["error"]?.amount.map { Int($0) }
        if response.statusCode == 429 || number == 29 {
            // A minute, then two, four... an hour at most.
            let times = (outUntil[source]?.times ?? 0) + 1
            outUntil[source] = (now().addingTimeInterval(min(60 * pow(2, Double(times - 1)), 3600)), times)
            throw LastFmProblem.slowDown
        }
        if let number { throw LastFmProblem.said(number) }
        guard (200..<300).contains(response.statusCode) else { throw LastFmProblem.refused(response.statusCode) }
        guard let answer, case .object = answer else { throw ServiceProblem.unreadable }
        outUntil[source] = nil
        return answer
    }

    /// The way an address and a form write their fields. Everything but letters and digits is written out: "AC/DC", "Sigur Rós", "R&B".
    static func form(_ fields: [String: String]) -> String {
        let plain = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return fields.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: plain) ?? "")" }.joined(separator: "&")
    }
}

extension Optional where Wrapped == JSON {
    /// A list, or the one thing Last.fm puts there in place of a list of one.
    var items: [JSON] {
        switch self {
        case .array(let a)?: a
        case .object?: [self!]
        default: []
        }
    }
}

extension JSON {
    /// A number, also one that is written as text.
    var amount: Double? { number ?? text.flatMap(Double.init) }
}

extension JSON: Encodable {
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .object(let v): try c.encode(v)
        case .array(let v): try c.encode(v)
        case .string(let v): try c.encode(v)
        case .number(let v): try c.encode(v)
        case .bool(let v): try c.encode(v)
        case .null: try c.encodeNil()
        }
    }
}
