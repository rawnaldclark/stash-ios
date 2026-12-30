import Foundation

/// What the listener has made of a song's names and cover (Android's Edit details). It is only worn on this phone: whatever looks the song up elsewhere, or recognises it in a sync, goes by the
/// names it came with.
public struct SongEdit: Equatable, Sendable {
    public var title, artist, album: String
    /// A picture among the covers. Nil: the cover it came with.
    public var artName: String?
    public init(title: String, artist: String, album: String, artName: String? = nil) { (self.title, self.artist, self.album, self.artName) = (title, artist, album, artName) }
    public init(_ track: Track) { self.init(title: track.title, artist: track.artist, album: track.album, artName: track.first.map { _ in track.artName } ?? nil) }

    /// Without spaces around them. A song keeps its name and its artist when the field was emptied; an album can go.
    func over(_ came: Track) -> SongEdit {
        func trimmed(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
        let title = trimmed(title), artist = trimmed(artist)
        return SongEdit(title: title.isEmpty ? came.title : title, artist: artist.isEmpty ? came.artist : artist, album: trimmed(album), artName: artName)
    }
}

/// A song as it came, before the listener changed it.
public struct FirstNames: Hashable, Sendable {
    public let title, artist, album: String
    public let artName: String?
}

extension Track {
    public var isEdited: Bool { first != nil }
    /// The song with the names and the cover it came with.
    public var came: Track {
        guard let first else { return self }
        var track = self
        (track.title, track.artist, track.album, track.artName, track.first) = (first.title, first.artist, first.album, first.artName, nil)
        return track
    }
    /// The song as anything elsewhere is asked for it: by the names it came with, or by the listener's where those never said which song it is (a file without tags).
    public var lookedUp: Track { first.map { SongWords.sayNothing($0.title, by: $0.artist) } == true ? self : came }
    /// The same, wearing [edit].
    public func wearing(_ edit: SongEdit?) -> Track {
        var track = came
        guard let edit else { return track }
        track.first = FirstNames(title: track.title, artist: track.artist, album: track.album, artName: track.artName)
        (track.title, track.artist, track.album) = (edit.title, edit.artist, edit.album)
        if let name = edit.artName { track.artName = name }
        return track
    }
}

extension SongWords {
    /// No artist, or a title that is only a file's name: a voice note, a recording (Android's LastFmLookupRules.isUnlookable).
    static func sayNothing(_ title: String, by artist: String) -> Bool {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines), artist = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        if title.isEmpty || ["", "unknown artist", "<unknown>", "unknown"].contains(artist.lowercased()) { return true }
        return [#"(?i)^(?:aud|ptt|vid|img|rec|recording|voice)[-_ ]?\d"#, #"(?i)-WA\d{3,}"#, #"(?i)\.(?:mp3|m4a|aac|ogg|oga|opus|wav|flac|amr|3gp|3ga|mp4|m4b|wma|webm|mka|aiff?)$"#, #"^(?=(?:\D*\d){8})[\d\s._-]+$"#]
            .contains { title.range(of: $0, options: .regularExpression) != nil }
    }
}

extension LibraryStore {
    static let editsSchema = [
        // [song]: a file's id, or below zero a service's song's, as in `Track`.
        "CREATE TABLE song_edits (song INTEGER PRIMARY KEY, title TEXT NOT NULL, artist TEXT NOT NULL, album TEXT NOT NULL, art_name TEXT)",
        "CREATE TRIGGER song_edits_file AFTER DELETE ON tracks BEGIN DELETE FROM song_edits WHERE song = OLD.id; END",
        "CREATE TRIGGER song_edits_song AFTER DELETE ON songs BEGIN DELETE FROM song_edits WHERE song = -OLD.id; END",
    ]

    func edits() throws -> [Int64: SongEdit] {
        Dictionary(try db.query("SELECT song, title, artist, album, art_name FROM song_edits") { r in
            (r.int(0), SongEdit(title: r.text(1) ?? "", artist: r.text(2) ?? "", album: r.text(3) ?? "", artName: r.text(4)))
        }, uniquingKeysWith: { a, _ in a })
    }

    /// [tracks] as the listener has made them.
    func worn(_ tracks: [Track]) throws -> [Track] {
        let edits = try edits()
        return edits.isEmpty ? tracks : tracks.map { track in edits[track.id].map { track.wearing($0) } ?? track }
    }

    /// Keeps [edit]; nil puts the original back, and so does one that changes nothing. Returns the song as it is now, and a picture that nothing needs any more.
    public func edit(_ track: Track, _ edit: SongEdit?) throws -> (track: Track, freed: String?) {
        try db.transaction {
            let before = try db.query("SELECT art_name FROM song_edits WHERE song = ?", [.int(track.id)]) { $0.text(0) }.first ?? nil, came = track.came
            let edit = edit?.over(came), isNone = edit.map { $0.title == came.title && $0.artist == came.artist && $0.album == came.album && $0.artName == nil } ?? true
            if isNone { try db.run("DELETE FROM song_edits WHERE song = ?", [.int(track.id)]) } else if let edit {
                try db.run("INSERT OR REPLACE INTO song_edits (song, title, artist, album, art_name) VALUES (?, ?, ?, ?, ?)",
                           [.int(track.id), .text(edit.title), .text(edit.artist), .text(edit.album), edit.artName.map { .text($0) } ?? .null])
            }
            let now = track.wearing(isNone ? nil : edit)
            guard let before, before != now.artName, try !hasCover(before) else { return (now, nil) }
            return (now, before)
        }
    }

    /// A song has a file from here on, or has it no longer: what the listener made of it goes with it. Inside the caller's transaction.
    func moveEdit(ofSong song: Int64, to track: Int64) throws {
        try db.run("INSERT OR IGNORE INTO song_edits (song, title, artist, album, art_name) SELECT ?2, title, artist, album, art_name FROM song_edits WHERE song = -?1", [.int(song), .int(track)])
        try db.run("DELETE FROM song_edits WHERE song = -?", [.int(song)])
    }
    func copyEdit(ofFile track: Int64) throws {
        try db.run("""
            INSERT OR REPLACE INTO song_edits (song, title, artist, album, art_name) SELECT -s.id, e.title, e.artist, e.album, e.art_name FROM song_edits e JOIN songs s ON s.track_id = ?1
            WHERE e.song = ?1
            """, [.int(track)])
    }
}
