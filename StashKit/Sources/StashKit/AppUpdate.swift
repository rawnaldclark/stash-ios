import Foundation

/// A build of Stash that can be had, as Stash's own AltStore source tells of it (`source.json`). iOS installs nothing for an app that isn't
/// from the App Store, so Stash only says that there is a newer one, and where.
public struct AppUpdate: Equatable, Sendable, Identifiable {
    /// "0.2.0"
    public let version: String
    public let build: Int
    public let notes: String
    /// Of the file, in bytes; 0 when it isn't said.
    public let size: Int
    /// The release's page, with the file and all its notes.
    public let page: URL
    public var id: String { "\(version) (\(build))" }

    public static let source = URL(string: "https://raw.githubusercontent.com/rawnaldclark/stash-ios/main/source.json")!

    /// The newest build in a source: the first, as AltStore reads it. Nil when it can't be read.
    public init?(source data: Data) {
        guard let app = JSON(data)?["apps"]?.array?.first, let newest = app["versions"]?.array?.first, let version = newest["version"]?.text,
              let build = newest["buildVersion"]?.text.flatMap({ Int($0) }), let file = newest["downloadURL"]?.text,
              // ".../releases/download/<tag>/<file>": its page is ".../releases/tag/<tag>".
              let tag = file.firstMatch("^https://github\\.com/rawnaldclark/stash-ios/releases/download/([^/]+)/"),
              let page = URL(string: "https://github.com/rawnaldclark/stash-ios/releases/tag/\(tag)") else { return nil }
        self.version = version
        self.build = build
        self.page = page
        notes = newest["localizedDescription"]?.text ?? ""
        size = newest["size"]?.number.map { Int($0) } ?? 0
    }

    /// Whether it is newer than the Stash that asks. Two builds of one version are told apart by their number.
    public func isNewer(than version: String, build: Int) -> Bool {
        switch self.version.compare(version, options: .numeric) {
        case .orderedDescending: true
        case .orderedAscending: false
        case .orderedSame: self.build > build
        }
    }
}
