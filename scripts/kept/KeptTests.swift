import StashKit
import XCTest
@testable import Stash

/// Test only: what an older Stash leaves in the Keychain and the settings, and whether this one finds it. The same file is built into both.
@MainActor
final class KeptTests: XCTestCase {
    private func accounts() -> Accounts { Accounts(isFresh: false) { service, _ in PretendService(service: service, isSlow: false) } }
    private func wanted() -> SyncSchedule {
        var schedule = SyncSchedule()
        (schedule.days, schedule.hour, schedule.minute, schedule.wifiOnly) = (SyncSchedule.weekends, 21, 45, false)
        return schedule
    }

    func testLeave() async throws {
        let accounts = accounts()
        for service in Service.allCases {
            await accounts.connect(service, with: "pretend")
            guard case .connected = accounts.state(service) else { return XCTFail("\(service) isn't connected: \(accounts.state(service))") }
        }
        SyncModel(folder: .temporaryDirectory, accounts: accounts).schedule = wanted()
        let downloads = DownloadSettings(source: nil)
        (downloads.choice.quality, downloads.choice.hiRes, downloads.choice.youtubeFallback) = (.aac, false, false)
        UserDefaults.standard.set(["ines okoro", "low tide"], forKey: "recentSearches")
        UserDefaults.standard.set(true, forKey: "downloadsPaused")
        UserDefaults.standard.synchronize()
        print("KEPT left: \(Service.allCases.count) sign-ins, the schedule, the download choices, the last searches")
    }

    func testFind() async throws {
        let accounts = accounts()
        for service in Service.allCases {
            print("KEPT \(service): \(accounts.state(service))")
            switch accounts.state(service) {
            case .connected, .expired: break
            default: XCTFail("\(service) is signed out")
            }
        }
        XCTAssertEqual(SyncModel(folder: .temporaryDirectory, accounts: accounts).schedule, wanted())
        let choice = DownloadSettings(source: nil).choice
        XCTAssertEqual(choice.quality, .aac); XCTAssertFalse(choice.hiRes); XCTAssertFalse(choice.youtubeFallback); XCTAssertTrue(choice.aacWhenNoFlac)
        XCTAssertEqual(UserDefaults.standard.stringArray(forKey: "recentSearches"), ["ines okoro", "low tide"])
        XCTAssertTrue(UserDefaults.standard.bool(forKey: "downloadsPaused"))
        print("KEPT found: schedule, download choices, last searches")
    }
}
