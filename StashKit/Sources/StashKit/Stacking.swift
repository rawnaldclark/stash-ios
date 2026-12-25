import Foundation

/// Mixes that keep every song they bring (Android's MixStacking): those a service makes anew around the listener's taste, where weeks
/// piled up make a library. Radios, decades, Release Radar and the yearly recaps are replaced: stacked, they would collect noise.
///
/// By name: these are the services' fixed English names. Another language's fall outside, so those mixes are replaced too.
extension Playlist {
    /// Whether it can stack.
    public var isStackable: Bool {
        guard kind == .mix else { return false }
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        func numbered(_ start: String) -> Bool { name.hasPrefix(start) && name.count > start.count && name.dropFirst(start.count).allSatisfy { ("0"..."9").contains($0) } }
        switch service {
        case "spotify": return numbered("daily mix ") || name == "discover weekly"
        case "youtubeMusic": return numbered("my mix ") || name == "discover mix"
        default: return false
        }
    }
}

extension LibraryStore {
    static let stackingSchema = ["ALTER TABLE playlists ADD COLUMN stacks INTEGER NOT NULL DEFAULT 0"]

    /// Its next reads add to it, or replace it again.
    public func setStacking(_ playlist: Int64, _ on: Bool) throws {
        // Read again even if it hasn't changed: what a stack kept leaves with the next read.
        try db.run("UPDATE playlists SET stacks = ?, revision = NULL WHERE id = ?", [.int(on ? 1 : 0), .int(playlist)])
    }
}

extension Syncer {
    public func setStacking(_ playlist: Int64, _ on: Bool) throws { try store.setStacking(playlist, on) }
}
