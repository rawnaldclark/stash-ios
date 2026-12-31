import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// What a song's sound is, for the player to say.
public struct SoundAbout: Codable, Equatable, Sendable {
    /// "tidal" or "youtube".
    public var source: String
    /// "FLAC" or "AAC".
    public var codec: String
    public var bitDepth: Int?
    public var sampleRate: Int?
    /// YouTube's: which video it is.
    public var video: String?
    /// How loud its service says it is.
    public var loudness: Loudness?

    public init(source: String, codec: String, bitDepth: Int? = nil, sampleRate: Int? = nil, video: String? = nil, loudness: Loudness? = nil) {
        self.source = source; self.codec = codec; self.bitDepth = bitDepth; self.sampleRate = sampleRate; self.video = video; self.loudness = loudness
    }
}

/// Where a song's sound is now. Such addresses last from minutes to hours: another is asked for when one stops working.
public struct FoundSound: Equatable, Sendable {
    public enum Place: Equatable, Sendable {
        /// One file, read in ranges. Its length in bytes, where that is known.
        case file(URL, length: Int?)
        case pieces(DashPlan)
    }
    public var place: Place
    public var about: SoundAbout
    /// How the song is known in the cache: another quality of it is another sound.
    public var key: String
    /// The best that was asked for before this was found (`SongCache.rank`): as long as no better is wanted, there is no need to look again.
    public var settles: Int

    public init(place: Place, about: SoundAbout, key: String, settles: Int = 0) { self.place = place; self.about = about; self.key = key; self.settles = settles }
}

/// Some of a song's sound, ready for the player.
public struct SoundChunk: Sendable {
    public enum Body: Sendable {
        /// Each channel's samples, from -1 to 1.
        case samples([[Float]])
        /// AAC packets, one after the other, and how long each is.
        case packets([UInt8], sizes: [Int])
    }
    public let body: Body
    /// How many samples at its front only get a decoder going, or come before the place that was asked for: they aren't to be heard.
    public let skip: Int
    /// How many are to be heard after those.
    public let count: Int
}

/// A song's sound as it streams: fetches the parts it needs a little ahead, and gives them in the order they play. It goes on through
/// short breaks in the network, and through addresses that stop working.
public actor SoundStream {
    /// Finds the sound; [again]: what was found before no longer works.
    public typealias Find = @Sendable (_ again: Bool) async throws -> FoundSound

    private let find: Find
    private let send: Send
    private let cache: SongCache?
    /// How long to wait before each new try of a part, in seconds.
    private let retryAfter: [Double]
    /// How far ahead parts are fetched, in seconds of sound.
    private let ahead: Double

    private var found: FoundSound?
    /// When the sound was last found, to find it again no more often than is of use.
    private var searches = 0
    public private(set) var plan: SoundPlan?
    public private(set) var about: SoundAbout?
    private var key: String?
    private var loads: [Int: Task<Data, any Error>] = [:]
    /// The parts being fetched now, and those that are in the cache.
    private var running = Set<Int>(), here = Set<Int>()

    // Where the reading is.
    private var part = 0
    /// Samples to pass over still, from the start of what is read next.
    private var skip = 0
    /// The next sample to be given, in the sound: its lead counts too.
    private var place = 0
    /// Bytes of a FLAC file that are in hand, and how far they have been read.
    private var held: [UInt8] = [], heldAt = 0
    /// Packets of the part that is being read, and the next of them.
    private var packets: (bytes: [UInt8], ranges: [Range<Int>], next: Int)?
    private var decoder: FlacDecoder?
    private var isClosed = false

    /// [kept]: a song of the cache that needs nobody asked where it is, unless a part is missing.
    public init(find: @escaping Find, send: @escaping Send, cache: SongCache? = nil, kept: String? = nil, retryAfter: [Double] = [0.5, 1.5, 4], ahead: Double = 90) {
        self.find = find; self.send = send; self.cache = cache; key = kept; self.retryAfter = retryAfter; self.ahead = ahead
    }

    // MARK: Opening

    /// Finds the sound and reads what it is.
    @discardableResult
    public func open() async throws -> SoundPlan {
        if isClosed { throw CancellationError() }
        if let plan { return plan }
        if let key, let kept = await cache?.sound(key) {
            await cache?.hold(key)
            return use(kept)
        }
        let found = try await self.found()
        if key != nil, key != found.key { key = nil }
        if var kept = await cache?.sound(found.key) {
            key = found.key
            // One that was kept before its service was asked how loud it is hears it now.
            if found.settles > kept.settles || kept.about.loudness == nil && found.about.loudness != nil {
                (kept.settles, kept.about.loudness) = (max(kept.settles, found.settles), found.about.loudness ?? kept.about.loudness)
                await cache?.keep(kept, as: found.key)
            }
            await cache?.hold(found.key)
            return use(kept)
        }
        let plan: SoundPlan
        switch found.place {
        case .pieces(let dash):
            guard !dash.ticks.isEmpty else { throw UnknownSound("pieces of an unknown length") }
            plan = try SoundPlan(first: [UInt8](try await fetch(dash.first, nil)), ticks: dash.ticks, timescale: dash.timescale)
        case .file(let url, let length):
            var length = length
            if length == nil {
                length = try await self.length(of: url)
                self.found?.place = .file(url, length: length)
            }
            guard let length, length > 0 else { throw UnknownSound("a file of no length") }
            plan = try await SoundPlan(length: length) { [UInt8](try await self.fetch(url, $0)) }
        }
        guard plan.samples > 0 else { throw UnknownSound("no sound") }
        if isClosed { throw CancellationError() }
        let kept = SongCache.Kept(plan: plan, about: found.about, settles: found.settles)
        key = found.key
        await cache?.keep(kept, as: found.key)
        await cache?.hold(found.key)
        return use(kept)
    }

    private func use(_ kept: SongCache.Kept) -> SoundPlan {
        plan = kept.plan
        about = kept.about
        if case .flac(let facts) = kept.plan.kind { decoder = FlacFacts(facts).map(FlacDecoder.init) }
        (part, skip, place) = (0, kept.plan.lead, 0)
        return kept.plan
    }

    /// Ends the fetching, for good. What is here stays in the cache.
    public func close() async {
        isClosed = true
        finding?.cancel()
        for load in loads.values { load.cancel() }
        (loads, running, here) = ([:], [], [])
        if let key, plan != nil { await cache?.letGo(key) }
        plan = nil
    }

    // MARK: Reading

    /// Goes on from [sample] of the song.
    public func seek(to sample: Int) async throws {
        let plan = try await open(), wanted = plan.lead + min(max(0, sample), plan.samples)
        (held, heldAt, packets) = ([], 0, nil)
        part = plan.part(at: wanted)
        place = plan.parts[part].first
        switch plan.layout {
        case .frames: try await seekFrame(wanted, plan)
        case .fragments, .table:
            // A decoder needs the packet before the one that is to be heard, which may be in the part before.
            if case .aac = plan.kind, part > 0, wanted - place < 1024 {
                part -= 1
                place = plan.parts[part].first
            }
            skip = wanted - place
        }
        for (n, load) in loads where n < part || n > part + 8 { load.cancel(); loads[n] = nil }
    }

    /// A FLAC file's frames aren't listed: the part where the place should be is looked at, and its frames say which way to go on.
    private func seekFrame(_ wanted: Int, _ plan: SoundPlan) async throws {
        guard let decoder else { throw UnknownSound("no FLAC facts") }
        // The last part that begins too late, as far as is known.
        var late = plan.parts.count
        for _ in 0..<12 where part > 0 {
            let bytes = [UInt8](try await load(part, plan)), each = max(1, plan.parts[part].count)
            guard let frame = decoder.next(in: bytes, from: 0), frame.first <= wanted else {
                late = part
                let over = decoder.next(in: bytes, from: 0).map { ($0.first - wanted) / each } ?? 0
                part = max(0, part - max(1, over))
                continue
            }
            // The next part may begin before the place too: then nothing of this one is needed.
            let left = wanted - frame.first
            if left > each * 3 / 2, part + 1 < late { part = min(late - 1, part + max(1, left / each)); continue }
            (held, heldAt, place, skip) = (bytes, frame.at, frame.first, left)
            part += 1
            return
        }
        // From the start then: slower, but sure.
        (part, held, heldAt, place, skip) = (0, [], 0, 0, wanted)
    }

    /// The next of the sound, about half a second of it; nil at the end.
    public func next() async throws -> SoundChunk? {
        let plan = try await open()
        while true {
            try Task.checkCancellation()
            guard place < plan.lead + plan.samples else { return nil }
            let given: SoundChunk?
            if plan.layout == .frames { given = try await nextFrames(plan) } else { given = try await nextPackets(plan) }
            guard let given else { return nil }
            // What comes before the place that was asked for gets a decoder going.
            if given.count > 0 || !plan.isLossless { return given }
        }
    }

    /// Cuts [count] samples, which are next, to what is to be heard of them.
    private func heard(_ count: Int, _ plan: SoundPlan) -> (skip: Int, count: Int) {
        let passed = min(skip, count), end = plan.lead + plan.samples
        let heard = max(0, min(count - passed, end - place - passed))
        skip -= passed
        place += count
        return (passed, heard)
    }

    private func nextFrames(_ plan: SoundPlan) async throws -> SoundChunk? {
        guard let decoder else { throw UnknownSound("no FLAC facts") }
        var frames: [FlacDecoder.Frame] = [], count = 0
        while count < plan.sampleRate / 2 {
            // Read again from its start when it isn't all there: a part ends in the middle of a frame.
            let isLast = part >= plan.parts.count, enough = max(decoder.facts.largest, 1 << 16)
            if !isLast, held.count - heldAt < enough {
                if !frames.isEmpty { break }
                held = Array(held[heldAt...]) + [UInt8](try await load(part, plan))
                heldAt = 0
                part += 1
                continue
            }
            if heldAt >= held.count { break }
            do {
                let (frame, end) = try decoder.frame(held, at: heldAt)
                frames.append(frame)
                count += frame.count
                heldAt = end
            } catch FlacDecoder.Problem.unfinished where isLast { heldAt = held.count } catch FlacDecoder.Problem.unfinished {
                held = Array(held[heldAt...]) + [UInt8](try await load(part, plan))
                heldAt = 0
                part += 1
            } catch {
                // A frame that was damaged on its way: what comes after it is still good.
                guard let next = decoder.next(in: held, from: heldAt + 1) else { heldAt = held.count; continue }
                heldAt = next.at
                if !frames.isEmpty { break }
                skip = max(0, skip - max(0, next.first - place))
                place = max(place, next.first)
            }
        }
        guard !frames.isEmpty else { return nil }
        let (skip, given) = heard(count, plan)
        return SoundChunk(body: .samples(Self.floats(frames, count)), skip: skip, count: given)
    }

    private func nextPackets(_ plan: SoundPlan) async throws -> SoundChunk? {
        if packets == nil {
            guard part < plan.parts.count else { return nil }
            let bytes = [UInt8](try await load(part, plan)), ranges: [Range<Int>]
            if let listed = plan.parts[part].packets { ranges = listed.map { $0[0]..<$0[0] + $0[1] } } else { ranges = try MP4.packets(bytes, plan.usual).packets }
            guard ranges.allSatisfy({ $0.upperBound <= bytes.count }) else { throw UnknownSound("a part that is cut off") }
            place = plan.parts[part].first
            // Straight to the packet before the one that is to be heard.
            let passed = plan.isLossless ? 0 : min(max(0, skip / 1024 - 1), ranges.count)
            place += passed * 1024
            skip -= passed * 1024
            packets = (bytes, ranges, passed)
        }
        guard var now = packets else { return nil }
        let isFlac = plan.isLossless
        var frames: [FlacDecoder.Frame] = [], count = 0, sizes: [Int] = [], body: [UInt8] = []
        while now.next < now.ranges.count, count < plan.sampleRate / 2 {
            let range = now.ranges[now.next]
            now.next += 1
            if isFlac {
                guard let decoder else { throw UnknownSound("no FLAC facts") }
                let frame = try decoder.frame(now.bytes, at: range.lowerBound).frame
                frames.append(frame)
                count += frame.count
            } else {
                body += now.bytes[range]
                sizes.append(range.count)
                count += 1024
            }
        }
        packets = now.next < now.ranges.count ? now : nil
        if packets == nil { part += 1 }
        let (skip, given) = heard(count, plan)
        return SoundChunk(body: isFlac ? .samples(Self.floats(frames, count)) : .packets(body, sizes: sizes), skip: skip, count: given)
    }

    private static func floats(_ frames: [FlacDecoder.Frame], _ count: Int) -> [[Float]] {
        (0..<(frames.first?.channels.count ?? 0)).map { channel in
            [Float](unsafeUninitializedCapacity: count) { out, filled in
                var at = 0
                for frame in frames {
                    let scale = 1 / Float(1 << (frame.bitDepth - 1))
                    frame.channels[channel].withUnsafeBufferPointer { for n in 0..<$0.count { out[at + n] = Float($0[n]) * scale } }
                    at += frame.count
                }
                filled = at
            }
        }
    }

    // MARK: Fetching

    /// Whether all of the song is on this phone.
    public func isWhole() async -> Bool { if let key { await cache?.isWhole(key) ?? false } else { false } }

    /// Fetches the front of the song, so it starts at once when its turn comes.
    public func prepare() async throws { _ = try await load(0, try await open()) }

    /// A part's bytes. Those after it come in meanwhile.
    private func load(_ n: Int, _ plan: SoundPlan) async throws -> Data {
        guard plan.parts.indices.contains(n) else { throw UnknownSound("a part that isn't there") }
        if here.contains(n), let key {
            if let data = await cache?.part(key, n), !data.isEmpty {
                fetchAhead(from: n + 1, plan)
                return data
            }
            // iOS has cleared it away.
            here.remove(n)
        }
        start(n, plan)
        fetchAhead(from: n + 1, plan)
        guard let load = loads[n] else { throw CancellationError() }
        defer { loads[n] = nil }
        // Whoever stops waiting for it wants another place, or another song.
        return try await withTaskCancellationHandler { try await load.value } onCancel: { load.cancel() }
    }

    private func fetchAhead(from first: Int, _ plan: SoundPlan) {
        var seconds = 0.0, next = first
        while next < plan.parts.count, seconds < ahead, running.count < 3, loads.count < 8 {
            start(next, plan)
            seconds += Double(plan.parts[next].count) / Double(plan.sampleRate)
            next += 1
        }
    }

    private func start(_ n: Int, _ plan: SoundPlan) {
        guard loads[n] == nil, !here.contains(n) else { return }
        running.insert(n)
        loads[n] = Task {
            defer { running.remove(n) }
            let data = try await self.fetchPart(n, plan)
            // Read from the phone when its turn comes, and not kept in memory until then.
            if here.contains(n), n > part { loads[n] = nil }
            running.remove(n)
            if !Task.isCancelled, self.plan != nil { fetchAhead(from: max(n, part) + 1, plan) }
            return data
        }
    }

    private func fetchPart(_ n: Int, _ plan: SoundPlan) async throws -> Data {
        if let key, let data = await cache?.part(key, n), !data.isEmpty {
            here.insert(n)
            return data
        }
        let range = plan.parts[n].bytes
        var waits = retryAfter, used: FoundSound?, isShort = false
        while true {
            do {
                let data: Data, now = try await self.found()
                used = now
                switch now.place {
                case .file(let url, _):
                    guard let range else { throw UnknownSound("another kind of sound than before") }
                    data = try await fetch(url, range)
                    guard data.count == range.count else { throw CutShort() }
                case .pieces(let dash):
                    guard range == nil, dash.pieces.count == plan.parts.count else { throw UnknownSound("another kind of sound than before") }
                    data = try await fetch(dash.pieces[n], nil)
                }
                if let key, await cache?.keep(data, as: n, of: key) == true { here.insert(n) }
                return data
            } catch {
                try Task.checkCancellation()
                if error is UnknownSound { throw error }
                // An answer that ends early, twice: the address has no more of the song than that. A network that is gone says so itself.
                let isCut = error is CutShort && (isShort || waits.isEmpty)
                isShort = error is CutShort
                let isRefused = if case .refused(let status)? = error as? ServiceProblem { [401, 403, 404, 410].contains(status) } else { false }
                if isRefused || isCut {
                    // The address no longer works. Another part may have seen that already.
                    if let used, found == used {
                        guard searches < 4 else { throw isCut ? UnknownSound("a file that is cut off") : error }
                        found = nil
                    }
                    isShort = false
                    continue
                }
                guard !waits.isEmpty else { throw error }
                try await Task.sleep(nanoseconds: UInt64(waits.removeFirst() * 1e9))
            }
        }
    }

    /// Fewer bytes than were asked for, and no word of trouble.
    private struct CutShort: Error {}

    private var finding: Task<FoundSound, any Error>?

    /// The sound's address, asked for once whoever needs it.
    private func found() async throws -> FoundSound {
        if let found { return found }
        if finding == nil {
            searches += 1
            let again = searches > 1
            finding = Task { try await self.find(again) }
        }
        defer { finding = nil }
        guard let asked = finding else { throw CancellationError() }
        let new = try await asked.value
        // The same song in another quality wouldn't fit the parts that are here.
        if plan != nil, let key, new.key != key { throw UnknownSound("another sound than before") }
        found = new
        return new
    }

    private func length(of url: URL) async throws -> Int? {
        var r = URLRequest(url: url, timeoutInterval: 20)
        r.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        let (_, response) = try await send(r)
        guard (200..<300).contains(response.statusCode) else { throw ServiceProblem.refused(response.statusCode) }
        // "bytes 0-0/12345"
        if let all = response.value(forHTTPHeaderField: "Content-Range")?.split(separator: "/").last.flatMap({ Int($0) }) { return all }
        return response.statusCode == 200 ? response.value(forHTTPHeaderField: "Content-Length").flatMap { Int($0) } : nil
    }

    private func fetch(_ url: URL, _ range: Range<Int>?) async throws -> Data {
        var r = URLRequest(url: url, timeoutInterval: 20)
        if let range { r.setValue("bytes=\(range.lowerBound)-\(range.upperBound - 1)", forHTTPHeaderField: "Range") }
        let (data, response) = try await send(r)
        guard (200..<300).contains(response.statusCode) else { throw ServiceProblem.refused(response.statusCode) }
        // A server that knows no ranges sends the whole file.
        if let range, response.statusCode == 200, data.count > range.count { return data.subdata(in: min(range.lowerBound, data.count)..<min(range.upperBound, data.count)) }
        return data
    }
}
