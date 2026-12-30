import Foundation

/// One person in a session: a colour and the first letters of their name stand for them (Android's personColor and initials).
public enum RoomPerson {
    /// Which of the eight colours is theirs, the same on every phone: by Java's hash of their id.
    public static func colour(_ id: String) -> Int {
        let hash = id.utf16.reduce(Int32(0)) { $0 &* 31 &+ Int32($1) }
        return ((Int(hash) % 8) + 8) % 8
    }
    /// "Maya Lopez" is ML, "Pixel5" is P.
    public static func initials(_ name: String?) -> String {
        let words = (name ?? "").split(whereSeparator: \.isWhitespace).prefix(2)
        return words.isEmpty ? "?" : words.map { $0.prefix(1).uppercased() }.joined()
    }
}

/// A guest's own songs in a private session: in Up next, or still waiting for the host's word.
public struct RoomMine: Equatable, Sendable, Identifiable {
    public let song: SharedSong
    /// Where it stands in Up next; nil while it waits.
    public let place: Int?
    public let id: String
}

/// The open decks as the screens show them (Android's DecksUi): the host and up to four listeners take turns, one song each.
public struct DecksLook: Equatable, Sendable {
    public struct Seat: Identifiable, Equatable, Sendable {
        public let id: String, name: String?
        public let isHost, isNow, isNext, isMe: Bool
        /// It has a song ready; the host always does.
        public let isReady: Bool
    }
    /// Where this phone is. [turnsAway] counts the song that plays: 0 is its own, 1 is next.
    public enum Place: Equatable, Sendable { case host, off, inLine(Int), onDecks(turnsAway: Int, isReady: Bool) }
    /// In the order of their turns, the host's first.
    public let seats: [Seat]
    public let open, waiting: Int
    public let place: Place

    init?(_ room: RoomNow) {
        guard let decks = room.decks else { return nil }
        let order = [room.host].compactMap(\.self) + decks.djs.map(\.id)
        seats = order.map { id in
            let isHost = id == room.host, isReady = isHost || decks.djs.contains { $0.id == id && $0.isReady }
            return Seat(id: id, name: room.members.first { $0.id == id }?.name ?? room.name(of: id), isHost: isHost, isNow: id == decks.now, isNext: id == decks.next, isMe: id == room.me, isReady: isReady)
        }
        (open, waiting) = (max(0, RoomDecks.seats - decks.djs.count), decks.line.count)
        if room.isHost { place = .host } else if let mine = decks.djs.first(where: { $0.id == room.me }) {
            let now = decks.now.flatMap(order.firstIndex) ?? 0, me = order.firstIndex(of: room.me) ?? 0
            place = .onDecks(turnsAway: (me - now + order.count) % order.count, isReady: mine.isReady)
        } else if let n = decks.line.firstIndex(of: room.me) { place = .inLine(n + 1) } else { place = .off }
    }

    public var isSeated: Bool { switch place { case .inLine, .onDecks: true; default: false } }
    /// What this phone has to know: "Your turn in 2 songs."
    public var standing: String? {
        switch place {
        case .host, .off: nil
        case .inLine(let n): "You're number \(n) in line for a spot."
        case .onDecks(turnsAway: 0, _): "Your song is playing. Pick your next one."
        case .onDecks(_, isReady: false): "Pick a song for your turn, or you'll be skipped."
        case .onDecks(turnsAway: 1, _): "You're up next."
        case .onDecks(let n, _): "Your turn in \(n) songs."
        }
    }
    /// "2 open spots · 1 waiting".
    public var spots: String { (open == 0 ? "No open spots" : "\(open) open spot\(open == 1 ? "" : "s")") + (waiting > 0 ? " · \(waiting) waiting" : "") }
}

/// What a guest's wide button does.
public enum RoomWay: Equatable, Sendable { case ask, requests, joinDecks, pick }

/// What the screens say of a session (Android's CrowdBand, SessionUi and SessionDjUi).
extension RoomNow {
    public static let mostAdded = 20, mostWaiting = 3

    /// The host first, then the others as they came.
    public var everyone: [RoomMember] { members.filter { $0.id == host } + others }
    /// Everyone but the host: the co-hosts first.
    public var others: [RoomMember] {
        let all = members.filter { $0.id != host }.sorted { $0.joinedAt < $1.joinedAt }
        return all.filter { isCohost($0.id) } + all.filter { !isCohost($0.id) }
    }
    public func isCohost(_ member: String) -> Bool { air?.cohosts.contains(member) == true }
    public static let mostCohosts = 3
    /// The host of a public session makes co-hosts of listeners and sends them away; nobody else does, and nobody themselves.
    public func isInHands(_ member: String) -> Bool { role == .host && member != me && member != host }
    public var hasRoomForCohost: Bool { (air?.cohosts.count ?? 0) < Self.mostCohosts }

    /// What waits for this phone's word: friends' suggestions, or a public session's requests, which its co-hosts answer too.
    public var toAnswer: [RoomWish] { isPrivate ? (isHost ? suggestions : []) : role == .host || role == .cohost ? requests : [] }
    /// "2 songs suggested", "1 request waiting".
    public var toAnswerWords: String? {
        let n = toAnswer.count
        if n == 0 { return nil }
        return isPrivate ? (n == 1 ? "1 song suggested" : "\(n) songs suggested") : n == 1 ? "1 request waiting" : "\(n) requests waiting"
    }

    /// "You, Lee and 8 more": who is there besides the host. This phone comes first.
    public var crowdWords: String {
        let floor = others
        if floor.isEmpty { return isPrivate ? "Waiting for friends to join" : "Nobody's tuned in yet" }
        let isMine = !isHost && floor.contains { $0.id == me }
        let names = floor.filter { $0.id != me }.map { $0.name?.nilIfEmpty ?? "Someone" }
        let shown = isMine ? ["You"] + names.prefix(2) : Array(names.prefix(3)), rest = floor.count - shown.count
        let list = shown.joined(separator: ", ")
        return rest > 0 ? "\(list) and \(rest) more" : list
    }

    /// "Rae's session".
    public var title: String { isHost ? "Your session" : hostName.map { "\($0)'s session" } ?? "Private session" }
    /// "3 here", or "just you".
    public var countWords: String { members.count > 1 ? "\(members.count) here" : "just you" }
    /// What the mini player says to VoiceOver.
    public var listeningWords: String {
        let names = members.filter { $0.id != me }.map { $0.name?.nilIfEmpty ?? "Someone" }
        if names.isEmpty { return "Waiting for friends to join" }
        let who = "Listening with " + (names.count <= 2 ? names.joined(separator: ", ") : "\(names[0]), \(names[1]) +\(names.count - 2)")
        return isHost && !suggestions.isEmpty ? who + ", a suggestion is waiting" : who
    }
    /// Who hosts when this phone leaves: whoever has been there longest.
    public var nextHost: String { members.filter { $0.id != me }.min { $0.joinedAt < $1.joinedAt }?.name?.nilIfEmpty ?? "Someone" }

    /// "Lee's pick", while a guest's song plays; nothing for the host's own.
    public var pick: (member: String, words: String)? {
        guard let by = song?.by, by != host else { return nil }
        return (by, by == me ? "Your pick" : name(of: by)?.nilIfEmpty.map { "\($0)'s pick" } ?? "A listener's pick")
    }

    /// This guest's songs: first what is in Up next, as it will play, then what waits.
    public var mine: [RoomMine] {
        queue.enumerated().compactMap { $1.by == me ? RoomMine(song: $1.song, place: $0, id: "q\($0)") : nil } + waiting.map { RoomMine(song: $0.song, place: nil, id: $0.id) }
    }
    private var waiting: [RoomWish] { (isPrivate ? suggestions : requests).filter { $0.from == me } }
    public var waitingCount: Int { waiting.count }
    /// The room would refuse another one.
    public var isFull: Bool { isPrivate && guestsAdd ? queue.filter { $0.by == me }.count >= Self.mostAdded : waitingCount >= Self.mostWaiting }

    /// How a guest gets a song into this room, in the words of the sheet for it.
    public struct Ask: Equatable, Sendable {
        /// "Add a song", "Add", and what the guest's own songs are called there.
        public let title, verb, own: String
        /// What becomes of the song.
        public let line: String?
        public let foot, full, none: String
        /// It goes straight in, and doesn't count as waiting.
        public let isDirect: Bool
    }
    public var ask: Ask {
        let same = "Play next and Add to queue, on any song in Stash, do the same.", nothing = "Nothing in your library matches. Search anywhere in Stash and choose Add to queue."
        guard let air else {
            return guestsAdd ? Ask(title: "Add a song", verb: "Add", own: "YOUR SONGS", line: guestSongs, foot: same, full: "You have \(Self.mostAdded) songs in Up next. You can add more when one has played.", none: nothing, isDirect: true)
                : Ask(title: "Suggest a song", verb: "Suggest", own: "YOUR SONGS", line: guestSongs, foot: "Up to \(Self.mostWaiting) waiting at a time. \(same)",
                      full: "You have \(Self.mostWaiting) waiting. You can suggest more when one is answered.", none: nothing, isDirect: false)
        }
        let host = hostName?.nilIfEmpty ?? "The host", all = "Requests play automatically."
        let line = air.isHostThere ? "\(host) is in the booth\(air.takesAll ? ". \(all)" : " and sees requests.")" : "\(host) is away. \(air.takesAll ? all : "Requests wait.")"
        return Ask(title: "Request a song", verb: "Request", own: "YOUR REQUESTS", line: line,
                   foot: "Up to \(Self.mostWaiting) waiting at a time. When \(host) plays yours, the room sees your name on it. You can also request from any song in Stash.",
                   full: "You have \(Self.mostWaiting) waiting. You can request more when one is answered.", none: nothing, isDirect: false)
    }

    public var decksLook: DecksLook? { DecksLook(self) }
    /// On the decks, or in their line.
    public func isOnDecks(_ member: String) -> Bool { decks.map { $0.djs.contains { $0.id == member } || $0.line.contains(member) } ?? false }
    /// A co-host answers requests; with the decks open one takes a turn there and asks for nothing.
    public var way: RoomWay {
        if role == .cohost { return .requests }
        return decksLook.map { $0.isSeated ? .pick : .joinDecks } ?? .ask
    }
    public var wayWords: String {
        switch way {
        case .ask: ask.title
        case .requests: "Requests"
        case .joinDecks: "Join the decks"
        case .pick: "Your pick"
        }
    }

    /// Between the song's two times: true is LIVE, for whoever is with the room; false BACK TO LIVE, for a guest who paused here. A private session's host has none.
    public func isLive(isPlaying: Bool) -> Bool? { isHost ? (air != nil && isPlaying ? true : nil) : !isPausedHere }

    /// The notice in a few words, for the bar at the top.
    public func words(_ notice: RoomNotice) -> String {
        let host = hostName ?? "The host"
        return switch notice {
        case .reconnecting: "Reconnecting…"
        case .hostPaused: "Paused"
        case .nothingPlays: "Nothing playing yet"
        case .unavailable: "This phone can't play this song"
        case .waitsForHost: "Waiting for \(host)…"
        case .lastSong: "Last song"
        case .hostAway: "\(host) is away"
        case .hostGone: "Finding a new host…"
        case .otherVersion: "Another version here"
        }
    }
    /// And in full, for the open room; nothing for a host who is away, which Up next says.
    public func longWords(_ notice: RoomNotice) -> String? {
        let host = hostName ?? "The host"
        return switch notice {
        case .reconnecting: "Reconnecting to the room. The music carries on meanwhile."
        case .hostPaused: isPrivate ? "Paused for everyone. Press play to carry on." : "Paused. Press play to go on the air."
        case .nothingPlays: isHost ? "Nothing is playing. Play a song to start the session." : "\(host) hasn't played a song yet."
        case .unavailable: song.map { "This phone can't play \($0.song.title) · \($0.song.artist). You'll hear the room again with the next song." } ?? "This phone can't play this song"
        case .waitsForHost: "This phone has the song. Waiting for \(host)'s phone to load it."
        case .lastSong: "Last song. The session ends when it finishes."
        case .hostAway: nil
        case .hostGone: "The host's phone dropped out. Someone else takes over in a moment."
        case .otherVersion: "This phone plays another version of the song, so it may be a few seconds off."
        }
    }
}

extension RoomMember {
    /// Why a friend doesn't hear the song, as their phone says it; nil while they do.
    public var trouble: String? { status == "ok" ? nil : status == "unavailable" ? "can't play this song" : "catching up" }
}

/// Where a face rises over the cover: across it from 0 to 1, so that several sent at once don't cover each other (Android's floatLane).
public func roomLane(_ id: Int) -> Double { Double((id * 67) % 210) / 210 }
