import Foundation

/// When the music goes to sleep (Android's SleepTimerController.State).
public enum SleepTimer: Equatable, Sendable { case off, until(Date), endOfSong }

/// What the timer says of the time that is left (Android's SleepTimerReadout). Every value is rounded up, as a countdown is: with 22:01 left the
/// caption says 23m, and it never reads nothing while the music still plays.
public enum SleepWords {
    private static func up(_ seconds: Double, _ unit: Double = 1) -> Int { seconds <= 0 ? 0 : Int((seconds / unit).rounded(.up)) }
    private static func two(_ n: Int) -> String { n < 10 ? "0\(n)" : "\(n)" }
    private static func counted(_ n: Int, _ unit: String) -> String { "\(n) \(unit)\(n == 1 ? "" : "s")" }

    /// Under the moon: "23m", "1h 5m", "3h", and a clock in the last minute, "0:45".
    public static func caption(_ left: Double) -> String {
        if left <= 60 {
            let seconds = up(left)
            return seconds == 60 ? "1:00" : "0:" + two(seconds)
        }
        let minutes = up(left, 60), rest = minutes % 60
        return minutes < 60 ? "\(minutes)m" : rest == 0 ? "\(minutes / 60)h" : "\(minutes / 60)h \(rest)m"
    }

    /// On the sheet: "22:41", "1:02:03", "0:45".
    public static func clock(_ left: Double) -> String {
        let seconds = up(left), hours = seconds / 3600, minutes = seconds % 3600 / 60
        return (hours > 0 ? "\(hours):" + two(minutes) : "\(minutes)") + ":" + two(seconds % 60)
    }

    /// Read out: "23 minutes", "1 hour 5 minutes", in the last minute "45 seconds"; [toTheSecond] always "22 minutes 41 seconds".
    public static func spoken(_ left: Double, toTheSecond: Bool = false) -> String {
        let isExact = toTheSecond || left <= 60, seconds = isExact ? up(left) : up(left, 60) * 60
        var parts: [String] = []
        if seconds >= 3600 { parts.append(counted(seconds / 3600, "hour")) }
        if seconds % 3600 >= 60 { parts.append(counted(seconds % 3600 / 60, "minute")) }
        if seconds % 60 > 0 || seconds == 0 { parts.append(counted(seconds % 60, "second")) }
        // A whole minute that is counted in seconds.
        return parts.joined(separator: " ")
    }

    /// How long until one of these reads something else: the next whole minute, or second in the last one and [everySecond]. Nil once the time is up.
    public static func untilNext(_ left: Double, everySecond: Bool = false) -> Double? {
        guard left > 0 else { return nil }
        let unit = everySecond || left <= 60 ? 1.0 : 60.0
        return left - Double(up(left, unit) - 1) * unit
    }
}
