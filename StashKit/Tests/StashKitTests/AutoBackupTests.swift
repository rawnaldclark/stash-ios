import XCTest
@testable import StashKit

final class AutoBackupTests: XCTestCase {
    private let folder = Data("a folder".utf8)
    private let calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "America/New_York")!; return c }()
    private func at(_ day: Int, _ hour: Int = 8, _ minute: Int = 0) -> Date { calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))! }

    func testNothingIsDueUntilTheyAreOnAndHaveAFolder() {
        var auto = AutoBackup()
        XCTAssertFalse(auto.isDue(at: at(1), calendar))
        XCTAssertFalse(auto.turn(.day), "a folder comes first")
        XCTAssertNil(auto.every)
        auto.use(folder, name: "Backups", isSame: false, every: .day)
        XCTAssertTrue(auto.isDue(at: at(1), calendar), "the first one right away")
        XCTAssertTrue(auto.turn(nil))
        XCTAssertFalse(auto.isDue(at: at(1), calendar))
        XCTAssertTrue(auto.turn(.week), "the folder is still known")
    }

    func testDaysCountAndNotHours() {
        var auto = AutoBackup()
        auto.use(folder, name: "Backups", isSame: false, every: .day)
        _ = auto.saved("a", at: at(1, 8))
        XCTAssertFalse(auto.isDue(at: at(1, 23, 59), calendar))
        XCTAssertTrue(auto.isDue(at: at(2, 7, 30), calendar))
        XCTAssertTrue(auto.turn(.week))
        XCTAssertFalse(auto.isDue(at: at(7, 23), calendar))
        XCTAssertTrue(auto.isDue(at: at(8, 0, 1), calendar))
        XCTAssertFalse(auto.isDue(at: at(1, 6), calendar), "the clock was put back a little")
        _ = auto.saved("b", at: at(28))
        XCTAssertTrue(auto.isDue(at: at(8), calendar), "the clock was far ahead when that one was saved")
    }

    func testTheNewestSevenStay() {
        var auto = AutoBackup()
        auto.use(folder, name: "Backups", isSame: false, every: .day)
        for day in 1...7 { XCTAssertEqual(auto.saved("\(day)", at: at(day)), []) }
        XCTAssertEqual(auto.saved("8", at: at(8)), ["1"])
        XCTAssertEqual(auto.files, ["2", "3", "4", "5", "6", "7", "8"])
        auto.use(folder, name: "Backups", isSame: true, every: .week)
        XCTAssertEqual(auto.files.count, 7, "the same folder, picked again")
        XCTAssertEqual(auto.savedAt, at(8))
        auto.use(Data("another".utf8), name: "Other", isSame: false, every: .week)
        XCTAssertEqual(auto.files, [], "what is in the one before stays there")
        XCTAssertNil(auto.savedAt)
    }

    func testWhatDidNotWorkIsTriedAgain() {
        var auto = AutoBackup()
        auto.use(folder, name: "Backups", isSame: false, every: .day)
        auto.failed(.notSaved, at: at(1, 8))
        XCTAssertFalse(auto.isDue(at: at(1, 8, 30), calendar))
        XCTAssertTrue(auto.isDue(at: at(1, 9, 1), calendar))
        _ = auto.saved("a", at: at(1, 9, 1))
        XCTAssertNil(auto.problem)
        auto.failed(.folder, at: at(2, 9))
        XCTAssertFalse(auto.turn(.day), "only picking a folder again helps")
        XCTAssertEqual(auto.every, .day)
        XCTAssertTrue(auto.turn(nil), "off is always possible")
        auto.use(folder, name: "Backups", isSame: true, every: .day)
        XCTAssertNil(auto.problem)
        XCTAssertTrue(auto.isDue(at: at(2, 9, 1), calendar))
    }

    func testNamesSortByAgeAndNoneIsWrittenOver() {
        XCTAssertEqual(AutoBackup.name(at: at(6, 3, 12), calendar.timeZone), "stash-backup-2026-12-06-0312.stashbackup")
        XCTAssertEqual(AutoBackup.name(at: at(6, 3, 12), calendar.timeZone) { $0 == "stash-backup-2026-12-06-0312.stashbackup" }, "stash-backup-2026-12-06-0312-2.stashbackup")
    }

    func testItIsKept() throws {
        var auto = AutoBackup()
        auto.use(folder, name: "Backups", isSame: false, every: .week)
        _ = auto.saved("a", at: at(1))
        auto.failed(.folder, at: at(9))
        XCTAssertEqual(try JSONDecoder().decode(AutoBackup.self, from: JSONEncoder().encode(auto)), auto)
    }
}
