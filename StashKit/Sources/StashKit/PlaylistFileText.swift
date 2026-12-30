import Foundation

/// A playlist file's bytes as text (Android's PlaylistFileText). Exporters disagree on encodings: Apple Music writes UTF-16 with a mark in front and old Mac line endings, M3U8 and most
/// spreadsheets are UTF-8, and an older player's .m3u is in the PC's own code page: Windows-1252, or Windows-1251 on a Russian PC.
enum PlaylistFileText {
    /// Without its mark, every line ending in one line feed. [isCut]: only the start of the file, so a character that the cut split in two is dropped. [isUTF8]: that by its kind.
    static func decode(_ bytes: [UInt8], isCut: Bool = false, isUTF8: Bool = false) -> String {
        let text = raw(bytes, isCut, isUTF8)
        return text.utf8.contains(13) ? text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n") : text
    }

    /// A song, a video, a picture, an archive or a PDF that was picked by mistake: known from its first bytes, and never read as a playlist.
    static func isMedia(_ bytes: [UInt8]) -> Bool {
        func at(_ offset: Int, _ sign: [UInt8]) -> Bool { bytes.count >= offset + sign.count && Array(bytes[offset..<offset + sign.count]) == sign }
        func at(_ offset: Int, _ words: String) -> Bool { at(offset, Array(words.utf8)) }
        return at(0, "ID3") || at(4, "ftyp") || at(0, "RIFF") || at(0, "OggS") || at(0, "fLaC") || at(0, "%PDF") || at(0, [0x50, 0x4B, 0x03, 0x04]) || at(0, [0x89, 0x50, 0x4E, 0x47]) || at(0, [0xFF, 0xD8, 0xFF])
    }

    private static func raw(_ bytes: [UInt8], _ isCut: Bool, _ isUTF8: Bool) -> String {
        if bytes.starts(with: [0xFF, 0xFE]) { return utf16(bytes, from: 2, isBig: false) }
        if bytes.starts(with: [0xFE, 0xFF]) { return utf16(bytes, from: 2, isBig: true) }
        if let isBig = isBigUTF16(bytes) { return utf16(bytes, from: 0, isBig: isBig) }
        let start = bytes.starts(with: [0xEF, 0xBB, 0xBF]) ? 3 : 0, end = max(start, isCut ? wholeEnd(bytes) : bytes.count)
        var valid = 0, stray = 0, i = start
        while i < end {
            let length = length(bytes, i, end)
            if length == 0 { stray += 1 } else if length > 1 { valid += 1 }
            i += max(length, 1)
        }
        if stray == 0 { return String(decoding: bytes[start..<end], as: UTF8.self) }
        // A Russian PC's: Cyrillic letters throughout, hardly any of them forming UTF-8 by chance.
        if !isUTF8, valid < stray, looksCyrillic(bytes) {
            var out = String.UnicodeScalarView()
            for b in bytes[start...] { out.append(scalar(b < 0x80 ? UInt32(b) : b < 0xC0 ? cyrillic[Int(b) - 0x80] : 0x0410 + UInt32(b) - 0xC0)) }
            return String(out)
        }
        // UTF-8 where it is well formed, and any other byte as Windows-1252 has it: a stray "é" in a list that was edited by hand can't turn every "Björk" into "BjÃ¶rk".
        var out: [UInt8] = []
        out.reserveCapacity(end - start + stray * 2)
        i = start
        while i < end {
            let length = length(bytes, i, end)
            if length > 0 { out += bytes[i..<i + length] } else { out += Array(String(Character(scalar(bytes[i] < 0xA0 ? western[Int(bytes[i]) - 0x80] : UInt32(bytes[i])))).utf8) }
            i += max(length, 1)
        }
        return String(decoding: out, as: UTF8.self)
    }

    private static func scalar(_ code: UInt32) -> Unicode.Scalar { Unicode.Scalar(code) ?? "\u{FFFD}" }

    /// How long the well-formed character at [i] is, or 0 when the byte there starts none.
    private static func length(_ b: [UInt8], _ i: Int, _ end: Int) -> Int {
        let c = b[i], length: Int
        switch c {
        case 0x00...0x7F: return 1
        case 0xC2...0xDF: length = 2
        case 0xE0...0xEF: length = 3
        case 0xF0...0xF4: length = 4
        default: return 0
        }
        guard i + length <= end, b[(i + 1)..<(i + length)].allSatisfy({ $0 & 0xC0 == 0x80 }) else { return 0 }
        let next = b[i + 1]
        return (c == 0xE0 && next < 0xA0) || (c == 0xED && next > 0x9F) || (c == 0xF0 && next < 0x90) || (c == 0xF4 && next > 0x8F) ? 0 : length
    }

    /// Where [bytes] end without a character cut in two.
    private static func wholeEnd(_ bytes: [UInt8]) -> Int {
        let n = bytes.count
        var i = n - 1
        while i >= 0, n - i <= 4, bytes[i] & 0xC0 == 0x80 { i -= 1 }
        guard i >= 0, n - i <= 4 else { return n }
        let length = bytes[i] >= 0xF0 ? 4 : bytes[i] >= 0xE0 ? 3 : bytes[i] >= 0xC0 ? 2 : 1
        return n - i < length ? i : n
    }

    private static func utf16(_ bytes: [UInt8], from start: Int, isBig: Bool) -> String {
        let units = stride(from: start, to: bytes.count - 1, by: 2).map { i -> UInt16 in
            let first = UInt16(bytes[i]), second = UInt16(bytes[i + 1])
            return isBig ? first << 8 | second : second << 8 | first
        }
        return String(decoding: units, as: UTF16.self)
    }

    /// UTF-16 without a mark: text that is mostly ASCII has a zero in every other byte. Nil for anything else.
    private static func isBigUTF16(_ bytes: [UInt8]) -> Bool? {
        let n = min(bytes.count, 512) & ~1, pairs = n / 2
        guard n >= 4 else { return nil }
        let even = stride(from: 0, to: n, by: 2).filter { bytes[$0] == 0 }.count, odd = stride(from: 1, to: n, by: 2).filter { bytes[$0] == 0 }.count
        if odd * 10 >= pairs * 7, even * 10 < pairs { return false }
        if even * 10 >= pairs * 7, odd * 10 < pairs { return true }
        return nil
    }

    /// A quarter or more of the letters are past ASCII. Western text has an accented one here and there.
    private static func looksCyrillic(_ bytes: [UInt8]) -> Bool {
        let high = bytes.filter { $0 >= 0xC0 }.count, low = bytes.filter { (0x41...0x5A).contains($0) || (0x61...0x7A).contains($0) }.count
        return high > 0 && high * 4 >= high + low
    }

    /// Windows-1252's 0x80 to 0x9F, and Windows-1251's 0x80 to 0xBF.
    private static let western: [UInt32] = [0x20AC, 0x81, 0x201A, 0x0192, 0x201E, 0x2026, 0x2020, 0x2021, 0x02C6, 0x2030, 0x0160, 0x2039, 0x0152, 0x8D, 0x017D, 0x8F,
                                            0x90, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014, 0x02DC, 0x2122, 0x0161, 0x203A, 0x0153, 0x9D, 0x017E, 0x0178]
    private static let cyrillic: [UInt32] = [0x0402, 0x0403, 0x201A, 0x0453, 0x201E, 0x2026, 0x2020, 0x2021, 0x20AC, 0x2030, 0x0409, 0x2039, 0x040A, 0x040C, 0x040B, 0x040F,
                                             0x0452, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014, 0x98, 0x2122, 0x0459, 0x203A, 0x045A, 0x045C, 0x045B, 0x045F,
                                             0xA0, 0x040E, 0x045E, 0x0408, 0xA4, 0x0490, 0xA6, 0xA7, 0x0401, 0xA9, 0x0404, 0xAB, 0xAC, 0xAD, 0xAE, 0x0407,
                                             0xB0, 0xB1, 0x0406, 0x0456, 0x0491, 0xB5, 0xB6, 0xB7, 0x0451, 0x2116, 0x0454, 0xBB, 0x0458, 0x0405, 0x0455, 0x0457]
}
