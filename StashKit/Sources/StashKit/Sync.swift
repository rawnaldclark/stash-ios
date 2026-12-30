import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A library on a service Stash can sync.
public protocol MusicService: Sendable {
    /// Whether the service has taken the sign-in, even if it couldn't say whose it is.
    var isSignedIn: Bool { get async }
    func profile() async throws -> AccountProfile
    func playlists() async throws -> Remote<RemotePlaylist>
    func mixes() async throws -> Remote<RemotePlaylist>
    func likedSongs() async throws -> Remote<RemoteTrack>
    /// The albums that the listener has saved there. `tracks(of:)` reads their songs too.
    func albums() async throws -> Remote<RemotePlaylist>
    func tracks(of playlist: String) async throws -> Remote<RemoteTrack>
    /// The same, from where a read that was cut off got to (see `ReadPlace`).
    func likedSongs(from place: ReadPlace?, keep: KeepPlace) async throws -> Remote<RemoteTrack>
    func tracks(of playlist: String, from place: ReadPlace?, keep: KeepPlace) async throws -> Remote<RemoteTrack>
    /// The account's profiles, where each can have a library of its own; empty where there is only the one.
    func profiles() async throws -> [ServiceProfile]
    /// This service as one of the account's other profiles.
    func acting(as identity: ProfileIdentity?) -> any MusicService
}

extension MusicService {
    /// Nothing is known of them.
    public func albums() async throws -> Remote<RemotePlaylist> { Remote([], isComplete: false) }
    /// Most say so only by answering.
    public var isSignedIn: Bool { get async { false } }
    public func likedSongs(from place: ReadPlace?, keep: KeepPlace) async throws -> Remote<RemoteTrack> { try await likedSongs() }
    public func tracks(of playlist: String, from place: ReadPlace?, keep: KeepPlace) async throws -> Remote<RemoteTrack> { try await tracks(of: playlist) }
    public func profiles() async throws -> [ServiceProfile] { [] }
    public func acting(as identity: ProfileIdentity?) -> any MusicService { self }
}

/// What a sync did with one service.
public struct SyncReport: Equatable, Sendable {
    public var newPlaylists = 0
    /// How many playlists and mixes the service listed.
    public var playlists = 0
    public var newSongs = 0
    /// Playlists that couldn't be read, or only partly.
    public var troubled: [String] = []
    /// Why nothing at all could be read.
    public var problem: ServiceProblem?
    public var isOffline = false
    public init() {}
    public var isClean: Bool { troubled.isEmpty && problem == nil && !isOffline }
}

/// Brings what the services have into the library. It writes over a connection of its own, so the screens stay free.
public actor Syncer {
    public enum Progress: Equatable, Sendable { case listing, reading(name: String, done: Int, total: Int) }

    let store: LibraryStore
    let now: @Sendable () -> Date

    public init(path: String, now: @escaping @Sendable () -> Date = { Date() }) throws {
        store = try LibraryStore(path: path)
        self.now = now
    }

    // MARK: The library, read and changed off the main thread

    public func playlists() throws -> [Playlist] { try store.playlists() }
    public func songs(in playlist: Int64) throws -> [SyncedSong] { try store.songs(in: playlist) }
    public func serviceLikes() throws -> [Int64] { try store.serviceLikes() }
    public func setOn(_ playlists: [Int64], _ on: Bool) throws { for p in playlists { try store.setOn(p, on) } }

    public func runs() throws -> [SyncRun] { try store.runs() }
    public func record(_ run: SyncRun) throws { try store.record(run) }

    // MARK: Syncing

    /// Lists a service's playlists and mixes, then reads the songs of those switched on. New ones start switched off: the listener
    /// picks what to keep. Throws only when the library can't be written, or the sync is cancelled. [since] is when the whole sync began, where
    /// this is one service of several: "Undo last sync" takes back all of them. [all]: the songs of every playlist are read, for a listener who streams. [mode]: what
    /// becomes of songs that left their playlist.
    public func sync(_ service: any MusicService, named name: String, since: Date? = nil, all: Bool = false, mode: SyncMode = .refresh, progress: @Sendable (Progress) async -> Void = { _ in }) async throws -> SyncReport {
        var report = SyncReport()
        await progress(.listing)
        let began = now()
        do {
            // A list that can't be read costs neither the other one nor the songs of Liked Songs and what is picked already. Each is filed as
            // soon as it is here: a sync that is cut off has brought that much.
            var playlists = Remote<RemotePlaylist>([], isComplete: false), mixes = playlists, failure: (any Error)?
            do {
                playlists = try await service.playlists()
                try Task.checkCancellation()
                // Only now that it brings something: one that reached nobody leaves the sync before it to undo.
                try store.keepForUndo(at: since ?? began)
                try store.list(Remote([RemotePlaylist(id: "liked", name: "Liked Songs")], isComplete: true), kind: .liked, of: name, at: now())
                report.newPlaylists += try store.list(playlists, kind: .playlist, of: name, at: now())
            } catch let error where !(error is DatabaseError) {
                try Self.stop(on: error)
                // No answer at all is the connection, not the list: anything more would only be waited for too.
                if error is URLError { throw error }
                failure = error
            }
            do { mixes = try await service.mixes() } catch {
                try Self.stop(on: error)
                // Neither works: it's the service, and asking for each playlist would take long for nothing.
                if let failure { throw failure }
                report.troubled.append("Mixes")
            }
            var albums = Remote<RemotePlaylist>([], isComplete: false)
            do { albums = try await service.albums() } catch {
                try Self.stop(on: error)
                report.troubled.append("Albums")
            }
            try Task.checkCancellation()
            // A mix the listener has saved is listed twice: it stays a mix.
            let mixIDs = Set(mixes.items.map(\.id))
            let own = Remote(playlists.items.filter { !mixIDs.contains($0.id) }, isComplete: playlists.isComplete)
            if !playlists.isComplete { report.troubled.append("Playlists") }
            report.playlists = own.items.count + mixes.items.count
            let date = now()
            try store.keepForUndo(at: since ?? began)
            try store.list(Remote([RemotePlaylist(id: "liked", name: "Liked Songs")], isComplete: true), kind: .liked, of: name, at: date)
            report.newPlaylists += try store.list(own, kind: .playlist, of: name, at: date)
            report.newPlaylists += try store.list(mixes, kind: .mix, of: name, at: date)
            _ = try store.list(albums, kind: .album, of: name, at: date)
            let revisions = Dictionary((playlists.items + mixes.items + albums.items).compactMap { p in p.revision.map { (p.id, $0) } }, uniquingKeysWith: { a, _ in a })
            try await readSongs(of: service, named: name, revisions: revisions, all: all, mode: mode, report: &report, progress: progress)
        } catch { try Self.file(error, in: &report) }
        return report
    }

    /// Reads only the playlists that were switched on (or [all] of them) and have never been read, right after the listener picked them; or [only] the
    /// one they opened.
    public func readNew(_ service: any MusicService, named name: String, all: Bool = false, only: Int64? = nil, mode: SyncMode = .refresh, progress: @Sendable (Progress) async -> Void = { _ in }) async throws -> SyncReport {
        var report = SyncReport()
        do { try await readSongs(of: service, named: name, revisions: nil, all: all, only: only, mode: mode, report: &report, progress: progress) } catch { try Self.file(error, in: &report) }
        return report
    }

    /// Asks the library again after each playlist, so one switched on meanwhile is read too. No [revisions]: only those never read.
    private func readSongs(of service: any MusicService, named name: String, revisions: [String: String]?, all: Bool, only: Int64? = nil, mode: SyncMode, report: inout SyncReport,
                           progress: @Sendable (Progress) async -> Void) async throws {
        var done = Set<Int64>(), albums = 0
        while true {
            let left = try store.playlists().filter { $0.service == name && (only == nil ? $0.isOn || all : $0.id == only) && !done.contains($0.id) && (revisions != nil || $0.syncedAt == nil) }
            // Albums come last. A listener may have saved thousands: so many a sync, and the next one goes on (Android's MAX_READS_PER_SYNC).
            guard let playlist = left.first(where: { $0.kind != .album }) ?? left.first(where: { $0.isOn }) ?? left.first, playlist.kind != .album || playlist.isOn || albums < Self.albumsPerSync else { return }
            await progress(.reading(name: playlist.name, done: done.count, total: done.count + left.count))
            try Task.checkCancellation()
            done.insert(playlist.id)
            // Unchanged since it was last read whole.
            if let revision = revisions?[playlist.ref], try store.revision(of: playlist.id) == revision { continue }
            if playlist.kind == .album {
                albums += 1
                // Not all at once: Spotify tells whoever asks too fast to slow down.
                if albums > 1 { try await Task.sleep(nanoseconds: 250_000_000) }
            }
            do {
                let place = try store.place(in: playlist.id, at: now()), keep: KeepPlace = { await self.keep($0, in: playlist.id) }
                var read = playlist.kind == .liked ? try await service.likedSongs(from: place, keep: keep)
                    : try await service.tracks(of: playlist.ref, from: place, keep: keep)
                try Task.checkCancellation()
                // Liked Songs in an order that holds still from one sync to the next.
                if playlist.kind == .liked { read.items = likedOrder(read.items, before: try store.songs(in: playlist.id, asListed: true).map(\.song.id)) }
                // An album stands as it is listed: its songs don't change, but for one that is saved anew.
                if playlist.kind == .album { read.revision = revisions?[playlist.ref] }
                let new = try store.fill(playlist, with: read, keeping: mode == .accumulate && playlist.kind != .album, at: now())
                if playlist.kind != .album { report.newSongs += new }
                if !read.isComplete { report.troubled.append(playlist.name) }
            } catch let error where !(error is DatabaseError) {
                try Self.stop(on: error)
                report.troubled.append(playlist.name)
            }
        }
    }

    private static let albumsPerSync = 200

    /// Without it the next read starts over: no reason to stop this one.
    private func keep(_ place: ReadPlace, in playlist: Int64) { try? store.keep(place, in: playlist, at: now()) }

    /// Throws when there is no point in asking for anything else: signed out, told to slow down, offline or stopped.
    private static func stop(on error: Error) throws {
        if Task.isCancelled { throw CancellationError() }
        if [.signedOut, .refused(429)].contains(error as? ServiceProblem) || error is CancellationError { throw error }
        if (error as? URLError)?.code == .notConnectedToInternet { throw error }
    }

    /// What ended a sync: the service's trouble goes in its report, anything else is thrown on.
    private static func file(_ error: Error, in report: inout SyncReport) throws {
        if Task.isCancelled { throw CancellationError() }
        switch error {
        case let problem as ServiceProblem: report.problem = problem
        case is URLError: report.isOffline = true
        default: throw error
        }
    }
}
