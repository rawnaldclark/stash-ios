import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// What the listener wants a download to be.
public struct DownloadChoice: Equatable, Sendable {
    public enum Quality: String, CaseIterable, Sendable { case lossless, aac, youtube }
    public var quality: Quality
    /// Hi-Res when Tidal has it; otherwise CD quality at most.
    public var hiRes: Bool
    /// Tidal's AAC for a song it has no FLAC of.
    public var aacWhenNoFlac: Bool
    /// YouTube for a song Tidal doesn't have.
    public var youtubeFallback: Bool

    public init(quality: Quality = .lossless, hiRes: Bool = true, aacWhenNoFlac: Bool = true, youtubeFallback: Bool = true) {
        self.quality = quality; self.hiRes = hiRes; self.aacWhenNoFlac = aacWhenNoFlac; self.youtubeFallback = youtubeFallback
    }

    /// The best and the least Tidal is asked for, in its own words; nil when Tidal isn't asked at all.
    var range: (tier: String, least: String)? {
        switch quality {
        case .lossless: (hiRes ? "hires" : "lossless", aacWhenNoFlac ? "high" : "lossless")
        case .aac: ("high", "high")
        case .youtube: nil
        }
    }
}

/// A song as Stash's Tidal lists it.
public struct TidalTrack: Equatable, Sendable {
    /// "td:" and Tidal's number.
    public let id: String
    public let song: RemoteTrack
    /// The best it comes in: "high" (AAC), "lossless" or "hires"; nil when the list doesn't say.
    public let best: String?
    public var isLossless: Bool { best == "lossless" || best == "hires" }

    public init(id: String, song: RemoteTrack, best: String?) { self.id = id; self.song = song; self.best = best }
}

/// Where a song's sound is, and what it is.
public struct TidalSound: Equatable, Sendable {
    public let url: URL
    /// The address is a list of pieces (DASH), not the file itself.
    public let inPieces: Bool
    /// "flac" or "aac".
    public let codec: String
    public let bitDepth: Int?
    public let sampleRate: Int?
    /// How loud Tidal says it is.
    public let loudness: Loudness?
    public var isLossless: Bool { codec == "flac" }

    public init(url: URL, inPieces: Bool, codec: String, bitDepth: Int? = nil, sampleRate: Int? = nil, loudness: Loudness? = nil) {
        self.url = url; self.inPieces = inPieces; self.codec = codec; self.bitDepth = bitDepth; self.sampleRate = sampleRate; self.loudness = loudness
    }
}

/// How much of the day's Tidal allowance an install has used.
public struct Allowance: Equatable, Sendable {
    public var used: Int
    /// Nil: no limit.
    public var limit: Int?
    public var resetsAt: Date

    public init(used: Int, limit: Int?, resetsAt: Date) { self.used = used; self.limit = limit; self.resetsAt = resetsAt }

    /// Reached, in a day that hasn't ended.
    public func isSpent(at now: Date) -> Bool { limit.map { used >= $0 } == true && now < resetsAt }
}

/// Why Stash's Tidal has no sound for a song. `miss` and `refused` are about the one song; the others about every song for now.
public enum TidalProblem: Error, Equatable, Sendable {
    /// This build has no Stash Tidal, or the config switches it off.
    case off
    /// Tidal doesn't have the song, or not in the quality asked for.
    case miss
    /// Tidal refused this one song.
    case refused
    /// Asked too often, or too busy: again in so many seconds.
    case busy(seconds: Int)
    /// Today's allowance is used up until then.
    case spent(until: Date)
}

/// Stash's own Tidal source: the add-on face of its server (`/v1/<token>/…`), found through the signed config, as the desktop and
/// Android find it. What it counts (a song fetched, FLAC or AAC) is counted per install, with a free allowance a day; each of those
/// requests is signed with the config's key and the install's id.
public actor StashTidal {
    /// What only the phone has, and tests replace.
    public struct Tools: Sendable {
        public var send: Send
        public var verify: StashConfig.Verify
        public var now: @Sendable () -> Date
        /// The config as it was last read, kept between runs.
        public var kept: @Sendable () -> Data?
        public var keep: @Sendable (Data) -> Void
        /// This phone's own pass (`StashPass`), kept likewise; nil takes it away.
        public var keptPass: @Sendable () -> Data?
        public var keepPass: @Sendable (Data?) -> Void

        public init(send: @escaping Send, verify: @escaping StashConfig.Verify, now: @escaping @Sendable () -> Date = { Date() },
                    kept: @escaping @Sendable () -> Data? = { nil }, keep: @escaping @Sendable (Data) -> Void = { _ in },
                    keptPass: @escaping @Sendable () -> Data? = { nil }, keepPass: @escaping @Sendable (Data?) -> Void = { _ in }) {
            self.send = send; self.verify = verify; self.now = now; self.kept = kept; self.keep = keep; self.keptPass = keptPass; self.keepPass = keepPass
        }
    }

    private let address: URL
    private let key, agent: String
    private let install: @Sendable () -> String
    private let tools: Tools

    private var config: StashConfig?
    private var readAt = Date.distantPast
    /// When Stash's servers were last asked for the config after a refusal.
    private var askedAgainAt = Date.distantPast
    /// The source's address, ending in a slash: its manifest is `manifest.json` there.
    private var source: URL?
    private var pass: StashPass?
    /// The check's page, once the source gave it, and when it was last asked for one.
    private var page: URL?
    private var askedPageAt = Date.distantPast
    /// The server's clock less this phone's, in seconds, learned from a refusal that gave its time.
    private var ahead = 0
    private var told: Allowance?

    /// [config] and [key]: where the signed config is and the public key that checks it, as the build was given them. [install]: this
    /// install's own id (see `newInstall`), read each time it is needed: it may not be readable at first. [agent]: how Stash names itself to
    /// its own servers, "Stash/0.1.0 (iPhone)".
    public init(config: URL, key: String, install: @escaping @Sendable () -> String, agent: String, tools: Tools) {
        address = config; self.key = key; self.install = install; self.agent = agent; self.tools = tools
    }

    /// A new install id: random, in a UUID's form, which is what Stash's servers take.
    public static func newInstall() -> String { UUID().uuidString.lowercased() }

    /// What the source last said of the allowance, as it stands now: a day that has ended since reads nothing used.
    public var allowance: Allowance? {
        guard let told else { return nil }
        let now = tools.now()
        if now < told.resetsAt { return told }
        let day = 86_400.0
        return Allowance(used: 0, limit: told.limit, resetsAt: Date(timeIntervalSince1970: (now.timeIntervalSince1970 / day).rounded(.down) * day + day))
    }

    // MARK: What is asked of it

    /// The song on Tidal, or nil: the same performance by the same artist (`SongMatch`), one that comes in FLAC first.
    public func find(_ song: RemoteTrack) async throws -> TidalTrack? {
        var asked = Set<String>()
        // The artist and the title as they are; then the title without its release labels, which Tidal often leaves out.
        for query in [SongMatch.query(song), SongMatch.query(RemoteTrack(id: "", title: SongMatch.titleKey(song.title), artists: song.artists))] where asked.insert(query).inserted {
            guard !query.trimmingCharacters(in: .whitespaces).isEmpty, var parts = URLComponents(string: "search") else { continue }
            parts.queryItems = [URLQueryItem(name: "q", value: query), URLQueryItem(name: "limit", value: "200")]
            let found = (try await ask(parts, signing: nil)["tracks"]?.array ?? []).compactMap(Self.track)
            for rows in [found.filter(\.isLossless), found] {
                if let pick = SongMatch.pick(song, from: rows.map(\.song)), let row = rows.first(where: { $0.song == pick }) { return row }
            }
        }
        return nil
    }

    /// Where the sound of [track] is, in the quality [choice] asks for. This is what the allowance counts.
    public func sound(of track: String, _ choice: DownloadChoice) async throws -> TidalSound {
        guard let range = choice.range else { throw TidalProblem.off }
        if let allowance, allowance.isSpent(at: tools.now()) { throw TidalProblem.spent(until: allowance.resetsAt) }
        guard var parts = URLComponents(string: "stream/" + (track.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))) ?? "")) else {
            throw TidalProblem.miss
        }
        // AAC is one file; FLAC may come whole or in pieces.
        parts.queryItems = [URLQueryItem(name: "tier", value: range.tier), URLQueryItem(name: "minTier", value: range.least),
                            URLQueryItem(name: "manifest", value: range.tier == "high" ? "none" : "none,dash")]
        let answer = try await ask(parts, signing: track)
        note(answer["quota"])
        guard let url = answer["url"]?.text.flatMap({ URL(string: $0) }), url.scheme == "https" || url.host == "127.0.0.1", let codec = answer["codec"]?.text,
              ["flac", "aac"].contains(codec) else { throw ServiceProblem.unreadable }
        return TidalSound(url: url, inPieces: answer["manifest"]?.text == "dash", codec: codec, bitDepth: answer["bitDepth"]?.number.map { Int($0) },
                          sampleRate: answer["sampleRate"]?.number.map { Int($0) }, loudness: .replayGain(answer["replayGain"]?.number, peak: answer["peakAmplitude"]?.number))
    }

    /// Asks the source how much of today's allowance is used.
    @discardableResult
    public func askAllowance() async throws -> Allowance? {
        guard let parts = URLComponents(string: "quota") else { return nil }
        note(try await ask(parts, signing: "quota"))
        return allowance
    }

    // MARK: The quick check

    /// The page of the source's quick check, where this phone has no pass yet and the source gives one. A source that gives none is asked again after half an
    /// hour, as on Android.
    public func checkPage() async -> URL? {
        guard let source = try? await found(), pass == nil, let origin = StashPass.origin(ofLink: source.appendingPathComponent("manifest.json")),
              let there = StashPass.page(of: origin) else { return nil }
        if page == there { return page }
        guard tools.now().timeIntervalSince(askedPageAt) >= 1800 else { return nil }
        askedPageAt = tools.now()
        guard let (_, response) = try? await tools.send(request(there)) else { return nil }
        page = response.statusCode == 200 ? there : nil
        return page
    }

    /// Hands in the check that was solved on `checkPage`: from here on this phone has a pass of its own.
    public func register(solved token: String) async throws(StashPass.Problem) {
        guard let page, let origin = StashPass.origin(of: page) else { throw .notAvailable }
        var r = request(page)
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try? JSONSerialization.data(withJSONObject: ["app": "ios", "proof": ["kind": "turnstile", "token": token]], options: .sortedKeys)
        guard let (data, response) = try? await tools.send(r) else { throw .unreachable }
        let body = JSON(data)
        switch response.statusCode {
        case 200:
            guard let given = body?["pass"]?.text, StashPass.isPass(given) else { throw .unreadable }
            let new = StashPass(origin: origin, pass: given)
            pass = new
            tools.keepPass(try? JSONEncoder().encode(new))
            // Looked for again, with the pass.
            source = nil
            self.page = nil
        case 403 where body?["error"]?["code"]?.text == "proof_refused": throw .refused
        case 404: throw .cantAdd
        case 429: throw .tooManyToday
        case 503: throw response.value(forHTTPHeaderField: "Retry-After") == nil ? .cantAdd : .busy
        default: throw .unreachable
        }
    }

    /// The source doesn't take this phone's pass any more: the access token is used again, and the check offered.
    private func dropPass() {
        pass = nil
        tools.keepPass(nil)
        source = nil
        askedPageAt = .distantPast
    }

    private func request(_ url: URL) -> URLRequest {
        var r = URLRequest(url: url, timeoutInterval: 20)
        r.setValue(agent, forHTTPHeaderField: "User-Agent")
        return r
    }

    // MARK: Answers

    static func track(_ row: JSON) -> TidalTrack? {
        guard let id = row["id"]?.text, let title = row["title"]?.text, let artist = row["artist"]?.text else { return nil }
        let art = row["artwork"]?.array?.first?["url"]?.text
        let song = RemoteTrack(id: id, title: title, artists: [artist], album: row["album"]?.text ?? "", artURL: art,
                               durationMs: row["durationMs"]?.number.map { Int($0) } ?? 0, explicit: row["explicit"].flatMap { $0 == .bool(true) ? true : $0 == .bool(false) ? false : nil })
        return TidalTrack(id: id, song: song, best: row["maxTier"]?.text)
    }

    private func note(_ quota: JSON?) {
        guard let quota, let used = quota["used"]?.number, let resets = quota["resetsAt"]?.number else { return }
        told = Allowance(used: Int(used), limit: quota["limit"]?.number.map { Int($0) }, resetsAt: Date(timeIntervalSince1970: resets))
    }

    /// What a refusal means, in the source's own words for it.
    private func problem(_ status: Int, _ body: JSON?, _ response: HTTPURLResponse) -> any Error {
        let error = body?["error"]
        let wait = error?["retryAfter"]?.number.map { Int($0) } ?? response.value(forHTTPHeaderField: "Retry-After").flatMap { Int($0) }
        // As on Android: no answer keeps Stash away for longer than an hour, or a quarter of one when the server is only out of room.
        let busy = TidalProblem.busy(seconds: min(wait ?? 60, status == 429 ? 3600 : 900))
        switch error?["code"]?.text {
        case "quality_unavailable", "not_found", "region_unavailable": return TidalProblem.miss
        case "quota_exceeded":
            note(error?["quota"])
            // By this phone's clock the day may be over already: asked again in a minute then, not at once.
            let until = max(told?.resetsAt ?? tools.now().addingTimeInterval(Double(wait ?? 3600)), tools.now().addingTimeInterval(60))
            told?.resetsAt = until
            return TidalProblem.spent(until: until)
        case "rate_limited": return busy
        default: break
        }
        if status == 503 || status == 429 { return busy }
        // Tidal refused this one request, not the source: the song's own failure.
        if status == 502 { return TidalProblem.refused }
        return ServiceProblem.refused(status)
    }

    // MARK: Asking

    /// Asks the source for [path] (and its query) there. [signing]: what the request is about, for those that are counted.
    private func ask(_ path: URLComponents, signing what: String?) async throws -> JSON {
        var hasCorrected = false, hasAskedAgain = false
        while true {
            let source = try await found()
            guard let url = path.url(relativeTo: source)?.absoluteURL else { throw ServiceProblem.unreadable }
            var r = request(url)
            r.setValue("application/json", forHTTPHeaderField: "Accept")
            if let what, let relayKey = config?.relayKey {
                let ts = Int(tools.now().timeIntervalSince1970) + ahead, install = self.install()
                let signature = SHA256.hmac(key: Array(relayKey.utf8), Array("\(install):\(what):\(ts)".utf8)).map { String(format: "%02x", $0) }.joined()
                for (name, value) in ["X-Stash-Install": install, "X-Stash-Ts": String(ts), "X-Stash-Auth": signature] { r.setValue(value, forHTTPHeaderField: name) }
            }
            let (data, response) = try await tools.send(r)
            if response.statusCode == 200, let json = JSON(data) { return json }
            if response.statusCode == 401 {
                // The source's clock, given with a refusal of the signature: signed once more by it.
                if what != nil, !hasCorrected, let theirs = response.value(forHTTPHeaderField: "X-Stash-Server-Time").flatMap({ Int($0) }) {
                    ahead = theirs - Int(tools.now().timeIntervalSince1970)
                    hasCorrected = true
                    continue
                }
                if let pass, source.absoluteString.hasPrefix("\(pass.origin)/v1/\(pass.pass)/") {
                    dropPass()
                    continue
                }
                // The access token was refused: the config may be newer than the one here. Asked for at most every ten minutes.
                if !hasAskedAgain, tools.now().timeIntervalSince(askedAgainAt) >= 600 {
                    askedAgainAt = tools.now()
                    hasAskedAgain = true
                    if (try? await read()) != nil { continue }
                }
            }
            guard response.statusCode != 200 else { throw ServiceProblem.unreadable }
            throw problem(response.statusCode, JSON(data), response)
        }
    }

    /// The source's address. The config is read again every six hours; one that can't be read then leaves the one here in use.
    private func found() async throws -> URL {
        if config == nil, let kept = tools.kept().flatMap(StashConfig.init) { config = kept }
        if config == nil || tools.now().timeIntervalSince(readAt) >= 6 * 3600 {
            do { try await read() } catch StashConfig.Problem.refused(let status) where config == nil && status >= 500 {
                throw ServiceProblem.refused(status)
            } catch { if config == nil { throw error } else { readAt = tools.now().addingTimeInterval(-6 * 3600 + 600) } }
        }
        if let source { return source }
        if pass == nil, let kept = tools.keptPass().flatMap({ try? JSONDecoder().decode(StashPass.self, from: $0) }), StashPass.isPass(kept.pass) { pass = kept }
        var failure: (any Error)?
        for plain in config?.tidalLinks ?? [] {
            var link = pass?.put(into: plain) ?? plain
            do {
                var (data, response) = try await tools.send(request(link))
                if response.statusCode == 401, link != plain {
                    dropPass()
                    link = plain
                    (data, response) = try await tools.send(request(link))
                }
                if response.statusCode >= 500 { failure = ServiceProblem.refused(response.statusCode) }
                guard response.statusCode == 200, let manifest = JSON(data) else { continue }
                // The one whose manifest is Tidal's and that gives sound.
                if manifest["id"]?.text == "tidal", manifest["resources"]?.array?.contains(.string("stream")) == true {
                    let here = link.deletingLastPathComponent()
                    source = here
                    return here
                }
            } catch { failure = error }
        }
        // Not reached, or in trouble, is not the same as not there: that passes.
        throw failure ?? TidalProblem.off
    }

    private func read() async throws {
        let (bytes, new) = try await StashConfig.fetch(from: address, key: key, floor: config?.updatedAt ?? 0, agent: agent, send: tools.send, verify: tools.verify)
        readAt = tools.now()
        if new != config {
            config = new
            source = nil
            tools.keep(bytes)
        }
    }
}
