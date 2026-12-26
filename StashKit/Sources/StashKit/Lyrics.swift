import Foundation

/// A song's words as far as they were found: in Apple's TTML with a time for each word, in LRC with one for each line, or plain.
public struct Lyrics: Equatable, Sendable {
    public var plain, lrc, ttml: String?
    /// The song is known to have no words, which is an answer too.
    public var isInstrumental = false
    /// Who gave them: "apple-ttml", "lrclib", as on Android.
    public var source = ""
    /// How much later the listener wants to see them, in milliseconds. Below zero, earlier.
    public var offsetMs = 0

    public init(plain: String? = nil, lrc: String? = nil, ttml: String? = nil, isInstrumental: Bool = false, source: String = "", offsetMs: Int = 0) {
        self.plain = plain; self.lrc = lrc; self.ttml = ttml; self.isInstrumental = isInstrumental; self.source = source; self.offsetMs = offsetMs
    }

    /// A word, or a part of one. All times are in milliseconds from the start of the song.
    public struct Syllable: Hashable, Sendable {
        public let text: String
        /// The next one belongs to the same word.
        public let isPart: Bool
        public let from, to: Int
        public init(_ text: String, isPart: Bool = false, _ from: Int, _ to: Int) { self.text = text; self.isPart = isPart; self.from = from; self.to = to }
    }

    /// What one voice sings in a line.
    public struct Voice: Hashable, Sendable {
        public let syllables: [Syllable]
        public let from, to: Int
        public var text: String { syllables.enumerated().map { $1.text + ($0 < syllables.count - 1 && !$1.isPart ? " " : "") }.joined() }
    }

    public struct Line: Hashable, Sendable {
        /// The second singer's: it stands on the other side.
        public let isOpposite: Bool
        public let lead: Voice
        public let backing: [Voice]
        var shown: String { lead.syllables.isEmpty ? backing.first?.text ?? "" : lead.text }
    }

    /// A line of LRC. One without words marks where the singing stops.
    public struct Stamp: Hashable, Sendable {
        public let at: Int
        public let text: String
    }

    /// What there is to show of them, the best first.
    public enum Body: Equatable, Sendable {
        case words([LyricsRow]), lines([LyricsRow]), plain([String]), instrumental, none
        /// The rows that follow the song.
        public var rows: [LyricsRow] { switch self { case .words(let r), .lines(let r): r; default: [] } }
    }

    public var body: Body {
        if let lines = ttml.flatMap(TTML.read), !lines.isEmpty { return .words(LyricsRow.rows(of: lines)) }
        if let stamps = lrc.map(LRC.read), !stamps.isEmpty { return .lines(LyricsRow.rows(of: stamps)) }
        if let plain = plain?.trimmingCharacters(in: .whitespacesAndNewlines), !plain.isEmpty { return .plain(plain.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }) }
        return isInstrumental ? .instrumental : .none
    }

    /// All of it to copy: the lines as they are shown, an empty one where the singing stops, and no times.
    public var toCopy: String? {
        let lines: [String]
        switch body {
        case .words(let rows), .lines(let rows): lines = rows.map(\.text)
        case .plain(let text): lines = text
        case .instrumental, .none: return nil
        }
        let tidy = lines.map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: "\n").replacing("\n{3,}", "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return tidy.isEmpty ? nil : tidy
    }

    // MARK: The clock

    /// The furthest a song's words can be moved, and those of everything on one pair of headphones.
    public static let mostOffset = 60_000, mostOutputOffset = 10_000

    /// Where the words are at [position] seconds of the song: the song's own offset and the headphones' hold them back together.
    public static func clock(_ position: Double, offsets: Int...) -> Int { max(0, Int((position * 1000).rounded()) - held(offsets)) }
    /// Where the song has to go for a line that begins at [ms] to begin as it is heard.
    public static func seek(to ms: Int, offsets: Int...) -> Double { Double(max(0, ms + held(offsets))) / 1000 }
    private static func held(_ offsets: [Int]) -> Int { min(max(offsets.reduce(0, +), -mostOffset), mostOffset) }
}

/// A row of lyrics that follow the song: a sung line, or a stretch of music without words.
public struct LyricsRow: Identifiable, Equatable, Sendable {
    public enum Content: Equatable, Sendable { case words(Lyrics.Line), line(String), rest }
    public let id: Int
    public let content: Content
    public let from: Int
    /// Nil where nothing follows: until the song ends.
    public let to: Int?
    public let isOpposite: Bool

    /// Less than this is a breath, and the line before stays lit through it.
    static let shortest = 3000

    public var isRest: Bool { content == .rest }
    public var text: String {
        switch content {
        case .words(let line): line.shown
        case .line(let text): text
        case .rest: ""
        }
    }
    public func isLive(at ms: Int) -> Bool { ms >= from && ms < to ?? .max }
    /// Whether anyone sings in it: the voices behind the line can begin before it and go on after.
    public func isSounding(at ms: Int) -> Bool {
        guard case .words(let line) = content else { return isLive(at: ms) }
        return ms >= line.backing.reduce(from) { min($0, $1.from) } && ms < line.backing.reduce(to ?? .max) { max($0, $1.to) }
    }
    /// How far through it the song is, 0 to 1; nil where it has no end.
    public func progress(at ms: Int) -> Double? { to.map { $0 > from ? min(max(Double(ms - from) / Double($0 - from), 0), 1) : 1 } }

    /// The rows of word-timed lines: a long gap between two of them, or before the first, is a row of its own.
    static func rows(of lines: [Lyrics.Line]) -> [LyricsRow] {
        var out: [LyricsRow] = []
        func add(_ content: Content, _ from: Int, _ to: Int?, _ isOpposite: Bool) { out.append(LyricsRow(id: out.count, content: content, from: from, to: to, isOpposite: isOpposite)) }
        if let first = lines.first, first.lead.from >= shortest { add(.rest, 0, first.lead.from, first.isOpposite) }
        for (n, line) in lines.enumerated() {
            add(.words(line), line.lead.from, line.lead.to, line.isOpposite)
            if n + 1 < lines.count, lines[n + 1].lead.from - line.lead.to >= shortest { add(.rest, line.lead.to, lines[n + 1].lead.from, lines[n + 1].isOpposite) }
        }
        return out
    }

    /// The rows of LRC, each until the next. A long intro is a rest of its own, so that the first line isn't lit before anyone sings it, and several empty lines are one.
    static func rows(of stamps: [Lyrics.Stamp]) -> [LyricsRow] {
        guard let first = stamps.first(where: { !$0.text.isEmpty }) else { return [] }
        var kept: [Lyrics.Stamp] = first.at >= shortest ? [Lyrics.Stamp(at: 0, text: "")] : []
        for (n, stamp) in stamps.enumerated() {
            if !stamp.text.isEmpty { kept.append(stamp); continue }
            if kept.last?.text.isEmpty == true { continue }
            let next = stamps[(n + 1)...].first { !$0.text.isEmpty }?.at
            if next.map({ $0 - stamp.at >= shortest }) ?? true { kept.append(stamp) }
        }
        return kept.enumerated().map { n, stamp in
            LyricsRow(id: n, content: stamp.text.isEmpty ? .rest : .line(stamp.text), from: stamp.at, to: n + 1 < kept.count ? kept[n + 1].at : nil, isOpposite: false)
        }
    }

    /// The row the song is at: the first that is being sung, or else the last that was. Before all of them it is the first.
    public static func current(in rows: [LyricsRow], at ms: Int) -> Int {
        rows.firstIndex { $0.isLive(at: ms) } ?? rows.lastIndex { $0.from <= ms } ?? 0
    }
}

/// Lyrics with a time for each line ("[01:06.80]the words").
enum LRC {
    private static let stamp = try! NSRegularExpression(pattern: #"^\[(\d{1,3}):(\d{2})(?:[.:](\d{1,3}))?\]"#)
    private static let offset = try! NSRegularExpression(pattern: #"(?i)^\[offset:\s*([+-]?\d{1,9})\s*\]$"#)

    /// The lines in order. One line can have several times. A time without words is kept, because it says where the singing stops, unless something is sung at that very moment.
    static func read(_ text: String) -> [Lyrics.Stamp] {
        var found: [Lyrics.Stamp] = [], early = 0
        for raw in text.components(separatedBy: .newlines) {
            var line = Substring(raw.trimmingCharacters(in: .whitespaces)), times: [Int] = []
            if let m = groups(offset, String(line)), let ms = Int(m[0].replacingOccurrences(of: "+", with: "")) { early = ms }
            while let m = groups(stamp, String(line)) {
                let part = m[2], ms = (Int(part) ?? 0) * [1, 100, 10, 1][part.count]
                times.append((Int(m[0]) ?? 0) * 60_000 + (Int(m[1]) ?? 0) * 1000 + ms)
                line = line[line.index(after: line.firstIndex(of: "]")!)...]
            }
            let words = line.trimmingCharacters(in: .whitespaces)
            found += times.map { Lyrics.Stamp(at: $0, text: words) }
        }
        let sung = Set(found.filter { !$0.text.isEmpty }.map(\.at))
        if sung.isEmpty { return [] }
        // Two lines at one time stay in the order they were written.
        return found.filter { !$0.text.isEmpty || !sung.contains($0.at) }.enumerated().map { ($0, Lyrics.Stamp(at: max(0, $1.at - early), text: $1.text)) }
            .sorted { ($0.1.at, $0.0) < ($1.1.at, $1.0) }.map(\.1)
    }

    private static func groups(_ regex: NSRegularExpression, _ text: String) -> [String]? {
        guard let m = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        return (1..<m.numberOfRanges).map { Range(m.range(at: $0), in: text).map { String(text[$0]) } ?? "" }
    }

    /// Its words alone.
    static func plain(_ text: String) -> String { read(text).map(\.text).filter { !$0.isEmpty }.joined(separator: "\n") }

    static func time(_ ms: Int) -> String { String(format: "[%02d:%02d.%02d]", ms / 60_000, ms / 1000 % 60, ms / 10 % 100) }
}
