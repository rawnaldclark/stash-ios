import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A signed-in YouTube session's cookies, and the signature its requests carry (Android's YouTubeCookieHelper).
public struct YouTubeCookies: Equatable, Sendable {
    public let header: String
    let sapisid: String

    /// Nil when the cookies aren't those of a signed-in session.
    public init?(_ header: String) {
        let header = header.trimmingCharacters(in: .whitespacesAndNewlines)
        var values: [String: String] = [:]
        for pair in header.split(separator: ";") {
            let parts = pair.split(separator: "=", maxSplits: 1)
            if parts.count == 2 { values[parts[0].trimmingCharacters(in: .whitespaces)] = parts[1].trimmingCharacters(in: .whitespaces) }
        }
        guard let id = values["SAPISID"] ?? values["__Secure-3PAPISID"], !id.isEmpty, !header.contains(where: \.isNewline) else { return nil }
        self.header = header
        sapisid = id
    }

    func authorization(at date: Date) -> String {
        let seconds = Int(date.timeIntervalSince1970)
        return "SAPISIDHASH \(seconds)_\(SHA1.hex("\(seconds) \(sapisid) https://music.youtube.com"))"
    }
}

/// YouTube Music's own web API, spoken to with the user's sign-in, as Android's InnerTubeClient.
public actor YouTubeMusicClient: MusicService {
    private let cookies: YouTubeCookies
    private let send: Send
    private let now: @Sendable () -> Date
    /// How long to wait, in seconds, before each new try of a request that failed.
    let retryAfter: [Double]
    /// The profile the requests are made as; nil is the account's own.
    private let identity: ProfileIdentity?
    private var visitor: String?

    public init(cookies: YouTubeCookies, as identity: ProfileIdentity? = nil, send: @escaping Send, now: @escaping @Sendable () -> Date = { Date() },
                retryAfter: [Double] = [0.5, 1.5]) {
        self.cookies = cookies
        self.identity = identity
        self.send = send
        self.now = now
        self.retryAfter = retryAfter
    }

    /// The account's own profile, or the one it has picked. Throws `signedOut` when YouTube doesn't take the sign-in.
    public func profile() async throws -> AccountProfile {
        let all = ServiceProfile.items(in: try await post("account/accounts_list", as: nil)).map(\.profile)
        guard let own = all.first(where: \.isSelected) ?? all.first else { throw ServiceProblem.signedOut }
        // Without a handle the line under the name may count subscribers: that isn't who it is.
        return AccountProfile(id: own.handle.flatMap { $0.contains("@") ? $0 : nil } ?? "", name: own.name)
    }

    /// Asked as the account itself, whichever profile is in use.
    public func profiles() async throws -> [ServiceProfile] { ServiceProfile.all(in: try await post("account/accounts_list", as: nil)) }

    nonisolated public func acting(as identity: ProfileIdentity?) -> any MusicService {
        YouTubeMusicClient(cookies: cookies, as: identity, send: send, now: now, retryAfter: retryAfter)
    }

    func post(_ action: String, _ fields: [String: Any] = [:], next: String? = nil) async throws -> JSON {
        try await post(action, fields, next: next, as: identity)
    }

    /// Posts to one of the API's actions; [fields] go beside the context every request carries. [next] is the place of a list's next page.
    private func post(_ action: String, _ fields: [String: Any] = [:], next: String? = nil, as identity: ProfileIdentity?) async throws -> JSON {
        let more = next.map { "&ctoken=\($0)&continuation=\($0)&type=next" } ?? ""
        guard let url = URL(string: "https://music.youtube.com/youtubei/v1/\(action)?prettyPrint=false\(more)") else { throw ServiceProblem.unreadable }
        let date = now()
        let version = Self.webVersion(at: date)
        var client: [String: Any] = ["clientName": "WEB_REMIX", "clientVersion": version, "hl": "en", "gl": "US"]
        if let visitor { client["visitorData"] = visitor }
        var body = fields
        body["context"] = ["client": client, "user": identity.map { ["onBehalfOfUser": $0.page] } ?? [:]] as [String: Any]

        var r = URLRequest(url: url, timeoutInterval: 15)
        r.httpMethod = "POST"
        r.httpShouldHandleCookies = false
        r.httpBody = try JSONSerialization.data(withJSONObject: body)
        for (name, value) in ["Content-Type": "application/json", "Cookie": cookies.header, "Authorization": cookies.authorization(at: date),
                              "Origin": "https://music.youtube.com", "Referer": "https://music.youtube.com/", "X-Goog-AuthUser": String(identity?.owner ?? 0),
                              "X-YouTube-Client-Name": "67", "X-YouTube-Client-Version": version,
                              "User-Agent": "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36"] {
            r.setValue(value, forHTTPHeaderField: name)
        }
        if let identity { r.setValue(identity.page, forHTTPHeaderField: "X-Goog-PageId") }
        if let visitor { r.setValue(visitor, forHTTPHeaderField: "X-Goog-Visitor-Id") }
        let (data, response) = try await send(r)
        if response.statusCode == 401 { throw ServiceProblem.signedOut }
        guard (200..<300).contains(response.statusCode) else { throw ServiceProblem.refused(response.statusCode) }
        guard let json = JSON(data) else { throw ServiceProblem.unreadable }
        if visitor == nil { visitor = json["responseContext"]?["visitorData"]?.text }
        return json
    }

    /// The web app's version is the day it was built: today's, as a fresh page would say.
    static func webVersion(at date: Date) -> String {
        let day = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX")
        day.dateFormat = "yyyyMMdd"
        return "1.\(day.string(from: date)).01.00"
    }

    /// YouTube writes a text as `simpleText` or as `runs`.
    static func text(_ value: JSON?) -> String? {
        if let simple = value?["simpleText"]?.text { return simple }
        let joined = (value?["runs"]?.array ?? []).compactMap { $0["text"]?.string }.joined()
        return JSON.string(joined).text
    }
}
