import AVFoundation
import StashKit

/// `Limiter` as a stop on the sound's way through iOS's engine, with the volume boost in front of it.
final class LimiterUnit: AUAudioUnit {
    private static var what: AudioComponentDescription {
        AudioComponentDescription(componentType: kAudioUnitType_Effect, componentSubType: 0x6c69_6d74, componentManufacturer: 0x5374_7368, componentFlags: 0, componentFlagsMask: 0)
    }

    private static let isKnown: Void = AUAudioUnit.registerSubclass(LimiterUnit.self, as: what, name: "Stash: Limiter", version: 1)

    static func node() -> AVAudioUnitEffect {
        _ = isKnown
        return AVAudioUnitEffect(audioComponentDescription: what)
    }

    private let limiter = Limiter()
    private let inlet: AUAudioUnitBus, outlet: AUAudioUnitBus
    private lazy var inlets = AUAudioUnitBusArray(audioUnit: self, busType: .input, busses: [inlet])
    private lazy var outlets = AUAudioUnitBusArray(audioUnit: self, busType: .output, busses: [outlet])

    override init(componentDescription: AudioComponentDescription, options: AudioComponentInstantiationOptions = []) throws {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2) else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(kAudioUnitErr_FormatNotSupported)) }
        inlet = try AUAudioUnitBus(format: format)
        outlet = try AUAudioUnitBus(format: format)
        for bus in [inlet, outlet] { bus.maximumChannelCount = 8 }
        try super.init(componentDescription: componentDescription, options: options)
    }

    /// How much louder all that comes in is made: the volume boost. The limiter is right behind it.
    func boost(to factor: Float) { limiter.boost(to: factor) }
    /// See `Limiter.comesIn`.
    func comesIn() { limiter.comesIn() }

    override var inputBusses: AUAudioUnitBusArray { inlets }
    override var outputBusses: AUAudioUnitBusArray { outlets }
    override var latency: TimeInterval { Double(limiter.delay) / outlet.format.sampleRate }

    override func allocateRenderResources() throws {
        try super.allocateRenderResources()
        limiter.configure(rate: outlet.format.sampleRate, channels: Int(outlet.format.channelCount))
    }

    /// Runs where iOS asks for the sound, so it takes no memory and waits for nothing.
    override var internalRenderBlock: AUInternalRenderBlock {
        nonisolated(unsafe) let limiter = limiter
        return { flags, time, frames, _, output, _, pull in
            guard let pull else { return kAudioUnitErr_NoConnection }
            let status = pull(flags, time, frames, 0, output)
            guard status == noErr else { return status }
            let sides = UnsafeMutableAudioBufferListPointer(output)
            guard sides.count == limiter.channels, sides.allSatisfy({ $0.mData != nil }) else { return kAudioUnitErr_FormatNotSupported }
            limiter.process(frames: Int(frames)) { sides[$0].mData!.assumingMemoryBound(to: Float.self) }
            // The end of a song is still inside when silence goes in.
            flags.pointee.remove(.unitRenderAction_OutputIsSilence)
            return noErr
        }
    }
}
