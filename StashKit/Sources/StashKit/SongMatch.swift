import Foundation

/// Whether two names are the same song: the desktop's rule (`matching.rs`). The same performance by the same artist. Case, accents,
/// punctuation, featuring credits and release labels (a remaster, mono, deluxe, album version) make no difference. A live take, a remix,
/// an acoustic or sped-up version, a cover and an edit are other songs. A length more than 8 s or 3 % off is another recording.
///
/// It is strict on purpose: a song that isn't found says so, while a wrong version would play as if it were right.
enum SongMatch {
    /// The one of [found] that is the song, or nil. First the explicit or clean twin asked for, then one credited the same way, then the
    /// closest in length, then the first.
    static func pick(_ wanted: RemoteTrack, from found: [RemoteTrack]) -> RemoteTrack? {
        found.enumerated().compactMap { place, song in
            same(wanted, song).map { (rank: (otherTwin(wanted, song) ? 1 : 0, $0.isNamed ? 1 : 0, $0.apart, place), song: song) }
        }
        .min { $0.rank < $1.rank }?.song
    }

    private static func otherTwin(_ a: RemoteTrack, _ b: RemoteTrack) -> Bool { a.explicit != nil && b.explicit != nil && a.explicit != b.explicit }

    /// What to search for: the first artist and the title.
    static func query(_ song: RemoteTrack) -> String {
        let artist = song.artists.first?.split(whereSeparator: { ",&".contains($0) }).first.map(String.init) ?? ""
        return String("\(trim(artist)) \(trim(song.title))".prefix(200))
    }

    /// Nil when they aren't the same song. `isNamed`: the artist is only named somewhere in the other credit, a weaker sign.
    static func same(_ a: RemoteTrack, _ b: RemoteTrack) -> (isNamed: Bool, apart: Int)? {
        var apart = 0
        if a.durationMs > 0, b.durationMs > 0 {
            apart = abs(a.durationMs - b.durationMs)
            if apart > max(8_000, a.durationMs * 3 / 100) { return nil }
        }
        let (mine, theirs) = (a.artists.joined(separator: ", "), b.artists.joined(separator: ", "))
        guard let isNamed = credits(mine, theirs) else { return nil }
        let (ours, others) = (titleKeys(a.title, mine), titleKeys(b.title, theirs))
        let isSame = ours.contains { others.contains($0) || nameInFront($0, b.title) } || others.contains { nameInFront($0, a.title) }
        return isSame ? (isNamed, apart) : nil
    }

    // MARK: Words

    private static let labels: Set<String> = [
        "remaster", "remastered", "remastering", "mono", "stereo", "deluxe", "edition", "version", "album", "single", "explicit", "clean", "original",
        "bonus", "track", "anniversary", "expanded", "digital", "official", "video", "audio", "music", "lyric", "lyrics", "visualizer", "hd", "hq", "4k", "mv",
    ]
    private static let versions: Set<String> = [
        "live", "remix", "mix", "acoustic", "instrumental", "karaoke", "cover", "demo", "edit", "session", "sped", "slowed", "reprise", "rework",
        "unplugged", "orchestral", "piano", "rehearsal", "take", "takes", "sessions", "extended", "alternate", "early", "outtake", "outtakes", "recorded",
        "rerecorded", "recording", "stripped", "symphonic", "cappella", "acapella", "acappella", "performance", "concert", "dub", "club", "vip", "bootleg",
        "mashup", "nightcore", "lofi",
    ]

    /// Lower case, without accents, punctuation or a bracketed featuring credit.
    static func fold(_ text: String) -> String {
        text.decomposedStringWithCompatibilityMapping
            .replacing(#"\p{M}"#, "").lowercased()
            .replacing(#"\s*[(\[]\s*(?:featuring|feat|ft)(?![\p{L}\p{N}])\.?[^)\]]*[)\]]"#, "")
            .replacing(#"[^\p{L}\p{N}]+"#, " ")
            .trimmingCharacters(in: .whitespaces)
    }

    private static func trim(_ s: some StringProtocol) -> String { s.trimmingCharacters(in: .whitespaces) }
    private static func words(_ folded: String) -> [String] { folded.split(separator: " ").map(String.init) }
    private static func namesVersion(_ part: some StringProtocol) -> Bool { words(fold(String(part))).contains(where: versions.contains) }

    /// "2011 Remaster", "Deluxe Edition", "From “Porco Rosso”": words that label a release, not a version.
    private static func isLabel(_ part: some StringProtocol) -> Bool {
        let folded = fold(String(part)), all = words(folded)
        // How dance music says "the song itself".
        if folded == "original mix" { return true }
        if !all.contains(where: versions.contains) {
            if all.contains(where: { $0.hasPrefix("remaster") }) { return true }
            if all.first == "from", all.count > 1 { return true }
        }
        return !all.isEmpty && all.allSatisfy { word in
            let digits = word.hasSuffix("th") ? word.dropLast(2) : Substring(word)
            return labels.contains(word) || ((1...4).contains(digits.count) && digits.allSatisfy { $0.isASCII && $0.isNumber })
        }
    }

    // MARK: Titles

    /// A title as it is compared: folded, without the release labels at its end. Anything else in brackets names a version, and stays.
    static func titleKey(_ title: String) -> String {
        var rest = withoutLabelParts(withoutFeaturing(trim(title)))
        while let (at, part, _) = lastPart(rest), at > rest.startIndex, isLabel(part) { rest = trim(rest[..<at]) }
        return fold(rest)
    }

    /// The bracket a title ends with, or what follows its last dash: where it starts, what it says, and its marks.
    private static func lastPart(_ title: String) -> (String.Index, Substring, (String, String))? {
        for (open, close) in [("(", ")"), ("[", "]")] where title.hasSuffix(close) {
            return title.range(of: open, options: .backwards).map { ($0.lowerBound, title[$0.upperBound..<title.index(before: title.endIndex)], (open, close)) }
        }
        return title.range(of: " - ", options: .backwards).map { ($0.lowerBound, title[$0.upperBound...], (" - ", "")) }
    }

    /// "(Radio Edit / Remastered 2025)" is "(Radio Edit)". A bare year stays: "(Live, 1970)" isn't "(Live)".
    private static func withoutLabelParts(_ title: String) -> String {
        guard let (at, inside, (open, close)) = lastPart(title), inside.contains(" / ") || inside.contains(", ") else { return title }
        let parts = inside.components(separatedBy: " / ").flatMap { $0.components(separatedBy: ", ") }.map { trim($0) }
        let kept = parts.filter { !isLabel($0) || !$0.contains(where: \.isLetter) }
        if kept.count == parts.count { return title }
        return kept.isEmpty ? trim(title[..<at]) : String(title[..<at]) + open + kept.joined(separator: " / ") + close
    }

    /// Without a featuring credit that has no bracket ("Potholderz feat. Count Bass D"). What follows it stays when it names a version.
    private static func withoutFeaturing(_ title: String) -> String {
        let at = [" feat. ", " ft. ", " featuring "].compactMap { title.range(of: $0, options: .caseInsensitive)?.lowerBound }.min()
        guard let at, at > title.startIndex, !title[..<at].contains(where: { "([".contains($0) }) else { return title }
        let after = title.index(after: at)
        let end = [" (", " [", " - "].compactMap { title.range(of: $0, range: after..<title.endIndex)?.lowerBound }.min()
        guard let end, namesVersion(title[end...]) else { return trim(title[..<at]) }
        return trim(title[..<at]) + title[end...]
    }

    /// The song's own title, as it stands among other words: without brackets, a version or a release's label behind it, or the artist in front.
    static func plainTitles(_ title: String, _ credit: String) -> [String] {
        let plain = trim(SongWords.title(title)), whole = plain.isEmpty ? title : plain, keys = titleKeys(whole, credit)
        // Where the artist stood in front, only what follows is the title.
        return keys.count > 1 ? Array(keys.dropFirst()) : keys
    }

    /// The ways a title may be the same song's: as it is; without the artist in front; either side of one written in two scripts.
    private static func titleKeys(_ title: String, _ credit: String) -> [String] {
        var keys = [titleKey(title)]
        let names = artists(credit)
        // Spotify names a song's other artists as "(with 2 Chainz)".
        if title.hasSuffix(")"), let (at, inner, _) = lastPart(title), inner.lowercased().hasPrefix("with ") {
            let named = artists(String(inner.dropFirst(5)))
            if !named.isEmpty, named.allSatisfy({ n in names.contains { sameName($0, n) } }) { keys.append(titleKey(String(title[..<at]))) }
        }
        if let dash = title.range(of: " - ") {
            let left = String(title[..<dash.lowerBound]), right = String(title[dash.upperBound...]), named = fold(left)
            if named == fold(credit) || names.contains(where: { sameName($0, named) }) { keys.append(titleKey(right)) } else {
                func latin(_ s: String) -> Bool { s.contains { $0.isASCII && $0.isLetter } }
                func other(_ s: String) -> Bool { s.contains { !$0.isASCII && $0.isLetter } }
                let isTwoScripts = (!latin(left) && other(left) && latin(right)) || (!latin(right) && other(right) && latin(left))
                if isTwoScripts, !namesVersion(left), !namesVersion(right) { keys += [fold(left), titleKey(right)] }
            }
        }
        return keys.filter { !$0.isEmpty }
    }

    /// "Rachmaninoff: Prélude…": a composer's or a work's name before the title. It may not name a version.
    private static func nameInFront(_ wanted: String, _ title: String) -> Bool {
        title.indices.contains { title[$0] == ":" && titleKey(String(title[title.index(after: $0)...])) == wanted && !namesVersion(title[..<$0]) }
    }

    // MARK: Artists

    private static func artists(_ credit: String) -> [String] {
        credit.lowercased().replacing(#",|&|;| x | feat\.? | ft\.? | featuring | with | and | / "#, "\u{1F}")
            .components(separatedBy: "\u{1F}").map(fold).filter { !$0.isEmpty }
    }

    /// The same but for a leading "The" or the spaces.
    private static func sameName(_ a: String, _ b: String) -> Bool {
        func plain(_ s: String) -> String { (s.hasPrefix("the ") ? String(s.dropFirst(4)) : s).replacingOccurrences(of: " ", with: "") }
        return plain(a) == plain(b)
    }

    /// Nil for another artist. False: the same credit, or the same first artist. True: the first of one is named somewhere in the other.
    private static func credits(_ mine: String, _ theirs: String) -> Bool? {
        if sameName(fold(mine), fold(theirs)) { return false }
        let (a, b) = (artists(mine), artists(theirs))
        guard let first = a.first, let other = b.first else { return nil }
        if sameName(first, other) { return false }
        return b.contains { sameName($0, first) } || a.contains { sameName($0, other) } ? true : nil
    }
}

/// Finds a song among those already on this phone, so that one isn't downloaded twice.
struct SongsHere {
    private var byTitle: [String: [(track: Int64, song: RemoteTrack)]] = [:]

    init(_ tracks: [Track]) { for t in tracks { add(t) } }

    mutating func add(_ t: Track) {
        let song = RemoteTrack(id: "", title: t.title, artists: [t.artist], album: t.album, durationMs: t.durationMs)
        byTitle[SongMatch.titleKey(t.title), default: []].append((t.id, song))
    }

    func find(_ song: RemoteTrack) -> Int64? {
        (byTitle[SongMatch.titleKey(song.title)] ?? []).first { SongMatch.same(song, $0.song)?.isNamed == false }?.track
    }
}
