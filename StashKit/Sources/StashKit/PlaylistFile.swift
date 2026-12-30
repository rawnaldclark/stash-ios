import Foundation

/// A playlist file that another app or service wrote (Android's PlaylistFileParser, issue #61): spreadsheets from Exportify, TuneMyMusic and Soundiiz, Apple Music's exported text, M3U,
/// M3U8 and PLS from players, XSPF, and plain "Artist - Title" lists. What it holds says which it is, and its ending only when that says nothing: Apple Music's .txt is really a
/// spreadsheet.
public struct PlaylistFile: Equatable, Sendable {
    enum Format { case m3u, pls, xspf, csv, text }
    /// What a file has, for the listener to look at: its songs, or the one link it holds, which is opened as if it were pasted.
    public enum Found: Equatable, Sendable { case songs(FoundLink), link(MusicLink) }

    /// The name it gives itself.
    var title: String?
    var format: Format
    /// In their order, at most two thousand. One whose Spotify track is known has "spotify:" and its id for an id; any other has its words.
    var songs: [RemoteTrack]
    /// It had more than that.
    var isCut: Bool
    /// The links it holds when it names no songs, each once.
    var links: [MusicLink]

    static let mostSongs = 2_000
    /// Two thousand songs of the widest export, Apple Music's in UTF-16, take about half of it.
    static let mostBytes = 4 << 20

    /// Reads the file, or as much of it as counts.
    public static func open(_ file: URL) throws -> Found {
        let bytes: [UInt8]
        do {
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            let head = try handle.read(upToCount: 4 << 10) ?? Data()
            // A song or a video is read no further.
            if PlaylistFileText.isMedia([UInt8](head)) { throw LinkTrouble.fileSaysNothing }
            bytes = [UInt8](head) + (try handle.read(upToCount: mostBytes + 1 - head.count) ?? Data())
        } catch let trouble as LinkTrouble { throw trouble } catch { throw LinkTrouble.cantOpenFile }
        return try found(Self(Array(bytes.prefix(mostBytes)), name: file.lastPathComponent, isCut: bytes.count > mostBytes), in: file.lastPathComponent)
    }

    static func found(_ file: Self, in name: String?) throws -> Found {
        if file.songs.isEmpty {
            guard let link = file.links.first else { throw LinkTrouble.fileSaysNothing }
            guard file.links.count == 1 else { throw LinkTrouble.fileHasLinks }
            return .link(link)
        }
        let name = file.name(in: name)
        return .songs(FoundLink(kind: .playlist, name: name, by: "From a file", service: "", songs: file.songs, isPartial: file.isCut, files: FoundLink.fileSongs, ref: ref(name)))
    }

    init(_ bytes: [UInt8], name: String?, isCut: Bool = false) {
        let ending = name.map { ($0 as NSString).pathExtension.lowercased() }
        // An .m3u8 is UTF-8 by definition: a stray byte in one is a typo, never a sign of a code page.
        let whole = PlaylistFileText.decode(bytes, isCut: isCut, isUTF8: ending == "m3u8")
        format = Self.format(of: whole, ending)
        // The line that a cut file stops in is half a line: never a song. XSPF's whole tracks are found as they are.
        let text = isCut && format != .xspf ? whole.lastIndex(of: "\n").map { String(whole[..<$0]) } ?? "" : whole
        // One too many says that there was more.
        let most = Self.mostSongs + 1, read: (title: String?, songs: [RemoteTrack])
        switch format {
        case .m3u: read = Self.m3u(text, most)
        case .pls: read = (nil, Self.pls(text, most))
        case .xspf: read = Self.xspf(text, most)
        case .csv: read = SheetPlaylist.read(text, most)
        case .text: read = (nil, Self.list(text, most))
        }
        title = read.title.flatMap { Self.clean($0).nilIfEmpty }
        songs = Array(read.songs.prefix(Self.mostSongs))
        self.isCut = isCut || read.songs.count > Self.mostSongs
        links = songs.isEmpty ? Array(text.split(separator: "\n").lazy.compactMap { MusicLink.find(in: String($0)) }.prefix(Self.mostSongs)).unique { $0 } : []
    }

    private static func format(of text: String, _ ending: String?) -> Format {
        let head = String(text.drop { $0.isWhitespace }.prefix(64 << 10)), start = head.prefix(16).lowercased()
        if start.hasPrefix("#extm3u") || head.has(#"(?im)^\s*#EXTINF:"#) { return .m3u }
        if start.hasPrefix("[playlist]") { return .pls }
        if start.hasPrefix("<"), head.has(#"(?i)<(?:[\w.-]+:)?trackList\b|xspf\.org/ns"#) { return .xspf }
        if SheetPlaylist.isOne(head) { return .csv }
        switch ending {
        case "m3u", "m3u8": return .m3u
        case "pls": return .pls
        case "xspf": return .xspf
        case "csv", "tsv": return .csv
        default: return .text
        }
    }

    // MARK: What it is called, and where it goes

    /// The name it gives itself, unless that is one a player gives every playlist, then its file's, then whatever it had.
    func name(in file: String?) -> String { (title.map(Self.isAnyName) == false ? title : nil) ?? file.flatMap(Self.name(ofFile:)) ?? title ?? Self.unnamed }

    static let unnamed = "Imported playlist"

    /// It says nothing about which playlist this is: "Playlist", which VLC writes into every one in the listener's language, "Untitled", "New playlist 2".
    static func isAnyName(_ name: String) -> Bool { anyNames.contains(SongMatch.fold(name).replacing(#"\s*\d+$"#, "")) }
    private static let anyNames = Set([
        "Playlist", "Playlists", "Untitled", "Untitled playlist", "Unnamed", "Unnamed playlist", "New playlist", "My playlist", unnamed, "Liste de lecture", "Wiedergabeliste",
        "Lista de reproducción", "Lista de reprodução", "Lista di riproduzione", "Afspeellijst", "Spellista", "Spilleliste", "Afspilningsliste", "Soittolista", "Lista odtwarzania",
        "Seznam skladeb", "Çalma listesi", "Плейлист", "Список воспроизведения", "Список відтворення", "プレイリスト", "播放列表", "재생 목록",
    ].map(SongMatch.fold))

    /// Without its ending or a browser's mark of a second copy, with spaces for underscores: "road_trip (1).csv", which is Exportify's file for "Road Trip", is "Road trip".
    static func name(ofFile file: String) -> String? {
        let words = file.trimmingCharacters(in: .whitespaces).replacing(#"\.[A-Za-z0-9]{1,5}$"#, "").replacing(#"\s*\(\d{1,3}\)$"#, "").replacing("_", " ").replacing(#"\s+"#, " ").trimmingCharacters(in: .whitespaces)
        guard let first = words.first else { return nil }
        return words == words.lowercased() ? first.uppercased() + words.dropFirst() : words
    }

    /// The first playlist that a file of this name would go into, however its name is written.
    static func ref(_ name: String) -> String { "link:file:" + (SongMatch.fold(name).nilIfEmpty ?? name.trimmingCharacters(in: .whitespaces)) }

    // MARK: Shared by the readers

    /// Nil without a title or an artist.
    static func song(_ title: String, by artist: String, album: String? = nil, ms: Int? = nil, spotify: String? = nil) -> RemoteTrack? {
        let title = clean(title), artist = clean(artist)
        guard !title.isEmpty, !artist.isEmpty else { return nil }
        return RemoteTrack(id: spotify.map { "spotify:\($0)" } ?? "\(SongMatch.fold(artist))|\(SongMatch.fold(title))", title: title, artists: [artist], album: album.map(clean) ?? "",
                           durationMs: ms.flatMap { (1...86_400_000).contains($0) ? $0 : nil } ?? 0)
    }

    /// One line, without what can't be seen, and not longer than a title is anywhere.
    static func clean(_ text: String) -> String {
        String(text.replacing(#"[\u200B-\u200F\u202A-\u202E\u2060-\u2064\u2066-\u2069\uFEFF]"#, "").replacing(#"[\s\p{Cc}]+"#, " ").trimmingCharacters(in: .whitespaces).prefix(300))
    }

    /// " - " with any dash, and room around it: "Jay-Z" is no two halves.
    private static let dash = #"\s+[-\u2013\u2014]\s+"#

    /// "Artist - Title", split at the first dash, since a title may have one of its own. Where the file named the artist already and the words end with it, they are "Title - Artist".
    static func halves(_ words: String, knowing artist: String? = nil) -> (artist: String, title: String)? {
        func trim(_ s: Substring) -> String { s.trimmingCharacters(in: .whitespaces) }
        guard let first = words.range(of: dash, options: .regularExpression) else { return nil }
        if let known = artist.flatMap({ SongMatch.fold($0).nilIfEmpty }) {
            var last = first
            while let next = words.range(of: dash, options: .regularExpression, range: last.upperBound..<words.endIndex) { last = next }
            let tail = trim(words[last.upperBound...])
            if SongMatch.fold(tail) == known, SongMatch.fold(trim(words[..<first.lowerBound])) != known {
                let title = trim(words[..<last.lowerBound])
                return title.isEmpty ? nil : (tail, title)
            }
        }
        let artist = trim(words[..<first.lowerBound]), title = trim(words[first.upperBound...])
        return artist.isEmpty || title.isEmpty ? nil : (artist, title)
    }

    /// What a song's place says when nothing else does: its file's name, read as "Artist - Title". A path alone doesn't say who the artist is.
    static func halves(ofPlace place: String) -> (artist: String, title: String)? {
        var path = place
        if place.contains("://") || place.lowercased().hasPrefix("file:") {
            path = String(place.prefix { $0 != "?" && $0 != "#" })
            path = path.removingPercentEncoding ?? path
        }
        while let last = path.last, last == "/" || last == "\\" { path.removeLast() }
        let name = path.split { $0 == "/" || $0 == "\\" }.last.map(String.init) ?? ""
        // "1-02 ", "02 - ", "02. ", "02_" and "02 " in front are a track's number. "99 Problems" isn't.
        return halves(name.replacing(#"\.[A-Za-z0-9]{2,5}$"#, "").replacing(#"^(?:\d{1,2}-\d{1,3}\s+|\d{1,3}\s*[-._)]\s*|0\d\s+)"#, "").replacing("_", " ").trimmingCharacters(in: .whitespaces))
    }

    /// A Spotify track's id from its address, or a bare one when [isBare].
    static func spotify(_ text: String?, isBare: Bool = false) -> String? {
        guard let text = text?.trimmingCharacters(in: .whitespaces), !text.isEmpty else { return nil }
        return text.firstMatch(#"(?:spotify:track:|open\.spotify\.com/(?:intl-[A-Za-z-]+/)?track/)([A-Za-z0-9]{22})"#) ?? (isBare ? text.firstMatch("^([A-Za-z0-9]{22})$") : nil)
    }

    /// A length as exports write it: "3:45" or "1:02:03", milliseconds when [isMs] says so, or else seconds, unless the number is too big for those.
    static func length(_ text: String?, isMs: Bool) -> Int? {
        guard let text = text?.trimmingCharacters(in: .whitespaces), !text.isEmpty else { return nil }
        var ms: Double
        if text.contains(":") {
            let parts = text.split(separator: ":", omittingEmptySubsequences: false).map { Double($0.trimmingCharacters(in: .whitespaces)) }
            guard parts.count <= 3, !parts.contains(nil) else { return nil }
            ms = parts.reduce(0) { $0 * 60 + ($1 ?? 0) } * 1000
        } else {
            guard let n = Double(text), n.isFinite, n > 0 else { return nil }
            ms = isMs || n >= tooManySeconds ? n : n * 1000
        }
        ms.round()
        return (1...86_400_000).contains(ms) ? Int(ms) : nil
    }

    /// No song runs ten hours.
    static let tooManySeconds = 36_000.0

    private static func ms(ofSeconds seconds: Double?) -> Int? { seconds.flatMap { $0 > 0 && $0 < 86_400 ? Int(($0 * 1000).rounded()) : nil } }

    private static func lines(_ text: String) -> LazyMapSequence<[Substring], String> { text.split(separator: "\n").lazy.map { $0.trimmingCharacters(in: .whitespaces) } }

    // MARK: A list

    /// A song a line: "Artist - Title", numbered or not. A line that names no artist is passed over, and one that is a path or an address is read from its file's name.
    private static func list(_ text: String, _ most: Int) -> [RemoteTrack] {
        var songs: [RemoteTrack] = []
        for line in lines(text) where !line.isEmpty {
            if songs.count >= most { break }
            // A list's number has a point or a bracket after it. "10cc" and "50 Cent" have none.
            let found = line.has(#"^(?:[A-Za-z][A-Za-z0-9+.-]*://|file:|[A-Za-z]:\\|\\\\|/)"#) ? halves(ofPlace: line) : halves(line.replacing(#"^\d{1,4}\s*[.)]\s+"#, ""))
            if let found, let song = song(found.title, by: found.artist) { songs.append(song) }
        }
        return songs
    }

    // MARK: M3U

    /// `#EXTINF:<seconds>,Artist - Title` before each song's path, `#PLAYLIST:` for the name, and now and then `#EXTALB:` and `#EXTART:`, which stand until the file names another.
    private static func m3u(_ text: String, _ most: Int) -> (String?, [RemoteTrack]) {
        var name: String?, album: String?, artist: String?, about: (ms: Int?, words: String)?
        var songs: [RemoteTrack] = []
        func add(_ place: String?) {
            let words = about?.words ?? ""
            guard let found = halves(words, knowing: artist) ?? artist.flatMap({ words.isEmpty ? nil : ($0, words) }) ?? place.flatMap(halves(ofPlace:)) else { return }
            if let song = song(found.title, by: found.artist, album: album, ms: about?.ms) { songs.append(song) }
        }
        for line in lines(text) where !line.isEmpty {
            if songs.count >= most { break }
            guard line.hasPrefix("#") else {
                add(line)
                about = nil
                continue
            }
            let parts = line.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false), value = parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespaces) : ""
            switch parts[0].uppercased() {
            case "#EXTINF":
                // One with no place after it is a song of its own.
                if about != nil { add(nil) }
                about = info(value)
            case "#PLAYLIST": name = name ?? value.nilIfEmpty
            case "#EXTALB": album = value.nilIfEmpty
            case "#EXTART": artist = value.nilIfEmpty
            default: break
            }
        }
        if songs.count < most, about != nil { add(nil) }
        return (name, songs)
    }

    /// The words start after the first comma that isn't in quotes: `240 tvg-name="Hello, World",Massive Attack - Teardrop`.
    private static func info(_ value: String) -> (Int?, String) {
        var isQuoted = false
        let comma = value.firstIndex { c in
            if c == "\"" { isQuoted.toggle() }
            return c == "," && !isQuoted
        }
        let head = value[..<(comma ?? value.endIndex)].trimmingCharacters(in: .whitespaces).split(separator: " ").first.map(String.init)
        return (ms(ofSeconds: head.flatMap(Double.init)), comma.map { value[value.index(after: $0)...].trimmingCharacters(in: .whitespaces) } ?? "")
    }

    // MARK: PLS

    /// Numbered `File1=`, `Title1=` and `Length1=`, in the order of their numbers.
    private static func pls(_ text: String, _ most: Int) -> [RemoteTrack] {
        var entries: [Int: (file: String?, title: String?, seconds: Double?)] = [:]
        for line in lines(text) {
            guard let kind = line.firstMatch(#"(?i)^(File|Title|Length)\d{1,6}\s*="#)?.lowercased(), let n = line.firstMatch(#"^[A-Za-z]+(\d{1,6})"#).flatMap(Int.init), let mark = line.firstIndex(of: "=") else { continue }
            // Nobody's file makes a million of them.
            if entries[n] == nil, entries.count > most { continue }
            let value = line[line.index(after: mark)...].trimmingCharacters(in: .whitespaces)
            switch kind {
            case "file": entries[n, default: (nil, nil, nil)].file = value
            case "title": entries[n, default: (nil, nil, nil)].title = value
            default: entries[n, default: (nil, nil, nil)].seconds = Double(value)
            }
        }
        return Array(entries.sorted { $0.key < $1.key }.lazy.compactMap { _, e in
            (e.title.flatMap { halves($0) } ?? e.file.flatMap(halves(ofPlace:))).flatMap { song($0.title, by: $0.artist, ms: ms(ofSeconds: e.seconds)) }
        }.prefix(most))
    }

    // MARK: XSPF

    /// Its elements are looked for in the text, and no XML reader sees it: a document type is never expanded, and a file that was cut short still gives its whole tracks.
    private static func xspf(_ text: String, _ most: Int) -> (String?, [RemoteTrack]) {
        let text = text.replacing(#"(?s)<!--.*?-->"#, "")
        // The playlist's own title comes before its tracks, and each of those has one too.
        let head = String(text[..<(text.range(of: #"(?i)<(?:[\w.-]+:)?track(?:List)?\b"#, options: .regularExpression)?.lowerBound ?? text.endIndex)])
        let songs = text.all(element("track"), most).compactMap { track -> RemoteTrack? in
            func field(_ name: String) -> String? { track.firstMatch(element(name)).flatMap { words($0).trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty } }
            let title = field("title"), by = field("creator")
            var found = title.flatMap { title in by.map { ($0, title) } ?? halves(title) }
            found = found ?? field("location").flatMap(halves(ofPlace:))
            guard let found else { return nil }
            let ids = (track.all(element("identifier"), 9) + track.all(element("location"), 9)).map(words)
            return song(found.1, by: found.0, album: field("album"), ms: length(field("duration"), isMs: true), spotify: ids.lazy.compactMap { spotify($0) }.first)
        }
        return (head.firstMatch(element("title")).map { words($0).trimmingCharacters(in: .whitespacesAndNewlines) }, songs)
    }

    /// With a namespace in front or without one. "track" is neither "trackList" nor "trackNum".
    private static func element(_ name: String) -> String { #"(?is)<(?:[\w.-]+:)?\#(name)(?:\s[^>]*)?>(.*?)</(?:[\w.-]+:)?\#(name)\s*>"# }

    /// An element's words: what is marked as it is, XML's five names and numbers decoded, and any markup in it dropped. No other name means anything here.
    private static func words(_ raw: String) -> String {
        var out = "", rest = raw[...]
        func plain(_ s: Substring) -> String {
            var s = String(s).replacing("<[^>]*>", "")
            guard s.contains("&") else { return s }
            for code in Set(s.all(#"&(#[0-9]{1,7}|#[xX][0-9a-fA-F]{1,6});"#, 9_999)) {
                let number = code.dropFirst().lowercased().hasPrefix("x") ? UInt32(code.dropFirst(2), radix: 16) : UInt32(code.dropFirst())
                if let scalar = number.flatMap(Unicode.Scalar.init) { s = s.replacingOccurrences(of: "&\(code);", with: String(Character(scalar))) }
            }
            for (name, sign) in [("lt", "<"), ("gt", ">"), ("quot", "\""), ("apos", "'"), ("amp", "&")] { s = s.replacingOccurrences(of: "&\(name);", with: sign) }
            return s
        }
        while let start = rest.range(of: "<![CDATA["), let end = rest.range(of: "]]>", range: start.upperBound..<rest.endIndex) {
            out += plain(rest[..<start.lowerBound]) + rest[start.upperBound..<end.lowerBound]
            rest = rest[end.upperBound...]
        }
        return out + plain(rest)
    }
}

extension String {
    func has(_ pattern: String) -> Bool { range(of: pattern, options: .regularExpression) != nil }

    /// What the first group of each match says, at most [most] of them.
    func all(_ pattern: String, _ most: Int) -> [String] {
        guard let pattern = try? NSRegularExpression(pattern: pattern) else { return [] }
        var found: [String] = []
        pattern.enumerateMatches(in: self, range: NSRange(startIndex..., in: self)) { match, _, stop in
            if let match, let range = Range(match.range(at: 1), in: self) { found.append(String(self[range])) }
            if found.count >= most { stop.pointee = true }
        }
        return found
    }
}

/// Exported spreadsheets, read by their first row (Android's CsvPlaylist): Exportify, TuneMyMusic, Soundiiz, Apple Music's exported text, and a plain "Title,Artist". Commas, tabs or
/// semicolons between the fields; one in quotes may hold any of them, line breaks and doubled quotes. A .csv without such a row is read as a list written by hand is: artist, then title.
enum SheetPlaylist {
    private struct Columns { var title, artist: Int, album: Int? = nil, ms: Int? = nil, length: Int? = nil, spotify: Int? = nil, playlist: Int? = nil, isBare = false }

    static func isOne(_ text: String) -> Bool {
        let text = Array(text.unicodeScalars)
        return header(text) != nil
    }

    static func read(_ text: String, _ most: Int) -> (String?, [RemoteTrack]) {
        let text = Array(text.unicodeScalars)
        guard let (separator, columns, start) = header(text) ?? headless(text) else { return (nil, []) }
        var songs: [RemoteTrack] = [], lengths: [String?] = [], playlists: Set<String> = [], at = start
        while at < text.count, songs.count < most {
            let fields = row(text, &at, separator)
            func cell(_ i: Int?) -> String? { i.flatMap { fields.indices.contains($0) ? fields[$0].trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty : nil } }
            // An older Exportify wrote "Tyler\, The Creator", and some join artists without a space.
            guard let title = cell(columns.title), let artist = cell(columns.artist)?.replacingOccurrences(of: "\\,", with: ",").replacing(#"[,;](?=\p{L})"#, ", "),
                  let song = PlaylistFile.song(title, by: artist, album: cell(columns.album), ms: PlaylistFile.length(cell(columns.ms), isMs: true),
                                               spotify: PlaylistFile.spotify(cell(columns.spotify), isBare: columns.isBare)) else { continue }
            songs.append(song)
            lengths.append(cell(columns.length))
            if playlists.count < 2, let playlist = cell(columns.playlist) { playlists.insert(playlist) }
        }
        // A length without a unit is in seconds or in milliseconds all the way down: one too big for seconds says milliseconds, for a short intro's "30000" too.
        let isMs = lengths.contains { ($0.flatMap(Double.init) ?? 0) >= PlaylistFile.tooManySeconds }
        for (i, length) in lengths.enumerated() where songs[i].durationMs == 0 { songs[i].durationMs = PlaylistFile.length(length, isMs: isMs) ?? 0 }
        // One playlist's export names it on every row. A file of several is one list, named by the file.
        return (playlists.count == 1 ? playlists.first : nil, songs)
    }

    /// Where the first row starts, past blank lines and Excel's own "sep=;", and what that names.
    private static func start(_ text: [Unicode.Scalar]) -> (Int, Unicode.Scalar?) {
        let start = text.firstIndex { $0 != "\n" } ?? text.count, end = text[start...].firstIndex(of: "\n") ?? text.count
        var line = String.UnicodeScalarView()
        line.append(contentsOf: text[start..<min(end, start + 20)])
        let hint = String(line).trimmingCharacters(in: .whitespaces).firstMatch(#"(?i)^"?sep=(.)"?$"#)
        return hint.map { (min(end + 1, text.count), $0.unicodeScalars.first) } ?? (start, nil)
    }

    private static func header(_ text: [Unicode.Scalar]) -> (Unicode.Scalar, Columns, Int)? {
        let (start, hint) = start(text)
        for separator in hint.map({ [$0] }) ?? [",", "\t", ";"] {
            var at = start
            if let columns = columns(row(text, &at, separator)) { return (separator, columns, at) }
        }
        return nil
    }

    /// Its separator is the one that splits the most of its first rows. A tab first when two do as well, since no name holds one.
    private static func headless(_ text: [Unicode.Scalar]) -> (Unicode.Scalar, Columns, Int)? {
        let (start, hint) = start(text)
        var best: (separator: Unicode.Scalar, rows: Int)?
        for separator in hint.map({ [$0] }) ?? ["\t", ",", ";"] {
            var at = start, rows = 0, split = 0
            while at < text.count, rows < 20 {
                let filled = row(text, &at, separator).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.count
                if filled > 0 { rows += 1 }
                if filled >= 2 { split += 1 }
            }
            if split > best?.rows ?? 0 { best = (separator, split) }
        }
        return best.map { ($0.separator, Columns(title: 1, artist: 0), start) }
    }

    /// The columns' names, the surest first: "Title" before "Track", which in some files is a number.
    private static func columns(_ header: [String]) -> Columns? {
        guard header.count >= 2 else { return nil }
        let names = header.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " \t\"")).lowercased().replacing(#"\s+"#, " ") }
        func find(_ any: String...) -> Int? { any.lazy.compactMap { names.firstIndex(of: $0) }.first }
        guard let title = find("track name", "title", "song name", "song title", "song", "name", "track title", "track"),
              let artist = find("artist name(s)", "artist name", "artist names", "artist(s)", "artist", "artists", "creator", "performer") else { return nil }
        let bare = find("spotify - id", "spotify id", "spotify_id", "spotify track id")
        return Columns(title: title, artist: artist, album: find("album name", "album", "album title"), ms: find("track duration (ms)", "duration (ms)", "duration_ms", "duration ms", "length (ms)"),
                       length: find("duration", "time", "length", "track duration"), spotify: bare ?? find("track uri", "spotify uri", "spotify track uri", "uri", "spotify url", "spotify link"),
                       playlist: find("playlist name", "playlist"), isBare: bare != nil)
    }

    /// The row at [at], which goes on to the next one.
    private static func row(_ text: [Unicode.Scalar], _ at: inout Int, _ separator: Unicode.Scalar) -> [String] {
        var fields: [String] = [], field = String.UnicodeScalarView(), isQuoted = false
        func end() { fields.append(String(field)); field = .init() }
        while at < text.count {
            let c = text[at]
            at += 1
            if isQuoted {
                if c != "\"" { field.append(c) } else if at < text.count, text[at] == "\"" {
                    field.append(c)
                    at += 1
                } else { isQuoted = false }
            } else if c == "\"", field.allSatisfy({ $0 == " " || $0 == "\t" }) {
                // A quote opens a field only at its start; inside one it is a character.
                field = .init()
                isQuoted = true
            } else if c == separator { end() } else if c == "\n" {
                end()
                return fields
            } else { field.append(c) }
        }
        end()
        return fields
    }
}

/// A playlist as a text file, a song a line, "Artist - Title" (Android's PlaylistTextExport, issue #1111): the list that is read back above, and the one converters take.
public enum PlaylistExport {
    /// A song with no artist is its title alone, and one with no title is left out.
    public static func of(_ songs: [Track]) -> String { songs.compactMap(line).map { $0 + "\n" }.joined() }

    private static func line(_ song: Track) -> String? {
        let artist = oneLine(song.artist), title = oneLine(song.title)
        return title.isEmpty ? nil : artist.isEmpty ? title : "\(artist) - \(title)"
    }

    /// The playlist's name without what a file's can't hold.
    public static func fileName(_ playlist: String) -> String {
        let name = oneLine(playlist.replacing(#"[\\/:*?"<>|\p{Cc}]"#, " ")).trimmingCharacters(in: CharacterSet(charactersIn: ". ")).prefix(100).trimmingCharacters(in: .whitespaces)
        return (name.nilIfEmpty ?? "Playlist") + ".txt"
    }

    private static func oneLine(_ text: String) -> String { text.replacing(#"[\s\p{Cc}]+"#, " ").trimmingCharacters(in: .whitespaces) }
}
