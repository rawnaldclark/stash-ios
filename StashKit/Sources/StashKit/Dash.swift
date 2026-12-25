import Foundation

/// What to fetch for a stream that comes in pieces: the first piece, which describes the sound, then the rest in the order they play.
public struct DashPlan: Equatable, Sendable {
    public let first: URL
    public let pieces: [URL]
    /// How long the pieces play, when the list says: a 30-second preview shows here before anything is fetched.
    public let durationMs: Int?
    /// How long each piece plays, in [timescale]ths of a second; empty when the list leaves one out.
    public let ticks: [Int]
    public let timescale: Int

    public init(first: URL, pieces: [URL], durationMs: Int?, ticks: [Int] = [], timescale: Int = 1) {
        self.first = first; self.pieces = pieces; self.durationMs = durationMs; self.ticks = ticks; self.timescale = timescale
    }
}

/// A list of pieces Stash can't read, in words. The download fails then; it never guesses.
public struct DashProblem: Error, Equatable, Sendable {
    public let why: String
    init(_ why: String) { self.why = why }
}

/// Reads the list of a stream's pieces (a DASH manifest) as Tidal writes it: one `SegmentTemplate` with a `SegmentTimeline`. Android's
/// `DashManifestParser`. Narrow on purpose: whatever it doesn't know (an open-ended repeat, a template word other than `$Number$`, no
/// timeline) is an error, so a change at Tidal shows as a failed download and not as a file cut short.
public enum Dash {
    /// The most pieces one song may have: a garbled list can't ask for millions of fetches.
    static let most = 10_000
    /// The longest one piece is counted as: an hour at 768 kHz. Longer is garbage.
    private static let longest = 3_600 * 768_000

    /// [address] is where the list came from: addresses in it that aren't whole are read from there (Tidal's are whole).
    public static func plan(_ text: String, from address: URL) throws -> DashPlan {
        let b = Array(text.utf8)
        guard let template = tag(b, "segmenttemplate", in: 0..<b.count) else { throw DashProblem("no SegmentTemplate") }
        let named = attributes(b, template.attributes)
        guard let first = named["initialization"], !first.trimmingCharacters(in: .whitespaces).isEmpty else { throw DashProblem("no first piece") }
        guard let media = named["media"], !media.trimmingCharacters(in: .whitespaces).isEmpty else { throw DashProblem("no media template") }
        guard try numbered(media, 1) != numbered(media, 2) else { throw DashProblem("the media template has no $Number$") }
        var start = 1
        if let said = named["startNumber"] {
            guard let n = Int(said) else { throw DashProblem("bad startNumber") }
            start = n
        }
        // What every `d` is counted in, a second; 1 when the list doesn't say.
        let timescale = named["timescale"].flatMap { Int($0) } ?? 1

        guard let open = tag(b, "segmenttimeline", in: 0..<b.count), let close = tag(b, "segmenttimeline", closing: true, in: open.end..<b.count) else {
            throw DashProblem("no SegmentTimeline")
        }
        var count = 0, ticks: [Int]? = [], at = open.end
        while let s = tag(b, "s", in: at..<close.start) {
            at = s.end
            let said = attributes(b, s.attributes)
            var again = 0
            if let r = said["r"] {
                // -1 means "until the end", which needs lengths this doesn't work out.
                guard let n = Int(r), n >= 0 else { throw DashProblem("a repeat this can't read") }
                again = n
            }
            guard again < most else { throw DashProblem("too many pieces") }
            count += 1 + again
            guard count <= most else { throw DashProblem("too many pieces") }
            // One piece without a length leaves the whole length unknown, not the plan.
            if let d = said["d"].flatMap({ Int($0) }), (1...longest).contains(d), ticks != nil { ticks! += repeatElement(d, count: 1 + again) } else { ticks = nil }
        }
        guard count > 0 else { throw DashProblem("an empty SegmentTimeline") }

        let base = try self.base(b, address)
        return DashPlan(first: try whole(first, base), pieces: try (0..<count).map { try whole(try numbered(media, start + $0), base) },
                        durationMs: timescale > 0 ? ticks.map { $0.reduce(0, +) * 1000 / timescale } : nil, ticks: ticks ?? [], timescale: timescale)
    }

    // MARK: The text

    private struct Tag {
        /// Where its `<` is, where its attributes are, and the place after its `>`.
        let start: Int
        let attributes: Range<Int>
        let end: Int
    }

    private static func isNamePart(_ c: UInt8) -> Bool { c == 0x5F || c == 0x2D || c == 0x2E || (0x30...0x39).contains(c) || (0x41...0x5A).contains(c) || (0x61...0x7A).contains(c) }

    /// The first tag in [range] with this name (given in lower case), whatever prefix it carries ("mpd:S"); [closing] for `</name>`. One
    /// pass forward: a tag ends at the next `>`, and when there is none, nothing more is found.
    private static func tag(_ b: [UInt8], _ name: String, closing: Bool = false, in range: Range<Int>) -> Tag? {
        let wanted = Array(name.utf8)
        var at = range.lowerBound
        while at < range.upperBound {
            guard b[at] == 0x3C else { at += 1; continue }
            var from = at + 1
            let isClosing = from < range.upperBound && b[from] == 0x2F
            if isClosing { from += 1 }
            var to = from
            while to < range.upperBound, isNamePart(b[to]) || b[to] == 0x3A {
                // A prefix ends at its colon: the name starts after it.
                if b[to] == 0x3A { from = to + 1 }
                to += 1
            }
            if isClosing == closing, b[from..<to].map({ (0x41...0x5A).contains($0) ? $0 + 32 : $0 }) == wanted {
                guard let end = b[to..<range.upperBound].firstIndex(of: 0x3E) else { return nil }
                return Tag(start: at, attributes: to..<end, end: end + 1)
            }
            at = max(to, at + 1)
        }
        return nil
    }

    /// A tag's attributes by name, without any prefix. A name counts only where a run of name letters starts.
    private static func attributes(_ b: [UInt8], _ range: Range<Int>) -> [String: String] {
        var found: [String: String] = [:], at = range.lowerBound
        func isSpace(_ c: UInt8) -> Bool { c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D }
        while at < range.upperBound {
            guard isNamePart(b[at]) || b[at] == 0x3A else { at += 1; continue }
            var name = at, to = at
            while to < range.upperBound, isNamePart(b[to]) || b[to] == 0x3A {
                if b[to] == 0x3A { name = to + 1 }
                to += 1
            }
            at = to
            while at < range.upperBound, isSpace(b[at]) { at += 1 }
            guard at < range.upperBound, b[at] == 0x3D else { continue }
            at += 1
            while at < range.upperBound, isSpace(b[at]) { at += 1 }
            guard at < range.upperBound, b[at] == 0x22 || b[at] == 0x27, let end = b[at + 1..<range.upperBound].firstIndex(of: b[at]) else { continue }
            found[String(decoding: b[name..<to], as: UTF8.self)] = plain(String(decoding: b[at + 1..<end], as: UTF8.self))
            at = end + 1
        }
        return found
    }

    /// An attribute's text as it was meant: Tidal's signed addresses arrive with `&amp;`.
    static func plain(_ s: String) -> String {
        var out = s
        // `&amp;` last, so "&amp;lt;" stays "&lt;".
        for (from, to) in [("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&apos;", "'"), ("&#38;", "&"), ("&amp;", "&")] { out = out.replacingOccurrences(of: from, with: to) }
        return out
    }

    // MARK: Addresses

    /// `$Number$`, or `$Number%05d$`, as the piece's number; `$$` is a dollar. Any other word between dollars (`$Time$`,
    /// `$RepresentationID$`) is a list this doesn't read.
    static func numbered(_ template: String, _ number: Int) throws -> String {
        var out = "", rest = Substring(template)
        let digits = String(number)
        while let token = rest.range(of: "$Number") {
            out += rest[..<token.lowerBound]
            let after = rest[token.upperBound...]
            if after.hasPrefix("$") {
                out += digits
                rest = after.dropFirst()
            } else if after.hasPrefix("%0"), let d = after.firstIndex(of: "d"), after[after.index(after: d)...].hasPrefix("$"),
                      case let width = after[after.index(after.startIndex, offsetBy: 2)..<d], !width.isEmpty, width.count <= 2, width.allSatisfy({ $0.isASCII && $0.isNumber }) {
                out += String(repeating: "0", count: max(0, Int(width)! - digits.count)) + digits
                rest = after[after.index(d, offsetBy: 2)...]
            } else {
                out += rest[token]
                rest = after
            }
        }
        out += rest
        if out.range(of: #"\$\w+\$"#, options: .regularExpression) != nil { throw DashProblem("a template word this can't read") }
        return out.replacingOccurrences(of: "$$", with: "$")
    }

    /// Where addresses that aren't whole are read from: the list's own address, or the `BaseURL` it names.
    private static func base(_ b: [UInt8], _ address: URL) throws -> URL {
        guard let open = tag(b, "baseurl", in: 0..<b.count), let end = b[open.end...].firstIndex(of: 0x3C) else { return address }
        let said = plain(String(decoding: b[open.end..<end], as: UTF8.self)).trimmingCharacters(in: .whitespacesAndNewlines)
        if said.isEmpty { return address }
        guard let base = URL(string: said, relativeTo: address)?.absoluteURL else { throw DashProblem("a base address this can't read") }
        return base
    }

    private static func whole(_ reference: String, _ base: URL) throws -> URL {
        let r = reference.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: r, relativeTo: base)?.absoluteURL, let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http", url.host != nil else {
            throw DashProblem("a piece's address this can't read")
        }
        return url
    }
}
