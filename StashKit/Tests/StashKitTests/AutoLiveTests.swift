@testable import StashKit
import XCTest

/// From Android's AutoLiveTest and AutoLiveScheduleTest.
final class AutoLiveTests: XCTestCase {
    private let zone = "America/New_York"
    /// Fridays from nine in the evening until one at night, and Saturday mornings.
    private var hours: StationSchedule { StationSchedule(zone: zone, windows: [.init(day: 5, start: "21:00", end: "01:00"), .init(day: 6, start: "09:00", end: "10:30")]) }
    private func date(_ text: String) -> Date { ISO8601DateFormatter().date(from: text + "-05:00")! }

    private func station(_ mode: String, _ schedule: StationSchedule? = nil, isHidden: Bool = false) -> Station {
        var fields: [String: Any] = ["id": "Station1", "name": "Night Bus", "mine": true, "autoLive": mode, "hidden": isHidden]
        fields["schedule"] = schedule?.fields
        return Station(JSON(try! JSONSerialization.data(withJSONObject: fields))!)!
    }

    func testHours() {
        // December 18, 2026 is a Friday.
        XCTAssertNil(hours.end(at: date("2026-12-18T20:59:00")))
        XCTAssertEqual(hours.end(at: date("2026-12-18T21:00:00")), date("2026-12-19T01:00:00"))
        XCTAssertEqual(hours.end(at: date("2026-12-19T00:59:00")), date("2026-12-19T01:00:00"), "past midnight")
        XCTAssertNil(hours.end(at: date("2026-12-19T01:00:00")))
        XCTAssertEqual(hours.end(at: date("2026-12-19T09:30:00")), date("2026-12-19T10:30:00"))
        XCTAssertNil(StationSchedule(zone: "Nowhere", windows: hours.windows).end(at: date("2026-12-18T22:00:00")))
    }

    func testChangingThem() {
        let monday = StationSchedule.Window(day: 1, start: "08:00", end: "09:00")
        XCTAssertEqual(hours.adding(monday, zone: zone)?.windows.map(\.day), [1, 5, 6])
        XCTAssertNil(hours.adding(hours.windows[0]))
        XCTAssertNil(hours.adding(.init(day: 1, start: "08:00", end: "08:00")))
        XCTAssertNil(hours.adding(.init(day: 1, start: "8:00", end: "09:00")))
        XCTAssertEqual(hours.without(hours.windows[0], zone: zone).windows.map(\.day), [6])
        let full = StationSchedule(zone: zone, windows: (1...7).map { .init(day: $0, start: "08:00", end: "09:00") })
        XCTAssertNil(full.adding(.init(day: 1, start: "10:00", end: "11:00")))
        let english = Locale(identifier: "en_US")
        XCTAssertEqual(hours.windows[0].words(english), "Fri 21:00 – 01:00")
        XCTAssertEqual((1...7).map { StationSchedule.Window.dayName($0, english) }, ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"])
        XCTAssertEqual(StationSchedule.time(1_290), "21:30")
    }

    func testOnTheAirWithTheMusic() {
        var auto = AutoLive()
        let always = station("always"), now = date("2026-12-18T12:00:00")
        func facts(_ isPlaying: Bool, _ room: AutoLive.Room = .none, isPossible: Bool = true, of station: Station? = nil) -> AutoLive.Facts { .init(station: station ?? always, isPlaying: isPlaying, room: room, isPossible: isPossible) }
        XCTAssertEqual(auto.look(facts(false), at: now), .nothing)
        XCTAssertEqual(auto.look(facts(true), at: now), .goLive(always))
        XCTAssertEqual(auto.look(facts(true), at: now.addingTimeInterval(1)), .nothing, "it is opening")
        XCTAssertEqual(auto.look(facts(true, .hosting), at: now.addingTimeInterval(5)), .nothing)
        // The listener ended it and plays on.
        XCTAssertEqual(auto.look(facts(true), at: now.addingTimeInterval(100)), .nothing)
        XCTAssertEqual(auto.look(facts(false), at: now.addingTimeInterval(110)), .nothing)
        XCTAssertEqual(auto.look(facts(true), at: now.addingTimeInterval(120)), .goLive(always), "the next time it plays")
        // Never out of a friend's session, and later than that once it is over.
        auto = AutoLive()
        XCTAssertEqual(auto.look(facts(true, .elsewhere), at: now), .nothing)
        XCTAssertEqual(auto.look(facts(true, isPossible: false), at: now), .nothing)
        XCTAssertEqual(auto.look(facts(true), at: now), .goLive(always))
        auto = AutoLive()
        XCTAssertEqual(auto.look(facts(true, of: station("off")), at: now), .nothing)
        XCTAssertEqual(auto.look(facts(true, of: station("always", isHidden: true)), at: now), .nothing)
    }

    func testTheHoursEndIt() {
        var auto = AutoLive()
        let mine = station("schedule", hours)
        func look(_ time: String, _ room: AutoLive.Room = .none) -> AutoLive.Step { auto.look(.init(station: mine, isPlaying: true, room: room, isPossible: true), at: date(time)) }
        XCTAssertEqual(look("2026-12-18T20:30:00"), .nothing)
        XCTAssertEqual(look("2026-12-18T21:00:10"), .goLive(mine), "music that plays already counts once the hours come")
        XCTAssertEqual(look("2026-12-18T21:00:20", .hosting), .nothing)
        XCTAssertEqual(look("2026-12-19T01:00:20", .hosting), .endAfterSong)
        XCTAssertEqual(look("2026-12-19T01:00:50", .hosting), .nothing, "once")
        XCTAssertEqual(look("2026-12-19T01:03:00"), .nothing)
        XCTAssertEqual(look("2026-12-19T09:00:10"), .goLive(mine))
        // One that the listener opened is theirs to end.
        auto = AutoLive()
        XCTAssertEqual(look("2026-12-18T21:10:00", .hosting), .nothing)
        XCTAssertEqual(look("2026-12-19T01:10:00", .hosting), .nothing)
    }
}
