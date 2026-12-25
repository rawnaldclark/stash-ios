import Foundation

/// How far the reading of a long list got: iOS gives an app that was left half a minute, and thousands of songs take longer. The next read
/// goes on from there.
public struct ReadPlace: Codable, Equatable, Sendable {
    /// The songs of the pages read so far.
    public var songs: [RemoteTrack] = []
    /// Where the next page is: how many items to pass over, or the service's own mark.
    public var next: String
    /// What the service sent, counting what isn't a song.
    public var raw = 0
    public var total: Int?
    public var revision: String?
    /// Every page so far could be read.
    public var isWhole = true
    /// The service didn't give everything this time.
    public var isUnsure = false

    public init(next: String) { self.next = next }
}

/// Told how far a read has got, now and then and when it is cut off.
public typealias KeepPlace = @Sendable (ReadPlace) async -> Void

extension LibraryStore {
    static let halfReadSchema = [
        "CREATE TABLE half_read (playlist_id INTEGER PRIMARY KEY REFERENCES playlists(id) ON DELETE CASCADE, place TEXT NOT NULL, at REAL NOT NULL)",
    ]
    /// A list changes meanwhile, and the services' marks don't last.
    private static let placeLasts = 86_400.0

    func place(in playlist: Int64, at now: Date) throws -> ReadPlace? {
        let kept = try db.query("SELECT place FROM half_read WHERE playlist_id = ? AND at > ?", [.int(playlist), .real(now.timeIntervalSince1970 - Self.placeLasts)]) { $0.text(0) ?? "" }
        return kept.first.flatMap { try? JSONDecoder().decode(ReadPlace.self, from: Data($0.utf8)) }
    }

    func keep(_ place: ReadPlace, in playlist: Int64, at now: Date) throws {
        let text = String(decoding: try JSONEncoder().encode(place), as: UTF8.self)
        try db.run("INSERT OR REPLACE INTO half_read (playlist_id, place, at) VALUES (?, ?, ?)", [.int(playlist), .text(text), .real(now.timeIntervalSince1970)])
    }

    func forgetPlace(in playlist: Int64) throws { try db.run("DELETE FROM half_read WHERE playlist_id = ?", [.int(playlist)]) }
}
