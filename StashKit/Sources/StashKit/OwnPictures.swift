import Foundation

/// A picture of the listener's own on a playlist that they made (Android's PlaylistCoverFiles). Without one it wears its first song's cover.
extension LibraryStore {
    static let picturesSchema = ["ALTER TABLE playlists ADD COLUMN picture TEXT"]

    /// [name]: the picture's file among the covers. Returns the one that it takes the place of.
    func setPicture(_ playlist: Int64, _ name: String?) throws -> String? {
        try db.transaction {
            let before = try db.query("SELECT picture FROM playlists WHERE id = ?", [.int(playlist)]) { $0.text(0) }.first ?? nil
            try db.run("UPDATE playlists SET picture = ? WHERE id = ? AND service = ?", [name.map { .text($0) } ?? .null, .int(playlist), .text(Playlist.ownService)])
            return before == name ? nil : before
        }
    }
}

/// Which likes the Liked list has (Android's LikedFilter).
public enum LikedFrom: String, CaseIterable, Sendable {
    case all, stash, spotify, youtubeMusic
    public var name: String {
        switch self {
        case .all: "All"
        case .stash: "Stash"
        case .spotify: "Spotify"
        case .youtubeMusic: "YouTube"
        }
    }
    /// Those with likes: a choice between one and all is none.
    public static func offered(hasOwn: Bool, services: Set<String>) -> [LikedFrom] {
        let some = allCases.filter { $0 == .stash ? hasOwn : $0 != .all && services.contains($0.rawValue) }
        return some.count > 1 ? [.all] + some : []
    }
}

extension LibraryStore {
    /// The services' likes as `serviceLikes` and `likedOnServices` have them, by service.
    func likesByService(isOnline: Bool) throws -> [String: [Int64]] {
        let all = try db.query("""
            SELECT p.service, \(isOnline ? "COALESCE(s.track_id, -s.id)" : "s.track_id") FROM playlists p JOIN playlist_songs l ON l.playlist_id = p.id JOIN songs s ON s.id = l.song_id
            WHERE p.kind = 'liked' AND p.is_gone = 0 \(isOnline ? "" : "AND p.is_on = 1 AND s.track_id IS NOT NULL") ORDER BY p.service, l.position
            """) { ($0.text(0) ?? "", $0.int(1)) }
        return Dictionary(grouping: all, by: \.0).mapValues { $0.map(\.1) }
    }
}

extension Array where Element == Track {
    /// The likes from one place only, or from all of them.
    public func liked(and likes: [String: [Int64]], from place: LikedFrom) -> [Track] {
        switch place {
        case .all: return liked(and: likes.sorted { $0.key < $1.key }.flatMap(\.value))
        case .stash: return liked(and: [])
        case .spotify, .youtubeMusic:
            let all = Dictionary(map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            return (likes[place.rawValue] ?? []).unique { $0 }.compactMap { all[$0] }
        }
    }
}

extension Syncer {
    public func setPicture(_ playlist: Int64, _ name: String?) throws -> String? { try store.setPicture(playlist, name) }
    public func likesByService(isOnline: Bool) throws -> [String: [Int64]] { try store.likesByService(isOnline: isOnline) }
}
