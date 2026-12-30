import Foundation

/// A song in the library, as Android's `Track`: what the lists and the player need.
public struct Track: Identifiable, Hashable, Sendable {
    public var id: Int64
    public var title: String
    public var artist: String
    public var album: String
    public var durationMs: Int
    /// The audio file's name in the app's Music folder.
    public var fileName: String
    /// The cover's name in the app's Covers folder.
    public var artName: String?
    /// "FLAC", "MP3"…: shown on Now Playing, and FLAC on the rows.
    public var format: String
    public var addedAt: Date
    public var likedAt: Date?
    public var playCount: Int
    /// What it streams from, for a song that has no file on this phone.
    public var stream: StreamSong?
    /// What it came with, for one that the listener has changed (`SongEdits.swift`).
    public internal(set) var first: FirstNames?

    public init(id: Int64 = 0, title: String, artist: String, album: String = "", durationMs: Int, fileName: String,
                artName: String? = nil, format: String = "", addedAt: Date = Date(), likedAt: Date? = nil, playCount: Int = 0) {
        self.id = id; self.title = title; self.artist = artist; self.album = album; self.durationMs = durationMs
        self.fileName = fileName; self.artName = artName; self.format = format; self.addedAt = addedAt
        self.likedAt = likedAt; self.playCount = playCount
    }

    public var isLiked: Bool { likedAt != nil }
    public var isLossless: Bool { ["FLAC", "ALAC", "WAV", "AIFF"].contains(format) }
}

/// "3:07", "1:02:45".
public func clock(_ seconds: Double) -> String {
    let s = seconds.isFinite ? max(0, Int(seconds)) : 0
    let tail = String(format: "%02d", s % 60)
    return s >= 3600 ? "\(s / 3600):" + String(format: "%02d", s / 60 % 60) + ":\(tail)" : "\(s / 60):\(tail)"
}
