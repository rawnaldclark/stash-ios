import Foundation

/// What a FLAC stream says of itself (STREAMINFO, 34 bytes).
public struct FlacFacts: Equatable, Sendable {
    /// The fewest and the most samples a frame holds; the same for a stream whose frames are all of one length.
    public let shortest: Int
    public let longest: Int
    /// The most bytes a frame takes; 0 when it isn't said.
    public let largest: Int
    public let sampleRate: Int
    public let channels: Int
    public let bitDepth: Int
    /// How many samples each channel has; 0 when it isn't said, as in a stream that comes in pieces.
    public let samples: Int
    /// The MD5 of the sound before it was packed; all zeros when it isn't said.
    let md5: [UInt8]

    init?(_ b: [UInt8]) {
        guard b.count >= 34 else { return nil }
        func be(_ at: Int, _ count: Int) -> Int { b[at..<at + count].reduce(0) { $0 << 8 | Int($1) } }
        shortest = be(0, 2)
        longest = be(2, 2)
        largest = be(7, 3)
        sampleRate = be(10, 3) >> 4
        channels = Int(b[12] >> 1 & 7) + 1
        bitDepth = (Int(b[12] & 1) << 4 | Int(b[13] >> 4)) + 1
        samples = Int(b[13] & 0x0F) << 32 | be(14, 4)
        md5 = Array(b[18..<34])
        guard sampleRate > 0, longest > 0, (4...32).contains(bitDepth) else { return nil }
    }
}

/// Unpacks FLAC frames (RFC 9639). iOS plays FLAC from files only, and a song that streams isn't one yet.
///
/// A frame says nowhere how long it is: it ends where its last sample does. So frames are read one after the other, and one that isn't
/// all there yet is read again once more has come.
public struct FlacDecoder: Sendable {
    /// A frame's sound: each channel's samples, as whole numbers of [bitDepth] bits.
    public struct Frame: Equatable, Sendable {
        /// Where in the song it begins, in samples.
        public let first: Int
        public let bitDepth: Int
        public var channels: [[Int32]]
        public var count: Int { channels.first?.count ?? 0 }
    }

    public enum Problem: Error, Equatable, Sendable {
        /// The frame isn't all there.
        case unfinished
        /// What is there isn't a frame, or it is damaged.
        case damaged
    }

    public let facts: FlacFacts
    public init(facts: FlacFacts) { self.facts = facts }

    /// The frame that begins at [at], and the place after it.
    public func frame(_ data: [UInt8], at: Int = 0) throws -> (frame: Frame, end: Int) {
        try data.withUnsafeBufferPointer { b in
            let head = try Head(b, at, facts)
            var bits = Bits(b, from: head.end)
            var channels = [[Int32]](repeating: [Int32](repeating: 0, count: head.count), count: head.channels)
            for n in 0..<head.channels {
                // The difference between two channels needs a bit more than they do.
                let isSide = head.stereo == .leftSide && n == 1 || head.stereo == .rightSide && n == 0 || head.stereo == .midSide && n == 1
                try channels[n].withUnsafeMutableBufferPointer { try Self.channel(&bits, depth: head.bitDepth + (isSide ? 1 : 0), into: $0) }
            }
            bits.align()
            let end = bits.byte
            guard end + 2 <= b.count else { throw Problem.unfinished }
            guard CRC.sixteen(b, at..<end) == UInt16(b[end]) << 8 | UInt16(b[end + 1]) else { throw Problem.damaged }
            head.stereo.join(&channels)
            return (Frame(first: head.first, bitDepth: head.bitDepth, channels: channels), end + 2)
        }
    }

    /// Where the next whole frame begins at or after [from], and which sample it begins with: how a place in the middle of a file is found.
    /// Nil when there is none that can be told for sure.
    public func next(in data: [UInt8], from: Int) -> (at: Int, first: Int)? {
        data.withUnsafeBufferPointer { b in
            var at = from
            while at + 6 < b.count {
                // Two bytes start each frame, and a check over its first few follows them. Sound can look like both by chance, about once in
                // twenty megabytes: only a frame that can be unpacked, with the check at its end, is one.
                if b[at] == 0xFF, b[at + 1] & 0xFE == 0xF8, let head = try? Head(b, at, facts), (try? frame(data, at: at)) != nil { return (at, head.first) }
                at += 1
            }
            return nil
        }
    }

    // MARK: A frame's start

    enum Stereo {
        case apart, leftSide, rightSide, midSide

        /// The two channels from one of them, or their middle, and their difference.
        func join(_ channels: inout [[Int32]]) {
            guard self != .apart, channels.count == 2 else { return }
            var (one, two) = (channels[0], channels[1])
            // Let go here first, so neither is copied when it is written to.
            channels = []
            one.withUnsafeMutableBufferPointer { a in
                two.withUnsafeMutableBufferPointer { b in
                    switch self {
                    case .apart: break
                    case .leftSide: for n in 0..<a.count { b[n] = a[n] &- b[n] }
                    case .rightSide: for n in 0..<a.count { a[n] = a[n] &+ b[n] }
                    case .midSide:
                        for n in 0..<a.count {
                            let side = b[n], middle = a[n] &<< 1 | side & 1
                            a[n] = (middle &+ side) &>> 1
                            b[n] = (middle &- side) &>> 1
                        }
                    }
                }
            }
            channels = [one, two]
        }
    }

    struct Head {
        let first, count, sampleRate, bitDepth, channels: Int
        let stereo: Stereo
        /// The place after it.
        let end: Int

        init(_ b: UnsafeBufferPointer<UInt8>, _ at: Int, _ facts: FlacFacts) throws {
            guard at + 5 <= b.count else { throw Problem.unfinished }
            guard b[at] == 0xFF, b[at + 1] & 0xFE == 0xF8 else { throw Problem.damaged }
            let size = b[at + 2] >> 4, rate = b[at + 2] & 0x0F, layout = b[at + 3] >> 4, depth = b[at + 3] >> 1 & 7
            guard size != 0, rate != 15, layout < 11, depth != 3, b[at + 3] & 1 == 0 else { throw Problem.damaged }
            // The number of the frame, or of its first sample, written as UTF-8 writes a letter.
            var to = at + 4, number = Int(b[to]), more = 0
            if number >= 0x80 {
                more = (~b[to]).leadingZeroBitCount - 1
                guard (1...6).contains(more) else { throw Problem.damaged }
                number &= 0x3F >> more
            }
            to += 1
            guard to + more + 5 <= b.count else { throw Problem.unfinished }
            for _ in 0..<more {
                guard b[to] & 0xC0 == 0x80 else { throw Problem.damaged }
                number = number << 6 | Int(b[to] & 0x3F)
                to += 1
            }
            switch size {
            case 1: count = 192
            case 2...5: count = 144 << Int(size)
            case 6: (count, to) = (Int(b[to]) + 1, to + 1)
            case 7: (count, to) = ((Int(b[to]) << 8 | Int(b[to + 1])) + 1, to + 2)
            default: count = 1 << Int(size)
            }
            switch rate {
            case 0: sampleRate = facts.sampleRate
            case 1...11: sampleRate = [88_200, 176_400, 192_000, 8_000, 16_000, 22_050, 24_000, 32_000, 44_100, 48_000, 96_000][Int(rate) - 1]
            case 12: (sampleRate, to) = (Int(b[to]) * 1000, to + 1)
            case 13: (sampleRate, to) = (Int(b[to]) << 8 | Int(b[to + 1]), to + 2)
            default: (sampleRate, to) = ((Int(b[to]) << 8 | Int(b[to + 1])) * 10, to + 2)
            }
            guard to < b.count else { throw Problem.unfinished }
            guard CRC.eight(b, at..<to) == b[to] else { throw Problem.damaged }
            end = to + 1
            bitDepth = [facts.bitDepth, 8, 12, 0, 16, 20, 24, 32][Int(depth)]
            channels = layout < 8 ? Int(layout) + 1 : 2
            stereo = layout == 8 ? .leftSide : layout == 9 ? .rightSide : layout == 10 ? .midSide : .apart
            // A stream whose frames are all of one length counts frames, another counts samples.
            first = b[at + 1] & 1 == 1 ? number : number * facts.longest
            // The player is set up for what the stream said. And 32 bits, which nobody streams, would need more room for a difference.
            guard sampleRate == facts.sampleRate, channels == facts.channels, bitDepth <= 24 else { throw Problem.damaged }
        }
    }

    // MARK: One channel

    private static func channel(_ bits: inout Bits, depth: Int, into out: UnsafeMutableBufferPointer<Int32>) throws {
        guard try bits.take(1) == 0 else { throw Problem.damaged }
        let kind = try bits.take(6)
        // Zeros that end every sample are left out, and their number written as ones.
        var spare = 0
        if try bits.take(1) == 1 { spare = try bits.zeros() + 1 }
        let depth = depth - spare
        guard depth > 0 else { throw Problem.damaged }
        switch kind {
        case 0:
            let value = Int32(truncatingIfNeeded: try bits.signed(depth))
            for n in 0..<out.count { out[n] = value }
        case 1: for n in 0..<out.count { out[n] = Int32(truncatingIfNeeded: try bits.signed(depth)) }
        case 8...12:
            let order = kind - 8
            guard order <= out.count else { throw Problem.damaged }
            for n in 0..<order { out[n] = Int32(truncatingIfNeeded: try bits.signed(depth)) }
            try rest(&bits, after: order, into: out)
            fixed(order, out)
        case 32...63:
            let order = kind - 31
            guard order <= out.count else { throw Problem.damaged }
            for n in 0..<order { out[n] = Int32(truncatingIfNeeded: try bits.signed(depth)) }
            let precision = try bits.take(4) + 1
            guard precision < 16 else { throw Problem.damaged }
            let shift = try bits.signed(5)
            guard shift >= 0 else { throw Problem.damaged }
            var factors = [Int](repeating: 0, count: order)
            for n in 0..<order { factors[n] = try bits.signed(precision) }
            try rest(&bits, after: order, into: out)
            predict(factors, shift, isWide: depth + precision + (Int.bitWidth - order.leadingZeroBitCount) > 32, out)
        default: throw Problem.damaged
        }
        if spare > 0 { for n in 0..<out.count { out[n] = out[n] &<< Int32(spare) } }
    }

    /// Each sample as what the ones before it lead to expect, and how far off that was: a line through the last few.
    private static func fixed(_ order: Int, _ s: UnsafeMutableBufferPointer<Int32>) {
        switch order {
        case 1: for n in 1..<max(1, s.count) { s[n] = s[n] &+ s[n - 1] }
        case 2: for n in 2..<max(2, s.count) { s[n] = s[n] &+ 2 &* s[n - 1] &- s[n - 2] }
        case 3: for n in 3..<max(3, s.count) { s[n] = s[n] &+ 3 &* (s[n - 1] &- s[n - 2]) &+ s[n - 3] }
        case 4: for n in 4..<max(4, s.count) { s[n] = s[n] &+ 4 &* (s[n - 1] &+ s[n - 3]) &- 6 &* s[n - 2] &- s[n - 4] }
        default: break
        }
    }

    /// The same with factors of the stream's own.
    private static func predict(_ factors: [Int], _ shift: Int, isWide: Bool, _ s: UnsafeMutableBufferPointer<Int32>) {
        let order = factors.count
        guard order < s.count else { return }
        if isWide {
            factors.withUnsafeBufferPointer { f in
                for n in order..<s.count {
                    var sum = 0
                    for k in 0..<order { sum = sum &+ f[k] &* Int(s[n - 1 - k]) }
                    s[n] = s[n] &+ Int32(truncatingIfNeeded: sum &>> shift)
                }
            }
        } else {
            factors.map { Int32($0) }.withUnsafeBufferPointer { f in
                let shift = Int32(shift)
                for n in order..<s.count {
                    var sum: Int32 = 0
                    for k in 0..<order { sum = sum &+ f[k] &* s[n - 1 - k] }
                    s[n] = s[n] &+ sum &>> shift
                }
            }
        }
    }

    /// How far off each sample after the first [order] was: small numbers in few bits (Rice's code), in parts with a width of their own.
    private static func rest(_ bits: inout Bits, after order: Int, into out: UnsafeMutableBufferPointer<Int32>) throws {
        let method = try bits.take(2)
        guard method < 2 else { throw Problem.damaged }
        let width = method == 0 ? 4 : 5, plain = method == 0 ? 15 : 31
        let parts = 1 << (try bits.take(4)), each = out.count / parts
        guard each * parts == out.count, each >= order else { throw Problem.damaged }
        var at = order
        for part in 0..<parts {
            let end = each * (part + 1), low = try bits.take(width)
            if low == plain {
                let depth = try bits.take(5)
                while at < end { out[at] = depth == 0 ? 0 : Int32(truncatingIfNeeded: try bits.signed(depth)); at += 1 }
            } else { try bits.rice(low, into: out, &at, end) }
        }
    }

    // MARK: Bits

    /// Reads bits, the highest of each byte first.
    struct Bits {
        private let b: UnsafeBufferPointer<UInt8>
        /// The next byte to take in.
        private var next: Int
        /// Bits taken in and not read yet, at the top.
        private var held: UInt64 = 0
        private var count = 0

        init(_ b: UnsafeBufferPointer<UInt8>, from: Int) { self.b = b; next = from }

        /// The place of the next bit that is not read, once it is a byte's first.
        var byte: Int { next - count / 8 }
        mutating func align() { drop(count % 8) }

        private mutating func fill() {
            while count <= 56, next < b.count {
                held |= UInt64(b[next]) &<< UInt64(56 - count)
                next += 1
                count += 8
            }
        }

        private mutating func drop(_ n: Int) {
            held = n < 64 ? held &<< UInt64(n) : 0
            count -= n
        }

        /// The next [n] bits, 32 at most.
        mutating func take(_ n: Int) throws -> Int {
            if n == 0 { return 0 }
            if count < n { fill() }
            guard count >= n else { throw Problem.unfinished }
            defer { drop(n) }
            return Int(held &>> UInt64(64 - n))
        }

        mutating func signed(_ n: Int) throws -> Int { n == 0 ? 0 : (try take(n) &<< (Int.bitWidth - n)) &>> (Int.bitWidth - n) }

        /// How many zeros come before the next one, which is read too.
        mutating func zeros() throws -> Int {
            var total = 0
            while true {
                if count == 0 { fill() }
                guard count > 0 else { throw Problem.unfinished }
                let zeros = min(held.leadingZeroBitCount, count)
                total += zeros
                // No frame has a run this long.
                guard total < 1 << 24 else { throw Problem.damaged }
                if zeros < count { drop(zeros + 1); return total }
                drop(zeros)
            }
        }

        /// Fills [out] from [at] to [end]: each number is a run of zeros up to a one, and [low] bits more. Its last bit says its sign.
        mutating func rice(_ low: Int, into out: UnsafeMutableBufferPointer<Int32>, _ at: inout Int, _ end: Int) throws {
            while at < end {
                if count < 40 { fill() }
                let zeros = held.leadingZeroBitCount
                let value: UInt64
                if zeros + 1 + low <= count {
                    // All of it is in hand, as almost always.
                    let shifted = held &<< UInt64(zeros + 1)
                    value = UInt64(zeros) &<< UInt64(low) | (low == 0 ? 0 : shifted &>> UInt64(64 - low))
                    held = zeros + 1 + low < 64 ? held &<< UInt64(zeros + 1 + low) : 0
                    count -= zeros + 1 + low
                } else {
                    let high = try self.zeros()
                    value = UInt64(high) << UInt64(low) | UInt64(try take(low))
                }
                out[at] = Int32(truncatingIfNeeded: Int64(bitPattern: value >> 1) ^ -Int64(value & 1))
                at += 1
            }
        }
    }
}

/// FLAC's two checks.
enum CRC {
    private static let table8: [UInt8] = (0..<256).map { n in (0..<8).reduce(UInt8(n)) { c, _ in c & 0x80 != 0 ? c << 1 ^ 0x07 : c << 1 } }
    private static let table16: [UInt16] = (0..<256).map { n in (0..<8).reduce(UInt16(n) << 8) { c, _ in c & 0x8000 != 0 ? c << 1 ^ 0x8005 : c << 1 } }

    static func eight(_ b: UnsafeBufferPointer<UInt8>, _ range: Range<Int>) -> UInt8 {
        table8.withUnsafeBufferPointer { t in range.reduce(0) { t[Int($0 ^ b[$1])] } }
    }
    static func sixteen(_ b: UnsafeBufferPointer<UInt8>, _ range: Range<Int>) -> UInt16 {
        table16.withUnsafeBufferPointer { t in
            var crc: UInt16 = 0
            for n in range { crc = crc &<< 8 ^ t[Int(crc &>> 8 ^ UInt16(b[n]))] }
            return crc
        }
    }
}
