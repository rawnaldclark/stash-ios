import StashKit
import XCTest
@testable import Stash

@MainActor
final class UpdatesTests: XCTestCase {
    private var defaults: UserDefaults!

    override func setUp() async throws {
        defaults = UserDefaults(suiteName: "updates-tests")
        defaults.removePersistentDomain(forName: "updates-tests")
    }

    private actor Server {
        private(set) var asked = 0
        private var build: Int?
        init(_ build: Int?) { self.build = build }
        func set(_ build: Int?) { self.build = build }
        func answer() throws -> Data {
            asked += 1
            guard let build else { throw URLError(.notConnectedToInternet) }
            return Data(#"{"apps":[{"versions":[{"version":"0.1.0","buildVersion":"\#(build)","downloadURL":"https://github.com/rawnaldclark/stash-ios/releases/download/v1/Stash.ipa"}]}]}"#.utf8)
        }
    }

    private func updates(_ server: Server) -> Updates { Updates(defaults: defaults, installed: ("0.1.0", 130)) { try await server.answer() } }

    func testANewerBuildIsOfferedOnceADayUntilItIsPutAway() async throws {
        let server = Server(131), now = Date(), u = updates(server)
        await u.lookNowAndThen(at: now)
        let update = try XCTUnwrap(u.offered)
        XCTAssertEqual(u.answer, .found(update))
        u.offered = nil
        await u.lookNowAndThen(at: now + 3600)
        XCTAssertNil(u.offered)
        await u.lookNowAndThen(at: now + 90_000)
        XCTAssertEqual(u.offered, update, "Later is not never")
        u.skip(update)
        XCTAssertNil(u.offered)
        let again = updates(server)
        await again.lookNowAndThen(at: now + 180_000)
        XCTAssertNil(again.offered)
        await again.lookNow()
        XCTAssertEqual(again.offered, update, "the listener asked")
        again.offered = nil
        await server.set(132)
        await again.lookNowAndThen(at: now + 270_000)
        XCTAssertEqual(again.offered?.build, 132)
        let asked = await server.asked
        XCTAssertEqual(asked, 5)
    }

    func testTheSameBuildAndNoAnswer() async throws {
        let server = Server(130), u = updates(server)
        await u.lookNow()
        XCTAssertEqual(u.answer, .latest)
        await server.set(nil)
        await u.lookNow()
        XCTAssertEqual(u.answer, .failed)
        XCTAssertNil(u.offered)
        // One that reached nobody is no look: the next time Stash opens it looks again.
        let other = updates(server)
        defaults.removeObject(forKey: "updateCheck")
        await other.lookNowAndThen()
        await server.set(131)
        await other.lookNowAndThen()
        XCTAssertNotNil(other.offered)
    }
}
