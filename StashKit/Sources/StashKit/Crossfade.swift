import Foundation

/// One song fading into the next: when, for how long, and how loud each of the two is (Android's CrossfadeFade and its service's
/// evaluateCrossfade). Every time here is on the listener's clock: at twice the speed the last six seconds of a song are over in three.
public enum Crossfade {
    /// What Settings offers, in seconds, and what it begins with.
    public static let choices = 1...12, usual = 6

    /// Whether a song this long is faded out of at all: a very short one would hardly be heard alone.
    public static func applies(_ wanted: Double, to song: Double) -> Bool { wanted > 0 && song > 2 * wanted }

    /// How long the fade is that begins now, with so much [left] of the song; nil while there is more left than that, or too little for one
    /// to be heard as one. It begins a moment early, so that all of it fits.
    public static func length(_ wanted: Double, left: Double) -> Double? {
        guard wanted > 0, left <= wanted + 0.3 else { return nil }
        let fade = min(wanted, left - 0.05)
        return fade >= min(0.8, wanted / 2) ? fade : nil
    }

    /// How loud the song that ends and the one that begins are, [t] of the way through: together as loud as one song all the way.
    public static func levels(_ t: Double) -> (out: Float, in: Float) {
        let angle = min(max(t, 0), 1) * .pi / 2
        return (Float(cos(angle)), Float(sin(angle)))
    }
}
