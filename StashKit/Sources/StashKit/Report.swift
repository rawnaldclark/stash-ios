import Foundation

/// The report a listener can share when something is wrong (Android's DiagnosticsBundleBuilder): parts with a title each, in plain text.
public struct Report {
    public struct Part: Sendable { public let title, body: String; public init(_ title: String, _ body: String) { self.title = title; self.body = body } }

    /// The parts as one text, without anything that opens an account.
    public static func text(_ parts: [Part]) -> String {
        clean(parts.map { "== \($0.title) ==\n\($0.body.isEmpty ? "none" : $0.body)" }.joined(separator: "\n\n"))
    }

    /// The last [count] lines of [log].
    public static func tail(_ log: String, _ count: Int) -> String {
        log.split(separator: "\n", omittingEmptySubsequences: true).suffix(count).joined(separator: "\n")
    }

    /// Cookies, tokens, signed addresses and e-mail addresses, wherever an error's own words carry them. A backstop: no part of a report is
    /// meant to hold any (Android's DiagnosticsRedactor, and the addresses).
    private static let secrets: [(NSRegularExpression, String)] = [
        // What a service signs an address with is in its query.
        (#"(?i)\b(https?://[^\s"'<>?]+)\?[^\s"'<>]+"#, "$1?[REDACTED]"),
        // The key in the path of Stash's own servers.
        (#"(/v1/)[\w\-.]{16,}"#, "$1[REDACTED]"),
        (#"(?i)\b(sp_dc|sp_key|SAPISID|APISID|HSID|SSID|SIDCC|SID|__Secure-[\w-]+|LOGIN_INFO)=[^;\s"']+"#, "$1=[REDACTED]"),
        // Any other cookie line. One that was cleaned just above keeps its names.
        (#"(?i)\b(set-cookie|cookie):(?![^\n]*\[REDACTED])[^\n]*"#, "$1: [REDACTED]"),
        (#"(?i)\bbearer\s+[A-Za-z0-9._~+/=\-]+"#, "Bearer [REDACTED]"),
        (#"(?i)\bauthorization["']?\s*[:=]\s*(?!Bearer \[REDACTED])[^\s,]+(\s+[^\s,]+)?"#, "Authorization: [REDACTED]"),
        (#"(?i)\b(access_?token|refresh_?token|id_?token|client_?token|api_?key|client_?secret)["']?\s*[:=]\s*["']?[A-Za-z0-9._~+/=\-]+["']?"#, "$1=[REDACTED]"),
        (#"(?i)\b[\w.%+-]+@[\w.-]+\.[A-Za-z]{2,}\b"#, "[REDACTED_EMAIL]"),
    ].map { (try! NSRegularExpression(pattern: $0.0), $0.1) }

    public static func clean(_ text: String) -> String {
        secrets.reduce(text) { text, secret in
            secret.0.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: secret.1)
        }
    }
}
