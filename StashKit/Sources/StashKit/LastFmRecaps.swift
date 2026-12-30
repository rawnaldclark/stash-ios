import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Whose listening a recap tells: what Stash played, or everything on the listener's own Last.fm page. The second says so wherever it is shown.
public enum RecapSource: Hashable, Sendable {
    case stash, lastFm

    /// "Your October on Last.fm".
    public func title(_ title: String) -> String { self == .lastFm ? title + " on Last.fm" : title }
    /// Before the first card's big number.
    public var lead: String { self == .lastFm ? "You scrobbled" : "You pressed play" }
    /// On the first card and on the last.
    public var credit: String? { self == .lastFm ? "Scrobbles from Last.fm" : nil }
    /// Under a picture that is shared.
    public func footer(_ period: RecapPeriod, _ locale: Locale = .current) -> String { (self == .lastFm ? "Stash · Last.fm · " : "Stash · ") + period.longName(locale) }
    /// How a picture's name begins.
    public var file: String { self == .lastFm ? "stash lastfm" : "stash" }
    /// Last.fm's songs may not be in the library: there is nothing to play or to save at the end.
    public var hasEnd: Bool { self == .stash }
}

/// Why there is no recap from Last.fm.
public enum LastFmTrouble: Error, Equatable, Sendable {
    /// No account is connected any more.
    case signedOut
    /// Fewer scrobbles than a story takes.
    case tooFew
    /// The listener keeps their page to themselves.
    case hidden
    /// There is no such page any more.
    case unknown
    case offline, busy, failed

    public var words: String {
        switch self {
        case .signedOut: "Connect Last.fm in Settings to see this recap."
        case .tooFew: "Not enough scrobbles here for a recap yet. A recap needs \(Recaps.least)."
        case .hidden: "This Last.fm profile keeps its listening private, so Stash can't read it. You can change that in Last.fm's privacy settings."
        case .unknown: "Last.fm doesn't know this profile any more."
        case .offline: "Couldn't reach Last.fm. Check your connection and try again."
        case .busy: "Last.fm is busy right now. Try again in a minute."
        case .failed: "Couldn't read your Last.fm history. Try again."
        }
    }
    public var canRetry: Bool { [.offline, .busy, .failed].contains(self) }

    init(_ error: any Error) {
        self = switch error {
        case let trouble as LastFmTrouble: trouble
        case LastFmProblem.slowDown: .busy
        case LastFmProblem.said(17): .hidden
        case LastFmProblem.said(6): .unknown
        case is URLError: .offline
        default: .failed
        }
    }
}

/// How far the reading of a recap from Last.fm is.
public enum LastFmStep: Equatable, Sendable {
    /// So many scrobbles of so many: 0 when that isn't known.
    case reading(Int, of: Int)
    /// They are all here: the songs' lengths and the artists' genres are looked up.
    case finishing

    public var words: String {
        switch self {
        case .reading(...0, _): "Reading your scrobbles from Last.fm…"
        case .reading(let read, let all) where all > 0: "Reading your scrobbles… \(HeardWords.grouped(min(read, all))) of \(HeardWords.grouped(all))"
        case .reading(let read, _): "Reading your scrobbles… \(HeardWords.grouped(read))"
        case .finishing: "Putting your story together…"
        }
    }
}

/// A play that a listener's Last.fm page lists, whichever app sent it.
struct Scrobble: Codable, Equatable, Sendable {
    /// Seconds since 1970.
    var at: Int
    var artist, title: String
    var album = ""
    /// The address of the album's cover there.
    var art: String?
}

/// One page of them, the latest first.
struct ScrobblePage: Equatable, Sendable {
    var rows: [Scrobble] = []
    /// How many pages there are, and how many scrobbles on all of them, as Last.fm counts.
    var pages = 0, total = 0
    /// It was an answer about scrobbles at all.
    var isGood = true

    init(_ answer: JSON) {
        guard let all = answer["recenttracks"], case .object = all else {
            isGood = false
            return
        }
        func number(_ name: String) -> Int { all["@attr"]?[name]?.amount.map { Int($0) } ?? 0 }
        (pages, total) = (number("totalPages"), number("total"))
        rows = all["track"].items.compactMap { row in
            // What plays right now comes first, without a time: it is no scrobble yet.
            guard row["@attr"]?["nowplaying"]?.text != "true", let at = row["date"]?["uts"]?.amount, let title = row["name"]?.text,
                  let artist = row["artist"]?["#text"]?.text ?? row["artist"]?["name"]?.text ?? row["artist"]?.text else { return nil }
            return Scrobble(at: Int(at), artist: artist, title: title, album: row["album"]?["#text"]?.text ?? row["album"]?.text ?? "", art: LastFm.picture(row["image"].items))
        }
    }
}

extension LastFm {
    /// Scrobbles from [span], in seconds since 1970. A public page is read by its name; one that is kept private only with the listener's own sign-in.
    func scrobbles(of user: String, _ span: Range<Int>, page: Int, limit: Int, as session: Session? = nil) async throws -> ScrobblePage {
        var fields = ["method": "user.getRecentTracks", "user": user, "from": "\(span.lowerBound)", "to": "\(span.upperBound - 1)", "page": "\(page)", "limit": "\(limit)"]
        guard let session else { return ScrobblePage(try await ask(fields, at: nil)) }
        fields["sk"] = session.key
        // Sent as a form, so that the sign-in is in no address.
        return ScrobblePage(try await signed(fields, isWrite: true))
    }

    /// When a listener joined, in seconds since 1970; nil when Last.fm doesn't say.
    func joined(_ user: String) async throws -> Int? {
        let at = try await ask(["method": "user.getInfo", "user": user], at: nil)["user"]?["registered"]
        return (at?["unixtime"]?.amount ?? at?["#text"]?.amount).map { Int($0) }.flatMap { $0 > 0 ? $0 : nil }
    }
}

/// A recap told from Last.fm, and the songs it is about, by their numbers in it. They are the library's where it has them.
public struct LastFmRecap: Sendable {
    public let story: RecapStory
    public let songs: [Int64: Track]
}

/// The recaps of the listener's Last.fm page (Android's LastFmRecapRepository, LastFmRecapLoader and LastFmRecapMapper). It is kept apart from what Stash played: nothing of it
/// counts as listening here, and nothing goes to Last.fm. What was read stays in files of its own, until the account is disconnected.
public actor LastFmHistory {
    private let lastFm: LastFm, library: String, folder: URL, calendar: Calendar
    private let now: @Sendable () -> Date, rest: @Sendable (Double) async throws -> Void
    /// When the next question may go out.
    private var free = Date.distantPast
    /// Pages that are kept private: their questions are signed at once.
    private var hidden = Set<String>()

    /// Seconds between two questions: Last.fm takes five a second.
    static let pace = 0.22
    /// How long to wait before a question that failed is asked again.
    static let waits = [5.0, 10, 20]
    static let page = 200, mostPages = 150, lookUps = 20, years = 10

    /// [library]: its file, for the songs and genres it knows. [folder]: where the scrobbles are kept.
    public init(library: String, folder: URL, lastFm: LastFm, calendar: Calendar = .current, now: @escaping @Sendable () -> Date = { Date() },
                rest: @escaping @Sendable (Double) async throws -> Void = { try await Task.sleep(nanoseconds: UInt64($0 * 1e9)) }) {
        (self.library, self.folder, self.lastFm, self.calendar, self.now, self.rest) = (library, folder, lastFm, calendar, now, rest)
    }

    /// With what the app has: what Last.fm said about songs and artists is kept next to the library, like the genres' answers.
    public init(library: String, folder: URL, keys: LastFmKeys, send: @escaping Send) {
        self.init(library: library, folder: folder, lastFm: LastFm(keys, path: URL(fileURLWithPath: library).deletingLastPathComponent().appendingPathComponent("lastfm.db").path, send: send))
    }

    /// Forgets every scrobble that was read.
    public func forget() {
        hidden = []
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: Which there are

    /// The last twelve months, then the years since the listener joined, each with enough scrobbles for a story; this month and this year too.
    public func recaps(of session: LastFm.Session) async throws -> [Recaps.Past] {
        let zone = calendar.timeZone.identifier, today = calendar.day(of: now())
        var totals = self.totals(of: session.name, zone)
        func keep() { save(totals, as: "totals", of: session.name) }
        if !totals.isAsked {
            do {
                totals.joined = try await request { try await lastFm.joined(session.name) }
                totals.isAsked = true
                keep()
            } catch {
                // Not knowing costs a few questions more. Without the page there is nothing to ask about.
                if error is CancellationError || LastFmTrouble(error) == .unknown { throw error }
            }
        }
        var found: [Recaps.Past] = []
        for period in Self.periods(today, joined: totals.joined.map { calendar.day(of: Date(timeIntervalSince1970: Double($0))) }) {
            let span = self.span(of: period), name = Self.name(period)
            var count = totals.all[name].flatMap { isGood($0.readAt, span, for: 1800) ? $0.count : nil }
            if count == nil {
                let page = try await self.page(session, now(in: span), page: 1, limit: 1)
                count = page.total
                if page.isGood {
                    totals.all[name] = Totals.Total(count: page.total, readAt: now())
                    keep()
                }
            }
            if let count, count >= Recaps.least { found.append(Recaps.Past(period: period, plays: count)) }
        }
        return found
    }

    /// Which periods to count, the latest first: none before the listener joined, and ten years at most. Without that day this year and the last.
    static func periods(_ today: Day, joined: Day?) -> [RecapPeriod] {
        let at = RecapPeriod.parts(of: today), start = joined.map { RecapPeriod.parts(of: $0) }
        let months = (0..<12).map { at.year * 12 + at.month - 1 - $0 }.filter { month in start.map { month >= $0.year * 12 + $0.month - 1 } ?? true }
        return months.map { .month(year: $0 / 12, month: $0 % 12 + 1) } + stride(from: at.year, through: max(start?.year ?? at.year - 1, at.year - years + 1), by: -1).map { .year($0) }
    }

    // MARK: The scrobbles

    /// All of one period, the earliest first. A year is read month by month, and each month is kept once it is here.
    func scrobbles(_ period: RecapPeriod, of session: LastFm.Session, _ told: @Sendable (LastFmStep) async -> Void = { _ in }) async throws -> [Scrobble] {
        let today = calendar.day(of: now()), totals = self.totals(of: session.name, calendar.timeZone.identifier), all = totals.all[Self.name(period)]?.count ?? 0
        let joined = totals.joined.map { RecapPeriod.month(of: calendar.day(of: Date(timeIntervalSince1970: Double($0)))).allDays.lowerBound } ?? .min
        var found: [Scrobble] = []
        for month in period.months where month.allDays.lowerBound <= today && month.allDays.lowerBound >= joined {
            let read = found.count
            found += try await self.month(month, of: session) { await told(.reading(read + $0, of: all)) }
            await told(.reading(found.count, of: all))
        }
        return found.sorted { $0.at < $1.at }
    }

    private func month(_ month: RecapPeriod, of session: LastFm.Session, _ told: (Int) async -> Void) async throws -> [Scrobble] {
        let span = self.span(of: month), name = Self.name(month), zone = calendar.timeZone.identifier
        if let kept: Month = read(name, of: session.name), kept.zone == zone, kept.isWhole ? isGood(kept.readAt, span, for: 600) : isFresh(kept.readAt, for: 600) { return kept.rows }
        struct Key: Hashable { let at: Int, artist, title: String }
        var seen = Set<Key>(), rows: [Scrobble] = [], number = 1, pages = 0, total = 0, isWhole = true
        // Up to now and no further, so that what is played meanwhile doesn't move the pages.
        let asked = now(in: span)
        repeat {
            let page = try await self.page(session, asked, page: number, limit: Self.page)
            if number == 1 { total = page.total }
            pages = page.pages
            // Anything odd, and the month isn't kept for good.
            if !page.isGood || page.pages == 0 && page.total > 0 || page.rows.isEmpty && number < page.pages { isWhole = false }
            for row in page.rows where span.contains(row.at) && seen.insert(Key(at: row.at, artist: row.artist, title: row.title)).inserted { rows.append(row) }
            await told(rows.count)
            number += 1
        } while number <= min(pages, Self.mostPages)
        rows.sort { $0.at < $1.at }
        save(Month(zone: zone, readAt: now(), isWhole: isWhole && pages <= Self.mostPages && Self.isWhole(rows.count, of: total), rows: rows), as: name, of: session.name)
        return rows
    }

    /// Last.fm counts a few that it doesn't list.
    static func isWhole(_ read: Int, of total: Int) -> Bool { Double(read) >= Double(total) * 0.98 }

    /// A page of the listener's own that they keep private is asked for once more, with their sign-in, and so are all after it.
    private func page(_ session: LastFm.Session, _ span: Range<Int>, page: Int, limit: Int) async throws -> ScrobblePage {
        let user = session.name.lowercased(), isHidden = hidden.contains(user)
        do {
            return try await request { try await lastFm.scrobbles(of: session.name, span, page: page, limit: limit, as: isHidden ? session : nil) }
        } catch LastFmProblem.said(17) where !isHidden {
            hidden.insert(user)
            return try await request { try await lastFm.scrobbles(of: session.name, span, page: page, limit: limit, as: session) }
        }
    }

    /// One question in its turn. When Last.fm is busy or stumbles it is asked again, three times at most; a wait of more than 75 seconds is too long for a story.
    private func request<T: Sendable>(_ ask: () async throws -> T) async throws -> T {
        var times = 0
        while true {
            try await turn()
            do { return try await ask() } catch {
                guard times < Self.waits.count, let wait = await pause(after: error, times) else { throw error }
                times += 1
                try await rest(wait)
            }
        }
    }

    private func pause(after error: any Error, _ times: Int) async -> Double? {
        switch error {
        case LastFmProblem.slowDown:
            let wait = await lastFm.waitForLastFm()
            return wait > 75 ? nil : wait > 0 ? wait + 0.25 : Self.waits[times]
        case LastFmProblem.said(8), LastFmProblem.said(11), LastFmProblem.said(16), LastFmProblem.refused(500...), URLError.timedOut: return Self.waits[times]
        default: return nil
        }
    }

    /// Books the next turn and waits for it.
    private func turn() async throws {
        let at = now(), mine = max(at, min(free, at.addingTimeInterval(60)))
        free = mine.addingTimeInterval(Self.pace)
        if mine > at { try await rest(mine.timeIntervalSince(at)) }
    }

    // MARK: The story

    public func recap(_ period: RecapPeriod, of session: LastFm.Session, _ told: @escaping @Sendable (LastFmStep) async -> Void = { _ in }) async throws -> LastFmRecap {
        await told(.reading(0, of: 0))
        do {
            let rows = try await scrobbles(period, of: session, told)
            guard rows.count >= Recaps.least else { throw LastFmTrouble.tooFew }
            await told(.finishing)
            let store = try? LibraryStore(path: library), known = LastFmTelling.known(((try? store?.tracks()) ?? []) + ((try? store?.streams()) ?? []))
            var telling = LastFmTelling(rows, known, calendar)
            telling.genres = (try? store?.genres()) ?? [:]
            telling.lengths = await lengths(telling.asksLengths(Self.lookUps))
            for (act, genres) in await genres(telling.asksGenres(40, but: (try? store?.answeredGenres(at: now())) ?? [])) { telling.genres[act] = genres }
            guard let recap = try telling.recap(period, today: calendar.day(of: now())) else { throw LastFmTrouble.tooFew }
            return recap
        } catch {
            if error is CancellationError || (error as? URLError)?.code == .cancelled || Task.isCancelled { throw CancellationError() }
            throw LastFmTrouble(error)
        }
    }

    /// How long songs are, as far as Last.fm says. A story doesn't wait for this: what isn't answered at once is guessed.
    private func lengths(_ songs: [(id: String, song: LastFm.Song)]) async -> [String: Int] {
        var found: [String: Int] = [:]
        for (id, song) in songs {
            do {
                try await turn()
                found[id] = try await lastFm.about(song, .now).durationMs
            } catch { if Self.isOver(error) { break } }
        }
        return found
    }

    /// The genres of acts that the library knows none of. They are for this story alone, so that Your listening's stay as they are.
    private func genres(_ acts: [String]) async -> [String: [SongTag]] {
        var found: [String: [SongTag]] = [:]
        for act in acts.prefix(Self.lookUps) {
            do {
                try await turn()
                found[fold(act)] = Genres.of(try await lastFm.tags(ofArtist: act))
            } catch { if Self.isOver(error) { break } }
        }
        return found
    }

    private static func isOver(_ error: any Error) -> Bool { error is CancellationError || [.busy, .offline].contains(LastFmTrouble(error)) }

    // MARK: What is kept

    /// How many scrobbles there were, by period, and when the listener joined.
    private struct Totals: Codable {
        struct Total: Codable { let count: Int, readAt: Date }
        /// Where the days began and ended: somewhere else they do at other times.
        let zone: String
        var joined: Int?, isAsked = false
        var all: [String: Total] = [:]
    }
    private struct Month: Codable { let zone: String, readAt: Date, isWhole: Bool, rows: [Scrobble] }

    private func totals(of user: String, _ zone: String) -> Totals { read("totals", of: user).flatMap { (kept: Totals) in kept.zone == zone ? kept : nil } ?? Totals(zone: zone) }

    private func place(of user: String) -> URL {
        let name = user.lowercased().unicodeScalars.map { ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "-" || $0 == "_" ? String($0) : "_" }.joined()
        return folder.appendingPathComponent(name.isEmpty ? "_" : name)
    }
    private func read<T: Decodable>(_ name: String, of user: String) -> T? {
        (try? Data(contentsOf: place(of: user).appendingPathComponent(name + ".json"))).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }
    private func save(_ value: some Encodable, as name: String, of user: String) {
        let place = place(of: user)
        try? FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        try? JSONEncoder().encode(value).write(to: place.appendingPathComponent(name + ".json"), options: .atomic)
    }

    /// "2026-10" or "2026".
    private static func name(_ period: RecapPeriod) -> String {
        switch period {
        case .month(let year, let month): "\(year)-\(month < 10 ? "0" : "")\(month)"
        case .year(let year): "\(year)"
        }
    }

    /// Last.fm takes scrobbles up to two weeks late: what was read after that is so for good.
    private func isGood(_ readAt: Date, _ span: Range<Int>, for seconds: Double) -> Bool { readAt.timeIntervalSince1970 >= Double(span.upperBound) + 14 * 86_400 || isFresh(readAt, for: seconds) }
    private func isFresh(_ readAt: Date, for seconds: Double) -> Bool { (0..<seconds).contains(now().timeIntervalSince(readAt)) }

    /// From its first second to the one after its last, on the listener's own clock.
    private func span(of period: RecapPeriod) -> Range<Int> {
        func start(_ day: Day) -> Int { Int(calendar.startOfDay(for: calendar.noon(of: day)).timeIntervalSince1970) }
        return start(period.allDays.lowerBound)..<start(period.allDays.upperBound + 1)
    }
    private func now(in span: Range<Int>) -> Range<Int> { span.lowerBound..<max(span.lowerBound + 1, min(span.upperBound, Int(now().timeIntervalSince1970) + 1)) }
}

/// Makes a story of scrobbles: they are put into a library of their own that is never written to disk, as if Stash had played them, and that is asked what it would ask Stash's.
struct LastFmTelling {
    private let rows: [Scrobble], known: [String: Track], calendar: Calendar
    /// The songs, the most scrobbled first, as they were spelled last.
    private let songs: [(id: String, latest: Scrobble, art: String?, plays: Int)]
    /// What Last.fm says a song lasts, for those that the library doesn't have, by its id.
    var lengths: [String: Int] = [:]
    /// By act, folded.
    var genres: [String: [SongTag]] = [:]

    /// For a song whose length nobody knows, where no other's is known either: 3:30.
    static let length = 210_000
    /// The numbers of a story's songs are far below any of the library's.
    static let base: Int64 = 1 << 40

    init(_ rows: [Scrobble], _ known: [String: Track], _ calendar: Calendar) {
        (self.rows, self.known, self.calendar) = (rows, known, calendar)
        songs = Dictionary(grouping: rows) { Heard.id(ofSong: $0.title, $0.artist) }.map { id, rows in
            let sorted = rows.sorted { $0.at > $1.at }
            return (id, sorted[0], sorted.lazy.compactMap(\.art).first, rows.count)
        }.sorted { ($0.plays, $0.latest.at, $1.id) > ($1.plays, $1.latest.at, $0.id) }
    }

    /// The library's songs by what they are called. Of several the one with a file here, then one whose length is known, then one with a cover.
    static func known(_ tracks: [Track]) -> [String: Track] {
        func rank(_ t: Track) -> (Int, Int, Int, Int64) { (t.isHere ? 1 : 0, t.durationMs > 0 ? 1 : 0, t.hasCover ? 1 : 0, -abs(t.id)) }
        return Dictionary(tracks.map { (Heard.id(ofSong: $0.title, $0.artist), $0) }) { rank($0) >= rank($1) ? $0 : $1 }
    }

    /// Songs whose length the library doesn't know.
    func asksLengths(_ most: Int) -> [(id: String, song: LastFm.Song)] {
        songs.filter { known[$0.id]?.durationMs ?? 0 <= 0 }.prefix(most).map { ($0.id, LastFm.Song($0.latest.artist, $0.latest.title)) }
    }
    /// Acts whose genres nobody has asked about, among the credits scrobbled most. [but]: those that were asked about, folded.
    func asksGenres(_ most: Int, but done: Set<String>) -> [String] {
        let credits = Dictionary(grouping: rows, by: \.artist).map { ($0.key, $0.value.count) }.sorted { ($0.1, $1.0) > ($1.1, $0.0) }
        var seen = done.union(genres.keys)
        return credits.prefix(most).map { Genres.act($0.0) }.filter { !$0.isEmpty && seen.insert(fold($0)).inserted }
    }

    /// Nil when there are too few scrobbles in it.
    func recap(_ period: RecapPeriod, today: Day, _ locale: Locale = .current) throws -> LastFmRecap? {
        let lengths = songs.map { song in known[song.id].flatMap { $0.durationMs > 0 ? $0.durationMs : nil } ?? self.lengths[song.id] }
        let said = lengths.compactMap { $0 }, usual = said.isEmpty ? Self.length : said.reduce(0, +) / said.count
        let store = try LibraryStore(path: ":memory:")
        // Every one gets a number there, with its cover on Last.fm.
        let filed = try store.file(zip(songs, lengths).map { song, length in
            RemoteTrack(id: MD5.hex(Data(song.id.utf8)), title: song.latest.title, artists: [song.latest.artist], album: song.latest.album, artURL: song.art, durationMs: length ?? usual)
        }, from: "lastfm")
        let numbers = Dictionary(zip(songs.map(\.id), filed).map { ($0, (number: $1.id, ms: $1.song.durationMs)) }) { a, _ in a }
        try store.add(rows.compactMap { row in numbers[Heard.id(ofSong: row.title, row.artist)].map { (row, song: $0.number, ms: $0.ms) } }, calendar)
        for (act, tags) in genres where !tags.isEmpty { try store.setGenres(tags, of: act, at: .distantFuture) }

        guard var facts = try store.recapFacts(period, today: today) else { return nil }
        // One period doesn't say what was heard before it.
        (facts.first, facts.new, facts.finds) = (nil, 0, [])
        var there: [Int64: Track] = [:]
        for (song, filed) in zip(songs, filed) {
            var track = Track(streaming: filed)
            track.id -= Self.base
            // The library's own plays from this phone and brings its cover, unless it has none.
            if let own = known[song.id], own.hasCover || !track.hasCover { track = own }
            there[-filed.id] = track
        }
        // An artist shows the cover of their most scrobbled song that has one.
        for n in facts.all.artists.indices.prefix(RecapStory.ranked) {
            let act = facts.all.artists[n].id
            if let song = facts.all.songs.first(where: { song in fold(song.artist.firstArtist) == act && song.track.flatMap { there[$0] }?.hasCover == true }) { facts.all.artists[n].track = song.track }
        }
        return RecapStory(facts, from: .lastFm, locale).map { LastFmRecap(story: $0, songs: there) }
    }
}

private extension Track { var hasCover: Bool { artName != nil || stream?.artURL != nil } }

private extension LibraryStore {
    /// Scrobbles as plays, each as long as its song: how long it really sounded nobody knows, so every time that is made from them is "about".
    func add(_ rows: [(row: Scrobble, song: Int64, ms: Int)], _ calendar: Calendar) throws {
        try db.transaction {
            for (row, song, ms) in rows {
                let at = Date(timeIntervalSince1970: Double(row.at)), local = row.at + calendar.timeZone.secondsFromGMT(for: at), day = calendar.day(of: at)
                try db.run("INSERT INTO plays (title, artist, album, duration_ms, song_id, started_at, local_day, local_minute) VALUES (?, ?, ?, ?, ?, ?, ?, ?)",
                           [.text(row.title), .text(row.artist), .text(row.album), .int(Int64(ms)), .int(song), .real(Double(row.at)), .int(Int64(day)), .int(Int64((local - day * 86_400) / 60))])
            }
        }
    }

    /// The acts that Last.fm has answered about, folded, also those it has nothing on.
    func answeredGenres(at now: Date) throws -> Set<String> {
        Set(try db.query("SELECT artist FROM artist_genres WHERE again_at > ?", [.real(now.timeIntervalSince1970)]) { $0.text(0) ?? "" })
    }
}

extension RecapPeriod {
    /// The months it is made of.
    var months: [RecapPeriod] { if case .year(let year) = self { (1...12).map { .month(year: year, month: $0) } } else { [self] } }
}
