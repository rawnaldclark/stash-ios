import Foundation

/// A link to music that a listener pasted, as far as the link alone says what it is (Android's MusicLinks).
public enum MusicLink: Hashable, Sendable {
    public enum Kind: String, Sendable { case playlist, album, song }
    case spotify(Kind, String), deezer(Kind, String)
    /// What the services' apps share: it shows what it is once it is followed.
    case spotifyShort(String), deezerShort(String)
    case youTubePlaylist(String), youTubeAlbum(String)
    /// `from`: the playlist it was opened from, when it is one worth adding.
    case youTubeSong(String, from: String?)
    /// Weekly Jams, or anybody's playlist.
    case listenBrainz(String)
    /// What Stash's own Share makes: a mix, and a song by the short link's id or whole in the long one.
    case stashMix(String), stashSong(String), stashNamed(SharedSong)

    /// The first music link in what was pasted: a sentence with one in it will do.
    public static func find(in text: String) -> MusicLink? { address(in: text).flatMap(MusicLink.init) }

    /// The link as it is written there.
    public static func address(in text: String) -> String? {
        let words = text.prefix(4_000).split { $0.isWhitespace || "<>\"'".contains($0) }.map(String.init)
        return words.lazy.compactMap { word -> String? in
            guard let start = word.range(of: "https?://|spotify:", options: [.regularExpression, .caseInsensitive]) else { return nil }
            var link = String(word[start.lowerBound...])
            while let last = link.last, ".,)!?;:".contains(last) { link.removeLast() }
            return link
        }
        .first { MusicLink($0) != nil }
    }

    public init?(_ address: String) {
        let address = address.trimmingCharacters(in: .whitespacesAndNewlines)
        if address.hasPrefix("spotify:") {
            let parts = address.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 3, let link = Self.spotify(parts[1], parts[2]) else { return nil }
            self = link
            return
        }
        guard let url = URLComponents(string: address), let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme), var host = url.host?.lowercased() else { return nil }
        for front in ["www.", "m."] where host.hasPrefix(front) { host.removeFirst(front.count) }
        var path = url.percentEncodedPath.split(separator: "/").map(String.init)
        func query(_ name: String) -> String? { url.queryItems?.first { $0.name == name }?.value }
        let found: MusicLink?
        switch host {
        case "open.spotify.com", "play.spotify.com":
            // "intl-de" and "embed" stand in front of the kind in some links.
            path = Array(path.drop { $0.hasPrefix("intl-") || $0 == "embed" })
            found = path.count >= 2 ? Self.spotify(path[0], path[1]) : nil
        case "spotify.link", "spotify.app.link": found = path.isEmpty ? nil : .spotifyShort("https://\(host)\(url.percentEncodedPath)")
        case "youtube.com", "music.youtube.com":
            switch path.first {
            case "playlist": found = query("list").flatMap { Self.isList($0) ? .youTubePlaylist($0) : nil }
            case "watch": found = query("v").flatMap { YouTubeSound.isVideo($0) ? .youTubeSong($0, from: Self.worthAdding(query("list"))) : nil }
            case "shorts": found = path.count > 1 && YouTubeSound.isVideo(path[1]) ? .youTubeSong(path[1], from: nil) : nil
            case "browse" where path.count > 1 && Self.isList(path[1]):
                found = path[1].hasPrefix("MPREb_") ? .youTubeAlbum(path[1]) : path[1].hasPrefix("VL") && path[1].count > 3 ? .youTubePlaylist(String(path[1].dropFirst(2))) : nil
            default: found = nil
            }
        case "youtu.be": found = path.first.flatMap { YouTubeSound.isVideo($0) ? .youTubeSong($0, from: Self.worthAdding(query("list"))) : nil }
        case "listenbrainz.org", "beta.listenbrainz.org":
            let isPlain = scheme == "https" && url.user == nil && url.port == nil
            found = isPlain && path.count == 2 && path[0] == "playlist" && UUID(uuidString: path[1]) != nil ? .listenBrainz(path[1].lowercased()) : nil
        case StashLinks.host, StashLinks.oldHost:
            guard scheme == "https" else { return nil }
            switch (path.first, path.count) {
            case ("m", 2): found = StashLinks.isID(path[1]) ? .stashMix(path[1]) : nil
            case ("t", 2): found = StashLinks.isID(path[1]) ? .stashSong(path[1]) : nil
            case ("t", 1):
                // Android writes a space as a plus.
                let said = Dictionary((url.percentEncodedQuery ?? "").split(separator: "&").compactMap { part -> (String, String)? in
                    guard let at = part.firstIndex(of: "=") else { return nil }
                    return (String(part[..<at]), part[part.index(after: at)...].replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? "")
                }, uniquingKeysWith: { a, _ in a })
                found = SharedSong(title: said["t"], artist: said["a"], album: said["al"], durationMs: said["d"].flatMap(Double.init), spotify: said["sp"], youTube: said["yt"]).map { .stashNamed($0) }
            default: found = nil
            }
        case "deezer.com":
            // A language or a country may stand in front of the kind.
            if let first = path.first, first.range(of: "^[A-Za-z]{2}(-[A-Za-z]{2})?$", options: .regularExpression) != nil { path.removeFirst() }
            guard path.count > 1, path[1].range(of: "^[1-9][0-9]{0,18}$", options: .regularExpression) != nil, let kind = Self.kind(path[0]) else { return nil }
            found = .deezer(kind, path[1])
        case "link.deezer.com": found = path.isEmpty ? nil : .deezerShort("https://\(host)\(url.percentEncodedPath)")
        default: found = nil
        }
        guard let found else { return nil }
        self = found
    }

    private static func kind(_ word: String) -> Kind? { word == "track" ? .song : word == "song" ? nil : Kind(rawValue: word) }
    private static func spotify(_ kind: String, _ id: String) -> MusicLink? {
        guard id.range(of: "^[A-Za-z0-9]{22}$", options: .regularExpression) != nil else { return nil }
        return Self.kind(kind).map { .spotify($0, id) }
    }
    private static func isList(_ id: String) -> Bool { id.range(of: "^[A-Za-z0-9_-]{2,64}$", options: .regularExpression) != nil }
    /// A playlist or an album. A radio, or the listener's own queue and likes, isn't one to offer.
    private static func worthAdding(_ list: String?) -> String? { list.flatMap { isList($0) && ($0.hasPrefix("PL") || $0.hasPrefix("OLAK5uy_")) ? $0 : nil } }
}
