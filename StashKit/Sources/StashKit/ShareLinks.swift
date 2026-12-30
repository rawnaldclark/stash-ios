import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A song as Share sends it on: its names, and what the services call it (Android's SharedTrack).
public struct SharedSong: Equatable, Sendable {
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

    /// What the site is asked with.
    var body: Data {
        var fields: [String: Any] = ["t": title, "a": artist]
        fields["al"] = album
        fields["d"] = durationMs
        fields["sp"] = spotify
        fields["yt"] = youTube
        fields["art"] = cover
        return (try? JSONSerialization.data(withJSONObject: fields, options: .sortedKeys)) ?? Data()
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
        guard let id, id.count == 8, id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return song.longLink }
        return "\(Self.site)/t/\(id)"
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
