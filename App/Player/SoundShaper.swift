import AVFoundation
import StashKit

/// The equalizer as iOS plays it: the twelve filters of `Equalizer`, and behind them a limiter for what a boost takes over full scale. It is in the player's way only while the
/// equalizer is on.
@MainActor
final class SoundShaper {
    let filters = AVAudioUnitEQ(numberOfBands: 12)
    /// It leaves everything a phone can play alone.
    let limiter = LimiterUnit.node()

    /// Takes what [equalizer] comes to. [comparing]: the song as it was made, as loud as the equalizer plays it. [rate]: the song's own.
    func set(_ equalizer: Equalizer, comparing: Bool, rate: Double) {
        for (filter, band) in zip(equalizer.filters, filters.bands) {
            band.filterType = switch filter.kind {
            case .peak: .parametric
            case .lowShelf: .resonantLowShelf
            case .highShelf: .resonantHighShelf
            }
            band.frequency = Float(filter.hz)
            // A song of a low rate has nothing where the highest bands are.
            band.bypass = filter.hz >= 0.49 * rate
            if !band.bypass { band.bandwidth = Float(filter.octaves(rate)) }
            band.gain = comparing ? 0 : Float(filter.db)
        }
        filters.globalGain = comparing ? Float(equalizer.compareLevel) : 0
    }
}
