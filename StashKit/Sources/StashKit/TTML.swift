import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

/// Apple's lyrics, with a time for each word or for each line (Android's TtmlParser).
enum TTML {
    /// The document as a tree. The text between two spans is in it too: it says whether they are one word.
    private final class Node {
        enum Child { case text(String), node(Node) }
        let name: String, attributes: [String: String]
        var children: [Child] = []
        init(_ name: String, _ attributes: [String: String]) { self.name = name; self.attributes = attributes }

        subscript(_ key: String) -> String { attributes[key] ?? "" }
        /// A word: a span that has no other part to play.
        var isSung: Bool { name == "span" && self["ttm:role"].isEmpty }
        var ownText: String { children.map { if case .text(let t) = $0 { t } else { "" } }.joined() }
        var allText: String { children.map { switch $0 { case .text(let t): t; case .node(let n): n.allText } }.joined() }
        func all(_ name: String) -> [Node] {
            children.flatMap { child -> [Node] in
                guard case .node(let n) = child else { return [] }
                return (n.name == name ? [n] : []) + n.all(name)
            }
        }
    }

    private final class Reader: NSObject, XMLParserDelegate {
        let root = Node("", [:])
        private lazy var open = [root]
        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
            let node = Node(name, attributes)
            open.last?.children.append(.node(node))
            open.append(node)
        }
        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) { if open.count > 1 { open.removeLast() } }
        func parser(_ parser: XMLParser, foundCharacters text: String) { open.last?.children.append(.text(text)) }
        func parser(_ parser: XMLParser, foundCDATA data: Data) { open.last?.children.append(.text(String(decoding: data, as: UTF8.self))) }
    }

    /// The root's word for its timing, "Word" or "Line".
    static func isWordTimed(_ text: String) -> Bool { text.range(of: #"^\s*<tt\b[^>]*?\b(?:lrc|itunes):timing\s*=\s*["'](?i:word)["']"#, options: .regularExpression) != nil }

    /// Nil when it can't be read, or has no times.
    static func read(_ text: String) -> [Lyrics.Line]? {
        // Nothing in lyrics needs a document type, and one could name other files.
        guard !text.contains("<!DOCTYPE") else { return nil }
        let reader = Reader(), parser = XMLParser(data: Data(text.replacingOccurrences(of: "\u{FEFF}", with: "").utf8))
        parser.delegate = reader
        parser.shouldResolveExternalEntities = false
        guard parser.parse(), case .node(let tt)? = reader.root.children.first(where: { if case .node = $0 { true } else { false } }), tt["itunes:timing"] != "None" else { return nil }
        var lines: [Lyrics.Line] = []
        for part in tt.all("div") where part["itunes:songPart"] != "Instrumental" { lines += part.all("p").compactMap { line($0, in: part) } }
        return lines.isEmpty ? nil : lines
    }

    private static func line(_ p: Node, in part: Node) -> Lyrics.Line? {
        let singer = p["ttm:agent"].isEmpty ? part["ttm:agent"] : p["ttm:agent"], from = time(p["begin"]), to = time(p["end"])
        var lead = syllables(p.children), backing: [Lyrics.Voice] = []
        if lead.isEmpty, let from, let to {
            // Only the line has a time: its words share it by their length.
            let text = p.children.map { child in
                switch child {
                case .text(let t): t
                case .node(let n): n.isSung ? n.allText : ""
                }
            }.joined().trimmingCharacters(in: .whitespacesAndNewlines)
            if isSeen(text) {
                // Apple writes an echo in brackets where it has no part of its own.
                let length = Double(max(text.count, 1)), brackets = matches(#"\(([^)]+)\)"#, in: text)
                func at(_ place: Int) -> Int { min(max(from + Int((Double(place) / length * Double(max(to - from, 0))).rounded()), from), to) }
                lead = spread(brackets.isEmpty ? text : text.replacing(#"\s*\([^)]+\)\s*"#, " "), from, to)
                backing = brackets.compactMap { place, inner, end in
                    let words = spread(inner, at(place), at(end))
                    return words.isEmpty ? nil : Lyrics.Voice(syllables: words, from: at(place), to: at(end))
                }
            }
        }
        lead = lead.filter { isSeen($0.text) }
        backing = p.children.compactMap { child in
            guard case .node(let n) = child, n["ttm:role"] == "x-bg" else { return nil }
            let words = syllables(n.children, withoutBrackets: true).filter { isSeen($0.text) }
            guard let first = words.first, let last = words.last else { return nil }
            return Lyrics.Voice(syllables: words, from: time(n["begin"]) ?? first.from, to: time(n["end"]) ?? last.to)
        } + backing
        if lead.isEmpty, backing.isEmpty { return nil }
        // The line lasts as long as what is sung behind it.
        let starts = backing.map(\.from) + [from ?? lead.first?.from].compactMap { $0 }, ends = backing.map(\.to) + [to ?? lead.last?.to].compactMap { $0 }
        return Lyrics.Line(isOpposite: singer == "v2" || singer == "v2000", lead: Lyrics.Voice(syllables: lead, from: starts.min() ?? 0, to: ends.max() ?? 0), backing: backing)
    }

    /// Two spans are one word where nothing at all stands between them.
    private static func syllables(_ children: [Node.Child], withoutBrackets: Bool = false) -> [Lyrics.Syllable] {
        children.enumerated().compactMap { n, child in
            guard case .node(let span) = child, span.isSung, let from = time(span["begin"]), let to = time(span["end"]) else { return nil }
            let raw = span.ownText
            var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if withoutBrackets { text = text.replacing("[()]", "").trimmingCharacters(in: .whitespacesAndNewlines) }
            if text.isEmpty { return nil }
            var isPart = false
            if n + 1 < children.count, case .node(let next) = children[n + 1], next.isSung {
                isPart = raw.last?.isWhitespace == false && !text.hasSuffix(",") && next.ownText.first?.isWhitespace != true
            }
            return Lyrics.Syllable(text, isPart: isPart, from, to)
        }
    }

    private static func spread(_ text: String, _ from: Int, _ to: Int) -> [Lyrics.Syllable] {
        let words = text.split(whereSeparator: \.isWhitespace).map(String.init), letters = Double(max(words.reduce(0) { $0 + $1.count }, 1))
        var at = from
        return words.enumerated().map { n, word in
            let end = n == words.count - 1 ? to : min(at + Int((Double(word.count) / letters * Double(max(to - from, 0))).rounded()), to)
            defer { at = end }
            return Lyrics.Syllable(word, at, end)
        }
    }

    /// Each match of [pattern]: where it begins, what its brackets hold, and where it ends.
    private static func matches(_ pattern: String, in text: String) -> [(Int, String, Int)] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { m in
            guard let whole = Range(m.range, in: text), let inner = Range(m.range(at: 1), in: text) else { return nil }
            return (text.distance(from: text.startIndex, to: whole.lowerBound), String(text[inner]).trimmingCharacters(in: .whitespaces), text.distance(from: text.startIndex, to: whole.upperBound))
        }
    }

    private static func isSeen(_ text: String) -> Bool { !text.replacing("[\u{200B}-\u{200D}\u{FEFF}]", "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// "1:02.345", "62.345s" and "62345ms", in milliseconds.
    static func time(_ text: String) -> Int? {
        let text = text.trimmingCharacters(in: .whitespaces)
        var seconds = 0.0
        if text.contains(":") {
            var parts = text.components(separatedBy: ":")
            guard (2...4).contains(parts.count) else { return nil }
            // A fourth part counts pictures.
            if parts.count == 4 { parts.removeLast() }
            for part in parts {
                guard let value = Double(part) else { return nil }
                seconds = seconds * 60 + value
            }
        } else {
            let unit = text.replacing("[0-9.+-]", "")
            guard let value = Double(text.dropLast(unit.count)), let factor = ["": 1, "s": 1, "ms": 0.001, "m": 60, "h": 3600][unit] else { return nil }
            seconds = value * factor
        }
        return seconds >= 0 ? Int((seconds * 1000).rounded()) : nil
    }

    // MARK: The same words without their times

    static func plain(_ lines: [Lyrics.Line]) -> String { lines.map(\.shown).filter { !$0.isEmpty }.joined(separator: "\n") }
    static func lrc(_ lines: [Lyrics.Line]) -> String { lines.filter { !$0.shown.isEmpty }.map { LRC.time($0.lead.from) + $0.shown }.joined(separator: "\n") }
}
