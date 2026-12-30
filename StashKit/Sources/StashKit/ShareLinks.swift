import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A song as Share sends it on: its names, and what the services call it (Android's SharedTrack).
public struct SharedSong: Hashable, Sendable {
    public var title, artist: String
    public var album: String?
    public var durationMs: Int?
    /// The services' ids for it, where they are known.
    public var spotify, youTube: String?
    /// Its cover, only when it is one of the services' own: an address on this phone, or anyone's server, never goes along.
    public var cover: String?

    public init(_ track: Track, ids: [String: String] = [:], cover: String? = nil) {
        func clean(_ s: String) -> String? { s.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty }
        title = clean(track.title) ?? "Unknown title"
        artist = clean(track.artist) ?? "Unknown artist"
        album = clean(track.album)
        durationMs = track.durationMs > 0 ? track.durationMs : nil
        spotify = ids["spotify"].flatMap(clean)
        youTube = ids["youtubeMusic"].flatMap(clean)
        self.cover = cover.flatMap { Self.isKnown(cover: $0) ? $0 : nil }
    }

    /// One that came with a link. Anybody can have written it: nothing longer than Stash itself sends gets in, and no address but a known one.
    init?(title: String?, artist: String?, album: String? = nil, durationMs: Double? = nil, spotify: String? = nil, youTube: String? = nil, cover: String? = nil) {
        func clean(_ s: String?, _ most: Int = Self.longest) -> String? { s.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).cut(most).nilIfEmpty } }
        guard let title = clean(title), let artist = clean(artist) else { return nil }
        (self.title, self.artist, self.album) = (title, artist, clean(album))
        self.durationMs = durationMs.flatMap { $0 >= 1 && $0 < 1e9 ? Int($0) : nil }
        self.spotify = spotify.flatMap { Self.isSpotify($0) ? $0 : nil }
        self.youTube = youTube.flatMap { YouTubeSound.isVideo($0) ? $0 : nil }
        self.cover = cover.flatMap { Self.isKnown(cover: $0) ? $0 : nil }
    }
    init?(_ answer: JSON) {
        self.init(title: answer["t"]?.text, artist: answer["a"]?.text, album: answer["al"]?.text, durationMs: answer["d"]?.number, spotify: answer["sp"]?.text, youTube: answer["yt"]?.text,
                  cover: answer["art"]?.text)
    }
    static let longest = 500
    private static func isSpotify(_ id: String) -> Bool { id.range(of: "^[A-Za-z0-9]{22}$", options: .regularExpression) != nil }

    /// The song as the library files it: by the first service that knows it, or by its names.
    var filed: (service: String, song: RemoteTrack) {
        let picture = cover ?? youTube.map { "https://i.ytimg.com/vi/\($0)/hqdefault.jpg" }
        let (service, id) = spotify.map { ("spotify", $0) } ?? youTube.map { ("youtubeMusic", $0) } ?? (Playlist.sharedService, "\(SongMatch.fold(artist))|\(SongMatch.fold(title))")
        return (service, RemoteTrack(id: id, title: title, artists: [artist], album: album ?? "", artURL: picture, durationMs: durationMs ?? 0))
    }
    /// Its picture, as far as the link says.
    public var picture: String? { filed.song.artURL }

    /// "Song info only".
    public var words: String { "\(artist) — \(title)" }
    public func words(with link: String) -> String { "\(words)\n\(link)" }

    public var spotifyLink: String? { spotify.map { "https://open.spotify.com/track/\($0)" } }
    public var youTubeLink: String? { youTube.map { "https://music.youtube.com/watch?v=\($0)" } }

    /// The link that holds the whole song and needs no server to be made.
    public var longLink: String {
        func safe(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: Self.plain) ?? "" }
        let parts = [("t", title), ("a", artist), ("al", album), ("d", durationMs.map(String.init)), ("sp", spotify), ("yt", youTube)]
        return StashLinks.site + "/t?" + parts.compactMap { name, value in value.map { "\(name)=\(safe($0))" } }.joined(separator: "&")
    }
    private static let plain = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._")

    /// As the site keeps it.
    var fields: [String: Any] {
        var fields: [String: Any] = ["t": title.cut(Self.longest), "a": artist.cut(Self.longest)]
        fields["al"] = album?.cut(Self.longest)
        fields["d"] = durationMs
        fields["sp"] = spotify
        fields["yt"] = youTube
        return fields
    }
    /// What the site is asked with.
    var body: Data { (try? JSONSerialization.data(withJSONObject: fieldsWithCover, options: .sortedKeys)) ?? Data() }
    var fieldsWithCover: [String: Any] {
        var fields = fields
        fields["art"] = cover
        return fields
    }

    /// Where the services keep their covers. Keep in step with Android's ShareConfig.
    private static let coverHosts = ["i.scdn.co", "mosaic.scdn.co", "i.ytimg.com", "lh3.googleusercontent.com", "yt3.googleusercontent.com", "yt3.ggpht.com",
                                     "lastfm.freetls.fastly.net", "lastfm-img.freetls.fastly.net", "static.qobuz.com", "c.saavncdn.com",
                                     "cdn-images.dzcdn.net", "e-cdns-images.dzcdn.net"]
    static func isKnown(cover: String) -> Bool {
        guard let url = URL(string: cover), url.scheme?.lowercased() == "https", let host = url.host?.lowercased() else { return false }
        return coverHosts.contains { host == $0 || host.hasSuffix("." + $0) }
    }
}

/// Stash's own links for songs: stashfm.app shows the song to anyone, and a phone with Stash can open it there.
public struct StashLinks: Sendable {
    static let site = "https://stashfm.app"
    /// Where links led before that, and where they still do. The same answers are there, for whoever's network doesn't know the new name.
    static let oldSite = "https://stash-share.rawnaldclark.workers.dev"
    static let host = String(site.dropFirst(8)), oldHost = String(oldSite.dropFirst(8))
    /// A private session's invite, and a station's page.
    static func room(_ code: String) -> String { "\(site)/l/\(code)" }
    static func station(_ id: String) -> String { "\(site)/s/\(id)" }
    /// How long Share waits for the short link.
    static let patience = 4.0
    private let send: Send

    public init(send: @escaping Send) { self.send = send }

    /// The short link, or, offline, refused or slow, the long one: sharing always works. The same song always gets the same link.
    public func link(for song: SharedSong) async -> String {
        guard let url = URL(string: Self.site + "/v1/tracks") else { return song.longLink }
        var request = URLRequest(url: url, timeoutInterval: Self.patience)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = song.body
        let (send, asked) = (send, request)
        let id: String? = await soon(Self.patience) {
            guard let (data, answer) = try? await send(asked), (200..<300).contains(answer.statusCode) else { return nil }
            return JSON(data)?["id"]?.text
        }
        guard let id, Self.isID(id) else { return song.longLink }
        return "\(Self.site)/t/\(id)"
    }

    /// What the site calls a mix or a song: eight letters and digits.
    static func isID(_ id: String) -> Bool { id.count == 8 && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) } }
}

extension String {
    /// The first [most] characters as the site counts them, and never half of one.
    func cut(_ most: Int) -> String {
        guard utf16.count > most else { return self }
        var short = self
        while short.utf16.count > most { short.removeLast() }
        return short
    }
}

/// [work]'s answer, or nil when it isn't in after so many [seconds]. What was still at work is cancelled.
public func soon<T: Sendable>(_ seconds: Double, _ work: @escaping @Sendable () async -> T?) async -> T? {
    await withTaskGroup(of: T?.self) { group in
        group.addTask(operation: work)
        group.addTask {
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            return nil
        }
        let first = await group.next() ?? nil
        group.cancelAll()
        return first
    }
}

extension LibraryStore {
    /// What the services call a song, by service, and its cover there: of the song itself, or of those whose file it is.
    public func ids(of track: Track) throws -> (ids: [String: String], cover: String?) {
        let rows = try db.query("SELECT service, ref, art_url FROM songs WHERE id = -?1 OR track_id = ?1 ORDER BY id", [.int(track.id)]) { ($0.text(0) ?? "", $0.text(1) ?? "", $0.text(2)) }
        return (Dictionary(rows.map { ($0.0, $0.1) }) { first, _ in first }, rows.lazy.compactMap(\.2).first)
    }
}
