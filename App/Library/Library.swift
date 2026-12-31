import Foundation
import Observation
import StashKit

/// The songs on this phone, as the screens see them. The files are in Application Support; the database says what they are.
@MainActor @Observable
final class Library {
    private(set) var tracks: [Track] = [] { didSet { songs = tracks + streams } }
    /// The services' songs that have no file here, while Stash is Online.
    private(set) var streams: [Track] = [] { didSet { songs = tracks + streams } }
    /// Everything there is to play.
    private(set) var songs: [Track] = []
    /// What went wrong or what was done, for the notice at the bottom of the screen.
    var message: String?
    /// The song whose details are open to be changed.
    var editing: Track?
    /// Told when a song has been given other names, or another cover.
    @ObservationIgnored var onEdit: (Track) -> Void = { _ in }
    /// Songs that need the listener's eye: those that weren't found, and those that came in as another song (see `StashKit/Review.swift`).
    private(set) var unmatched: [SyncedSong] = []
    private(set) var flagged: [Track] = []
    /// What the button beside that notice does: Undo. It counts for the notice it came with alone.
    @ObservationIgnored private var undoing: (message: String, act: @MainActor () -> Void)?
    func say(_ message: String, undo act: @escaping @MainActor () -> Void) { (undoing, self.message) = ((message, act), message) }
    func undo(of message: String) -> (@MainActor () -> Void)? { undoing?.message == message ? undoing?.act : nil }
    /// A chip the Library tab is asked to open on: Home's Liked Songs card sets it.
    var show: LibraryPage.Chip?
    /// "Importing 3 of 12" while files are coming in.
    private(set) var importing: (done: Int, total: Int)?

    @ObservationIgnored private var store: LibraryStore?
    /// Services' songs that came to this phone since Stash started, and their file's `Track`: a list or a queue may still have the old one.
    @ObservationIgnored private var arrivals: [Int64: Int64] = [:]
    /// Told when a song that was streaming has a file now.
    @ObservationIgnored var onArrival: (Int64, Track) -> Void = { _, _ in }
    /// What stays out of every sync, the latest first.
    private(set) var blocked: [BlockedSong] = []
    /// Told when a song was deleted, blocked or unblocked: it may be on a service's playlist still.
    @ObservationIgnored var onDelete: () -> Void = {}
    @ObservationIgnored private let files: MusicFiles
    @ObservationIgnored let folder: URL
    /// Stash had no folder when it started: it has just been put on this phone.
    @ObservationIgnored let isNew: Bool

    init(folder: URL = .applicationSupportDirectory.appending(path: "Stash")) {
        files = MusicFiles(root: folder)
        self.folder = folder
        // Only when iOS clearly says so. Before the first unlock after a restart it can't read a file, but it does know what is there.
        do { isNew = try !folder.checkResourceIsReachable() } catch { isNew = (error as? CocoaError)?.code == .fileReadNoSuchFile }
        open()
    }

    /// Opens the library when that didn't work before: see `StashApp.openAgain`. True when it has been opened now.
    @discardableResult
    func open() -> Bool {
        guard store == nil else { return false }
        let opened = Result {
            try files.create()
            let store = try LibraryStore(path: folder.appending(path: "library.db").path(percentEncoded: false))
            // The iPhone's backup has the list of songs, but not what was downloaded: on a phone restored from it those songs wait for
            // their download again.
            if let downloaded = try? store.downloadedFiles(), let here = try? files.musicHere() {
                try? store.wantAgain(downloaded.subtracting(here))
                files.leaveOutOfBackup(downloaded.intersection(here))
            }
            return (store, try store.tracks(), (try? store.blocked()) ?? [])
        }
        store = try? opened.get().0
        switch opened {
        case .success(let found): (tracks, blocked, message) = (found.1, found.2, nil)
        case .failure(let error): message = "Your library couldn't be opened. \(error)"
        }
        return store != nil
    }

    var isOpen: Bool { store != nil }

    /// The library has other songs now: a backup came back.
    func readAgain() {
        if let now = try? store?.tracks(), now != tracks { tracks = now }
        if let now = try? store?.blocked(), now != blocked { blocked = now }
    }

    var musicFiles: MusicFiles { files }

    /// What the services call a song, by service, and its cover there.
    func ids(of track: Track) -> (ids: [String: String], cover: String?) { (try? store?.ids(of: track)) ?? ([:], nil) }

    func fileURL(_ track: Track) -> URL { files.music(track.fileName) }

    /// Copies audio files into the library. Songs already here are skipped, and files iOS can't play are counted.
    func add(_ urls: [URL]) async {
        guard let store, importing == nil, !urls.isEmpty else { return }
        var added = 0, known = 0, unreadable = 0
        importing = (0, urls.count)
        for (n, url) in urls.enumerated() {
            importing = (n, urls.count)
            do {
                let song = try await files.bringIn(url)
                if tracks.contains(where: { $0.title == song.title && $0.artist == song.artist && $0.album == song.album && abs($0.durationMs - song.durationMs) < 1000 }) {
                    files.deleteMusic(song.fileName)
                    known += 1
                } else {
                    do { tracks.insert(try store.add(song), at: 0) } catch { files.deleteMusic(song.fileName); throw error }
                    added += 1
                }
            } catch { unreadable += 1 }
        }
        importing = nil
        // A file that is added isn't blocked any more.
        if !blocked.isEmpty { readAgain() }
        var parts = ["Added \(added) \(added == 1 ? "song" : "songs")"]
        if known > 0 { parts.append("\(known) already here") }
        if unreadable > 0 { parts.append("\(unreadable) couldn't be read") }
        message = parts.joined(separator: " · ")
    }

    /// A service's song that the downloads brought in.
    func arrived(_ track: Track, for song: Int64) {
        arrivals[song] = track.id
        if !tracks.contains(where: { $0.id == track.id }) { tracks.insert(track, at: 0) }
        if streams.contains(where: { $0.id == -song }) { streams.removeAll { $0.id == -song } }
        onArrival(song, track)
    }

    /// Told when the listener has hearted a song, or taken that back.
    @ObservationIgnored var onHeart: (Track, Bool) -> Void = { _, _ in }

    /// Gives a song other names, or another cover; nil puts the original back. False when that couldn't be saved.
    func edit(_ track: Track, _ edit: SongEdit?) -> Bool {
        guard let store, let (now, freed) = try? store.edit(current(track), edit) else { return false }
        if let i = tracks.firstIndex(where: { $0.id == now.id }) { tracks[i] = now } else if let i = streams.firstIndex(where: { $0.id == now.id }) { streams[i] = now }
        if let freed { files.deleteCover(freed) }
        onEdit(now)
        return true
    }

    func toggleLike(_ track: Track) {
        let now = current(track), date = now.isLiked ? nil : Date()
        defer { if current(track).isLiked != now.isLiked { onHeart(now, date != nil) } }
        change {
            if let song = now.stream?.id {
                try $0.setLiked(song: song, at: date)
                keep(now) { $0.likedAt = date }
            } else if let i = tracks.firstIndex(where: { $0.id == now.id }) {
                try $0.setLiked(now.id, at: date)
                tracks[i].likedAt = date
            }
        }
    }

    // MARK: What was played

    /// Told when a song has counted as played.
    @ObservationIgnored var onPlay: () -> Void = {}
    /// Whether what plays is kept: the listener can pause that.
    @ObservationIgnored var keepsPlays: () -> Bool = { true }
    /// Told when a song begins to sound, and how long it is in seconds.
    @ObservationIgnored var onStart: (Track, Double) -> Void = { _, _ in }

    /// Keeps a song that has been heard long enough to count, and returns the play's id.
    func add(_ listen: Listen) -> Int64? {
        guard keepsPlays() else { return nil }
        let now = current(listen.track)
        var play: Int64?
        change {
            play = try $0.add(listen)
            if now.stream != nil { keep(now) { $0.playCount += 1 } } else if let i = tracks.firstIndex(where: { $0.id == now.id }) { tracks[i].playCount += 1 }
        }
        if play != nil { onPlay() }
        return play
    }

    /// Plays have gone out of the history: how often each song was played is read again.
    func countAgain() {
        guard let store else { return }
        if let now = try? store.tracks(), now != tracks { tracks = now }
        let played = streams.filter { $0.playCount > 0 }.compactMap { $0.stream?.id }
        guard !played.isEmpty, let found = try? store.streams(played) else { return }
        let counts = Dictionary(found.map { ($0.id, $0.playCount) }, uniquingKeysWith: { a, _ in a })
        show(streams: streams.map { var song = $0; song.playCount = counts[song.id] ?? song.playCount; return song })
    }

    /// How long that play has lasted by now.
    func setHeard(_ listen: Listen, of play: Int64) { change { try $0.setHeard(listen.heard, of: play) } }

    /// The songs played last, the latest first and each of them once.
    func lastPlayed(_ count: Int) -> [Track] {
        guard let plays = try? store?.plays(limit: count * 20) else { return [] }
        let here = Dictionary(songs.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var seen = Set<Int64>()
        return Array(plays.compactMap { $0.track.flatMap { here[$0] } }.filter { seen.insert($0.id).inserted }.prefix(count))
    }

    /// The listener moved on before the song counted. Not worth a word when it can't be kept.
    func skipped(_ listen: Listen, at position: Double) { if keepsPlays() { try? store?.addSkip(of: current(listen.track), at: position, on: Date()) } }

    /// Changes a song that streams. One that is liked is in the library from then on, wherever it was found.
    private func keep(_ track: Track, _ change: (inout Track) -> Void) {
        var new = track
        change(&new)
        if let i = streams.firstIndex(where: { $0.id == track.id }) { streams[i] = new } else if new.isLiked { streams.append(new) }
    }

    // MARK: Songs that stream

    /// What the services' playlists have that isn't on this phone; nothing while Stash is Offline.
    func show(streams new: [Track]) {
        guard new != streams else { return }
        let bare = Set(streams.filter { $0.art == nil }.map(\.id))
        streams = new
        // One whose cover was found since may be playing without it.
        if !bare.isEmpty { for track in new where track.art != nil && bare.contains(track.id) { onEdit(track) } }
    }

    /// Files songs of a service, and returns what plays for each: its file here, or the song itself, to stream.
    func file(_ found: [RemoteTrack], from service: String = "youtubeMusic") -> [Track] {
        guard let store, let filed = try? store.file(found, from: service) else { return [] }
        let here = Dictionary(tracks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let known = Dictionary(((try? store.streams(filed.map(\.id))) ?? []).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return filed.map { song in song.trackID.flatMap { here[$0] } ?? known[-song.id] ?? Track(streaming: song) }
    }

    /// Songs by their ids, those too that were only ever streamed.
    func songs(_ ids: [Int64]) -> [Int64: Track] {
        let wanted = Set(ids)
        var found = Dictionary(songs.filter { wanted.contains($0.id) }.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let others = wanted.filter { $0 < 0 && found[$0] == nil }.map { -$0 }
        if let store, !others.isEmpty { for track in (try? store.streams(others)) ?? [] { found[track.id] = track } }
        return found
    }

    /// What a saved queue is put back from: the songs, and which of those that streamed have come to this phone since.
    func songs(for saved: SavedQueue) -> (songs: [Track], files: [Int64: Int64]) {
        let ids = saved.streams
        guard let store, !ids.isEmpty else { return (tracks, [:]) }
        return (tracks + ((try? store.streams(ids)) ?? []), (try? store.files(of: ids)) ?? [:])
    }

    func delete(_ track: Track) {
        change {
            try $0.remove(track.id)
            tracks.removeAll { $0.id == track.id }
            clear(track, in: $0)
            onDelete()
        }
    }

    /// Deletes the downloads that nothing holds any more, but for the songs [playing] now: their turn comes after the next sync.
    func clearLeft(sparing playing: Set<Int64>) {
        change {
            let gone = try $0.clearLeft(sparing: playing), ids = Set(gone.map(\.id))
            guard !gone.isEmpty else { return }
            tracks.removeAll { ids.contains($0.id) }
            for track in gone { clear(track, in: $0) }
            Journal.shared.note("sync", "\(gone.count) downloads deleted: no playlist has them any more")
            onDelete()
        }
    }

    func readReviews() {
        let (songs, files) = ((try? store?.unmatched()) ?? [], (try? store?.flagged()) ?? [])
        if songs != unmatched { unmatched = songs }
        if files != flagged { flagged = files }
    }

    /// "Flag as Wrong Match": the file is another song. false: it is right after all.
    func flag(_ track: Track, _ isWrong: Bool = true) {
        change { try $0.flag(track.id, at: isWrong ? Date() : nil) }
        readReviews()
    }

    /// Whether Stash brought the file in: only then can it have been the wrong one.
    func isDownload(_ track: Track) -> Bool { track.isHere && (try? store?.isDownload(track.id)) == true }
    /// The videos that a song's file or its stream is from, where that is known.
    func video(of track: Track) -> String? { (try? store?.video(of: track.id)) ?? nil }
    func picked(for song: Int64) -> String? { (try? store?.picked(for: song)) ?? nil }

    /// Another file stands in the song's place.
    func swapped(_ track: Track, for old: String) {
        if let n = tracks.firstIndex(where: { $0.id == track.id }) { tracks[n] = track }
        files.deleteMusic(old)
        readReviews()
    }

    private func clear(_ track: Track, in store: LibraryStore) {
        files.deleteMusic(track.fileName)
        for art in [track.artName, track.first?.artName] { if let art, (try? store.hasCover(art)) == false { files.deleteCover(art) } }
        arrivals = arrivals.filter { $0.value != track.id }
    }

    /// "Delete & Block" (Android's BlocklistGuard): the songs go, wherever they are, and stay out of every sync until they are unblocked.
    func block(_ songs: [Track]) {
        change {
            try $0.block(songs.map(\.came), at: Date())
            for song in songs where song.isHere { clear(song, in: $0) }
            readAgain()
            onDelete()
        }
    }

    func unblock(_ song: BlockedSong) {
        change {
            try $0.unblock(song)
            readAgain()
            onDelete()
        }
    }

    /// The song, or its file where that has come in since a list was made.
    func arrival(_ track: Track) -> Track {
        guard let song = track.stream?.id, let id = arrivals[song] else { return track }
        return tracks.first { $0.id == id } ?? track
    }

    /// The song as it is now: the queue holds copies, and one that was streaming may have a file since.
    func current(_ track: Track) -> Track {
        let id = track.stream.flatMap { arrivals[$0.id] } ?? track.id
        return (id > 0 ? tracks : streams).first { $0.id == id } ?? track
    }

    private func change(_ work: (LibraryStore) throws -> Void) {
        guard let store else { return }
        do { try work(store) } catch { message = "That couldn't be saved. \(error)" }
    }
}
