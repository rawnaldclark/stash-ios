import Foundation

/// How a song's sound is laid out where it streams from: what it is, and the parts to fetch for each moment of it. Made from the front of
/// the file, or of a stream's first piece, so any place in the song can be played without what comes before it.
public struct SoundPlan: Codable, Equatable, Sendable {
    public enum Kind: Codable, Equatable, Sendable {
        /// AAC, with the few bytes a decoder needs to know (AudioSpecificConfig).
        case aac(config: [UInt8])
        /// FLAC, with its STREAMINFO.
        case flac(facts: [UInt8])
    }

    /// How a part holds its packets.
    enum Layout: String, Codable, Sendable {
        /// MP4 fragments: each part says itself where its packets are.
        case fragments
        /// An ordinary MP4 file: the front of the file says it.
        case table
        /// A FLAC file: frames one after the other. A part ends anywhere, in the middle of one too.
        case frames
    }

    struct Part: Codable, Equatable, Sendable {
        /// Its bytes in the file; nil for a piece that has an address of its own.
        var bytes: Range<Int>?
        /// Its first sample and how many it has. A guess for `frames`.
        var first: Int
        var count: Int
        /// For `table`: where each packet begins in the part, and its size.
        var packets: [[Int]]?
    }

    public let kind: Kind
    public let sampleRate: Int
    public let channels: Int
    /// The whole song, in samples.
    public let samples: Int
    /// Samples at the very start that aren't the song's: what an encoder needs to get going.
    let lead: Int
    let layout: Layout
    let parts: [Part]
    /// What a fragment's packets are like when it doesn't say.
    var usual = MP4.Usual()

    public var seconds: Double { Double(samples) / Double(sampleRate) }
    public var isLossless: Bool { if case .flac = kind { true } else { false } }

    /// What Apple's decoder is told about AAC: the few bytes of its config, wrapped as an MP4 file wraps them (an ES descriptor).
    public var cookie: [UInt8]? {
        guard case .aac(let config) = kind else { return nil }
        func wrapped(_ tag: UInt8, _ body: [UInt8]) -> [UInt8] { [tag, 0x80, 0x80, 0x80, UInt8(body.count)] + body }
        let decoder = wrapped(4, [0x40, 0x15] + [UInt8](repeating: 0, count: 11) + wrapped(5, config))
        return wrapped(3, [0, 0, 0] + decoder)
    }

    /// The part that has [sample].
    func part(at sample: Int) -> Int { max(0, (parts.lastIndex { $0.first <= sample }) ?? 0) }
}

/// Sound that streams in a way Stash can't read, in words. Another source is asked then.
public struct UnknownSound: Error, Equatable, Sendable {
    public let why: String
    public init(_ why: String) { self.why = why }
}

extension SoundPlan {
    /// Reads some of a file's bytes: fewer than were asked for only at its end.
    typealias Read = (Range<Int>) async throws -> [UInt8]
    /// Enough for nearly every file's front.
    static let front = 1 << 16
    /// How long a part plays, where Stash is free to choose.
    private static let partSeconds = 8.0

    /// The plan of a stream in pieces: [first] says what the sound is, [ticks] how long each of the others plays, in [timescale]ths of a second.
    init(first: [UInt8], ticks: [Int], timescale: Int) throws {
        let track = try MP4.Track(first)
        guard timescale > 0, !ticks.isEmpty else { throw UnknownSound("no pieces") }
        var at = 0, parts: [Part] = []
        for t in ticks {
            let from = at * track.sampleRate / timescale
            at += t
            parts.append(Part(bytes: nil, first: from, count: at * track.sampleRate / timescale - from))
        }
        self.init(track, .fragments, parts)
    }

    /// The plan of one file of [length] bytes.
    init(length: Int, read: Read) async throws {
        let b = try await read(0..<min(length, Self.front))
        if b.starts(with: Flac.mark) { self = try await Self.flac(b, length, read) } else { self = try await Self.mp4(b, length, read) }
    }

    private init(_ track: MP4.Track, _ layout: Layout, _ parts: [Part]) {
        kind = track.kind
        sampleRate = track.sampleRate
        channels = track.channels
        lead = track.lead
        let end = parts.last.map { $0.first + $0.count } ?? 0
        samples = max(0, end - track.lead)
        self.layout = layout
        self.parts = parts
        usual = track.usual
    }

    // MARK: A FLAC file

    private static func flac(_ front: [UInt8], _ length: Int, _ read: Read) async throws -> SoundPlan {
        // Its blocks first: the facts, then words and covers, which are passed over.
        var at = 4, info: [UInt8]?
        while true {
            var head = at + 38 <= front.count ? Array(front[at..<at + 38]) : try await read(at..<min(at + 38, length))
            guard head.count >= 4 else { throw UnknownSound("the FLAC file has no sound") }
            let size = Int(head[1]) << 16 | Int(head[2]) << 8 | Int(head[3]), isLast = head[0] & 0x80 != 0
            if info == nil {
                guard head[0] & 0x7F == 0, head.count == 38 else { throw UnknownSound("the FLAC file doesn't start with its facts") }
                head.removeFirst(4)
                info = head
            }
            at += 4 + size
            guard at < length else { throw UnknownSound("the FLAC file has no sound") }
            if isLast { break }
        }
        guard let info, let facts = FlacFacts(info), facts.samples > 0, facts.bitDepth <= 24, facts.channels <= 2 else { throw UnknownSound("a FLAC file this can't play") }
        // Evenly laid out as a first guess: a frame says itself which one it is.
        let bytes = length - at, seconds = Double(facts.samples) / Double(facts.sampleRate)
        let size = min(max(Int(Double(bytes) / seconds * partSeconds), 1 << 17), 1 << 23), count = (bytes + size - 1) / size
        let parts = (0..<count).map { n in
            let from = n * size, to = min(bytes, from + size)
            func sample(_ byte: Int) -> Int { Int(Double(byte) / Double(bytes) * Double(facts.samples)) }
            return Part(bytes: at + from..<at + to, first: sample(from), count: sample(to) - sample(from))
        }
        return SoundPlan(kind: .flac(facts: info), sampleRate: facts.sampleRate, channels: facts.channels, samples: facts.samples, lead: 0, layout: .frames, parts: parts)
    }

    private init(kind: Kind, sampleRate: Int, channels: Int, samples: Int, lead: Int, layout: Layout, parts: [Part]) {
        self.kind = kind; self.sampleRate = sampleRate; self.channels = channels; self.samples = samples; self.lead = lead; self.layout = layout; self.parts = parts
    }

    // MARK: An MP4 file

    private static func mp4(_ front: [UInt8], _ length: Int, _ read: Read) async throws -> SoundPlan {
        // The boxes at the top, by their first bytes alone: `moov` says what the sound is, `sidx` where the fragments are. `mdat` can be
        // in front of them.
        func bytes(_ range: Range<Int>) async throws -> [UInt8] { range.upperBound <= front.count ? Array(front[range]) : try await read(range) }
        var at = 0, moov: [UInt8]?, index: (at: Int, box: [UInt8])?, hasFragments = false
        while at + 8 <= length, moov == nil || (index == nil && !hasFragments && isInFragments(moov)) {
            let head = try await bytes(at..<min(at + 16, length))
            guard let box = MP4.boxHead(head, room: length - at) else { throw UnknownSound("not an MP4 file") }
            let body = at + box.start..<at + box.length
            switch box.kind {
            // Longer than any song's: not one.
            case "moov": moov = try await bytes(at..<at + min(box.length, 1 << 25))
            case "sidx": index = (body.upperBound, try await bytes(at..<at + min(box.length, 1 << 22)))
            case "moof": hasFragments = true
            default: break
            }
            at += box.length
        }
        guard let moov else { throw UnknownSound("the MP4 file doesn't say what it holds") }
        let track = try MP4.Track(moov)
        if let index { return SoundPlan(track, .fragments, try MP4.index(index.box, end: index.at, rate: track.sampleRate, length: length)) }
        guard !isInFragments(moov) else { throw UnknownSound("fragments without an index") }
        return SoundPlan(track, .table, try MP4.table(moov, track, partSeconds: partSeconds, length: length))
    }

    private static func isInFragments(_ moov: [UInt8]?) -> Bool {
        guard let moov, let box = MP4.child(moov, of: 0..<moov.count, "moov") else { return false }
        return MP4.child(moov, of: box, "mvex") != nil
    }
}

// MARK: - What an MP4 file says of its sound

extension MP4 {
    /// What a fragment's packets are like when it doesn't say (`trex`).
    struct Usual: Codable, Equatable, Sendable { var ticks = 0, size = 0 }

    /// A box's name, where its contents begin and how long all of it is, from its first bytes. [room] is what is left of the file.
    static func boxHead(_ b: [UInt8], room: Int) -> (kind: String, start: Int, length: Int)? {
        guard b.count >= 8, let size = be32(b, 0, 0..<b.count) else { return nil }
        var start = 8, length = size
        if size == 1 {
            guard let high = be32(b, 8, 0..<b.count), let low = be32(b, 12, 0..<b.count), high < 1 << 20 else { return nil }
            (start, length) = (16, high << 32 | low)
        } else if size == 0 { length = room }
        guard length >= start, length <= room else { return nil }
        return (String(decoding: b[4..<8], as: UTF8.self), start, length)
    }

    /// The one track of a song's file.
    struct Track {
        let kind: SoundPlan.Kind
        let sampleRate, channels, timescale, lead: Int
        let usual: Usual
        /// Where its sample tables are.
        let stbl: Range<Int>

        /// Reads `moov`, in [b] as a box.
        init(_ b: [UInt8]) throws {
            guard let moov = MP4.child(b, of: 0..<b.count, "moov") else { throw UnknownSound("the front doesn't say what it holds") }
            // A cover can be a track too: the one with sound in it.
            for (kind, trak) in MP4.boxes(b, moov) where kind == "trak" {
                guard let mdia = MP4.child(b, of: trak, "mdia"), let mdhd = MP4.child(b, of: mdia, "mdhd"), !mdhd.isEmpty,
                      let clock = MP4.be32(b, mdhd.lowerBound + (b[mdhd.lowerBound] == 1 ? 20 : 12), mdhd), clock > 0,
                      let stbl = MP4.child(b, of: mdia, "minf").flatMap({ MP4.child(b, of: $0, "stbl") }), let stsd = MP4.child(b, of: stbl, "stsd"), stsd.count > 8 else { continue }
                let entries = stsd.lowerBound + 8..<stsd.upperBound
                if let entry = MP4.child(b, of: entries, "mp4a") {
                    guard let config = MP4.aacConfig(b, entry), let (rate, channels) = MP4.aac(config) else { throw UnknownSound("AAC of a kind this can't play") }
                    (self.kind, sampleRate, self.channels) = (.aac(config: config), rate, channels)
                } else if let entry = MP4.child(b, of: entries, "fLaC") {
                    guard entry.count > 28, let dfla = MP4.child(b, of: entry.lowerBound + 28..<entry.upperBound, "dfLa"), dfla.count >= 42,
                          b[dfla.lowerBound + 4] & 0x7F == 0, let facts = FlacFacts(Array(b[dfla.lowerBound + 8..<dfla.lowerBound + 42])),
                          facts.bitDepth <= 24, facts.channels <= 2 else { throw UnknownSound("FLAC of a kind this can't play") }
                    (self.kind, sampleRate, channels) = (.flac(facts: Array(b[dfla.lowerBound + 8..<dfla.lowerBound + 42])), facts.sampleRate, facts.channels)
                } else { continue }
                timescale = clock
                self.stbl = stbl
                lead = (MP4.child(b, of: trak, "edts").flatMap { MP4.child(b, of: $0, "elst") }.flatMap { MP4.lead(b, $0) } ?? 0) * sampleRate / clock
                let trex = MP4.child(b, of: moov, "mvex").flatMap { MP4.child(b, of: $0, "trex") }
                // After the flags: the track's number, which description it uses, then the usual length and size.
                usual = trex.map { Usual(ticks: MP4.be32(b, $0.lowerBound + 12, $0) ?? 0, size: MP4.be32(b, $0.lowerBound + 16, $0) ?? 0) } ?? Usual()
                return
            }
            throw UnknownSound("no sound this can play")
        }
    }

    /// Where in the sound the song begins, by the file's edit list.
    private static func lead(_ b: [UInt8], _ elst: Range<Int>) -> Int? {
        guard !elst.isEmpty, let count = be32(b, elst.lowerBound + 4, elst), count > 0 else { return nil }
        let isLong = b[elst.lowerBound] == 1
        for n in 0..<min(count, 4) {
            let at = elst.lowerBound + 8 + n * (isLong ? 20 : 12)
            // A start of -1 is silence in front, which isn't in the sound.
            if isLong {
                guard let high = be32(b, at + 8, elst), let low = be32(b, at + 12, elst) else { return nil }
                if high == 0 { return low }
            } else {
                guard let from = be32(b, at + 4, elst) else { return nil }
                if from < 1 << 31 { return from }
            }
        }
        return nil
    }

    /// The decoder's few bytes inside `esds`: a description in a description in a description.
    private static func aacConfig(_ b: [UInt8], _ entry: Range<Int>) -> [UInt8]? {
        guard entry.count > 28 else { return nil }
        // QuickTime's newer entry has 16 bytes more.
        let isNewer = b[entry.lowerBound + 8] == 0 && b[entry.lowerBound + 9] == 1
        guard entry.count > (isNewer ? 44 : 28), let esds = child(b, of: entry.lowerBound + (isNewer ? 44 : 28)..<entry.upperBound, "esds"), esds.count > 4 else { return nil }
        var at = esds.lowerBound + 4
        func open(_ tag: UInt8) -> Int? {
            guard at < esds.upperBound, b[at] == tag else { return nil }
            at += 1
            var size = 0
            for _ in 0..<4 {
                guard at < esds.upperBound else { return nil }
                size = size << 7 | Int(b[at] & 0x7F)
                at += 1
                if b[at - 1] & 0x80 == 0 { return size }
            }
            return nil
        }
        guard open(3) != nil, at + 3 <= esds.upperBound else { return nil }
        let flags = b[at + 2]
        at += 3 + (flags & 0x80 != 0 ? 2 : 0) + (flags & 0x20 != 0 ? 2 : 0)
        if flags & 0x40 != 0 { guard at < esds.upperBound else { return nil }; at += 1 + Int(b[at]) }
        guard open(4) != nil, at + 13 <= esds.upperBound, b[at] == 0x40 else { return nil }
        at += 13
        guard let size = open(5), size >= 2, at + size <= esds.upperBound else { return nil }
        return Array(b[at..<at + size])
    }

    /// The rate and channels of plain AAC (AAC-LC, 1024 samples a packet), or nil for any other kind.
    static func aac(_ config: [UInt8]) -> (rate: Int, channels: Int)? {
        let bits = config.prefix(8).reduce(0) { $0 << 8 | UInt64($1) } << UInt64(8 * (8 - min(8, config.count)))
        func take(_ from: Int, _ count: Int) -> Int { Int((bits << UInt64(from)) >> UInt64(64 - count)) }
        guard take(0, 5) == 2 else { return nil }
        let rates = [96_000, 88_200, 64_000, 48_000, 44_100, 32_000, 24_000, 22_050, 16_000, 12_000, 11_025, 8_000, 7_350], n = take(5, 4)
        let rate = n == 15 ? take(9, 24) : n < rates.count ? rates[n] : 0, at = n == 15 ? 33 : 9
        let channels = take(at, 4)
        // The bit after them: packets of 960 samples, which only broadcasts use.
        guard rate > 0, (1...2).contains(channels), take(at + 4, 1) == 0 else { return nil }
        return (rate, channels)
    }

    /// The fragments an index (`sidx`) lists. [end] is where the box ends in the file.
    static func index(_ b: [UInt8], end: Int, rate: Int, length: Int) throws -> [SoundPlan.Part] {
        guard let sidx = child(b, of: 0..<b.count, "sidx"), sidx.count > 24, let clock = be32(b, sidx.lowerBound + 8, sidx), clock > 0 else { throw UnknownSound("an index this can't read") }
        let isLong = b[sidx.lowerBound] == 1, times = sidx.lowerBound + 12
        func number(_ at: Int) -> Int? {
            guard isLong else { return be32(b, at, sidx) }
            guard let high = be32(b, at, sidx), let low = be32(b, at + 4, sidx), high < 1 << 20 else { return nil }
            return high << 32 | low
        }
        guard let start = number(times), let gap = number(times + (isLong ? 8 : 4)) else { throw UnknownSound("an index this can't read") }
        let list = times + (isLong ? 16 : 8) + 4
        guard let count = be32(b, list - 4, sidx).map({ $0 & 0xFFFF }), count > 0 else { throw UnknownSound("an empty index") }
        var at = end + gap, ticks = start, parts: [SoundPlan.Part] = []
        for n in 0..<count {
            guard let size = be32(b, list + n * 12, sidx), let long = be32(b, list + n * 12 + 4, sidx) else { throw UnknownSound("an index that is cut off") }
            // An index of indexes, which songs don't have.
            guard size >> 31 == 0, size > 0, at + size <= length else { throw UnknownSound("an index this can't read") }
            let first = ticks * rate / clock
            ticks += long
            parts.append(.init(bytes: at..<at + size, first: first, count: ticks * rate / clock - first))
            at += size
        }
        return parts
    }

    /// The packets of an ordinary file, from its tables, in parts that play about [partSeconds] each.
    static func table(_ b: [UInt8], _ track: Track, partSeconds: Double, length: Int) throws -> [SoundPlan.Part] {
        func box(_ kind: String) -> Range<Int>? { child(b, of: track.stbl, kind) }
        func counted(_ box: Range<Int>, _ at: Int, each: Int) -> Int? {
            be32(b, box.lowerBound + at, box).flatMap { $0 >= 0 && box.lowerBound + at + 4 + $0 * each <= box.upperBound ? $0 : nil }
        }
        guard let stsz = box("stsz"), let same = be32(b, stsz.lowerBound + 4, stsz), let total = be32(b, stsz.lowerBound + 8, stsz), total > 0,
              total < 1 << 24, same > 0 || stsz.lowerBound + 12 + total * 4 <= stsz.upperBound,
              let stts = box("stts"), let times = counted(stts, 4, each: 8), let stsc = box("stsc"), let runs = counted(stsc, 4, each: 12), runs > 0,
              let offsets = box("stco") ?? box("co64"), case let isLong = box("stco") == nil, let chunks = counted(offsets, 4, each: isLong ? 8 : 4) else {
            throw UnknownSound("tables this can't read")
        }
        var ticks: [Int] = []
        ticks.reserveCapacity(total)
        for n in 0..<times {
            let at = stts.lowerBound + 8 + n * 8, count = be32(b, at, stts) ?? 0, each = be32(b, at + 4, stts) ?? 0
            ticks += repeatElement(each, count: min(count, total - ticks.count))
        }
        guard ticks.count == total else { throw UnknownSound("tables that don't agree") }
        var parts: [SoundPlan.Part] = [], packet = 0, run = 0, elapsed = 0
        let most = Int(partSeconds * Double(track.sampleRate))
        func at(_ ticks: Int) -> Int { ticks * track.sampleRate / track.timescale }
        for chunk in 0..<chunks {
            let place = offsets.lowerBound + 8 + chunk * (isLong ? 8 : 4)
            guard var offset = be32(b, place, offsets) else { break }
            if isLong { offset = offset << 32 | (be32(b, place + 4, offsets) ?? 0) }
            // Which chunks hold how many packets is said only where that changes; chunks are counted from 1.
            while run + 1 < runs, let next = be32(b, stsc.lowerBound + 8 + (run + 1) * 12, stsc), next <= chunk + 1 { run += 1 }
            let count = be32(b, stsc.lowerBound + 8 + run * 12 + 4, stsc) ?? 0
            for _ in 0..<min(count, total - packet) {
                let size = same > 0 ? same : be32(b, stsz.lowerBound + 12 + packet * 4, stsz) ?? 0
                guard size > 0, offset + size <= length else { throw UnknownSound("a packet outside the file") }
                let first = at(elapsed)
                elapsed += ticks[packet]
                if let last = parts.last, last.count < most, let bytes = last.bytes, offset >= bytes.upperBound, offset - bytes.upperBound < 1 << 16 {
                    parts[parts.count - 1].bytes = bytes.lowerBound..<offset + size
                    parts[parts.count - 1].count = at(elapsed) - last.first
                    parts[parts.count - 1].packets?.append([offset - bytes.lowerBound, size])
                } else { parts.append(.init(bytes: offset..<offset + size, first: first, count: at(elapsed) - first, packets: [[0, size]])) }
                offset += size
                packet += 1
            }
        }
        guard packet == total else { throw UnknownSound("tables that don't agree") }
        return parts
    }

    /// The packets of the fragments in [b], and when the first of them plays, in the track's clock, where that is said.
    static func packets(_ b: [UInt8], _ usual: Usual) throws -> (start: Int?, packets: [Range<Int>]) {
        var at = 0, start: Int?, found: [Range<Int>] = []
        while at + 8 <= b.count {
            guard let box = boxHead(Array(b[at..<min(at + 16, b.count)]), room: b.count - at) else { throw UnknownSound("a piece that is cut off") }
            defer { at += box.length }
            guard box.kind == "moof" else { continue }
            var next = at + box.length + 8
            for (kind, traf) in boxes(b, at + box.start..<at + box.length) where kind == "traf" {
                guard let tfhd = child(b, of: traf, "tfhd"), let flags = be32(b, tfhd.lowerBound, tfhd).map({ $0 & 0xFF_FFFF }) else { throw UnknownSound("a piece without its description") }
                if start == nil, let tfdt = child(b, of: traf, "tfdt"), !tfdt.isEmpty {
                    start = b[tfdt.lowerBound] == 1 ? be32(b, tfdt.lowerBound + 8, tfdt) : be32(b, tfdt.lowerBound + 4, tfdt)
                }
                var place = tfhd.lowerBound + 8 + (flags & 0x1 != 0 ? 8 : 0) + (flags & 0x2 != 0 ? 4 : 0) + (flags & 0x8 != 0 ? 4 : 0), size = usual.size
                if flags & 0x10 != 0 { size = be32(b, place, tfhd) ?? 0; place += 4 }
                for (kind, trun) in boxes(b, traf) where kind == "trun" {
                    guard let flags = be32(b, trun.lowerBound, trun).map({ $0 & 0xFF_FFFF }), let count = be32(b, trun.lowerBound + 4, trun) else { throw UnknownSound("a piece this can't read") }
                    var field = trun.lowerBound + 8
                    // Counted from the start of `moof`: a piece alone can't know its place in the file, so none counts from there.
                    if flags & 0x1 != 0 { next = at + Int(Int32(truncatingIfNeeded: be32(b, field, trun) ?? 0)); field += 4 }
                    if flags & 0x4 != 0 { field += 4 }
                    let step = [0x100, 0x200, 0x400, 0x800].filter { flags & $0 != 0 }.count * 4
                    guard count >= 0, step == 0 ? count < 1 << 16 : field + count * step <= trun.upperBound else { throw UnknownSound("a piece this can't read") }
                    for n in 0..<count {
                        let size = flags & 0x200 != 0 ? be32(b, field + n * step + (flags & 0x100 != 0 ? 4 : 0), trun) ?? 0 : size
                        guard size > 0, next >= 0, next + size <= b.count else { throw UnknownSound("a packet outside its piece") }
                        found.append(next..<next + size)
                        next += size
                    }
                }
            }
        }
        guard !found.isEmpty else { throw UnknownSound("a piece without sound") }
        return (start, found)
    }
}
