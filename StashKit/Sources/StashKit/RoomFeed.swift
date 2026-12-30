import Foundation

/// A session's reactions and phrases as they are shown.
public enum RoomFace {
    /// One frame for most. Two for a big one, which steps between them as it climbs over everyone's screen; the last is how it rests. Nil for one that this app doesn't know: nothing is shown.
    public static func frames(_ id: String) -> [String]? { all[id] ?? (Room.oldReactions.contains(id) ? [id] : nil) }
    public static func text(_ id: String) -> String? { frames(id)?.last }
    public static func isBig(_ id: String) -> Bool { (all[id]?.count ?? 0) > 1 }
    /// "/shrug"; an emoji needs none.
    public static func name(_ id: String) -> String? { id.hasPrefix("k:") ? "/" + id.dropFirst(2) : nil }
    public static func spoken(_ id: String) -> String { id.hasPrefix("k:") ? String(id.dropFirst(2)) : id }
    /// What stands on the closed room, one tap each: short ones, so that four fit.
    public static let quick = ["k:love", "k:yay", "k:cool", "k:bear"]
    /// Those that a room takes, the quick ones first.
    public static func all(for room: RoomNow) -> [String] { room.isLively ? quick + Room.faces.filter { !quick.contains($0) } : Room.oldReactions }

    private static let all: [String: [String]] = [
        "k:shrug": [#"¯\_(ツ)_/¯"#], "k:lenny": ["( ͡° ͜ʖ ͡°)"], "k:yay": [#"\(^o^)/"#],
        // The heart of the text, not the red one.
        "k:love": ["(♥\u{FE0E}‿♥\u{FE0E})"],
        "k:cool": ["(⌐■_■)"], "k:look": ["ಠ_ಠ"], "k:wow": ["(⊙_⊙)"], "k:cry": ["(╥﹏╥)"], "k:wave": ["( ﾟ◡ﾟ)/"], "k:notes": ["♪♫♪"], "k:heart": ["<3"], "k:bear": ["ʕ•ᴥ•ʔ"],
        "k:tableflip": ["(°□°) ┬─┬", "(╯°□°)╯︵ ┻━┻"], "k:unflip": ["┻━┻ ( º _ º)", "┬─┬ノ( º _ ºノ)"], "k:dance": ["┏(･o･)┛♪", "♪┗(･o･)┓"],
        "k:rockon": [#"\m/ (>_<) \m/"#, #"\m/ (^o^) \m/"#], "k:sparkle": ["(ﾉ◕ヮ◕)ﾉ", "(ﾉ◕ヮ◕)ﾉ*:･ﾟ✧"],
    ]

    public static func phrase(_ id: String) -> String? {
        switch id {
        case "hi": "Hi all"
        case "who": "Who is this?"
        case "tune": "Tune!"
        case "again": "Run it back!"
        case "louder": "Turn it up"
        case "more": "More like this"
        case "chills": "Chills"
        case "thanks": "Thanks for the set"
        case "morning": "Good morning"
        case "night": "Good night"
        default: nil
        }
    }
}

/// The last few things that happened in a room, the newest last (Android's Feed). Nothing of it is kept.
public struct RoomFeed: Equatable, Sendable {
    public enum Event: Equatable, Sendable {
        case joined, back
        case said(String), reacted(String)
        case did(RoomDeed)
        case favorite(String), offDecks, lastSong
    }
    public struct Line: Identifiable, Equatable, Sendable {
        public let id: Int
        public let event: Event
        /// Whom it is about; nil for the room's own lines.
        public let member: String?
        public let name: String?
        /// Of the same, one after the other.
        public internal(set) var count = 1
        public internal(set) var at: Double

        /// Said by several, so nobody's in particular.
        public var isEveryones: Bool { if case .said = event { count > 1 } else { false } }

        /// In Android's words. [me]: this phone's own member.
        public func words(me: String?) -> String {
            let who = name ?? "Someone", isMine = member != nil && member == me
            switch event {
            case .joined: return "\(who) tuned in"
            case .back: return "\(who) is back"
            case .said(let id): return isEveryones ? "\(RoomFace.phrase(id) ?? "") ×\(count)" : "\(who) · \(RoomFace.phrase(id) ?? "")"
            case .reacted(let id): return "\(who)  \(RoomFace.text(id) ?? "")" + (count > 1 ? " ×\(count)" : "")
            case .favorite(let title): return "\(title) is a crowd favourite"
            case .offDecks: return "\(who) is off the decks"
            case .lastSong: return "Last song"
            case .did(let deed):
                switch deed.kind {
                case .joined: return "\(who) joined"
                case .left: return "\(who) left"
                case .skipped: return "\(who) skipped"
                case .wentBack: return "\(who) went back"
                case .paused: return "\(who) paused"
                case .resumed: return "\(who) resumed"
                case .hosts: return isMine ? "You're hosting now" : "\(who) is hosting now"
                case .added: return deed.count == 1 ? "\(who) added \(deed.song ?? "a song")" : "\(who) added \(deed.count) songs"
                case .cantPlay: return "Skipped \(deed.song ?? "a song"): \(isMine ? "you" : who) can't play it"
                }
            }
        }
    }
    public private(set) var lines: [Line] = []
    private var last = 0
    /// How many the open room shows, how long the same counts as one, and how long the closed room shows the newest.
    static let shown = 5, folds = 10.0, fresh = 60.0
    public init() {}

    /// The same phrase again joins its line, whoever said it; the same face only from the same person.
    public mutating func add(_ event: Event, of member: String? = nil, name: String? = nil, at now: Double) {
        switch event {
        case .said(let id) where RoomFace.phrase(id) == nil: return
        case .reacted(let id) where RoomFace.text(id) == nil: return
        default: break
        }
        let same = lines.lastIndex { line in
            guard now - line.at < Self.folds, line.event == event else { return false }
            return switch event {
            case .said: true
            case .reacted: member != nil && line.member == member
            default: false
            }
        }
        if let same {
            // The newest thing in the room again.
            var line = lines.remove(at: same)
            (line.count, line.at) = (line.count + 1, now)
            return lines.append(line)
        }
        last += 1
        lines = (lines + [Line(id: last, event: event, member: member, name: name, at: now)]).suffix(Self.shown)
    }
    /// What the closed room says: the newest line, for a minute.
    public func newest(at now: Double) -> Line? { lines.last.flatMap { now - $0.at < Self.fresh ? $0 : nil } }
}

/// Everything that people did in a session, the newest first (Android's ActivityLog).
public struct RoomLog: Equatable, Sendable {
    public enum Kind: Equatable, Sendable { case face(String), phrase(String), joined, asked(String) }
    public struct Line: Identifiable, Equatable, Sendable {
        public let id: Int, kind: Kind, member: String, name: String?, at: Double
        /// "reacted ʕ•ᴥ•ʔ".
        public func words(isPrivate: Bool) -> (verb: String, what: String?) {
            switch kind {
            case .face(let id): ("reacted", RoomFace.text(id))
            case .phrase(let id): ("said", RoomFace.phrase(id).map { "“\($0)”" })
            case .joined: (isPrivate ? "joined" : "tuned in", nil)
            case .asked(let song): ("asked for", song)
            }
        }
    }
    public private(set) var lines: [Line] = []
    static let most = 500, energy = 60.0
    public init() {}
    public mutating func add(_ kind: Kind, of member: String, name: String?, at now: Double) {
        if case .face(let id) = kind, RoomFace.text(id) == nil { return }
        if case .phrase(let id) = kind, RoomFace.phrase(id) == nil { return }
        lines = Array(([Line(id: (lines.first?.id ?? 0) + 1, kind: kind, member: member, name: name, at: at(now))] + lines).prefix(Self.most))
    }
    private func at(_ now: Double) -> Double { max(now, lines.first?.at ?? now) }
    /// How many faces and phrases the others sent within a minute.
    public func energy(at now: Double, without me: String?) -> Int {
        lines.prefix { now - $0.at < Self.energy }.filter { line in
            if line.member == me { return false }
            return switch line.kind { case .face, .phrase: true; default: false }
        }.count
    }
}

/// What a listener should know of the room now (Android's SessionNotice).
public enum RoomNotice: Equatable, Sendable {
    case reconnecting, hostPaused, nothingPlays, unavailable, waitsForHost, lastSong, hostAway, hostGone, otherVersion
    /// This phone doesn't hear the room.
    public var isOffAir: Bool { switch self { case .reconnecting, .hostPaused, .nothingPlays, .unavailable, .waitsForHost: true; default: false } }
}

extension RoomNow {
    /// Friends with an invite: no station, nobody in Community.
    public var isPrivate: Bool { air == nil }

    /// First what keeps this phone from hearing the room, then what is about to change, then what is only good to know.
    public func notice(isPlaying: Bool) -> RoomNotice? {
        if isReconnecting { return .reconnecting }
        if isHost, !isPlaying { return .hostPaused }
        if song == nil { return .nothingPlays }
        if isUnavailable { return .unavailable }
        if waitsForHost { return .waitsForHost }
        if air?.isLastSong == true { return .lastSong }
        if !isHost, air?.isHostThere == false { return .hostAway }
        if isPrivate, !members.contains(where: { $0.id == host }) { return .hostGone }
        // The host's own sets the time: theirs is never the one that is off.
        if isPrivate, !isHost, isOtherVersion { return .otherVersion }
        return nil
    }

    /// What a guest is told of adding songs.
    public var guestSongs: String? {
        guard isPrivate, !isHost else { return nil }
        let host = hostName ?? "The host"
        if isHostOutdated { return "\(host)'s Stash needs an update to let you add songs." }
        return guestsAdd ? "Your songs go straight in." : "\(host) approves each song first."
    }
}

extension StashLinks {
    /// "R2YH-WS55".
    public static func words(code: String) -> String { code.count == 8 ? "\(code.prefix(4))-\(code.suffix(4))" : code }

    /// The code of a session, from the code as people write it or from a whole invite.
    public static func roomCode(_ typed: String) -> String? {
        var text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        if let found = text.firstMatch("(?i)(?:https?://)?(?:\(host)|\(oldHost))/l/([A-Za-z0-9-]+)".replacingOccurrences(of: ".", with: "\\.")) { text = found }
        let code = text.uppercased().filter { !$0.isWhitespace && $0 != "-" && $0 != "–" }
        // Without what is easily mistaken: no 0 and O, no 1 and I.
        return code.range(of: "^[A-HJ-NP-Z2-9]{8}$", options: .regularExpression) == nil ? nil : code
    }

    /// The station that a pasted link leads to.
    public static func stationID(_ typed: String) -> String? {
        let link = "(?i)(?:https?://)?(?:\(host)|\(oldHost))/s/([A-Za-z0-9]+)".replacingOccurrences(of: ".", with: "\\.")
        return typed.firstMatch(link).flatMap { isID($0) ? $0 : nil }
    }
}
