import Foundation

/// A playlist as a service lists it.
public struct RemotePlaylist: Equatable, Sendable {
    public var id, name: String
    public var artURL: String?
    /// Songs and everything else in it, as the service counts them.
    public var count: Int
    /// Changes whenever the playlist does; nil when the service doesn't say.
    public var revision: String?
    /// Made by the service for this listener: a Daily Mix, Discover Weekly…
    public var isMix: Bool

    public init(id: String, name: String, artURL: String? = nil, count: Int = 0, revision: String? = nil, isMix: Bool = false) {
        self.id = id; self.name = name; self.artURL = artURL; self.count = count; self.revision = revision; self.isMix = isMix
    }
}

/// A song as a service lists it.
public struct RemoteTrack: Codable, Equatable, Sendable {
    /// The service's id for it.
    public var id, title: String
    public var artists: [String]
    public var album: String
    public var artURL: String?
    public var durationMs: Int
    public var explicit: Bool?
    /// When it was liked; nil outside Liked Songs.
    public var addedAt: Date?

    public init(id: String, title: String, artists: [String], album: String = "", artURL: String? = nil, durationMs: Int = 0, explicit: Bool? = nil, addedAt: Date? = nil) {
        self.id = id; self.title = title; self.artists = artists; self.album = album; self.artURL = artURL
        self.durationMs = durationMs; self.explicit = explicit; self.addedAt = addedAt
    }
}

/// What a read brought. Incomplete means part of it is missing: what isn't in [items] may still exist, so nothing may be
/// removed because of it.
public struct Remote<Item: Equatable & Sendable>: Equatable, Sendable {
    public var items: [Item]
    public var isComplete: Bool
    public var revision: String?
    public init(_ items: [Item], isComplete: Bool, revision: String? = nil) { self.items = items; self.isComplete = isComplete; self.revision = revision }
}

/// Reading a Spotify library, as Android's SpotifyApiClient does. Each read throws when nothing could be read at all.
extension SpotifyClient {
    /// Every playlist in the library, the ones filed in folders included.
    public func playlists() async throws -> Remote<RemotePlaylist> {
        var found: [RemotePlaylist] = [], known = Set<String>(), complete = true
        var folders: [String?] = [nil], seen = Set<String>()
        while !folders.isEmpty {
            let folder = folders.removeFirst()
            let read = try await walk(size: 50, firstMustWork: folder == nil) { offset, size in
                var v: [String: Any] = ["filters": ["Playlists"], "order": NSNull(), "textFilter": "", "features": ["LIKED_SONGS", "YOUR_EPISODES"],
                                        "limit": size, "offset": offset]
                if let folder { v["folderUri"] = folder }
                return Self.libraryPage(try await self.query(.libraryV3, variables: Self.variables(v)))
            }
            complete = complete && read.isComplete
            for row in read.items {
                switch row {
                case .folder(let uri): if seen.insert(uri).inserted { folders.append(uri) }
                case .playlist(let p): if known.insert(p.id).inserted { found.append(p) }
                }
            }
        }
        return Remote(found, isComplete: complete)
    }

    /// A playlist's songs. Local files, podcasts and audiobooks are left out: Stash can't play them. So is what Spotify sends in
    /// place of a song it no longer has.
    public func tracks(of playlist: String) async throws -> Remote<RemoteTrack> { try await tracks(of: playlist, from: nil) { _ in } }

    public func tracks(of playlist: String, from place: ReadPlace?, keep: KeepPlace) async throws -> Remote<RemoteTrack> {
        if playlist.hasPrefix(Self.albumRef) { return try await tracks(ofAlbum: String(playlist.dropFirst(Self.albumRef.count))) }
        let read = try await walk(size: 100, from: place, keep: keep) { offset, size in
            let v: [String: Any] = ["uri": "spotify:playlist:\(playlist)", "offset": offset, "limit": size, "enableWatchFeedEntrypoint": false]
            return Self.playlistPage(try await self.query(.fetchPlaylist, variables: Self.variables(v)), isFirst: offset == 0)
        }
        // No songs is only an answer when Spotify's own count says so.
        if read.items.isEmpty, !read.isComplete { throw ServiceProblem.unreadable }
        return read
    }

    /// Liked Songs, in Spotify's order: see `likedOrder` for the one to keep.
    public func likedSongs() async throws -> Remote<RemoteTrack> { try await likedSongs(from: nil) { _ in } }

    public func likedSongs(from place: ReadPlace?, keep: KeepPlace) async throws -> Remote<RemoteTrack> {
        try await walk(size: 50, from: place, keep: keep) { offset, size in
            Self.likedPage(try await self.query(.fetchLibraryTracks, variables: Self.variables(["offset": offset, "limit": size])))
        }
    }

    /// The playlists Spotify makes for this listener: what the home page shows, and the ones it often leaves out, searched for
    /// by name. Incomplete when any of that couldn't be read.
    public func mixes() async throws -> Remote<RemotePlaylist> {
        var found: [RemotePlaylist] = [], known = Set<String>(), complete = true
        var problem: Error?
        func read(_ operation: Operation, _ v: [String: Any], _ parse: (JSON) -> [RemotePlaylist]?) async throws {
            do {
                guard let mixes = parse(try await query(operation, variables: Self.variables(v))) else { throw ServiceProblem.unreadable }
                for m in mixes where known.insert(m.id).inserted { found.append(m) }
            } catch { try Self.giveUp(on: error); complete = false; problem = error }
        }
        try await read(.home, ["homeEndUserIntegration": "INTEGRATION_WEB_PLAYER", "timeZone": TimeZone.current.identifier, "sp_t": device ?? "",
                               "facet": NSNull(), "sectionItemsLimit": 40, "includeEpisodeContentRatingsV2": false], Self.homeMixes)
        for term in ["Your Top Songs", "Your All-Time Top Songs", "Discover Weekly", "Release Radar", "Daily Mix"] {
            try await read(.searchDesktop, ["searchTerm": term, "offset": 0, "limit": 20, "numberOfTopResults": 5,
                                            "includeAudiobooks": false, "includePreReleases": false], Self.searchedMixes)
        }
        if found.isEmpty, let problem { throw problem }
        return Remote(found, isComplete: complete)
    }

    // MARK: Walking pages

    struct Page<Item> {
        var items: [Item]
        /// What Spotify sent, before anything was left out: pages are counted by this, or one podcast would end the walk early.
        var raw: Int
        var total: Int?
        var revision: String?
        /// Holds something that should have been readable and wasn't.
        var isDamaged = false
        /// Holds something Spotify didn't give this time.
        var isUnsure = false
    }

    /// Reads a list of songs, from [place] where an earlier read of it was cut off. When the list has changed since, from its start.
    private func walk(size: Int, from place: ReadPlace?, keep: KeepPlace, _ page: (Int, Int) async throws -> Page<RemoteTrack>?) async throws -> Remote<RemoteTrack> {
        var now = place ?? ReadPlace(next: "0")
        if let offset = Int(now.next), offset > 0 {
            let next = try? await page(offset, size)
            if Task.isCancelled { throw CancellationError() }
            if next == nil || next?.total != now.total || next?.revision != now.revision { now = ReadPlace(next: "0") }
        }
        while let offset = Int(now.next) {
            do {
                guard let p = try await page(offset, size) else { throw ServiceProblem.unreadable }
                if offset == 0 { (now.total, now.revision) = (p.total, p.revision) }
                now.songs += p.items
                now.raw += p.raw
                now.next = String(offset + size)
                if p.isDamaged { now.isWhole = false }
                if p.isUnsure { now.isUnsure = true }
                if p.raw < size { break }
                // Now and then too: an app that is closed on the screen is never told.
                if offset / size % 10 == 9 { await keep(now) }
                try Task.checkCancellation()
            } catch {
                if offset > 0, Task.isCancelled { await keep(now) }
                try Self.giveUp(on: error)
                if offset == 0 { throw error }
                now.isWhole = false
                break
            }
        }
        return Self.judged(Remote(now.songs, isComplete: now.isWhole, revision: now.revision), raw: now.raw, total: now.total, isUnsure: now.isUnsure)
    }

    /// Reads pages until one isn't full. When the first fails there is nothing to return, so it throws; a later one leaves the
    /// result incomplete.
    func walk<Item>(size: Int, firstMustWork: Bool = true, _ page: (Int, Int) async throws -> Page<Item>?) async throws -> Remote<Item> {
        var result = Remote<Item>([], isComplete: true), offset = 0, raw = 0, total: Int?, isUnsure = false
        while true {
            do {
                guard let p = try await page(offset, size) else { throw ServiceProblem.unreadable }
                if offset == 0 { total = p.total; result.revision = p.revision }
                result.items += p.items
                raw += p.raw
                if p.isDamaged { result.isComplete = false }
                if p.isUnsure { isUnsure = true }
                if p.raw < size { break }
            } catch {
                try Self.giveUp(on: error)
                if offset == 0, firstMustWork { throw error }
                result.isComplete = false
                break
            }
            offset += size
        }
        return Self.judged(result, raw: raw, total: total, isUnsure: isUnsure)
    }

    /// [result] as far as Spotify's own count of the list ([total]) bears it out.
    private static func judged<Item>(_ result: Remote<Item>, raw: Int, total: Int?, isUnsure: Bool) -> Remote<Item> {
        var result = result
        if let total { if raw < total { result.isComplete = false } } else if raw == 0 { result.isComplete = false }
        // What Spotify didn't give may be a song again next time: no revision, so the list is read again then. And it is no proof
        // that a list is empty.
        if isUnsure {
            result.revision = nil
            if result.items.isEmpty { result.isComplete = false }
        }
        return result
    }

    /// A dead sign-in and a stopped sync end everything; any other failure costs only its own part.
    private static func giveUp(on error: Error) throws {
        if error as? ServiceProblem == .signedOut || error is CancellationError || Task.isCancelled { throw error }
    }

    static func variables(_ v: [String: Any]) -> String {
        String(decoding: (try? JSONSerialization.data(withJSONObject: v, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data("{}".utf8), as: UTF8.self)
    }

    // MARK: Reading answers

    enum LibraryRow: Equatable, Sendable { case playlist(RemotePlaylist), folder(String) }

    static func hasErrors(_ json: JSON) -> Bool {
        switch json["errors"] {
        case nil, .null?, .array([])?: false
        default: true
        }
    }

    static func libraryPage(_ json: JSON) -> Page<LibraryRow>? {
        let list = json["data"]?["me"]?["libraryV3"]
        guard let items = list?["items"]?.array else { return nil }
        var page = Page<LibraryRow>(items: [], raw: items.count, total: list?["totalCount"]?.number.map { Int($0) }, isDamaged: hasErrors(json))
        // Without a count, a short page is the end.
        if page.total == nil { page.total = 0 }
        for item in items {
            guard let data = item["item"]?["data"] else { page.isDamaged = true; continue }
            let type = data["__typename"]?.text, uri = data["uri"]?.text
            if type == "Folder" || uri?.contains(":folder:") == true {
                if let uri { page.items.append(.folder(uri)) } else { page.isDamaged = true }
            } else if type == "Playlist" {
                if let p = playlist(data) { page.items.append(.playlist(p)) } else { page.isDamaged = true }
            }
        }
        return page
    }

    private static func playlist(_ data: JSON, isMix: Bool = false) -> RemotePlaylist? {
        guard let uri = data["uri"]?.text, uri.hasPrefix("spotify:playlist:") else { return nil }
        return RemotePlaylist(id: String(uri.dropFirst(17)), name: data["name"]?.text ?? "Untitled",
                              artURL: largest(data["images"]?["items"]?.array?.first?["sources"]),
                              count: Int(data["content"]?["totalCount"]?.number ?? 0), revision: data["revisionId"]?.text, isMix: isMix)
    }

    static func largest(_ sources: JSON?) -> String? {
        var best: (url: String, width: Double)?
        for s in sources?.array ?? [] {
            guard let url = s["url"]?.text else { continue }
            let width = s["width"]?.number ?? 0
            if best == nil || width > best!.width { best = (url, width) }
        }
        return best?.url
    }

    static func playlistPage(_ json: JSON, isFirst: Bool) -> Page<RemoteTrack>? {
        let playlist = json["data"]?["playlistV2"], content = playlist?["content"]
        let total = content?["totalCount"]?.number.map { Int($0) }, revision = playlist?["revisionId"]?.text
        guard let items = content?["items"]?.array else {
            // An empty playlist may come with its count and no list. Anything else without one is a failed page.
            return isFirst && total == 0 && !hasErrors(json) ? Page(items: [], raw: 0, total: 0, revision: revision) : nil
        }
        if items.isEmpty, hasErrors(json) { return nil }
        var page = Page<RemoteTrack>(items: [], raw: items.count, total: total, revision: revision)
        for item in items {
            let entry = item == .null ? item : item["itemV2"], data = entry?["data"], uri = data?["uri"]?.text
            if let t = track(data, uri: uri) { page.items.append(t) } else { leaveOut(entry, uri, of: &page) }
        }
        // Items that are missing together with an error: part of the page failed.
        if page.isUnsure, hasErrors(json) { page.isDamaged = true }
        return page
    }

    static func likedPage(_ json: JSON) -> Page<RemoteTrack>? {
        let me = json["data"]?["me"]
        guard let list = me?["library"]?["tracks"] ?? me?["libraryTracks"], let items = list["items"]?.array else { return nil }
        if items.isEmpty, hasErrors(json) { return nil }
        var page = Page<RemoteTrack>(items: [], raw: items.count, total: list["totalCount"]?.number.map { Int($0) })
        let dates = AddedDates()
        for item in items {
            let entry = item == .null ? item : item["track"] ?? item["item"] ?? item["itemV2"]
            let data = entry?["data"], uri = data?["uri"]?.text ?? entry?["_uri"]?.text
            if var t = track(data, uri: uri) {
                t.addedAt = dates.read(item["addedAt"]?["isoString"] ?? item["addedAt"] ?? item["added_at"])
                page.items.append(t)
            } else { leaveOut(entry, uri, of: &page) }
        }
        if page.isUnsure, hasErrors(json) { page.isDamaged = true }
        return page
    }

    /// What Spotify's own player leaves out of a list too: what isn't a song, and what it sends for a song it no longer has.
    private static let notSongs: Set<String> = [
        "LocalTrackResponseWrapper", "EpisodeOrChapterResponseWrapper", "PodcastOrAudiobookResponseWrapper", "LocalTrack", "Episode",
        "Chapter", "Podcast", "Audiobook", "NotFound",
    ]

    /// Files an item that isn't a song Stash can read. Only one in a shape Stash doesn't know makes the page damaged.
    private static func leaveOut(_ entry: JSON?, _ uri: String?, of page: inout Page<RemoteTrack>) {
        let data = entry?["data"], type = data?["__typename"]?.text
        if let uri, uri.hasPrefix("spotify:local:") || uri.hasPrefix("spotify:episode:") { return }
        if [type, entry?["__typename"]?.text].contains(where: { $0.map(notSongs.contains) ?? false }) { return }
        // A failed look-up, a song Spotify doesn't show here and now, or nothing at all where the song should be.
        let isMissing = entry != nil && [nil, .null, .object([:])].contains(data)
        if isMissing || ["GenericError", "RestrictedContent"].contains(type) { page.isUnsure = true } else { page.isDamaged = true }
    }

    static func track(_ data: JSON?, uri: String?) -> RemoteTrack? {
        guard let data, let uri, uri.hasPrefix("spotify:track:") else { return nil }
        // A song Spotify no longer has can still come with its address: without this it would be filed as "Unknown".
        if let type = data["__typename"]?.text, type != "Track" { return nil }
        let album = data["albumOfTrack"]
        let length = data["trackDuration"]?["totalMilliseconds"]?.number ?? data["duration"]?["totalMilliseconds"]?.number
        return RemoteTrack(id: String(uri.dropFirst(14)), title: data["name"]?.text ?? "Unknown",
                           artists: (data["artists"]?["items"]?.array ?? []).compactMap { $0["profile"]?["name"]?.text },
                           album: album?["name"]?.text ?? "", artURL: largest(album?["coverArt"]?["sources"]),
                           durationMs: Int(length ?? 0), explicit: data["contentRating"]?["label"]?.text.map { $0 == "EXPLICIT" })
    }

    // MARK: Mixes

    /// Playlists Spotify curates for everyone carry this; the ones it makes for one listener don't.
    private static let editorial = "37i9dQZF1D"
    private static let named: Set<String> = ["discover weekly", "release radar", "on repeat", "repeat rewind", "time capsule", "daylist"]

    private static func hasMixName(_ name: String) -> Bool {
        named.contains(name.lowercased()) || name.range(of: "^Daily Mix [0-9]+$", options: .regularExpression) != nil
    }

    static func homeMixes(_ json: JSON) -> [RemotePlaylist]? {
        guard let sections = json["data"]?["home"]?["sectionContainer"]?["sections"]?["items"]?.array else { return nil }
        let cards = sections.flatMap { $0["sectionItems"]?["items"]?.array ?? [] }
        return cards.compactMap { card in
            guard let data = card["content"]?["data"], data["__typename"]?.text == "Playlist", let p = playlist(data, isMix: true) else { return nil }
            let owner = data["ownerV2"]?["data"]
            // No owner: it may be someone's own playlist, so it isn't called a mix.
            guard let by = owner?["username"]?.text ?? owner?["id"]?.text ?? owner?["uri"]?.text else { return nil }
            if hasMixName(p.name) { return p }
            return !p.id.hasPrefix(editorial) && (by == "spotify" || by == "spotify:user:spotify") ? p : nil
        }
    }

    /// The listener's own mixes among a search's results: strangers' copies and curated lists have the same names.
    static func searchedMixes(_ json: JSON) -> [RemotePlaylist]? {
        guard let search = json["data"]?["search"] else { return nil }
        let results = ["playlists", "topResults", "genres"].flatMap { search[$0]?["items"]?.array ?? [] }
        return results.compactMap { result in
            guard let p = playlist(result["data"] ?? result, isMix: true), p.id.hasPrefix("37i9dQ"), !p.id.hasPrefix(editorial) else { return nil }
            return hasMixName(p.name) || p.name.lowercased().hasPrefix("your") ? p : nil
        }
    }
}

/// The dates Spotify gives liked songs: ISO 8601, with or without fractions, or a number of seconds or milliseconds.
struct AddedDates {
    private let plain = ISO8601DateFormatter(), precise = ISO8601DateFormatter()
    init() { precise.formatOptions = [.withInternetDateTime, .withFractionalSeconds] }

    func read(_ value: JSON?) -> Date? {
        if let n = value?.number ?? value?.text.flatMap(Double.init) { return Date(timeIntervalSince1970: n >= 1e11 ? n / 1000 : n) }
        return value?.text.flatMap { plain.date(from: $0) ?? precise.date(from: $0) }
    }
}

/// Liked Songs newest first. Where dates can't decide, songs keep the order they had ([before], ids from the top), with new ones
/// above them: Spotify's own order changes from one read to the next.
public func likedOrder(_ songs: [RemoteTrack], before: [String] = []) -> [RemoteTrack] {
    let places = Dictionary(before.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
    if places.isEmpty, songs.allSatisfy({ $0.addedAt == nil }) { return songs }
    func comesFirst(_ a: (offset: Int, element: RemoteTrack), _ b: (offset: Int, element: RemoteTrack)) -> Bool {
        let (da, db) = (a.element.addedAt ?? .distantPast, b.element.addedAt ?? .distantPast)
        if da != db { return da > db }
        let (pa, pb) = (places[a.element.id] ?? -1, places[b.element.id] ?? -1)
        return pa != pb ? pa < pb : a.offset < b.offset
    }
    return songs.enumerated().sorted(by: comesFirst).map(\.element)
}
