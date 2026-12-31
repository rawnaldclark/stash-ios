import AVFoundation
import StashKit

/// The equalizer as iOS plays it: the twelve filters of `Equalizer`, then the volume boost, and behind them a limiter for what either takes over full scale. It is in the player's way
/// only while the equalizer is on or the boost is up.
@MainActor
final class SoundShaper {
    let filters = AVAudioUnitEQ(numberOfBands: 12)
    /// It leaves everything a phone can play alone.
    let limiter = LimiterUnit.node()
    private var unit: LimiterUnit? { limiter.auAudioUnit as? LimiterUnit }

    /// The sound goes through here from now on: it comes in as loud as it was, and glides to the boost.
    func comesIn() { unit?.comesIn() }

    /// Takes what [equalizer] comes to. [comparing]: the song as it was made, as loud as the equalizer plays it. [boost]: the volume boost, in decibels; it isn't the equalizer's.
    /// [rate]: the song's own.
    func set(_ equalizer: Equalizer, comparing: Bool, boost: Int = 0, rate: Double) {
        unit?.boost(to: VolumeBoost.factor(boost))
        for (filter, band) in zip(equalizer.filters, filters.bands) {
            band.filterType = switch filter.kind {
            case .peak: .parametric
            case .lowShelf: .resonantLowShelf
            case .highShelf: .resonantHighShelf
            }
            band.frequency = Float(filter.hz)
            // A song of a low rate has nothing where the highest bands are.
            band.bypass = filter.hz >= 0.49 * rate || !equalizer.on
            if !band.bypass { band.bandwidth = Float(filter.octaves(rate)) }
            band.gain = comparing ? 0 : Float(filter.db)
        }
        filters.globalGain = comparing && equalizer.on ? Float(equalizer.compareLevel) : 0
    }
}
