import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// What is known of a song whose words are looked for.
struct WordsWanted: Equatable, Sendable {
    var title, artist, album: String
    /// Nil when nobody knows.
    var seconds: Int?
    /// Its video on YouTube, where it is one.
    var video: String?

    init(_ track: Track) {
        // By the names it came with, whatever the listener calls it.
        let track = track.came
        title = track.title; artist = track.artist; album = track.album
        seconds = track.durationMs > 0 ? track.durationMs / 1000 : nil
        video = track.stream.flatMap { $0.service == "youtubeMusic" ? $0.ref : nil }
    }

    var key: String { "\(title)\n\(artist)\n\(album)\n\(seconds ?? 0)".lowercased() }

    /// A name as the lyrics sites' answers are held against it: without what is in brackets or after a dash.
    static func plain(_ name: String) -> String {
        name.lowercased().replacing(#"\s*[(\[][^)\]]*[)\]]"#, "").replacing(#"\s+-\s+.*$"#, "").replacing(#"[^\p{L}\p{N}]+"#, " ").trimmingCharacters(in: .whitespaces)
    }

    /// How well another title and artist fit: 3 for the same title, 1 for one inside the other, nil for another song.
    func fits(title: String, artist: String) -> Int? {
        let (mine, theirs) = (Self.plain(self.title), Self.plain(title)), (me, them) = (Self.plain(self.artist), Self.plain(artist))
        guard !mine.isEmpty, !theirs.isEmpty, !me.isEmpty, !them.isEmpty, them.contains(me) || me.contains(them) else { return nil }
        return theirs == mine ? 3 : theirs.contains(mine) || mine.contains(theirs) ? 1 : nil
    }
}

/// A site's own trouble, which isn't "there are no words": the song is asked about again.
enum LyricsProblem: Error, Equatable { case refused(Int), unreadable, resting }

/// The sites that have songs' words, one function each (Android's LyricsSource classes). Nil says that the site was asked and has none; what goes wrong is thrown.
struct LyricsSites: Sendable {
    let send: Send
    let version: String

    private var agent: String { "Stash/\(version) (iPhone)" }

    /// The answer to a question, or nil for "not found".
    private func get(_ address: String, _ query: [(String, String)] = [], agent: String? = nil, wait: Double) async throws -> Data? {
        var parts = URLComponents(string: address)
        if !query.isEmpty { parts?.queryItems = query.map { URLQueryItem(name: $0.0, value: $0.1) } }
        // A plus in a query is a space to these sites.
        let escaped = parts?.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        parts?.percentEncodedQuery = escaped
        guard let url = parts?.url else { throw LyricsProblem.unreadable }
        var request = URLRequest(url: url, timeoutInterval: wait)
        request.setValue(agent ?? self.agent, forHTTPHeaderField: "User-Agent")
        let (data, response) = try await send(request)
        if response.statusCode == 404 { return nil }
        guard (200..<300).contains(response.statusCode) else { throw LyricsProblem.refused(response.statusCode) }
        return data
    }

    // MARK: LRCLIB: each line with its time, or plain

    func lrclib(_ song: WordsWanted) async throws -> Lyrics? {
        let agent = "Stash/\(version) (https://github.com/rawnaldclark/stash-ios)", site = "https://lrclib.net/api/"
        func lyrics(_ row: JSON) -> Lyrics { Lyrics(plain: row["plainLyrics"]?.text, lrc: row["syncedLyrics"]?.text, isInstrumental: row["instrumental"] == .bool(true), source: "lrclib") }
        // Not the album: one that is spelled another way would be "not found".
        if let seconds = song.seconds, let data = try await get(site + "get", [("track_name", song.title), ("artist_name", song.artist), ("duration", "\(seconds)")], agent: agent, wait: 20) {
            guard let row = JSON(data) else { throw LyricsProblem.unreadable }
            return lyrics(row)
        }
        guard let data = try await get(site + "search", [("q", "\(song.artist) \(song.title)")], agent: agent, wait: 20) else { return nil }
        guard let rows = JSON(data)?.array else { throw LyricsProblem.unreadable }
        let wanted = "\(song.artist) \(song.title)".lowercased()
        let near = rows.compactMap { row -> (JSON, Double)? in
            if let mine = song.seconds, let theirs = row["duration"]?.number, abs(theirs - Double(mine)) > 5.99 { return nil }
            return (row, Self.likeness(wanted, "\(row["artistName"]?.string ?? "") \(row["trackName"]?.string ?? "")".lowercased()))
        }
        return near.max { $0.1 < $1.1 }.flatMap { $0.1 >= 0.85 ? lyrics($0.0) : nil }
    }

    /// Jaro and Winkler's measure of two names, 0 to 1.
    static func likeness(_ a: String, _ b: String) -> Double {
        let (a, b) = (Array(a), Array(b))
        if a == b { return 1 }
        if a.isEmpty || b.isEmpty { return 0 }
        let reach = max(max(a.count, b.count) / 2 - 1, 0)
        var inA = [Bool](repeating: false, count: a.count), inB = [Bool](repeating: false, count: b.count), same = 0.0
        for i in a.indices {
            let from = max(0, i - reach), to = min(i + reach + 1, b.count)
            if from < to, let j = (from..<to).first(where: { !inB[$0] && b[$0] == a[i] }) { (inA[i], inB[j]) = (true, true); same += 1 }
        }
        if same == 0 { return 0 }
        let first = a.indices.filter { inA[$0] }.map { a[$0] }, second = b.indices.filter { inB[$0] }.map { b[$0] }
        let swapped = Double(zip(first, second).filter { $0 != $1 }.count) / 2
        let jaro = (same / Double(a.count) + same / Double(b.count) + (same - swapped) / same) / 3
        return jaro + Double(zip(a, b).prefix(4).prefix { $0 == $1 }.count) * 0.1 * (1 - jaro)
    }

    // MARK: Apple's: each word with its time

    /// Which of Apple's songs it is, by its public search.
    func appleID(_ song: WordsWanted, wait: Double) async throws -> String? {
        if WordsWanted.plain(song.title).isEmpty { return nil }
        guard let data = try await get("https://itunes.apple.com/search", [("term", "\(song.title) \(song.artist)"), ("media", "music"), ("entity", "song"), ("limit", "10")], wait: wait) else { return nil }
        guard let rows = JSON(data)?["results"]?.array else { throw LyricsProblem.unreadable }
        var best: (id: String, score: Int)?
        for row in rows {
            guard let id = row["trackId"]?.number, var score = song.fits(title: row["trackName"]?.string ?? "", artist: row["artistName"]?.string ?? "") else { continue }
            if let mine = song.seconds, let theirs = row["trackTimeMillis"]?.number, theirs > 0 {
                let apart = abs(Double(mine) - theirs / 1000)
                if apart > 8 { continue }
                score += apart <= 3 ? 2 : 1
            }
            if score > best?.score ?? 0 { best = ("\(Int(id))", score) }
        }
        return best?.id
    }

    /// What was made ready before. That is quick; asking for it afresh takes the site up to a minute, and makes it ready for the next time.
    func appleReady(_ id: String) async -> Lyrics? { (try? await get("https://lyrics.paxsenix.org/apple-music/cache/\(id)", wait: 4)).flatMap { $0 }.flatMap { Self.timed($0, "apple-ttml") } }

    func apple(_ id: String, wait: Double) async throws -> Lyrics? {
        guard let data = try await get("https://lyrics.paxsenix.org/apple-music/lyrics", [("id", id), ("ttml", "true")], wait: wait) else { return nil }
        if let lyrics = Self.timed(data, "apple-ttml") { return lyrics }
        // At times it stands inside JSON, under one name or another.
        guard let json = JSON(data) else { return nil }
        for place in [json, json["data"], json["result"]].compactMap({ $0 }) + (json.array ?? []) {
            if let type = place["type"]?.text, type.uppercased() != "TTML" { continue }
            for key in ["ttml", "data", "lyrics", "content", "xml"] { if let text = place[key]?.text, let lyrics = Self.timed(Data(text.utf8), "apple-ttml") { return lyrics } }
        }
        return nil
    }

    private static func timed(_ data: Data, _ source: String) -> Lyrics? {
        let text = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\u{FEFF}", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.hasPrefix("<"), let lines = TTML.read(text) else { return nil }
        return Lyrics(plain: TTML.plain(lines), lrc: TTML.lrc(lines), ttml: text, source: source)
    }

    // MARK: lrc.red and Binimum: each word with its time, by the recording's own number

    /// The number of the recording that has a time for each word. It is used for this alone: a search by name is no proof of which recording a song is.
    func recording(_ song: WordsWanted, wait: Double) async throws -> String? {
        if WordsWanted.plain(song.title).isEmpty || WordsWanted.plain(song.artist).isEmpty { return nil }
        guard let data = try await get("https://lrc.red/api/v1", [("track", song.title), ("artist", song.artist)], wait: wait) else { return nil }
        // A page instead of an answer: something stands in front of it.
        guard let json = JSON(data) else { throw LyricsProblem.unreadable }
        var best: (id: String, score: Int)?
        for row in json["results"]?.array ?? [] {
            guard row["timing_type"]?.string?.lowercased() == "word", let id = row["isrc"]?.string?.trimmingCharacters(in: .whitespaces).uppercased(), id.count == 12, id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }),
                  var score = song.fits(title: row["track_name"]?.string ?? "", artist: row["artist_name"]?.string ?? "") else { continue }
            if let mine = song.seconds, let theirs = row["duration"]?.number, theirs > 0 {
                let apart = abs(Double(mine) - theirs)
                if apart > 5 { continue }
                score += apart <= 2 ? 2 : 1
            }
            if !song.album.isEmpty, WordsWanted.plain(row["album_name"]?.string ?? "") == WordsWanted.plain(song.album) { score += 1 }
            if score > best?.score ?? 0 { best = (id, score) }
        }
        return best?.id
    }

    enum Shelf: String, CaseIterable { case lrcRed = "lrc-red", binimum }

    /// Only with a time for each word: one with times for its lines would take the place of better ones.
    func words(_ recording: String, from shelf: Shelf, wait: Double) async throws -> Lyrics? {
        let address = shelf == .lrcRed ? "https://lrc.red/s/\(recording).ttml" : "https://lyrics-storage.binimum.org/\(recording).ttml"
        guard let data = try await get(address, wait: wait) else { return nil }
        let text = String(decoding: data, as: UTF8.self)
        if text.lowercased().hasPrefix("<!doctype html") || text.lowercased().hasPrefix("<html") { throw LyricsProblem.unreadable }
        return TTML.isWordTimed(text.replacingOccurrences(of: "\u{FEFF}", with: "")) ? Self.timed(data, shelf.rawValue) : nil
    }

    // MARK: KuGou: each line with its time
    // Ported, as on Android, from YumaPlayer (MuwMix) and ArchiveTune (Rukamori), GPL-3.0: moe.rukamori.archivetune.kugou.KuGou.

    func kugou(_ song: WordsWanted) async throws -> Lyrics? {
        if WordsWanted.plain(song.title).isEmpty || WordsWanted.plain(song.artist).isEmpty { return nil }
        let browser = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36"
        func ask(_ address: String, _ query: [(String, String)]) async throws -> JSON {
            guard let data = try await get(address, query, agent: browser, wait: 15) else { throw LyricsProblem.refused(404) }
            guard let json = JSON(data) else { throw LyricsProblem.unreadable }
            return json
        }
        let title = Self.brackets.reduce(song.title) { $0.replacing($1, "") }.replacing(#"\s+"#, " ").trimmingCharacters(in: .whitespaces)
        let artist = song.artist.replacingOccurrences(of: ", ", with: "、").replacingOccurrences(of: " & ", with: "、").replacingOccurrences(of: ".", with: "").replacing(#"[(（].*?[)）]"#, "").trimmingCharacters(in: .whitespaces)
        let words = "\(title) - \(artist)"
        func sheets(_ query: [(String, String)]) async throws -> [JSON] {
            let found = try await ask("https://lyrics.kugou.com/search", [("ver", "1"), ("man", "yes"), ("client", "pc")] + query)["candidates"]?.array ?? []
            // Its own editors' come first; the others are what people sent in.
            let named = found.filter { Self.isSame(song, $0["song"]?.string ?? "", $0["singer"]?.string ?? "") }, own = "官方推荐歌词"
            return named.filter { $0["product_from"]?.string == own } + named.filter { $0["product_from"]?.string != own }
        }
        var sheet: JSON?
        let songs = try await ask("https://mobileservice.kugou.com/api/v3/search/song", [("version", "9108"), ("plat", "0"), ("pagesize", "8"), ("showtype", "0"), ("keyword", words)])["data"]?["info"]?.array ?? []
        for found in songs where Self.isSame(song, found["songname"]?.string ?? "", found["singername"]?.string ?? "") {
            if let mine = song.seconds, abs((found["duration"]?.number ?? 0) - Double(mine)) > 8 { continue }
            guard let hash = found["hash"]?.text else { continue }
            sheet = try await sheets([("hash", hash)]).first
            if sheet != nil { break }
        }
        if sheet == nil { sheet = try await sheets((song.seconds.map { [("duration", "\($0 * 1000)")] } ?? []) + [("keyword", words)]).first }
        guard let sheet, let id = sheet["id"]?.string ?? sheet["id"]?.number.map({ "\(Int($0))" }) else { return nil }
        let file = try await ask("https://lyrics.kugou.com/download", [("fmt", "lrc"), ("charset", "utf8"), ("client", "pc"), ("ver", "1"), ("id", id), ("accesskey", sheet["accesskey"]?.string ?? "")])
        guard let content = file["content"]?.text, let data = Data(base64Encoded: content) else { throw LyricsProblem.unreadable }
        let lrc = Self.withoutCredits(String(decoding: data, as: UTF8.self)), plain = LRC.plain(lrc)
        // An instrumental's sheet asks the listener to enjoy the music, and nothing more.
        let says = plain.components(separatedBy: "\n").map { $0.replacing(#"[\p{Z}\s\p{P}]+"#, "") }.filter { !$0.isEmpty }
        if says.allSatisfy({ $0.range(of: "^(?:此歌曲为没有填词的)?纯音乐请(?:您)?欣赏$", options: .regularExpression) != nil }) { return nil }
        return Lyrics(plain: plain, lrc: lrc, source: "kugou")
    }

    private static let brackets = [#"\(.*?\)"#, "（.*?）", "「.*?」", "『.*?』", "<.*?>", "《.*?》", "〈.*?〉", "＜.*?＞", #"\[.*?\]"#]

    /// KuGou answers any words with something, so a title and an artist are held against the song's. One of them may be in another script, and then the other has to be the same.
    static func isSame(_ song: WordsWanted, _ title: String, _ artist: String) -> Bool {
        enum Match { case same, otherScript, different }
        func match(_ theirs: String, _ mine: String) -> Match {
            let (a, b) = (WordsWanted.plain(theirs), WordsWanted.plain(mine))
            if a.isEmpty || b.isEmpty { return .different }
            if a.contains(b) || b.contains(a) { return .same }
            func isLatin(_ s: String) -> Bool { s.contains { $0.isASCII && $0.isLetter } }
            return isLatin(a) == isLatin(b) ? .different : .otherScript
        }
        let both = [match(title, song.title), match(artist, song.artist)]
        return !both.contains(.different) && both.contains(.same)
    }

    /// The lines that have a time, without the ones at either end that say who wrote, played and recorded the song.
    static func withoutCredits(_ text: String) -> String {
        let lines = text.replacingOccurrences(of: "&apos;", with: "'").components(separatedBy: .newlines).filter { $0.range(of: #"^\[\d\d:\d\d\.\d{2,3}\]"#, options: .regularExpression) != nil }
        let credit = #"(?i)^\[\d\d:\d\d\.\d{2,3}\]\s*(?:[\p{Han}\p{Hangul}]{1,6}|(?:lyrics?|lyricist|words|music|composer|composed|written|producer|produced|arranger|arranged|arrangement|mix|mixed|mixing|master|mastered|mastering|vocals?|guitars?|bass|drums|keys|keyboards?|piano|strings|engineer|engineered|recorded|recording|artist|album|title|song|feat|ft|op|sp)(?:\s+by)?)\s*[:：].+"#
        func isCredit(_ line: String) -> Bool { line.range(of: credit, options: .regularExpression) != nil }
        // Never past the middle: a short song's last credit doesn't take its words along.
        let region = min(30, lines.count / 2), head = lines.prefix(region).lastIndex(where: isCredit).map { $0 + 1 } ?? 0
        let tail = lines.suffix(region).firstIndex(where: isCredit).map { lines.count - $0 } ?? 0
        return lines.dropFirst(head).dropLast(tail).joined(separator: "\n")
    }
}
