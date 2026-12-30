import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// Full art: Now Playing's cover across the whole width, behind the controls (Android's FullArtMath.kt, its numbers and its choices).
public enum FullArt {
    /// How fast a cover drifts across the part the screen can't show, in points a second.
    public enum Pan: String, CaseIterable, Sendable {
        case off, slow, normal, fast
        public var speed: Double {
            switch self {
            case .off: 0
            case .slow: 8
            case .normal: 16
            case .fast: 28
            }
        }
        public var name: String { rawValue.capitalized }
    }

    /// What the cover melts into under the controls.
    public enum Blend: String, CaseIterable, Sendable {
        case blurred, solid
        public var name: String { self == .blurred ? "Blurred art" : "Solid color" }
    }

    /// A square cover is this many screen widths across: 1 fits all of it.
    public static let zooms = 1.0...2.0
    /// The art's height at most, of the screen's.
    public static let tallest = 0.62
    /// How much of its brightness the cover's bottom edge keeps as a solid blend.
    static let darkened = 0.62

    /// Where the art goes on a screen of [screen], and the zoom left over past its greatest height, which scales the cover up inside it.
    public static func box(on screen: CGSize, zoom: Double) -> (box: CGRect, zoom: Double) {
        let width = Double(screen.width), height = max(1, min(zoom * width, tallest * Double(screen.height)))
        return (CGRect(x: 0, y: 0, width: width, height: height), max(1, zoom * width / height))
    }

    /// A cover of [cover] filling [box], centred, its sides cut.
    public static func crop(_ cover: CGSize, to box: CGSize, zoom: Double = 1) -> CGRect {
        let scale = max(Double(box.width / cover.width), Double(box.height / cover.height)) * zoom
        let width = Double(cover.width) * scale, height = Double(cover.height) * scale
        return CGRect(x: (Double(box.width) - width) / 2, y: (Double(box.height) - height) / 2, width: width, height: height)
    }

    /// The same [seconds] into its time there: it goes from one edge of what the crop hides toward the other, slow at both ends, then rests. What is too
    /// wide to cross within [hold] is crossed through its middle, so that it never hurries.
    public static func pan(_ cover: CGSize, over box: CGSize, zoom: Double = 1, after seconds: Double, back: Bool = false, hold: Double, speed: Double) -> CGRect {
        var crop = crop(cover, to: box, zoom: zoom)
        let (hidden, travel, isWide) = way(crop, over: box, hold: hold, speed: speed)
        guard travel > 0 else { return crop }
        let gone = ease(seconds / max(0.001, travel / speed))
        let along: Double = (hidden - travel) / 2 + travel * (back ? 1 - gone : gone)
        if isWide { crop.origin.x = -along } else { crop.origin.y = -along }
        return crop
    }

    /// How long that takes; 0 where nothing is hidden or nothing moves.
    public static func panTime(_ cover: CGSize, over box: CGSize, zoom: Double = 1, hold: Double, speed: Double) -> Double {
        let travel = way(crop(cover, to: box, zoom: zoom), over: box, hold: hold, speed: speed).travel
        return travel > 0 ? travel / speed : 0
    }

    private static func way(_ crop: CGRect, over box: CGSize, hold: Double, speed: Double) -> (hidden: Double, travel: Double, isWide: Bool) {
        let wide = Double(crop.width - box.width), high = Double(crop.height - box.height), isWide = wide >= high
        let hidden = isWide ? wide : high
        return hidden > 0.5 && speed > 0 ? (hidden, min(hidden, speed * hold), isWide) : (0, 0, isWide)
    }

    /// How long a cover is held in a song of [length] seconds: all of it, or an even share of at most 40 seconds. 20 where the length isn't known.
    public static func hold(in length: Double) -> Double { length > 0 ? length / max(1, (length / 40).rounded(.up)) : 20 }

    /// How a song paces the pages of its album: which one each stretch of it shows, and how long a stretch is. They share the song evenly, 10 to 40 seconds each, so that the last one ends with it.
    public struct Turns: Equatable, Sendable {
        let pages: [Int]
        let hold: Double
        /// The song's length isn't known: they go round for as long as it plays.
        let isEndless: Bool

        /// [cycles] off: the front stays.
        public init(length: Double, pages count: Int, cycles: Bool) {
            let count = max(1, count)
            if !cycles { (pages, hold, isEndless) = ([0], length > 0 ? length : 20, false) } else if length <= 0 { (pages, hold, isEndless) = (Array(0..<count), 20, true) } else {
                // A long song goes round them again; a short one shows the first ones, for which it has time.
                let all = length / Double(count) < 10 ? Array(0..<min(count, max(1, Int(length / 10)))) : (0..<(max(1, Int((length / Double(count * 40)).rounded(.up))) * count)).map { $0 % count }
                (pages, hold, isEndless) = (all, length / Double(all.count), false)
            }
        }
        public func stretch(at seconds: Double) -> Int {
            let stretch = Int(max(0, seconds) / hold)
            return isEndless ? stretch : min(stretch, pages.count - 1)
        }
        public func page(_ stretch: Int) -> Int { pages[max(0, stretch) % pages.count] }
    }

    static func ease(_ part: Double) -> Double { 0.5 - 0.5 * cos(.pi * min(1, max(0, part))) }

    /// [from] to [to], [part] of the way.
    public static func between(_ from: CGRect, _ to: CGRect, _ part: Double) -> CGRect {
        func mix(_ a: CGFloat, _ b: CGFloat) -> Double { Double(a) + Double(b - a) * part }
        let x = mix(from.minX, to.minX), y = mix(from.minY, to.minY), width = mix(from.width, to.width), height = mix(from.height, to.height)
        return CGRect(x: x, y: y, width: width, height: height)
    }

    /// The solid blend: the average of a cover's lowest pixels, darkened for the white type on it.
    public static func solid(_ pixels: [ARGB]) -> ARGB {
        guard !pixels.isEmpty else { return ARGB(0xFF000000) }
        func part(_ shift: UInt32) -> UInt32 {
            let sum = pixels.reduce(0) { $0 + Int($1.value >> shift & 0xFF) }
            return UInt32((Double(sum / pixels.count) * darkened).rounded()) << shift
        }
        return ARGB(0xFF000000 | part(16) | part(8) | part(0))
    }
}
