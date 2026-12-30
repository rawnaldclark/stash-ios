import Foundation

/// A day of the listener's own clock, counted from January 1, 1970, as the plays keep it.
public typealias Day = Int

public extension Calendar {
    /// Which day [date] is on this calendar's clock.
    func day(of date: Date) -> Day { Int(((date.timeIntervalSince1970 + Double(timeZone.secondsFromGMT(for: date))) / 86_400).rounded(.down)) }
    /// Noon of [day], where no change of the clocks can move it to another one.
    func noon(of day: Day) -> Date {
        let utc = Date(timeIntervalSince1970: Double(day) * 86_400 + 43_200)
        return utc.addingTimeInterval(-Double(timeZone.secondsFromGMT(for: utc)))
    }
}

/// The periods that the numbers are shown for, each ending today: Android's ListeningRange.
public enum Span: String, CaseIterable, Identifiable, Sendable {
    case week = "7d", month = "30d", quarter = "3m", year = "12m", all
    public var id: String { rawValue }

    public var name: String {
        switch self {
        case .week: "7 days"
        case .month: "30 days"
        case .quarter: "3 months"
        case .year: "12 months"
        case .all: "All time"
        }
    }

    /// "vs the week before".
    public var before: String {
        switch self {
        case .week: "vs the week before"
        case .year: "vs the year before"
        default: "vs the \(name.lowercased()) before"
        }
    }

    /// The days it covers. "3 months" starts a day after the same date three months ago, so that it never jumps at the start of a month.
    public func days(to today: Day, first: Day?, _ calendar: Calendar = .current) -> ClosedRange<Day> {
        func back(_ months: Int) -> ClosedRange<Day> {
            let start = calendar.date(byAdding: .month, value: -months, to: calendar.noon(of: today)).map { calendar.day(of: $0) + 1 } ?? today
            return min(start, today)...today
        }
        switch self {
        case .week: return today - 6...today
        case .month: return today - 29...today
        case .quarter: return back(3)
        case .year: return back(12)
        case .all: return min(first ?? today, today)...today
        }
    }
}

/// How much was heard on one day.
public struct DayCount: Equatable, Sendable {
    public let day: Day, plays, ms: Int
    public init(_ day: Day, plays: Int, ms: Int) { self.day = day; self.plays = plays; self.ms = ms }
}

/// A song, an artist or an album with how often it was played.
public struct Heard: Identifiable, Equatable, Sendable {
    /// The same for the same one, however its name is spelled in the plays.
    public let id: String
    public var title, artist: String
    public var plays, ms: Int
    public var latest: Date
    /// A song of the library that it is, or that it holds: for its cover, and to play it. Nil once that is gone.
    public var track: Int64?

    /// A song is its main act's: with a guest named or not, it is the same one.
    static func id(ofSong title: String, _ artist: String) -> String { fold(title.trimmingCharacters(in: .whitespaces)) + "\u{1}" + fold(artist.firstArtist) }
}

/// What was listened to on some days, as Android's Your listening counts it.
public struct Listened: Equatable, Sendable {
    public var plays = 0, ms = 0
    /// Some of the time is only the songs' length, because Stash was ended before it could say how long they sounded.
    public var isAbout = false
    /// The most played first.
    public var songs: [Heard] = [], artists: [Heard] = [], albums: [Heard] = []
    /// Plays in each hour of the day, 0 to 23.
    public var hours = [Int](repeating: 0, count: 24)
    public init() {}

    /// The hour with the most plays, the earliest when several have them.
    public var peak: Int? { plays == 0 ? nil : hours.firstIndex(of: hours.max()!) }

    /// How much of it was in the morning (5 to 12), the afternoon (to 17), the evening (to 22) and the night, in percent that make 100.
    public var parts: [Int]? {
        let all = hours.reduce(0, +)
        guard all > 0 else { return nil }
        var sums = [0, 0, 0, 0]
        for (h, n) in hours.enumerated() { sums[h < 5 || h > 21 ? 3 : h < 12 ? 0 : h < 17 ? 1 : 2] += n }
        let exact = sums.map { Double($0) * 100 / Double(all) }
        var whole = exact.map { Int($0) }
        for i in exact.indices.sorted(by: { (exact[$0] - Double(whole[$0]), -$0) > (exact[$1] - Double(whole[$1]), -$1) }).prefix(100 - whole.reduce(0, +)) { whole[i] += 1 }
        return whole
    }
}

/// What the days say, from how much was heard on each: Android's ListeningStatsCalculator and ListeningInsights.
public enum Days {
    /// A run of days with a play on each.
    public struct Streak: Equatable, Sendable { public let days: ClosedRange<Day>; public var length: Int { days.count } }
    /// One bar of the chart.
    public struct Bar: Equatable, Sendable { public let days: ClosedRange<Day>, ms: Int }
    /// Every month from the first play's to this one, by its first day.
    public static func months(from first: Day, to today: Day, _ calendar: Calendar = .current) -> [Day] {
        func start(_ day: Day) -> Date { calendar.dateInterval(of: .month, for: calendar.noon(of: day))?.start ?? calendar.noon(of: day) }
        var months: [Day] = [], at = start(min(first, today))
        while at <= start(today) {
            months.append(calendar.day(of: at))
            guard let next = calendar.date(byAdding: .month, value: 1, to: at) else { break }
            at = next
        }
        return months
    }

    /// What one bar is.
    public enum Step: Sendable { case day, week, month }
    /// A square of the calendar: 0 is no play, 4 as many as on the busiest day.
    public struct Square: Equatable, Sendable { public let day: Day, plays, level: Int }

    /// The run that is still going: it ends today, or yesterday while nothing has been heard yet today.
    public static func streak(_ all: [DayCount], today: Day) -> Streak? {
        let heard = Set(all.filter { $0.plays > 0 }.map(\.day))
        guard let end = [today, today - 1].first(where: heard.contains) else { return nil }
        var start = end
        while heard.contains(start - 1) { start -= 1 }
        return Streak(days: start...end)
    }

    /// The longest run, the latest of several.
    public static func longest(_ all: [DayCount]) -> Streak? {
        var best: Streak?, start: Day?, last: Day?
        for day in all.filter({ $0.plays > 0 }).map(\.day).sorted() {
            if last != day - 1 { start = day }
            last = day
            let run = Streak(days: start!...day)
            if run.length >= best?.length ?? 0 { best = run }
        }
        return best
    }

    /// The day with the most plays; of several, the one with more time, then the later one.
    public static func busiest(_ all: [DayCount]) -> DayCount? { all.filter { $0.plays > 0 }.max { ($0.plays, $0.ms, $0.day) < ($1.plays, $1.ms, $1.day) } }

    /// Days for up to a month, weeks for up to a year, months beyond.
    public static func step(for days: ClosedRange<Day>) -> Step { days.count <= 31 ? .day : days.count <= 366 ? .week : .month }

    /// Every bar from the first day to the last, the empty ones too. The first and the last are cut to the days shown.
    public static func bars(_ all: [DayCount], _ days: ClosedRange<Day>, _ calendar: Calendar = .current) -> [Bar] {
        let step = step(for: days), ms = Dictionary(all.map { ($0.day, $0.ms) }, uniquingKeysWith: +)
        var bars: [Bar] = [], start = days.lowerBound
        while start <= days.upperBound {
            let end: Day
            switch step {
            case .day: end = start
            case .week: end = week(of: start, calendar) + 6
            case .month: end = calendar.dateInterval(of: .month, for: calendar.noon(of: start)).map { calendar.day(of: $0.end) - 1 } ?? start
            }
            let shown = start...min(max(end, start), days.upperBound)
            bars.append(Bar(days: shown, ms: shown.reduce(0) { $0 + (ms[$1] ?? 0) }))
            start = shown.upperBound + 1
        }
        return bars
    }

    /// The first day of the week that [day] is in.
    static func week(of day: Day, _ calendar: Calendar) -> Day {
        let weekday = calendar.component(.weekday, from: calendar.noon(of: day))
        return day - (weekday - calendar.firstWeekday + 7) % 7
    }

    /// The calendar of days: a column for each week, the oldest first, seven squares in each. At least 13 weeks, so that it never looks empty to somebody new.
    /// Nil for a day outside what is shown.
    public static func calendar(_ all: [DayCount], _ days: ClosedRange<Day>, _ calendar: Calendar = .current) -> [[Square?]] {
        let last = week(of: days.upperBound, calendar), widened = last - 12 * 7, natural = week(of: days.lowerBound, calendar)
        let shown = (widened < natural ? widened : days.lowerBound)...days.upperBound
        let plays = Dictionary(all.map { ($0.day, $0.plays) }, uniquingKeysWith: +), most = plays.filter { shown.contains($0.key) }.values.max() ?? 0
        return stride(from: min(natural, widened), through: last, by: 7).map { start in
            (start..<start + 7).map { day in
                guard shown.contains(day) else { return nil }
                let n = plays[day] ?? 0
                return Square(day: day, plays: n, level: n == 0 ? 0 : min(4, (n * 4 + most - 1) / most))
            }
        }
    }

    /// How the listening time went against as many days before, in percent. Whole days only: today is still going, and would read as a drop every morning.
    /// Nil where the plays don't reach back that far, which would read as a rise.
    public static func change(_ all: [DayCount], _ span: Span, _ days: ClosedRange<Day>, today: Day, first: Day?) -> Int? {
        guard let first, span != .all else { return nil }
        let now = today - days.count...today - 1, before = now.lowerBound - days.count...now.lowerBound - 1
        guard first <= before.lowerBound else { return nil }
        func time(_ days: ClosedRange<Day>) -> Int { all.filter { days.contains($0.day) }.reduce(0) { $0 + $1.ms } }
        let was = time(before)
        return was == 0 ? nil : Int((Double(time(now) - was) * 100 / Double(was)).rounded())
    }
}

public extension LibraryStore {
    /// The first day with a play; nil while there is none.
    func firstDay() throws -> Day? { try db.query("SELECT local_day FROM plays ORDER BY local_day LIMIT 1") { Int($0.int(0)) }.first }

    /// How much was heard on each day that had a play, the oldest first.
    func dayCounts(_ days: ClosedRange<Day>? = nil) throws -> [DayCount] {
        try db.query("SELECT local_day, COUNT(*), SUM(COALESCE(heard_ms, duration_ms)) FROM plays WHERE local_day BETWEEN ? AND ? GROUP BY local_day ORDER BY local_day",
                     Self.bounds(days)) { DayCount(Int($0.int(0)), plays: Int($0.int(1)), ms: Int($0.int(2))) }
    }

    private static func bounds(_ days: ClosedRange<Day>?) -> [Database.Value] { [.int(Int64(days?.lowerBound ?? 0)), .int(Int64(days?.upperBound ?? Int(Int32.max)))] }

    /// Everything that was played on [days], added up.
    func listened(_ days: ClosedRange<Day>? = nil) throws -> Listened {
        var all = Listened()
        // A song's words are those of its latest play: SQLite takes the other columns from the row that has the maximum.
        let rows = try db.query("""
            SELECT p.title, p.artist, p.album, COALESCE(s.track_id, p.track_id, -p.song_id), COUNT(*), SUM(COALESCE(p.heard_ms, p.duration_ms)), SUM(p.heard_ms IS NULL), MAX(p.started_at)
            FROM plays p LEFT JOIN songs s ON s.id = p.song_id WHERE p.local_day BETWEEN ? AND ? GROUP BY p.title, p.artist, p.album
            """, Self.bounds(days)) { r in
            (title: r.text(0) ?? "", artist: r.text(1) ?? "", album: r.text(2) ?? "", track: r.real(3).map { Int64($0) }, plays: Int(r.int(4)), ms: Int(r.int(5)), unsaid: Int(r.int(6)),
             latest: Date(timeIntervalSince1970: r.real(7) ?? 0))
        }
        var songs: [String: Heard] = [:], artists: [String: Heard] = [:], albums: [String: Heard] = [:]
        for r in rows {
            all.plays += r.plays
            all.ms += r.ms
            if r.unsaid > 0 { all.isAbout = true }
            let artist = fold(r.artist.trimmingCharacters(in: .whitespaces))
            func add(_ to: inout [String: Heard], _ key: String, _ title: String, _ by: String) {
                let one = Heard(id: key, title: title, artist: by, plays: r.plays, ms: r.ms, latest: r.latest, track: r.track)
                guard var had = to[key] else { return to[key] = one }
                // The latest spelling stands for all, and a song that is still here for one that is gone.
                if one.latest > had.latest { (had.title, had.artist, had.latest) = (title, by, r.latest); had.track = r.track ?? had.track } else { had.track = had.track ?? r.track }
                had.plays += r.plays
                had.ms += r.ms
                to[key] = had
            }
            // A song and an album are their main act's too: with a guest named or not, they are the same one.
            let act = fold(r.artist.firstArtist)
            add(&songs, Heard.id(ofSong: r.title, r.artist), r.title, r.artist)
            if !artist.isEmpty { add(&artists, artist, r.artist, "") }
            if !r.album.isEmpty { add(&albums, fold(r.album.trimmingCharacters(in: .whitespaces)) + "\u{1}" + act, r.album, r.artist.firstArtist) }
        }
        func ranked(_ found: [String: Heard]) -> [Heard] { found.values.sorted { ($0.plays, $0.latest, $1.id) > ($1.plays, $1.latest, $0.id) } }
        // By main act, as Android's MainArtists: "Drake, Future" counts for Drake. The credit that was played most gives the spelling and the cover.
        let acts = Dictionary(grouping: artists.values) { fold($0.title.firstArtist) }.compactMapValues { credits -> Heard? in
            guard let lead = credits.max(by: { ($0.plays, $0.latest) < ($1.plays, $1.latest) }) else { return nil }
            let name = lead.title.firstArtist
            return name.isEmpty ? nil : Heard(id: fold(name), title: name, artist: "", plays: credits.reduce(0) { $0 + $1.plays }, ms: credits.reduce(0) { $0 + $1.ms },
                                              latest: credits.map(\.latest).max() ?? lead.latest, track: lead.track ?? credits.lazy.compactMap(\.track).first)
        }
        (all.songs, all.artists, all.albums) = (ranked(songs), ranked(acts), ranked(albums))
        for (hour, plays) in try db.query("SELECT local_minute / 60, COUNT(*) FROM plays WHERE local_day BETWEEN ? AND ? GROUP BY 1", Self.bounds(days), { (Int($0.int(0)), Int($0.int(1))) }) where all.hours.indices.contains(hour) {
            all.hours[hour] += plays
        }
        return all
    }

    /// The song that was played most times on one day, when that was three times or more.
    func onRepeat(_ days: ClosedRange<Day>) throws -> (song: Heard, day: Day)? {
        try db.query("""
            SELECT p.title, p.artist, COALESCE(s.track_id, p.track_id, -p.song_id), COUNT(*), SUM(COALESCE(p.heard_ms, p.duration_ms)), MAX(p.started_at), p.local_day
            FROM plays p LEFT JOIN songs s ON s.id = p.song_id WHERE p.local_day BETWEEN ? AND ? GROUP BY p.local_day, LOWER(p.title), LOWER(p.artist)
            HAVING COUNT(*) >= 3 ORDER BY COUNT(*) DESC, p.local_day DESC, MAX(p.started_at) DESC LIMIT 1
            """, Self.bounds(days)) { r in
            (Heard(id: Heard.id(ofSong: r.text(0) ?? "", r.text(1) ?? ""), title: r.text(0) ?? "", artist: r.text(1) ?? "", plays: Int(r.int(3)), ms: Int(r.int(4)), latest: Date(timeIntervalSince1970: r.real(5) ?? 0), track: r.real(2).map { Int64($0) }),
             Int(r.int(6)))
        }.first
    }

    // MARK: History

    /// The plays before [play], or the latest ones, with [words] in their title, artist or album, the latest first.
    func history(before play: Play? = nil, _ words: String = "", limit: Int = 200) throws -> [Play] {
        try page("(p.started_at < ? OR (p.started_at = ? AND p.id < ?))", play, words, "p.started_at DESC, p.id DESC", limit)
    }

    /// The plays after [play], the nearest first.
    func history(after play: Play, _ words: String = "", limit: Int = 200) throws -> [Play] {
        try page("(p.started_at > ? OR (p.started_at = ? AND p.id > ?))", play, words, "p.started_at, p.id", limit)
    }

    /// The plays of one day, the first one first.
    func plays(on day: Day) throws -> [Play] {
        try db.query("SELECT \(Self.playColumns) FROM plays p LEFT JOIN songs s ON s.id = p.song_id WHERE p.local_day = ? ORDER BY p.started_at, p.id", [.int(Int64(day))]) { Self.play($0) }
    }

    /// The last play of [day], or of the nearest day before it that has one.
    func lastPlay(upTo day: Day, _ words: String = "") throws -> Play? {
        let (condition, values) = Self.matching(words)
        return try db.query("SELECT \(Self.playColumns) FROM plays p LEFT JOIN songs s ON s.id = p.song_id WHERE p.local_day <= ? AND \(condition) ORDER BY p.started_at DESC, p.id DESC LIMIT 1",
                            [.int(Int64(day))] + values) { Self.play($0) }.first
    }

    private func page(_ from: String, _ play: Play?, _ words: String, _ order: String, _ limit: Int) throws -> [Play] {
        let (condition, values) = Self.matching(words), at = play.map { [Database.Value.real($0.startedAt.timeIntervalSince1970), .real($0.startedAt.timeIntervalSince1970), .int($0.id)] } ?? []
        return try db.query("SELECT \(Self.playColumns) FROM plays p LEFT JOIN songs s ON s.id = p.song_id WHERE \(play == nil ? "1" : from) AND \(condition) ORDER BY \(order) LIMIT ?",
                            at + values + [.int(Int64(limit))]) { Self.play($0) }
    }

    private static func matching(_ words: String) -> (String, [Database.Value]) {
        let words = words.trimmingCharacters(in: .whitespaces)
        guard !words.isEmpty else { return ("1", []) }
        let pattern = "%" + words.map { "%_\\".contains($0) ? "\\\($0)" : "\($0)" }.joined() + "%"
        return (#"(p.title LIKE ? ESCAPE '\' OR p.artist LIKE ? ESCAPE '\' OR p.album LIKE ? ESCAPE '\')"#, [.text(pattern), .text(pattern), .text(pattern)])
    }

    /// Takes one play out of the history. What was sent to Last.fm or ListenBrainz stays there.
    func removePlay(_ id: Int64) throws { _ = try removePlays("p.id = ?", [.int(id)]) }

    /// Takes whole days out, and says how many plays that were.
    func removePlays(in days: ClosedRange<Day>) throws -> Int { try removePlays("p.local_day BETWEEN ? AND ?", [.int(Int64(days.lowerBound)), .int(Int64(days.upperBound))]) }

    /// The songs' numbers forget these plays too, as on Android. What was counted before plays had a date stays.
    private func removePlays(_ which: String, _ values: [Database.Value]) throws -> Int {
        try db.transaction {
            let songs = try db.query("SELECT COALESCE(s.track_id, p.track_id, -p.song_id), COUNT(*) FROM plays p LEFT JOIN songs s ON s.id = p.song_id WHERE \(which) GROUP BY 1", values) { ($0.real(0), $0.int(1)) }
            for (song, plays) in songs {
                guard let song = song.map({ Int64($0) }) else { continue }
                try db.run("UPDATE \(song > 0 ? "tracks" : "songs") SET play_count = MAX(0, play_count - ?) WHERE id = ?", [.int(plays), .int(abs(song))])
            }
            try db.run("DELETE FROM plays WHERE id IN (SELECT p.id FROM plays p WHERE \(which))", values)
            return songs.reduce(0) { $0 + Int($1.1) }
        }
    }

    /// Nothing was ever played: not even what was counted before plays had a date.
    func removeAllPlays() throws -> Int {
        try db.transaction {
            let all = try db.query("SELECT COUNT(*) FROM plays") { Int($0.int(0)) }.first ?? 0
            try db.run("DELETE FROM plays")
            // Whose genres are known is a list of who was heard.
            try db.run("DELETE FROM artist_genres")
            for table in ["tracks", "songs", "lost"] { try db.run("UPDATE \(table) SET play_count = 0 WHERE play_count > 0") }
            return all
        }
    }
}
