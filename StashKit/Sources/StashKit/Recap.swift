import Foundation

/// The month or the year that a recap tells (Android's RecapPeriod). One that still runs is told "so far".
public enum RecapPeriod: Hashable, Identifiable, Sendable {
    case month(year: Int, month: Int), year(Int)
    public var id: Self { self }

    /// Days are counted from January 1, 1970 wherever the listener is, and so are these.
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }()
    static func day(_ year: Int, _ month: Int, _ day: Int) -> Day {
        calendar.date(from: DateComponents(year: year, month: month, day: day)).map { Int(($0.timeIntervalSince1970 / 86_400).rounded()) } ?? 0
    }
    static func parts(of day: Day) -> (year: Int, month: Int, day: Int) {
        let parts = calendar.dateComponents([.year, .month, .day], from: Date(timeIntervalSince1970: Double(day) * 86_400))
        return (parts.year ?? 1970, parts.month ?? 1, parts.day ?? 1)
    }
    static func month(of day: Day) -> RecapPeriod { let at = parts(of: day); return .month(year: at.year, month: at.month) }

    /// Every day of it, also those to come.
    public var allDays: ClosedRange<Day> {
        switch self {
        case .month(let year, let month): Self.day(year, month, 1)...(month == 12 ? Self.day(year + 1, 1, 1) : Self.day(year, month + 1, 1)) - 1
        case .year(let year): Self.day(year, 1, 1)...Self.day(year, 12, 31)
        }
    }
    /// Its days up to [today].
    public func days(to today: Day) -> ClosedRange<Day> { let all = allDays; return all.lowerBound...max(all.lowerBound, min(all.upperBound, today)) }
    public func isOn(_ today: Day) -> Bool { allDays.contains(today) }

    /// "October" or "2026".
    public func name(_ locale: Locale = .current) -> String {
        guard case .month = self else { return longName(locale) }
        return words("LLLL", locale)
    }
    /// "October 2026" or "2026": under a picture that is shared, and in the playlist's name.
    public func longName(_ locale: Locale = .current) -> String {
        switch self {
        case .month: words("LLLL yyyy", locale)
        case .year(let year): String(year)
        }
    }
    private func words(_ format: String, _ locale: Locale) -> String {
        let f = DateFormatter()
        (f.calendar, f.timeZone, f.locale, f.dateFormat) = (Self.calendar, Self.calendar.timeZone, locale, format)
        return f.string(from: Date(timeIntervalSince1970: Double(allDays.lowerBound) * 86_400 + 43_200))
    }

    /// Whether it is told "so far": it still runs, and isn't a year in its December.
    public func isSoFar(_ today: Day) -> Bool {
        if case .year = self, Self.parts(of: today).month == 12 { return false }
        return isOn(today)
    }
    /// "Your October", "Your October so far", "Your 2026".
    public func title(_ today: Day, _ locale: Locale = .current) -> String { "Your \(name(locale))" + (isSoFar(today) ? " so far" : "") }
    /// What the top songs are saved as: "Your October 2026".
    public func playlistName(_ locale: Locale = .current) -> String { "Your \(longName(locale))" }
    /// On its tile under Your listening: this year's months go without the year.
    public func tileName(_ today: Day, _ locale: Locale = .current) -> String {
        if case .month(let year, _) = self, year == Self.parts(of: today).year { return name(locale) }
        return longName(locale)
    }
}

/// Which recaps there are (Android's RecapAvailability), and what else their screens go by.
public enum Recaps {
    /// Fewer plays make a thin story.
    public static let least = 20

    /// The year from December 1 to January 15: the one that is ending, or has just ended.
    static func shownYear(_ today: Day) -> Int? {
        let at = RecapPeriod.parts(of: today)
        return at.month == 12 ? at.year : at.month == 1 && at.day <= 15 ? at.year - 1 : nil
    }
    /// In a month's first week the one before it, then this one.
    private static func months(_ today: Day) -> [RecapPeriod] {
        let at = RecapPeriod.parts(of: today), now = RecapPeriod.month(of: today)
        return at.day > 7 ? [now] : [.month(of: today - at.day), now]
    }
    /// What Home's card tells, the best first.
    public static func onHome(_ today: Day) -> [RecapPeriod] { (shownYear(today).map { [.year($0)] } ?? []) + months(today) }
    /// What the card in Your listening tells: for the longest spans the year.
    public static func onPage(_ today: Day, _ span: Span) -> [RecapPeriod] {
        span == .year || span == .all ? [.year(shownYear(today) ?? RecapPeriod.parts(of: today).year)] : months(today)
    }

    /// One of the recaps there have been.
    public struct Past: Identifiable, Equatable, Sendable {
        public let period: RecapPeriod
        public let plays: Int
        public var id: RecapPeriod { period }
        /// "so far · 82 plays", and from Last.fm "1,204 scrobbles".
        public func line(_ today: Day, from source: RecapSource = .stash) -> String {
            (period.isOn(today) ? "so far · " : "") + (source == .stash || plays == 1 ? HeardWords.count(plays, source == .stash ? "play" : "scrobble") : "\(HeardWords.grouped(plays)) scrobbles")
        }
    }
    /// Every month with enough plays, this one too, the latest first; then the years that are over.
    public static func past(_ all: [DayCount], today: Day) -> [Past] {
        var months: [Int: Int] = [:], years: [Int: Int] = [:]
        for one in all {
            let at = RecapPeriod.parts(of: one.day)
            months[at.year * 12 + at.month - 1, default: 0] += one.plays
            years[at.year, default: 0] += one.plays
        }
        func enough(_ found: [Int: Int]) -> [(Int, Int)] { found.filter { $0.value >= least }.sorted { $0.key > $1.key }.map { ($0.key, $0.value) } }
        return enough(months).map { Past(period: .month(year: $0 / 12, month: $0 % 12 + 1), plays: $1) }
            + enough(years).filter { $0.0 < RecapPeriod.parts(of: today).year }.map { Past(period: .year($0), plays: $1) }
    }

    /// A title as the cards show it, without "(2004 Remaster)", which says nothing about the song. "Live" and the like stay.
    public static func title(_ title: String) -> String {
        let tag = #"(?:\d{4}\s+)?(?:digital(?:ly)?\s+)?remaster(?:ed)?(?:\s+\d{4})?(?:\s+version)?\s*"#
        var short = title
        // "Song - Remastered 2011 (2011 Remaster)" has two.
        for _ in 0..<2 { short = short.replacing("(?i)\\s*[(\\[]\\s*\(tag)[)\\]]\\s*$", "").replacing("(?i)\\s+[-–—]\\s+\(tag)$", "") }
        short = short.trimmingCharacters(in: .whitespacesAndNewlines)
        return short.isEmpty ? title : short
    }

    /// Where in a song its card begins, in seconds: past the intro, with something left to hear.
    public static func start(in seconds: Double) -> Double { max(0, min(seconds * 0.3, seconds - 25)) }

    /// "12 plays · about 10 min".
    public static func plays(_ plays: Int, _ ms: Int, isAbout: Bool) -> String {
        [HeardWords.count(plays, "play"), ms > 0 ? (isAbout ? "about " : "") + HeardWords.time(ms) : nil].compactMap { $0 }.joined(separator: " · ")
    }
}

/// A recap that a card offers: "Your October so far", "11 h · #1 Garden".
public struct RecapOffer: Equatable, Sendable {
    public let period: RecapPeriod
    public let title, line: String
    /// The song that was played most, for its cover.
    public let song: Heard?

    init(_ period: RecapPeriod, _ all: Listened, today: Day, _ locale: Locale = .current) {
        self.period = period
        title = period.title(today, locale)
        song = all.songs.first
        let minutes = max(1, (all.ms + 30_000) / 60_000), time = minutes < 60 ? "\(minutes) min" : "\(HeardWords.grouped(minutes / 60)) h"
        line = [all.ms > 0 ? (all.isAbout ? "about " : "") + time : HeardWords.count(all.plays, "play"), song.map { "#1 \(Recaps.title($0.title))" }].compactMap { $0 }.joined(separator: " · ")
    }
}

/// Everything that a recap is told from (Android's RecapData).
struct RecapFacts: Equatable, Sendable {
    var period: RecapPeriod
    /// Up to today while it runs.
    var days: ClosedRange<Day>
    var today: Day
    var all = Listened(), genres = Genres.Top()
    /// The days on which the first artist was heard.
    var artistDays = Set<Day>()
    var longest: Days.Streak?, busiest: DayCount?
    /// The busiest day's songs, the most played first.
    var busiestSongs: [Heard] = []
    var onRepeat: Heard?, onRepeatDay: Day = 0
    /// Songs that were never heard before, and the most played of them. None when these are the first days there are.
    var new = 0, finds: [Heard] = []
    /// When the first song was heard for the very first time.
    var first: FirstPlay?

    /// An artist's most played song that isn't the first of all: their cards come before the question, and mustn't play its answer.
    func song(of artist: String) -> Heard? {
        let act = fold(artist.firstArtist)
        return all.songs.dropFirst().first { fold($0.artist.firstArtist) == act }
    }
}

/// When a song was played for the first time, on the listener's own clock.
public struct FirstPlay: Equatable, Sendable {
    public let day: Day, minute: Int
    public init(day: Day, minute: Int) { self.day = day; self.minute = minute }
}

/// The time listened as one big number: "38 hours", or "94 minutes" for less than two hours.
public struct BigTime: Equatable, Sendable {
    public let value: Int, unit: String
    init(_ ms: Int) {
        if ms < 7_200_000 {
            value = max(1, (ms + 30_000) / 60_000)
            unit = value == 1 ? "minute" : "minutes"
        } else { (value, unit) = (Int((Double(ms) / 3_600_000).rounded()), "hours") }
    }

    /// The same as something one can picture: days of music, films or albums.
    static func like(_ ms: Int) -> String {
        let hours = Double(ms) / 3_600_000
        if hours >= 36 {
            let tenths = Int((hours / 24 * 10).rounded())
            return "That's \(tenths / 10)\(tenths % 10 == 0 ? "" : ".\(tenths % 10)") days of music."
        }
        if hours >= 4 { return "That's as long as \(Int((hours / 2).rounded())) movies." }
        let albums = max(1, Int((hours * 60 / 45).rounded()))
        return albums == 1 ? "That's about one album, start to finish." : "That's about \(albums) albums, start to finish."
    }
}

/// What the hours call a listener, and the share that says so.
public struct ClockName: Equatable, Sendable {
    public let title: String, percent: Int
    /// "after 10 PM".
    public let when: String
    /// "35% of your listening after 10 PM".
    public var line: String { "\(percent)% of your listening \(when)" }

    private init(_ title: String, _ share: Double, _ when: String) { (self.title, percent, self.when) = (title, Int((share * 100).rounded()), when) }

    /// Night owl and early bird by a third or so of the listening, everyone else by the part of the day with the most.
    static func of(_ hours: [Int]) -> ClockName? {
        let all = hours.reduce(0, +)
        guard all > 0, hours.count == 24 else { return nil }
        func share(_ part: some Sequence<Int>) -> Double { Double(part.reduce(0) { $0 + hours[$1] }) / Double(all) }
        let night = share([22, 23, 0, 1, 2, 3]), early = share(5..<9)
        if night >= 0.35 { return ClockName("Night owl", night, "after 10 PM") }
        if early >= 0.30 { return ClockName("Early bird", early, "before 9 AM") }
        let parts = [("Morning listener", share(5..<12), "between 5 AM and noon"), ("Afternoon listener", share(12..<17), "between noon and 5 PM"),
                     ("Evening listener", share(17..<22), "between 5 and 10 PM"), ("Night listener", night, "after 10 PM")]
        var most = parts[0]
        for part in parts.dropFirst() where part.1 > most.1 { most = part }
        return ClockName(most.0, most.1, most.2)
    }
}

/// One card of the story (Android's RecapCard).
public enum RecapCard: Equatable, Sendable {
    case intro(plays: Int, songs: [Heard])
    case time(BigTime, isAbout: Bool, like: String)
    case genres([Genres.Share])
    /// [of]: how many days there have been.
    case topArtist(Heard, days: Set<Day>, of: Int, isAbout: Bool)
    case topArtists([Heard])
    /// [right]: which of them was played most.
    case quiz([Heard], right: Int)
    case topSong(Heard, first: FirstPlay?, isAbout: Bool)
    case topSongs([Heard])
    case onRepeat(Heard, Day)
    case clock(hours: [Int], peak: Int, ClockName)
    /// [songs]: the busiest day's. One is a line; several are its covers, when an earlier card was about its first song already.
    case streak(Days.Streak?, busiest: DayCount?, songs: [Heard], isAbout: Bool)
    case new(Int, best: Heard?)
    case summary(BigTime, isAbout: Bool, artists: [Heard], songs: [Heard], genre: String?, ClockName?)

    /// It reveals something, and stays longer.
    var isReveal: Bool {
        switch self {
        case .topArtists, .topSong, .topSongs, .summary: true
        default: false
        }
    }
    /// How long it stays, in seconds.
    var seconds: Double { if case .summary = self { 12 } else { isReveal ? 9 : 6 } }

    /// What a picture of it is called.
    public var name: String {
        switch self {
        case .intro: "intro"
        case .time: "time"
        case .genres: "genres"
        case .topArtist: "top artist"
        case .topArtists: "top artists"
        case .quiz: "quiz"
        case .topSong: "top song"
        case .topSongs: "top songs"
        case .onRepeat: "on repeat"
        case .clock: "clock"
        case .streak: "streak"
        case .new: "new to you"
        case .summary: "summary"
        }
    }
}

/// A recap as it is told: its cards in their order, each left out where there is too little to say (Android's RecapDeck). The same plays always tell the same story.
public struct RecapStory: Equatable, Sendable {
    public struct Page: Equatable, Sendable {
        public let card: RecapCard
        /// The song whose cover gives the card its colours. None for the question: that would be the answer.
        public let tint: Heard?
        /// What sounds under it. The question is silent.
        public let song: Heard?
    }
    public let period: RecapPeriod
    public let source: RecapSource
    public let today: Day
    public let title: String
    public let pages: [Page]
    /// What can be played at the end, and saved as a playlist: the first is the one that was played most.
    public let songs: [Heard]

    static let ranked = 5, playlist = 50

    /// Nil when there are too few plays for a story.
    init?(_ facts: RecapFacts, from source: RecapSource = .stash, _ locale: Locale = .current) {
        let all = facts.all, songs = all.songs, artists = all.artists, top = songs.first, clock = ClockName.of(all.hours), about = all.isAbout
        guard all.plays >= Recaps.least else { return nil }
        var pages: [Page] = []
        // Songs that a card was about already.
        var told = Set<String>()
        let fifth = songs.prefix(Self.ranked).last, genreSong = facts.genres.all.first?.artists.first.flatMap { facts.song(of: $0) }, artistSong = artists.first.flatMap { facts.song(of: $0.title) }
        // Without a song of its own a card keeps the one before it, so that going back and forth always has the same song under the same card.
        var sounds = fifth
        func add(_ card: RecapCard, _ tint: Heard?, _ song: Heard?) {
            sounds = song ?? sounds ?? top
            pages.append(Page(card: card, tint: tint, song: sounds))
        }
        add(.intro(plays: all.plays, songs: Array(songs.prefix(Self.ranked))), top, fifth)
        if all.ms > 0 { add(.time(BigTime(all.ms), isAbout: about, like: BigTime.like(all.ms)), songs.count >= Self.ranked ? fifth : top, fifth) }
        if facts.genres.isShown { add(.genres(Array(facts.genres.all.prefix(3))), genreSong ?? top, genreSong ?? fifth) }
        if let first = artists.first, first.plays >= 3 {
            add(.topArtist(first, days: facts.artistDays.filter(facts.days.contains), of: facts.days.count, isAbout: about), first, artistSong)
        }
        if artists.count >= 3 { add(.topArtists(Array(artists.prefix(Self.ranked))), artists.first, artistSong) }
        if let quiz = Self.quiz(songs, facts.period) { pages.append(Page(card: quiz, tint: nil, song: nil)) }
        if let top, top.plays >= 2 {
            add(.topSong(top, first: facts.first, isAbout: about), top, top)
            told.insert(top.id)
        }
        if songs.count >= 3 { add(.topSongs(Array(songs.prefix(Self.ranked))), songs[1], songs[1]) }
        let again = facts.onRepeat.flatMap { $0.plays >= 4 ? $0 : nil }
        if let again {
            add(.onRepeat(again, facts.onRepeatDay), again, nil)
            told.insert(again.id)
        }
        if let peak = all.peak, let clock { add(.clock(hours: all.hours, peak: peak, clock), top, nil) }
        let longest = facts.longest.flatMap { $0.length >= 2 ? $0 : nil }, busiest = facts.busiest.flatMap { $0.plays >= 5 ? $0 : nil }
        if longest != nil || busiest != nil {
            let song = busiest == nil ? nil : facts.busiestSongs.first
            let isTold = song.map { told.contains($0.id) || again != nil && facts.onRepeatDay == busiest?.day } ?? false
            let shown = isTold && facts.busiestSongs.count > 1 ? Array(facts.busiestSongs.prefix(3)) : song.map { [$0] } ?? []
            add(.streak(longest, busiest: busiest, songs: shown, isAbout: about), song ?? top, nil)
            if shown.count == 1 { told.insert(shown[0].id) }
        }
        if facts.new >= 3 {
            let best = facts.finds.first { !told.contains($0.id) } ?? facts.finds.first
            add(.new(facts.new, best: best), best ?? top, nil)
        }
        add(.summary(BigTime(all.ms), isAbout: about, artists: Array(artists.prefix(Self.ranked)), songs: Array(songs.prefix(Self.ranked)),
                     genre: facts.genres.isShown ? facts.genres.all.first?.name : nil, clock), top, top)
        (period, self.source, today, title) = (facts.period, source, facts.today, source.title(facts.period.title(facts.today, locale)))
        (self.pages, self.songs) = (pages, Array(songs.prefix(Self.playlist)))
    }

    /// The most played song among three of the seven after it, none of them played as often. Nil when there aren't as many.
    static func quiz(_ songs: [Heard], _ period: RecapPeriod) -> RecapCard? {
        guard let top = songs.first else { return nil }
        let others = songs.dropFirst().prefix(7).filter { $0.plays < top.plays }
        guard others.count >= 3 else { return nil }
        var chance = Chance(period)
        let options = (others.shuffled(using: &chance).prefix(3) + [top]).shuffled(using: &chance)
        return .quiz(options, right: options.firstIndex(of: top) ?? 0)
    }

    /// The same for one period each time, so that a recap asks the same question again.
    private struct Chance: RandomNumberGenerator {
        var state: UInt64
        init(_ period: RecapPeriod) {
            switch period {
            case .month(let year, let month): state = UInt64(year * 100 + month)
            case .year(let year): state = UInt64(year * 100)
            }
        }
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }
}

/// Where a story is: which of its cards is on, and how much of that card's time is over. The question waits for its answer.
public struct RecapPlace: Equatable, Sendable {
    public enum Answer: Equatable, Sendable { case picked(Int), skipped }
    public private(set) var card = 0
    /// 0 to 1.
    public private(set) var past = 0.0
    public private(set) var answer: Answer?
    private let seconds: [Double], quiz: Int?

    public init(_ story: RecapStory) {
        seconds = story.pages.map(\.card.seconds)
        quiz = story.pages.firstIndex { if case .quiz = $0.card { true } else { false } }
    }

    /// To another card, or to the start of the time of the one that is on.
    public mutating func go(to card: Int) { (self.card, past) = (min(max(0, card), max(0, seconds.count - 1)), 0) }
    public mutating func answer(_ answer: Answer) { if card == quiz, self.answer == nil { self.answer = answer } }

    /// So much time is over: the next card comes when it is this one's. The last one stays.
    public mutating func pass(_ time: Double) {
        guard seconds.indices.contains(card), !(card == quiz && answer == nil), past < 1 else { return }
        past = min(1, past + time / (card == quiz ? 2.6 : seconds[card]))
        if past == 1, card < seconds.count - 1 { go(to: card + 1) }
    }
}

public extension ListeningReader {
    /// The first of [periods] with enough plays, as a card offers it.
    func offer(_ periods: [RecapPeriod], today: Day) throws -> RecapOffer? {
        for period in periods {
            let all = try store.listened(period.days(to: today))
            if all.plays >= Recaps.least { return RecapOffer(period, all, today: today) }
        }
        return nil
    }

    func pastRecaps(today: Day) throws -> [Recaps.Past] { Recaps.past(try store.dayCounts(), today: today) }

    /// Nil when there are too few plays for it.
    func recap(_ period: RecapPeriod, today: Day) throws -> RecapStory? { try store.recapFacts(period, today: today).flatMap { RecapStory($0) } }
}

extension LibraryStore {
    /// Everything a recap says, from the plays; nil when there are too few of them.
    func recapFacts(_ period: RecapPeriod, today: Day) throws -> RecapFacts? {
        let days = period.days(to: today)
        var facts = RecapFacts(period: period, days: days, today: today)
        facts.all = try listened(days)
        guard facts.all.plays >= Recaps.least else { return nil }
        facts.genres = Genres.top(facts.all.artists.map { ($0.title, $0.ms) }, try genres())
        if let first = facts.all.artists.first { facts.artistDays = try self.days(of: first.id, days) }
        let counts = try dayCounts(days)
        (facts.longest, facts.busiest) = (Days.longest(counts), Days.busiest(counts))
        if let busiest = facts.busiest { facts.busiestSongs = Array(try listened(busiest.day...busiest.day).songs.prefix(3)) }
        if let most = try onRepeat(days) { (facts.onRepeat, facts.onRepeatDay) = (most.song, most.day) }
        if let first = try firstDay(), first < days.lowerBound {
            let known = Set(try listened(first...days.lowerBound - 1).songs.map(\.id)), new = facts.all.songs.filter { !known.contains($0.id) }
            (facts.new, facts.finds) = (new.count, Array(new.prefix(5)))
        }
        if let top = facts.all.songs.first { facts.first = try firstPlay(of: top.id) }
        return facts
    }

    /// The days on which an act was heard, by its id.
    func days(of act: String, _ days: ClosedRange<Day>) throws -> Set<Day> {
        Set(try db.query("SELECT DISTINCT local_day, artist FROM plays WHERE local_day BETWEEN ? AND ?", [.int(Int64(days.lowerBound)), .int(Int64(days.upperBound))]) { (Int($0.int(0)), $0.text(1) ?? "") }
            .filter { fold($0.1.firstArtist) == act }.map(\.0))
    }

    /// When a song was played first, by its id.
    func firstPlay(of song: String) throws -> FirstPlay? {
        // SQLite takes the other columns from the row that has the minimum.
        try db.query("SELECT title, artist, MIN(started_at), local_day, local_minute FROM plays GROUP BY title, artist") { r in
            (id: Heard.id(ofSong: r.text(0) ?? "", r.text(1) ?? ""), at: r.real(2) ?? 0, first: FirstPlay(day: Int(r.int(3)), minute: Int(r.int(4))))
        }.filter { $0.id == song }.min { $0.at < $1.at }?.first
    }
}
