import Foundation

/// A setting that can be looked for: its name as its page shows it, and the other words people have for it (Android's SettingsSearch.kt).
public struct FoundSetting: Identifiable, Equatable, Sendable {
    public enum Page: String, CaseIterable, Sendable {
        case playback, audio, accounts, storage, appearance, about
        public var name: String {
            switch self {
            case .playback: "Playback"
            case .audio: "Audio & Quality"
            case .accounts: "Accounts & Sync"
            case .storage: "Library & Storage"
            case .appearance: "Appearance"
            case .about: "About & Help"
            }
        }
    }
    public let title: String
    public let page: Page
    let others: [String]
    public var id: String { page.rawValue + "/" + title }

    init(_ title: String, _ page: Page, _ others: String...) { (self.title, self.page, self.others) = (title, page, others) }

    /// Every word of [query] starts a word of the setting's name, of its other words or of its page's name. Those found by their name come first, then the order of the screens.
    public static func search(_ query: String, on pages: Set<Page> = Set(Page.allCases)) -> [FoundSetting] {
        let asked = plain(query), parts = asked.split(separator: " ").map(String.init)
        guard !parts.isEmpty else { return [] }
        func has(_ words: [String]) -> Bool { parts.allSatisfy { part in words.contains { $0.hasPrefix(part) } } }
        var found: [[FoundSetting]] = [[], [], []]
        for setting in all where pages.contains(setting.page) {
            let name = words(setting.title)
            guard has(name + setting.others.flatMap(words) + words(setting.page.name)) else { continue }
            found[plain(setting.title).hasPrefix(asked) ? 0 : has(name) ? 1 : 2].append(setting)
        }
        return found.flatMap { $0 }
    }

    private static func plain(_ text: String) -> String {
        String(text.lowercased().map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : " " }).split(separator: " ").joined(separator: " ")
    }
    /// Neighbours are a word together too: "wifi" finds Wi-Fi, and "lastfm" Last.fm.
    private static func words(_ text: String) -> [String] {
        let parts = plain(text).split(separator: " ").map(String.init)
        return parts + zip(parts, parts.dropFirst()).map { $0 + $1 }
    }

    /// As the screens have them. A new setting belongs here too.
    static let all: [FoundSetting] = [
        .init("Online or offline", .playback, "stream only", "download mode", "mode"),
        .init("Stream on cellular", .playback, "mobile data", "5g", "lte"),
        .init("Autoplay radio", .playback, "endless", "keep playing", "continue"),
        .init("Start radio right away", .playback, "one tap", "skip", "radio sheet", "quick", "instant"),
        .init("Radio reach", .playback, "depth", "close", "mixed", "far out", "deep cuts", "discovery"),
        .init("Crossfade", .playback, "fade", "gapless", "transition"),
        .init("Resume when headphones reconnect", .playback, "bluetooth", "earbuds", "airpods", "unplug", "auto play", "dac"),
        .init("Lossless", .audio, "flac", "hifi", "hi res", "quality", "youtube", "lossy"),
        .init("Streaming on Wi-Fi", .audio, "quality", "bitrate"),
        .init("Streaming on cellular", .audio, "quality", "mobile data"),
        .init("Data saver", .audio, "save data", "mobile data", "low quality", "cellular"),
        .init("Prefer Tidal AAC while streaming", .audio, "small"),
        .init("Download quality", .audio, "format", "flac", "aac"),
        .init("FLAC quality", .audio, "max", "hi res", "cd", "24 bit", "96", "48", "44.1", "khz", "sample rate", "dac"),
        .init("Tidal AAC when no FLAC", .audio, "fallback"),
        .init("Lossy fallback", .audio, "youtube"),
        .init("Loudness normalization", .audio, "normalisation", "volume", "replaygain", "level", "loud", "quiet"),
        .init("Even out streamed songs", .audio, "loudness", "normalization", "normalisation", "volume", "replaygain", "level", "stream", "streaming"),
        .init("Tuning", .audio, "432", "440", "444", "528", "pitch", "concert pitch", "a4", "hz", "hertz", "frequency", "baroque", "retune"),
        .init("Equalizer", .audio, "eq", "sound", "bass", "treble", "look", "preset", "curve", "compare"),
        .init("Volume boost", .audio, "loud", "louder", "quiet", "amplify", "amplifier", "gain", "preamp", "max", "speaker"),
        .init("Spotify", .accounts, "connect", "sign in", "login"),
        .init("YouTube Music", .accounts, "google", "connect", "sign in", "login", "profile"),
        .init("Like on Spotify too", .accounts, "heart", "liked songs", "mirror", "sync your likes"),
        .init("Like on YouTube Music too", .accounts, "heart", "liked songs", "mirror", "sync your likes"),
        .init("Last.fm", .accounts, "scrobble", "love"),
        .init("ListenBrainz", .accounts, "scrobble", "musicbrainz", "weekly"),
        .init("Stash Mixes", .storage, "daily discover", "deep cuts", "first listen"),
        .init("Listening history", .storage, "plays", "stats", "recap", "pause"),
        .init("Backup & transfer", .storage, "restore", "export", "import"),
        .init("Automatic backups", .storage, "schedule", "every day", "daily", "weekly", "folder", "restore"),
        .init("Song cache limit", .storage, "clear cache", "storage", "data", "offline", "replay", "streamed songs", "space"),
        .init("Theme", .appearance, "dark mode", "light mode", "night", "system"),
        .init("Pure black (AMOLED)", .appearance, "oled", "dark"),
        .init("Album colours", .appearance, "color", "accent", "neutral", "dynamic"),
        .init("Edit Home", .appearance, "sections", "order", "made for you", "community", "moods", "decades", "your listening", "layout", "liked", "rotation"),
        .init("Open Stash on", .appearance, "start tab", "launch", "startup"),
        .init("Moods & genres in Search", .appearance, "moments", "browse", "tiles", "search tab"),
        .init("Ambient motion", .appearance, "now playing", "animation", "background", "battery", "glow"),
        .init("Title alignment", .appearance, "now playing", "center", "left", "middle"),
        .init("Cycle album art", .appearance, "now playing", "back cover", "inside", "booklet"),
        .init("Button beside the title", .appearance, "now playing", "sleep timer"),
        .init("Full art", .appearance, "zoom", "pan", "blend", "cover", "now playing"),
        .init("Check for updates", .about, "version", "new version"),
        .init("Share diagnostics", .about, "logs", "bug", "report", "problem"),
        .init("Share latest crash report", .about, "bug"),
        .init("Open-source notices", .about, "licenses", "licences", "third party", "license"),
        .init("Star Stash on GitHub", .about, "source code", "repository"),
    ]
}

extension PlayedFrom {
    /// The queue's own line: what it was played from.
    public var source: String? {
        switch kind {
        case .liked: "Liked Songs"
        case .search: "Search"
        case .alone: nil
        default: name.flatMap { $0.isEmpty ? nil : $0 }
        }
    }
}

extension PlayQueue {
    /// Where a song comes in [upNext], for Undo.
    public func place(of id: UUID) -> Int? { upNext.firstIndex { $0.id == id }.map { $0 - index - 1 } }
    /// Undo: it is back at [place] of [upNext], or at the end when the queue is shorter by now.
    public mutating func putBack(_ entry: Entry, at place: Int) {
        guard !entries.contains(where: { $0.id == entry.id }) else { return }
        guard !entries.isEmpty else { return insert(entry, at: 0) }
        insert(entry, at: min(entries.count, index + 1 + max(0, place)))
    }
}
