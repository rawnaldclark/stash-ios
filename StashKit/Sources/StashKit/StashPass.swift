import Foundation

/// This phone's own pass for Stash's Tidal (Android's TidalInstallPass, the desktop's `first_party.rs`).
///
/// The access token in Stash's config is the same in every copy of Stash, so the source hands each install a pass of its own, once, after a quick check
/// that a person is adding it: a page of the source's own. The pass then takes the token's place in the source's address. Until the source gives the check,
/// the token is used as before. An iPhone has nothing else to show: Apple vouches for an app by who signed it, and every Stash here is signed by its owner.
public struct StashPass: Codable, Equatable, Sendable {
    /// The source it was given by. It is sent nowhere else.
    public let origin: String
    public let pass: String

    /// Why the check gave no pass, in Android's words.
    public enum Problem: Error, Equatable, Sendable {
        case notAvailable, unreadable, refused, tooManyToday, busy, cantAdd, unreachable

        public var words: String {
            switch self {
            case .notAvailable: "Stash's Tidal isn't available right now."
            case .unreadable: "Stash's servers gave an answer Stash can't read."
            case .refused: "The check didn't go through. Try again."
            case .tooManyToday: "Too many phones were added from this network today. Try again tomorrow."
            case .busy: "Stash's Tidal is busy. Try again in a minute."
            case .cantAdd: "Stash's Tidal can't add phones right now. Try again later."
            case .unreachable: "Stash's servers couldn't be reached. Try again."
            }
        }
    }

    /// Whether [text] is shaped like a pass: two parts in base64url, at most 400 characters.
    static func isPass(_ text: String) -> Bool {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        return text.utf8.count <= 400 && parts.count == 2 && parts.allSatisfy { part in !part.isEmpty && part.utf8.allSatisfy { isLetter($0) || $0 == UInt8(ascii: "-") || $0 == UInt8(ascii: "_") } }
    }
    private static func isLetter(_ byte: UInt8) -> Bool { (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte) }

    /// "https://tidal.example", with its port where it isn't the usual one.
    static func origin(of url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased(), let host = url.host?.lowercased(), !host.isEmpty else { return nil }
        let usual = scheme == "https" ? 443 : 80
        return "\(scheme)://\(host)" + (url.port.map { $0 == usual ? "" : ":\($0)" } ?? "")
    }

    /// The origin of a link that carries an access token (`/v1/<token>/manifest.json`); nil for any other.
    static func origin(ofLink link: URL) -> String? {
        let parts = link.path.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 4, parts[0].isEmpty, parts[1] == "v1", !parts[2].isEmpty, parts[3] == "manifest.json", link.query == nil else { return nil }
        return origin(of: link)
    }

    /// [link] with this pass where its access token was, when the pass is its source's own.
    func put(into link: URL) -> URL {
        guard Self.origin(ofLink: link) == origin else { return link }
        return URL(string: "\(origin)/v1/\(pass)/manifest.json") ?? link
    }

    // MARK: The check's page

    /// Where the source gives its check.
    static func page(of origin: String) -> URL? { URL(string: origin + "/register") }

    /// Whether [url] is where the check's page goes once it is passed.
    public static func isHandBack(_ url: URL, from page: URL) -> Bool { origin(of: url) == origin(of: page) && url.path == "/register/done" }

    /// The solved check in that address (`#turnstile=…`); nil when there is none that could be one.
    public static func solved(in url: URL, from page: URL) -> String? {
        guard isHandBack(url, from: page), let fragment = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedFragment, fragment.hasPrefix("turnstile="),
              let token = String(fragment.dropFirst("turnstile=".count)).removingPercentEncoding,
              !token.isEmpty, token.utf8.count <= 2048, token.utf8.allSatisfy({ (0x21...0x7E).contains($0) }) else { return nil }
        return token
    }
}
