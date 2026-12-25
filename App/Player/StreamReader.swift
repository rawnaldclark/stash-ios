import AVFoundation
import StashKit

/// A song that streams, as sound for the engine: FLAC as StashKit reads it, AAC through iOS's own decoder.
actor StreamReader {
    /// Made here and handed over once: nobody else has it.
    struct Sound: @unchecked Sendable { let buffer: AVAudioPCMBuffer }

    /// The engine's own kind of sound, so a stream and a file of one sample rate run together.
    nonisolated let format: AVAudioFormat
    /// The whole song, in samples.
    nonisolated let length: Int
    nonisolated let about: SoundAbout?
    private let stream: SoundStream
    private let decoder: AVAudioConverter?

    init(_ stream: SoundStream) async throws {
        let plan = try await stream.open(), about = await stream.about
        guard plan.channels <= 2, let format = AVAudioFormat(standardFormatWithSampleRate: Double(plan.sampleRate), channels: AVAudioChannelCount(plan.channels)) else {
            await stream.close()
            throw UnknownSound("more than two channels")
        }
        var decoder: AVAudioConverter?
        if let cookie = plan.cookie {
            var kind = AudioStreamBasicDescription(mSampleRate: format.sampleRate, mFormatID: kAudioFormatMPEG4AAC, mFormatFlags: 0, mBytesPerPacket: 0, mFramesPerPacket: 1024,
                                                   mBytesPerFrame: 0, mChannelsPerFrame: format.channelCount, mBitsPerChannel: 0, mReserved: 0)
            decoder = AVAudioFormat(streamDescription: &kind).flatMap { AVAudioConverter(from: $0, to: format) }
            guard decoder != nil else {
                await stream.close()
                throw UnknownSound("AAC iOS can't decode")
            }
            decoder?.magicCookie = Data(cookie)
        }
        self.stream = stream
        self.format = format
        self.decoder = decoder
        self.about = about
        length = plan.samples
    }

    /// Goes on from [sample] of the song.
    func start(at sample: Int) async throws {
        try await stream.seek(to: sample)
        decoder?.reset()
    }

    /// The next of the song, about half a second of it; nil at the end.
    func next() async throws -> Sound? {
        while let chunk = try await stream.next() {
            if let buffer = try decode(chunk) { return Sound(buffer: buffer) }
        }
        return nil
    }

    /// Fetches the front of the song, so it starts at once when its turn comes.
    func prepare() async throws { try await stream.prepare() }

    func close() async { await stream.close() }

    private func decode(_ chunk: SoundChunk) throws -> AVAudioPCMBuffer? {
        switch chunk.body {
        case .samples(let channels):
            guard let (buffer, out) = empty(chunk.count) else { return nil }
            for (c, samples) in channels.enumerated() where c < out.count {
                samples.withUnsafeBufferPointer { from in
                    guard let start = from.baseAddress else { return }
                    out[c].update(from: start + chunk.skip, count: chunk.count)
                }
            }
            return buffer
        case .packets(let bytes, let sizes):
            let whole = try decode(bytes, sizes)
            guard let from = whole.floatChannelData, let (buffer, out) = empty(min(chunk.count, Int(whole.frameLength) - chunk.skip)) else { return nil }
            for c in 0..<out.count { out[c].update(from: from[c] + chunk.skip, count: Int(buffer.frameLength)) }
            return buffer
        }
    }

    private func empty(_ count: Int) -> (AVAudioPCMBuffer, [UnsafeMutablePointer<Float>])? {
        guard count > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)), let out = buffer.floatChannelData else { return nil }
        buffer.frameLength = AVAudioFrameCount(count)
        return (buffer, (0..<Int(format.channelCount)).map { out[$0] })
    }

    /// AAC packets, 1024 samples each, one after the other.
    private func decode(_ bytes: [UInt8], _ sizes: [Int]) throws -> AVAudioPCMBuffer {
        guard let decoder, let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(sizes.count * 1024 + 4096)) else { throw UnknownSound("no AAC decoder") }
        let packets = AVAudioCompressedBuffer(format: decoder.inputFormat, packetCapacity: AVAudioPacketCount(sizes.count), maximumPacketSize: max(1, sizes.max() ?? 1))
        guard bytes.count <= Int(packets.byteCapacity), let places = packets.packetDescriptions else { throw UnknownSound("AAC iOS can't decode") }
        bytes.withUnsafeBytes { from in
            guard let start = from.baseAddress else { return }
            packets.data.copyMemory(from: start, byteCount: from.count)
        }
        packets.byteLength = UInt32(bytes.count)
        packets.packetCount = AVAudioPacketCount(sizes.count)
        var at = 0
        for (n, size) in sizes.enumerated() {
            places[n] = AudioStreamPacketDescription(mStartOffset: Int64(at), mVariableFramesInPacket: 0, mDataByteSize: UInt32(size))
            at += size
        }
        var isGiven = false, problem: NSError?
        let status = decoder.convert(to: out, error: &problem) { _, state in
            guard !isGiven else { state.pointee = .noDataNow; return nil }
            isGiven = true
            state.pointee = .haveData
            return packets
        }
        guard status != .error else { throw problem ?? UnknownSound("AAC that can't be decoded") }
        return out
    }
}
