import Foundation

/// What the player can do with its song (Android's NowPlayingAction): a button in its top bar, or a row of its menu. They stand there in this order. Their names are what is
/// kept, so none of them can be renamed.
public enum PlayerAction: String, CaseIterable, Identifiable, Sendable {
    case airplay, radio, lyrics, queue, session, save, share, post, album, artist, speed, sound, quality, download
    public var id: Self { self }

    /// How many fit in the bar on a small phone.
    public static let mostPins = 5
    /// AirPlay is among them: on an iPhone the way to a speaker is looked for on the screen, where Android starts with its own in the menu.
    public static let usualPins: Set<PlayerAction> = [.airplay, .radio, .queue]

    /// The pins as they were kept; the usual ones when none ever were. A name that nothing has any more is passed over.
    public static func pins(_ kept: [String]?) -> Set<PlayerAction> {
        guard let kept else { return usualPins }
        return Set(allCases.filter { kept.contains($0.rawValue) }.prefix(mostPins))
    }
    /// Pins or unpins it; nil when the bar is full.
    public func toggled(in pins: Set<PlayerAction>) -> Set<PlayerAction>? { pins.contains(self) ? pins.subtracting([self]) : pins.count < Self.mostPins ? pins.union([self]) : nil }

    /// What it is, whatever state it is in.
    public var name: String {
        switch self {
        case .airplay: "AirPlay"
        case .radio: "Radio"
        case .lyrics: "Lyrics"
        case .queue: "Queue"
        case .session: "Start a session"
        case .save: "Save to Playlist"
        case .share: "Share song"
        case .post: "Post to Community"
        case .album: "View Album"
        case .artist: "View Artist"
        case .speed: "Playback speed"
        case .sound: "Equalizer"
        case .quality: "Streaming quality"
        case .download: "Download"
        }
    }
}

/// The button beside the song's title, next to the one that likes it (Android's TitleButton).
public enum TitleButton: Hashable, Sendable {
    case sleep, nothing, action(PlayerAction)

    public static let all: [TitleButton] = [.sleep, .nothing] + [.lyrics, .queue, .radio, .speed, .save, .share, .download, .album].map { .action($0) }

    public var action: PlayerAction? { if case .action(let action) = self { action } else { nil } }
    public var name: String {
        switch self {
        case .sleep: "Sleep timer"
        case .nothing: "Nothing"
        case .action(let action): action.name
        }
    }
    /// What is kept of it.
    public var key: String {
        switch self {
        case .sleep: "sleep"
        case .nothing: "none"
        case .action(let action): action.rawValue
        }
    }
    /// The sleep timer when it never was chosen, or when nothing is called so.
    public init(_ key: String?) { self = Self.all.first { $0.key == key } ?? .sleep }
}

/// The player's top bar and its menu, for the song that is on (Android's topRowActions, fitTopRow and menuActions).
public struct PlayerBar: Equatable, Sendable {
    /// What the song and the app can do now.
    public struct Now: Equatable, Sendable {
        /// This build has a radio.
        public var hasRadio: Bool
        /// Songs stream: Stash is Online.
        public var streams: Bool
        public var hasAlbum: Bool, hasArtist: Bool
        /// The song is on this phone: a pinned Download only says so then.
        public var isHere: Bool
        /// Community is on.
        public var hasCommunity: Bool
        /// Listening together: what comes next, how fast it goes and the radio are the room's then.
        public var isInSession = false
        /// This version has sessions.
        public var hasSessions = true
        public init(hasRadio: Bool = true, streams: Bool = true, hasAlbum: Bool = true, hasArtist: Bool = true, isHere: Bool = false, hasCommunity: Bool = false) {
            (self.hasRadio, self.streams, self.hasAlbum, self.hasArtist, self.isHere, self.hasCommunity) = (hasRadio, streams, hasAlbum, hasArtist, isHere, hasCommunity)
        }

        public func allows(_ action: PlayerAction) -> Bool {
            switch action {
            case .radio: hasRadio && !isInSession
            case .queue, .speed: !isInSession
            case .session: hasSessions && !isInSession
            case .album: hasAlbum
            case .artist: hasArtist
            case .quality: streams
            case .post: hasCommunity
            default: true
            }
        }
        /// Why a button isn't there now; nil when it is.
        public func reason(_ action: PlayerAction) -> String? {
            if allows(action) { return nil }
            if isInSession, action != .post { return "Not while you listen together" }
            switch action {
            case .album: return "This song names no album"
            case .artist: return "This song names no artist"
            case .quality: return "Nothing streams in Offline"
            case .post: return "Community is turned off"
            default: return "Not available right now"
            }
        }
    }

    /// Left of the menu.
    public let buttons: [PlayerAction]
    /// The queue keeps its place at the far right.
    public let hasQueue: Bool
    /// The menu's rows: what isn't pinned, and pins that this screen has no room for.
    public let menu: [PlayerAction]
    public let noRoom: [PlayerAction]
    /// How wide each button is.
    public let slot: Double

    static let widest = 48.0, narrowest = 44.0

    /// [width]: the bar's. Besides the pins it has a button that closes the player, the menu, and [others]. Those and the queue always stay; of the others the last go into the menu
    /// first, until each button left can be tapped with ease.
    public init(_ pins: Set<PlayerAction>, _ now: Now, width: Double, others: Int = 0) {
        let shown = PlayerAction.allCases.filter { pins.contains($0) && now.allows($0) }, all = shown.filter { $0 != .queue }
        hasQueue = shown.contains(.queue)
        let fixed = 2 + others + (hasQueue ? 1 : 0), room = max(0, min(all.count, Int(width / Self.narrowest) - fixed))
        (buttons, noRoom) = (Array(all.prefix(room)), Array(all.dropFirst(room)))
        slot = min(Self.widest, max(Self.narrowest, width / Double(fixed + room)))
        let waiting = Set(noRoom)
        menu = PlayerAction.allCases.filter { now.allows($0) && (!pins.contains($0) || waiting.contains($0)) && !($0 == .download && now.isHere) }
    }

    /// What can be pinned: all of it, also what this song or Offline hides now. A radio that this build doesn't have, and Community while it is off, only while they are pinned.
    public static func choices(_ pins: Set<PlayerAction>, _ now: Now) -> [PlayerAction] { PlayerAction.allCases.filter { ($0 != .radio || now.hasRadio) && ($0 != .post || now.hasCommunity) && ($0 != .session || now.hasSessions) || pins.contains($0) } }
}
