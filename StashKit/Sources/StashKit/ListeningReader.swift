import Foundation

/// Reads what was listened to, away from the screen's thread: the pages of Your listening ask it.
public actor ListeningReader {
    /// What Home shows: the last 7 days, and what the two doors under them say.
    public struct Glance: Equatable, Sendable {
        /// What was played last, the latest first.
        public var last: [Play] = []
        /// By a playlist's number, the songs whose covers it wears: for those that were heard last.
        public var covers: [Int64: [Int64]] = [:]
        public var today = 0
        public var latest: Date
        /// The last 7 days, with a bar for each.
        public var plays = 0, songs = 0, ms = 0, isAbout = false, bars: [Days.Bar] = []
        /// Days in a row with a play, up to today or yesterday.
        public var streak = 0
        /// The most played song of the last 30 days.
        public var top: Heard?
        /// "Your October so far"; nil while there are too few plays for a recap.
        public var recap: RecapOffer?
    }

    /// The page of one span.
    public struct Numbers: Equatable, Sendable {
        public var span: Span
        public var days: ClosedRange<Day>
        public var all = Listened()
        /// Against as many days before, in percent.
        public var change: Int?
        public var bars: [Days.Bar] = [], step = Days.Step.day
        public var streak = 0, longest = 0, daysHeard = 0
        public var busiest: DayCount?
        /// For three months or more.
        public var calendar: [[Days.Square?]] = []
        public var onRepeat: Heard?, onRepeatDay: Day = 0
        /// Songs heard for the first time in these days, and the most played of them. None when these are all the days there are.
        public var new = 0, bestNew: Heard?
        public var genres = Genres.Top()
        /// Some artists have genres already.
        public var hasGenres = false
        /// The recap that goes with the span, and all there have been.
        public var recap: RecapOffer?, pastRecaps: [Recaps.Past] = []
        /// The days go back to the first play.
        public var isAll = true
        /// Too little for lists and charts.
        public var isStart: Bool { all.plays < 10 }
    }

    let store: LibraryStore

    public init(path: String) throws { store = try LibraryStore(path: path) }

    /// Nil while nothing has been played.
    public func glance(today: Day, _ calendar: Calendar = .current) throws -> Glance? {
        let last = try store.plays(limit: 240)
        guard let latest = last.first else { return nil }
        let days = Span.week.days(to: today, first: nil, calendar), week = try store.listened(days), counts = try store.dayCounts()
        var covers: [Int64: [Int64]] = [:]
        for id in Set(last.compactMap { $0.from.id.flatMap { Int64($0) } }) { covers[id] = try store.coverSongs(of: id) }
        return Glance(last: last, covers: covers, today: counts.first { $0.day == today }?.plays ?? 0, latest: latest.startedAt,
                      plays: week.plays, songs: week.songs.count, ms: week.ms, isAbout: week.isAbout, bars: Days.bars(counts, days, calendar), streak: Days.streak(counts, today: today)?.length ?? 0,
                      top: try store.listened(Span.month.days(to: today, first: nil, calendar)).songs.first, recap: try offer(Recaps.onHome(today), today: today))
    }

    public func numbers(_ span: Span, today: Day, _ calendar: Calendar = .current) throws -> Numbers {
        let first = try store.firstDay(), days = span.days(to: today, first: first, calendar), counts = try store.dayCounts(), here = counts.filter { days.contains($0.day) }
        var n = Numbers(span: span, days: days)
        n.all = try store.listened(days)
        n.change = Days.change(counts, span, days, today: today, first: first)
        (n.bars, n.step) = (Days.bars(counts, days, calendar), Days.step(for: days))
        (n.streak, n.longest, n.daysHeard, n.busiest) = (Days.streak(counts, today: today)?.length ?? 0, Days.longest(here)?.length ?? 0, here.count, Days.busiest(here))
        if days.count >= 84 { n.calendar = Days.calendar(counts, days, calendar) }
        let known = try store.genres()
        (n.genres, n.hasGenres) = (Genres.top(n.all.artists.map { ($0.title, $0.ms) }, known), !known.isEmpty)
        if let most = try store.onRepeat(days) { (n.onRepeat, n.onRepeatDay) = (most.song, most.day) }
        if let first, first < days.lowerBound {
            n.isAll = false
            let known = Set(try store.listened(first...days.lowerBound - 1).songs.map(\.id)), new = n.all.songs.filter { !known.contains($0.id) }
            (n.new, n.bestNew) = (new.count, new.first)
        }
        (n.recap, n.pastRecaps) = (try offer(Recaps.onPage(today, span), today: today), Recaps.past(counts, today: today))
        return n
    }

    /// What the top lists of a span are made from.
    public struct Top: Equatable, Sendable { public var all = Listened(), genres = Genres.Top(), hasGenres = false }

    public func top(_ span: Span, today: Day, _ calendar: Calendar = .current) throws -> Top {
        let all = try store.listened(span.days(to: today, first: try store.firstDay(), calendar)), known = try store.genres()
        return Top(all: all, genres: Genres.top(all.artists.map { ($0.title, $0.ms) }, known), hasGenres: !known.isEmpty)
    }

    // MARK: History

    public func dayCounts() throws -> [DayCount] { try store.dayCounts() }
    public func history(before play: Play?, _ words: String) throws -> [Play] { try store.history(before: play, words) }
    public func history(after play: Play, _ words: String) throws -> [Play] { try store.history(after: play, words) }
    /// A page that begins with the last play of [day], or of the nearest day before it with one.
    public func history(from day: Day, _ words: String) throws -> [Play] {
        guard let last = try store.lastPlay(upTo: day, words) else { return [] }
        return [last] + (try store.history(before: last, words))
    }
    public func plays(on day: Day) throws -> [Play] { try store.plays(on: day) }
    public func remove(_ play: Int64) throws { try store.removePlay(play) }
    public func remove(_ days: ClosedRange<Day>) throws -> Int { try store.removePlays(in: days) }
    /// Takes the whole history out.
    public func removeAll() throws -> Int { try store.removeAllPlays() }
}

/// How Your listening says it: Android's ListeningLabels.
public enum HeardWords {
    /// "1 play", "12 plays".
    public static func count(_ n: Int, _ one: String) -> String { n == 1 ? "1 \(one)" : "\(n) \(one)s" }

    /// "47 min", "2 h", "1,234 h 5 min". Anything at all is at least a minute.
    public static func time(_ ms: Int) -> String {
        guard ms > 0 else { return "0 min" }
        let minutes = max(1, (ms + 30_000) / 60_000), h = minutes / 60, m = minutes % 60
        return h == 0 ? "\(m) min" : m == 0 ? "\(grouped(h)) h" : "\(grouped(h)) h \(m) min"
    }

    public static func grouped(_ n: Int) -> String {
        let digits = Array(String(n))
        return digits.enumerated().map { ($0.offset > 0 && (digits.count - $0.offset) % 3 == 0 ? "," : "") + String($0.element) }.joined()
    }

    /// "9,999", then "12.3K", so that a number never needs cutting.
    public static func short(_ n: Int) -> String {
        guard n >= 10_000 else { return grouped(n) }
        let (size, letter) = n >= 1_000_000 ? (1_000_000, "M") : (1000, "K"), tenths = n * 10 / size
        return tenths >= 1000 || tenths % 10 == 0 ? "\(tenths / 10)\(letter)" : "\(tenths / 10).\(tenths % 10)\(letter)"
    }

    private static func date(_ day: Day, _ format: String, _ calendar: Calendar) -> String {
        let f = DateFormatter()
        (f.calendar, f.timeZone, f.locale, f.dateFormat) = (calendar, calendar.timeZone, calendar.locale ?? .current, format)
        return f.string(from: calendar.noon(of: day))
    }
    private static func year(_ day: Day, _ calendar: Calendar) -> Int { calendar.component(.year, from: calendar.noon(of: day)) }

    /// "Sat, Oct 11", with the year when it isn't this one.
    public static func date(_ day: Day, today: Day, _ calendar: Calendar = .current) -> String { date(day, year(day, calendar) == year(today, calendar) ? "EEE, MMM d" : "EEE, MMM d, yyyy", calendar) }
    /// "Today", "Yesterday", or the date.
    public static func day(_ day: Day, today: Day, _ calendar: Calendar = .current) -> String { day == today ? "Today" : day == today - 1 ? "Yesterday" : date(day, today: today, calendar) }
    /// "Oct 11, 2026".
    public static func longDate(_ day: Day, _ calendar: Calendar = .current) -> String { date(day, "MMM d, yyyy", calendar) }
    /// "Oct 11", with the year when it isn't this one.
    public static func shortDate(_ day: Day, today: Day, _ calendar: Calendar = .current) -> String { date(day, year(day, calendar) == year(today, calendar) ? "MMM d" : "MMM d, yyyy", calendar) }
    /// "October 2026".
    public static func month(_ day: Day, _ calendar: Calendar = .current) -> String { date(day, "LLLL yyyy", calendar) }

    /// "Sep 19 – Oct 18", with the years when they aren't both this one.
    public static func span(_ days: ClosedRange<Day>, today: Day, _ calendar: Calendar = .current) -> String {
        let now = year(today, calendar), format = year(days.lowerBound, calendar) == now && year(days.upperBound, calendar) == now ? "MMM d" : "MMM d, yyyy"
        return days.count == 1 ? date(days.upperBound, format, calendar) : "\(date(days.lowerBound, format, calendar)) – \(date(days.upperBound, format, calendar))"
    }

    /// What a bar of the chart is called: "Oct 11" for a day or a week's first day, "Oct" for a month.
    public static func bar(_ bar: Days.Bar, _ step: Days.Step, today: Day, _ calendar: Calendar = .current) -> String {
        guard step == .month else { return shortDate(bar.days.lowerBound, today: today, calendar) }
        return date(bar.days.lowerBound, year(bar.days.lowerBound, calendar) == year(today, calendar) ? "MMM" : "MMM yyyy", calendar)
    }

    /// "12 plays · 47 min".
    public static func summary(_ day: DayCount) -> String { [count(day.plays, "play"), day.ms > 0 ? time(day.ms) : nil].compactMap { $0 }.joined(separator: " · ") }

    /// "just now", "5 min ago", "3 h ago", "yesterday", "4 days ago", then the date.
    public static func ago(_ then: Date, now: Date = Date(), _ calendar: Calendar = .current) -> String {
        let minutes = Int(max(0, now.timeIntervalSince(then)) / 60), today = calendar.day(of: now), day = calendar.day(of: then)
        if minutes < 1 { return "just now" }
        if minutes < 60 { return "\(minutes) min ago" }
        switch today - day {
        case ...0: return "\(minutes / 60) h ago"
        case 1: return "yesterday"
        case ..<7: return "\(today - day) days ago"
        default: return shortDate(day, today: today, calendar)
        }
    }
}
