import Foundation

/// Off, on a schedule, or whenever music plays: how a station goes on the air by itself (Android's AutoLiveMode).
public enum AutoLiveMode: String, CaseIterable, Sendable {
    case off, schedule, always
    public var name: String {
        switch self {
        case .off: "Off"
        case .schedule: "On a schedule"
        case .always: "Always"
        }
    }
    public var words: String {
        switch self {
        case .off: "Your station goes on the air only when you tap Go live."
        case .schedule: "Playing music during these hours puts your station on the air. It ends after the song that's playing when the hours do."
        case .always: "Whenever you play music, your station is on the air. Never while Offline or during a private session."
        }
    }
}

extension Station {
    public var mode: AutoLiveMode { goesLive.flatMap(AutoLiveMode.init) ?? .off }
}

extension StationSchedule {
    public static let mostWindows = 7
    /// "09:00" as minutes since midnight.
    static func minutes(_ time: String) -> Int? {
        guard time.range(of: "^([01][0-9]|2[0-3]):[0-5][0-9]$", options: .regularExpression) != nil else { return nil }
        let parts = time.split(separator: ":").compactMap { Int($0) }
        return parts[0] * 60 + parts[1]
    }
    public static func time(_ minutes: Int) -> String { String(format: "%02d:%02d", minutes / 60 % 24, minutes % 60) }

    private func runs(_ calendar: Calendar, from first: Int, to last: Int, of now: Date) -> [(start: Date, end: Date)] {
        let today = calendar.startOfDay(for: now)
        return (first...last).flatMap { n -> [(start: Date, end: Date)] in
            guard let day = calendar.date(byAdding: .day, value: n, to: today), let after = calendar.date(byAdding: .day, value: 1, to: day) else { return [] }
            // Monday is 1 here, and 2 in the calendar.
            let number = (calendar.component(.weekday, from: day) + 5) % 7 + 1
            func at(_ minutes: Int, _ day: Date) -> Date? { calendar.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: day) }
            return windows.filter { $0.day == number }.compactMap { window in
                guard let from = Self.minutes(window.start), let to = Self.minutes(window.end), let start = at(from, day), let end = at(to, to > from ? day : after) else { return nil }
                return (start, end)
            }
        }
    }
    private var calendar: Calendar? {
        guard let zone = TimeZone(identifier: zone) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar
    }
    /// When the window that [now] is in is over; yesterday's may still run past midnight.
    public func end(at now: Date) -> Date? { calendar.flatMap { runs($0, from: -1, to: 0, of: now).filter { $0.start <= now && now < $0.end }.map(\.end).max() } }

    /// With this one too, in the order of the week; nil for one that is there already, that is no time, or when there are enough. The same time twice would be a whole day by accident.
    public func adding(_ window: Window, zone: String = TimeZone.current.identifier) -> StationSchedule? {
        guard windows.count < Self.mostWindows, !windows.contains(window), (1...7).contains(window.day), let from = Self.minutes(window.start), let to = Self.minutes(window.end), from != to else { return nil }
        return StationSchedule(zone: zone, windows: (windows + [window]).sorted { ($0.day, $0.start) < ($1.day, $1.start) })
    }
    public func without(_ window: Window, zone: String = TimeZone.current.identifier) -> StationSchedule { StationSchedule(zone: zone, windows: windows.filter { $0 != window }) }
}

extension StationSchedule.Window {
    /// "Fri 21:00 – 01:00".
    public func words(_ locale: Locale = .current) -> String { "\(Self.dayName(day, locale)) \(start) – \(end)" }
    public static func dayName(_ day: Int, _ locale: Locale = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = locale
        return calendar.shortStandaloneWeekdaySymbols[min(7, max(1, day)) % 7]
    }
}

/// Puts the listener's station on the air when music begins in its hours, once for each time it does, and lets it end with them (Android's AutoLive).
public struct AutoLive: Sendable {
    public enum Room: Sendable { case none, hosting, elsewhere }
    public struct Facts: Sendable {
        public var station: Station?
        public var isPlaying: Bool
        public var room: Room
        /// Stash isn't Offline, Community is on, the server has sessions and there is a network.
        public var isPossible: Bool
        public init(station: Station?, isPlaying: Bool, room: Room, isPossible: Bool) { (self.station, self.isPlaying, self.room, self.isPossible) = (station, isPlaying, room, isPossible) }
    }
    public enum Step: Equatable, Sendable { case nothing, goLive(Station), endAfterSong }

    private var was = false, isWaiting = false, until: Date?, opened: Date?, hasAsked = false
    /// A session takes a moment to exist.
    static let opening = 30.0
    public init() {}

    public mutating func look(_ facts: Facts, at now: Date) -> Step {
        let mode = facts.station?.mode ?? .off, end = mode == .schedule ? facts.station?.schedule?.end(at: now) : nil
        let isTime = facts.isPlaying && (mode == .always || end != nil)
        defer { was = isTime }
        if facts.room == .hosting {
            isWaiting = false
            guard opened != nil, let until, now >= until, !hasAsked else { return .nothing }
            hasAsked = true
            return .endAfterSong
        }
        if let opened, facts.room == .none, now.timeIntervalSince(opened) >= Self.opening { (self.opened, until, hasAsked) = (nil, nil, false) }
        if opened != nil { return .nothing }
        // It begins once with the music; whoever ends the session isn't put on again while that plays on.
        if isTime, !was { isWaiting = true }
        if !isTime { isWaiting = false }
        guard isWaiting, let station = facts.station, facts.room == .none, facts.isPossible, !station.isHidden, !station.isRemoved else { return .nothing }
        (isWaiting, opened, until, hasAsked) = (false, now, end, false)
        return .goLive(station)
    }
}
