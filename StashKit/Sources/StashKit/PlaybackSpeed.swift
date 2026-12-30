import Foundation

/// How fast songs play, in words (Android's PlaybackSpeedText).
public enum PlaybackSpeed {
    public static let presets = [0.25, 0.5, 0.75, 1, 1.25, 1.5, 1.75, 2]
    public static let range = 0.1...4.0

    /// "1x", "1.25x", "0.1x".
    public static func words(_ speed: Double) -> String {
        let hundredths = Int((speed * 100).rounded()), rest = hundredths % 100
        let part = rest == 0 ? "" : rest % 10 == 0 ? ".\(rest / 10)" : rest < 10 ? ".0\(rest)" : ".\(rest)"
        return "\(hundredths / 100)\(part)x"
    }

    /// As the picker calls it: 1x is "Normal".
    public static func label(_ speed: Double) -> String { speed == 1 ? "Normal" : words(speed) }

    /// What the field for a speed of one's own takes after a keystroke, or nil to refuse it: digits and one point, with two places at most. A
    /// comma becomes a point, as the keypad types one where numbers are written with it.
    public static func typed(_ text: String) -> String? {
        let text = text.replacingOccurrences(of: ",", with: "."), parts = text.split(separator: ".", omittingEmptySubsequences: false)
        let isFine = parts.count <= 2 && text.count <= 6 && parts.allSatisfy { $0.allSatisfy { ("0"..."9").contains($0) } } && (parts.count < 2 || parts[1].count <= 2)
        return isFine ? text : nil
    }

    /// The speed [text] asks for; nil outside of what Stash plays.
    public static func parse(_ text: String) -> Double? { Double(text).flatMap { range.contains($0) ? $0 : nil } }
}
