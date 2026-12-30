import Foundation

/// What a finger on the player's cover asks for (Android's ArtGestureMath): a swipe skips, and two taps on a side seek ten seconds.
public enum CoverHand {
    public enum Skip: Sendable { case next, previous }
    /// The share of the cover's width that a swipe has to go, and that a flick has to: below it a flick is a tap that slid.
    static let far = 0.3, near = 0.08
    /// Points a second that make it a flick.
    static let flick = 900.0
    /// How much the cover follows toward a side where there is nothing.
    static let stiff = 0.3

    /// The skip that a swipe over [travel] points asks for when the finger lifts at [speed]; less than nothing is to the left, where the next song comes in. A flick back takes it back.
    public static func skip(_ travel: Double, speed: Double, width: Double, hasNext: Bool, hasPrevious: Bool) -> Skip? {
        guard width > 0, travel != 0 else { return nil }
        let share = abs(travel) / width, isFast = abs(speed) >= flick, isSame = (speed < 0) == (travel < 0)
        if isFast, !isSame { return nil }
        guard share >= far || (isFast && share >= near) else { return nil }
        return travel < 0 ? (hasNext ? .next : nil) : (hasPrevious ? .previous : nil)
    }
    /// Where the cover is for a finger that went [travel].
    public static func place(_ travel: Double, hasNext: Bool, hasPrevious: Bool) -> Double { (travel < 0 ? hasNext : hasPrevious) ? travel : travel * stiff }

    /// Two taps on the left third go back, on the right one forward, and in the middle nowhere.
    public static func side(_ x: Double, width: Double) -> Int { width <= 0 ? 0 : x < width / 3 ? -1 : x > width * 2 / 3 ? 1 : 0 }

    /// Two taps, or several such the same way soon after each other: they add up, each from where the last one went, since the player is a moment behind.
    public struct Seek: Equatable, Sendable {
        public static let step = 10.0, window = 1.2
        public let side: Int
        public let seconds: Double
        /// Where it leaves the song.
        public let target: Double
        public let at: Double

        public init(_ side: Int, after last: Seek?, at: Double, position: Double, duration: Double) {
            let run = last.flatMap { $0.side == side && (0...Self.window).contains(at - $0.at) ? $0 : nil }
            self.side = side
            seconds = (run?.seconds ?? 0) + Self.step
            target = min(max(0, (run?.target ?? position) + Double(side) * Self.step), max(0, duration))
            self.at = at
        }
        /// "+20 s".
        public var words: String { "\(side < 0 ? "−" : "+")\(Int(seconds)) s" }
    }
    /// One tap on a side turns the cover over, unless it is one more of a run.
    public static func turns(after last: Seek?, at: Double) -> Bool { last.map { !(0...Seek.window).contains(at - $0.at) } ?? true }
}

extension PlayQueue {
    /// Whether a swipe finds a song there: where the buttons do.
    public var hasNext: Bool { following(skipping: true) != nil }
    public var hasPrevious: Bool {
        var other = self
        return other.goBack()
    }
}
