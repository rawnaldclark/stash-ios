import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Who a sign-in belongs to, as the service itself says.
public struct AccountProfile: Codable, Equatable, Sendable {
    /// The service's own id for the account: never changes, and tells two accounts apart. Empty when the service has none to give.
    public let id: String
    public let name: String
    public init(id: String, name: String) { self.id = id; self.name = name }

    /// Compares ids only: two accounts can share a name.
    public func isSameAccount(as other: AccountProfile) -> Bool { Self.key(id) == Self.key(other.id) }

    static func key(_ id: String) -> String {
        let k = id.trimmingCharacters(in: .whitespaces).lowercased()
        return k.hasPrefix("spotify:user:") ? String(k.dropFirst(13)) : k
    }
}

/// Spotify's web player, spoken to with the user's own sign-in (the `sp_dc` cookie), as Android's SpotifyAuthManager and
/// SpotifyApiClient do.
public actor SpotifyClient: MusicService {
    private let cookie: String
    private let send: Send
    private let now: @Sendable () -> Date

    private var access: (token: String, clientID: String, until: Date)?
    private var isSigningIn = false
    private var clientToken: String?
    private var version: (text: String, readAt: Date)?
    /// Spotify has refused something since, as it does when the version is too old.
    private var isVersionRefused = false
    /// Spotify's `sp_t` cookie: the id it ties a client token to.
    private(set) var device: String?
    /// Query hashes read from the live web player, once the ones below have gone stale.
    private var hashes: [String: String]?
    private var isReadingHashes = false
    /// They aren't read again before then.
    private var hashesAgain = Date.distantPast

    public init(cookie: String, send: @escaping Send, now: @escaping @Sendable () -> Date = { Date() }) {
        self.cookie = cookie
        self.send = send
        self.now = now
    }

    /// The web player's persisted queries, as of Android 0.9.128. They change with its builds; a stale one is read again from the live player.
    public enum Operation: String, Sendable {
        case profileAttributes, libraryV3, fetchPlaylist, fetchLibraryTracks, home, searchDesktop, getAlbum, areEntitiesInLibrary, addToLibrary, removeFromLibrary
        var hash: String {
            switch self {
            case .profileAttributes: "08ffb4730af3746e04a8301396f20875dbbce10c75243803091a9274eacc8ac0"
            case .libraryV3: "973e511ca44261fda7eebac8b653155e7caee3675abb4fb110cc1b8c78b091c3"
            case .fetchPlaylist: "32b05e92e438438408674f95d0fdad8082865dc32acd55bd97f5113b8579092b"
            case .fetchLibraryTracks: "087278b20b743578a6262c2b0b4bcd20d879c503cc359a2285baf083ef944240"
            case .home: "76243c78b0e20ecdbe41b794dec8cbe73f75e585b0a7201b8d2e84578412847a"
            case .searchDesktop: "75bbf6bfcfdf85b8fc828417bfad92b7cd66bf7f556d85670f4da8292373ebec"
            case .getAlbum: "0b6ce3511e1b02e4a40fa95440f992acbe85080eb308af9194322d708fc1914f"
            case .areEntitiesInLibrary: "134337999233cc6fdd6b1e6dbf94841409f04a946c5c7b744b09ba0dfe5a85ed"
            // One document has both.
            case .addToLibrary, .removeFromLibrary: "1ad0d40b3c09660d818b9e770eb1e84745dfbe941df159a64f8772b6fa2bfc3a"
            }
        }
    }

    /// Spotify has given this sign-in a token.
    public var isSignedIn: Bool { access != nil }

    /// Whose account this is. Throws `signedOut` when Spotify doesn't take the sign-in.
    public func profile() async throws -> AccountProfile {
        let answer = try await query(.profileAttributes)
        let profile = answer["data"]?["me"]?["profile"]
        let uri = profile?["uri"]?.text
        let fromURI = uri.flatMap { $0.hasPrefix("spotify:user:") ? String($0.dropFirst(13)) : nil }
        guard let id = profile?["username"]?.text ?? fromURI else { throw ServiceProblem.unreadable }
        return AccountProfile(id: id, name: profile?["name"]?.text ?? id)
    }

    /// Runs one of the web player's queries. A token or hash that has gone stale is replaced, and the query sent once more. [isChange]: it changes something there, which goes
    /// in a body.
    public func query(_ operation: Operation, variables: String = "{}", isChange: Bool = false) async throws -> JSON {
        var renewed = false, rehashed = false
        while true {
            let access = try await signIn()
            let hash = hashes?[operation.rawValue] ?? operation.hash
            let (data, response) = try await send(try await request(operation, variables, hash, access.token, client: access.clientID, isChange: isChange))
            let missing = String(decoding: data, as: UTF8.self).range(of: "PersistedQueryNotFound", options: .caseInsensitive) != nil
            if missing, !rehashed {
                rehashed = true
                try await readHashes()
                if let new = hashes?[operation.rawValue], new != hash { continue }
            }
            if missing { throw ServiceProblem.unreadable }
            if (200..<300).contains(response.statusCode) {
                guard let json = JSON(data) else { throw ServiceProblem.unreadable }
                return json
            }
            guard !renewed, response.statusCode == 401 || response.statusCode == 400 else { throw ServiceProblem.refused(response.statusCode) }
            renewed = true
            (clientToken, isVersionRefused) = (nil, true)
            // Unless another request has renewed it meanwhile.
            if response.statusCode == 401, self.access?.token == access.token { self.access = nil }
        }
    }

    // MARK: Signing in

    private struct TokenAnswer: Decodable {
        let accessToken: String?
        let accessTokenExpirationTimestampMs: Double?
        let isAnonymous: Bool?
        let clientId: String?
    }

    private func signIn() async throws -> (token: String, clientID: String, until: Date) {
        // A sync and the Accounts page can ask at once: the second waits for what the first gets, as Spotify turns away too many sign-ins.
        while isSigningIn { try await Task.sleep(for: .milliseconds(50)) }
        if let access, access.until > now().addingTimeInterval(300) { return access }
        isSigningIn = true
        defer { isSigningIn = false }
        let clock = try await serverTime(), code = SpotifyCode.make(at: Int64(clock.timeIntervalSince1970))
        var r = Self.get("https://open.spotify.com/api/token?reason=transport&productType=web-player&totp=\(code)&totpServer=\(code)&totpVer=\(SpotifyCode.version)")
        r.setValue("sp_dc=\(cookie)", forHTTPHeaderField: "Cookie")
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        r.setValue("WebPlayer", forHTTPHeaderField: "App-Platform")
        r.setValue("https://open.spotify.com/", forHTTPHeaderField: "Referer")
        let (data, response) = try await send(r)
        noteDevice(response)
        if response.statusCode == 401 { throw ServiceProblem.signedOut }
        guard response.statusCode == 200 else { throw ServiceProblem.refused(response.statusCode) }
        guard let answer = try? JSONDecoder().decode(TokenAnswer.self, from: data) else { throw ServiceProblem.unreadable }
        // Spotify answers a dead cookie with a token for nobody.
        if answer.isAnonymous == true { throw ServiceProblem.signedOut }
        guard let token = answer.accessToken, !token.isEmpty, let client = answer.clientId, !client.isEmpty,
              let until = answer.accessTokenExpirationTimestampMs else { throw ServiceProblem.unreadable }
        // By the phone's own clock: on one that is ahead the token would look over at once, and each request would sign in again.
        let new = (token, client, now().addingTimeInterval(until / 1000 - clock.timeIntervalSince1970))
        access = new
        return new
    }

    /// Spotify's clock, so a phone set to the wrong time can still sign in.
    private func serverTime() async throws -> Date {
        var r = Self.get("https://open.spotify.com/")
        r.httpMethod = "HEAD"
        let (_, response) = try await send(r)
        noteDevice(response)
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = TimeZone(identifier: "GMT")
        format.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return response.value(forHTTPHeaderField: "Date").flatMap(format.date) ?? now()
    }

    private func noteDevice(_ response: HTTPURLResponse) {
        if let id = response.value(forHTTPHeaderField: "Set-Cookie")?.firstMatch("(?:^|[ ,;])sp_t=([^;, ]+)") { device = id }
    }

    private func tokenForClient(_ clientID: String) async throws -> String {
        if let clientToken { return clientToken }
        let data: [String: Any] = ["client_data": [
            "client_version": try await webPlayerVersion(), "client_id": clientID,
            "js_sdk_data": ["device_brand": "unknown", "device_model": "unknown", "os": "windows", "os_version": "NT 10.0",
                            "device_id": device ?? UUID().uuidString.lowercased(), "device_type": "computer"],
        ] as [String: Any]]
        var r = Self.get("https://clienttoken.spotify.com/v1/clienttoken")
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        r.httpBody = try JSONSerialization.data(withJSONObject: data)
        let (answer, response) = try await send(r)
        guard response.statusCode == 200 else {
            if response.statusCode == 400 { isVersionRefused = true }
            throw ServiceProblem.refused(response.statusCode)
        }
        guard let token = JSON(answer)?["granted_token"]?["token"]?.text else { throw ServiceProblem.unreadable }
        clientToken = token
        return token
    }

    // MARK: What the web player says about itself

    private func page(_ url: String) async throws -> String {
        let (data, response) = try await send(Self.get(url))
        noteDevice(response)
        guard response.statusCode == 200 else { throw ServiceProblem.refused(response.statusCode) }
        return String(decoding: data, as: UTF8.self)
    }

    private func webPlayerVersion() async throws -> String {
        // Also kept when it couldn't be read, so a sync doesn't fetch the page again for every request. Nor for every refusal: once a minute.
        if let version, !isVersionRefused || now().timeIntervalSince(version.readAt) < 60 { return version.text }
        let found = (try? await page("https://open.spotify.com")).flatMap(Self.version)
        let text = found ?? version?.text ?? "1.2.87.311.g2db0c2c4"
        (version, isVersionRefused) = ((text, now()), false)
        return text
    }

    /// Written plainly in the page, or inside its base64 `appServerConfig`.
    static func version(in page: String) -> String? {
        let plain = "\"clientVersion\"\\s*:\\s*\"([^\"]+)\""
        if let v = page.firstMatch(plain) { return v }
        guard let packed = page.firstMatch("<script id=\"appServerConfig\"[^>]*>([A-Za-z0-9+/=\\s]+)</script>"),
              let data = Data(base64Encoded: packed, options: .ignoreUnknownCharacters) else { return nil }
        return String(decoding: data, as: UTF8.self).firstMatch(plain)
    }

    /// Reads every query's hash from the live player: several MB, so at most once in ten minutes, or in one when it didn't work.
    private func readHashes() async throws {
        while isReadingHashes { try await Task.sleep(for: .milliseconds(50)) }
        guard now() >= hashesAgain else { return }
        isReadingHashes = true
        defer { isReadingHashes = false }
        hashesAgain = now().addingTimeInterval(60)
        guard let script = try await page("https://open.spotify.com").firstMatch("src=\"(https://[^\"]*/web-player/web-player\\.[a-f0-9]+\\.js)\"") else { return }
        hashes = Self.hashes(in: try await page(script))
        hashesAgain = now().addingTimeInterval(600)
    }

    static func hashes(in script: String) -> [String: String] {
        guard let r = try? NSRegularExpression(pattern: "\"([A-Za-z0-9_]+)\",\"(?:query|mutation)\",\"([0-9a-f]{64})\"") else { return [:] }
        let text = script as NSString
        var found: [String: String] = [:]
        for m in r.matches(in: script, range: NSRange(location: 0, length: text.length)) {
            found[text.substring(with: m.range(at: 1))] = text.substring(with: m.range(at: 2))
        }
        return found
    }

    // MARK: Requests

    private func request(_ operation: Operation, _ variables: String, _ hash: String, _ token: String, client: String, isChange: Bool = false) async throws -> URLRequest {
        var url = URLComponents(string: "https://api-partner.spotify.com/pathfinder/v1/query")!
        url.queryItems = [URLQueryItem(name: "operationName", value: operation.rawValue), URLQueryItem(name: "variables", value: variables),
                          URLQueryItem(name: "extensions", value: "{\"persistedQuery\":{\"version\":1,\"sha256Hash\":\"\(hash)\"}}")]
        // A plus in a search would otherwise arrive as a space.
        url.percentEncodedQuery = url.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        var r = Self.get(isChange ? "https://api-partner.spotify.com/pathfinder/v1/query" : url.url!.absoluteString)
        if isChange {
            r.httpMethod = "POST"
            r.httpBody = Data("{\"variables\":\(variables),\"operationName\":\"\(operation.rawValue)\",\"extensions\":{\"persistedQuery\":{\"version\":1,\"sha256Hash\":\"\(hash)\"}}}".utf8)
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        for (name, value) in ["Authorization": "Bearer \(token)", "Client-Token": try await tokenForClient(client), "Accept": "application/json",
                              "App-Platform": "WebPlayer", "Spotify-App-Version": try await webPlayerVersion(),
                              "Origin": "https://open.spotify.com", "Referer": "https://open.spotify.com/"] {
            r.setValue(value, forHTTPHeaderField: name)
        }
        return r
    }

    private static func get(_ url: String) -> URLRequest {
        var r = URLRequest(url: URL(string: url)!, timeoutInterval: 15)
        r.httpShouldHandleCookies = false
        r.setValue("Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/132.0.0.0 Safari/537.36", forHTTPHeaderField: "User-Agent")
        return r
    }
}

/// The six-digit code the web player sends with a sign-in (Android's SpotifyTotp).
enum SpotifyCode {
    static let version = 61
    private static let cipher: [UInt8] = [44, 55, 47, 42, 70, 40, 34, 114, 76, 74, 50, 111, 120, 97, 75, 76, 94, 102, 43, 69, 49, 120, 118, 80, 64, 78]

    static func make(at seconds: Int64) -> String {
        let key = cipher.enumerated().map { String($1 ^ UInt8($0 % 33 + 9)) }.joined()
        let hash = SHA1.hmac(key: Array(key.utf8), SHA1.bytes(UInt64(max(0, seconds) / 30)))
        let at = Int(hash[19] & 0x0F)
        let number = hash[at..<at + 4].reduce(UInt32(0)) { $0 << 8 | UInt32($1) } & 0x7FFF_FFFF
        return String(format: "%06u", number % 1_000_000)
    }
}
