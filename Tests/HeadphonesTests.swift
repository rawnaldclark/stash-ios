import AVFoundation
import StashKit
import XCTest
@testable import Stash

/// Headphones that are pulled out and come back, by what iOS tells the player of them. Android's HeadphoneResumeGateTest.
@MainActor
final class HeadphonesTests: XCTestCase {
    private var folder: URL!
    private var library: Library!
    private var player: Player!
    private var defaults: UserDefaults!
    private var suite = ""

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        suite = UUID().uuidString
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        library = Library(folder: folder)
        player = Player(library: library, rule: PlaybackTests.rule)
        await library.add([try XCTUnwrap(Bundle(for: Self.self).url(forResource: "tagged.flac", withExtension: nil))])
        player.setRepeat(.all)
    }

    override func tearDown() async throws {
        player.pause()
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: folder)
    }

    private func wait(_ seconds: Double = 6, for what: String, _ met: () -> Bool) async throws {
        let end = Date().addingTimeInterval(seconds)
        while !met() {
            guard Date() < end else { return XCTFail("Waited \(seconds) s for: \(what)") }
            try await Task.sleep(for: .milliseconds(20))
        }
    }
    private func unplug(_ port: AVAudioSession.Port = .bluetoothA2DP) { player.routeChanged(.oldDeviceUnavailable, from: [port], to: [.builtInSpeaker]) }
    private func plugIn(_ port: AVAudioSession.Port = .bluetoothA2DP) { player.routeChanged(.newDeviceAvailable, from: [.builtInSpeaker], to: [port]) }
    /// Longer than the player takes to go on.
    private func staysPaused(_ why: String) async throws {
        try await Task.sleep(for: .milliseconds(900))
        XCTAssertFalse(player.isPlaying, why)
    }
    private func begin() async throws {
        player.play(library.tracks)
        try await wait(for: "sound") { player.position > 0.2 }
    }

    func testOffTheMusicStaysPaused() async throws {
        let headphones = Headphones(player: player, defaults: defaults)
        XCTAssertFalse(headphones.resumes, "off at first, as on Android")
        try await begin()
        unplug()
        XCTAssertFalse(player.isPlaying)
        XCTAssertFalse(player.isWaitingForHeadphones)
        plugIn()
        try await staysPaused("nobody asked for it")
    }

    func testTheMusicGoesOnWhereItWas() async throws {
        let headphones = Headphones(player: player, defaults: defaults)
        headphones.resumes = true
        XCTAssertTrue(Headphones(player: Player(library: library, rule: PlaybackTests.rule), defaults: defaults).resumes, "the next run has it")
        for port in [AVAudioSession.Port.bluetoothA2DP, .headphones, .usbAudio, .bluetoothLE] {
            try await begin()
            let song = player.current?.id
            unplug(port)
            // iOS may tell it twice.
            unplug(port)
            XCTAssertFalse(player.isPlaying, "never out loud")
            XCTAssertTrue(player.isWaitingForHeadphones)
            let place = player.position
            try await Task.sleep(for: .milliseconds(300))
            XCTAssertEqual(player.position, place, "silent while it waits")
            plugIn(port)
            try await wait(for: "the music to go on in \(port.rawValue)") { player.isPlaying && player.position > place }
            XCTAssertLessThan(player.position, place + 0.6)
            XCTAssertEqual(player.current?.id, song)
            XCTAssertFalse(player.isWaitingForHeadphones)
        }
    }

    func testWhatElseHappensEndsTheWaiting() async throws {
        Headphones(player: player, defaults: defaults).resumes = true
        try await begin()
        // Paused already: whoever did that meant it.
        player.pause()
        unplug()
        XCTAssertFalse(player.isWaitingForHeadphones)
        plugIn()
        try await staysPaused("it was paused before they went")
        // Paused once more while it waits, as on the lock screen.
        player.resume()
        unplug()
        XCTAssertTrue(player.isWaitingForHeadphones)
        player.pause()
        XCTAssertFalse(player.isWaitingForHeadphones)
        plugIn()
        try await staysPaused("the listener is done")
        // Played on out loud, and paused there.
        player.resume()
        unplug()
        player.resume()
        XCTAssertFalse(player.isWaitingForHeadphones)
        player.pause()
        plugIn()
        try await staysPaused("that was another pause")
        // A speaker is no pair of headphones: not the one that went, nor the one that comes.
        player.resume()
        unplug(.airPlay)
        XCTAssertFalse(player.isPlaying)
        XCTAssertFalse(player.isWaitingForHeadphones)
        player.resume()
        unplug()
        plugIn(.airPlay)
        try await staysPaused("a speaker came")
        XCTAssertTrue(player.isOnAirPlay)
        XCTAssertTrue(player.isWaitingForHeadphones)
    }

    func testItWaitsAFewMinutesAndNoLonger() async throws {
        let headphones = Headphones(player: player, defaults: defaults)
        headphones.resumes = true
        XCTAssertEqual(player.patience, 300)
        player.patience = 0.3
        try await begin()
        unplug()
        try await wait(for: "the end of the waiting") { !player.isWaitingForHeadphones }
        plugIn()
        try await staysPaused("too late")
        // Turned off while it waits.
        player.patience = 300
        player.resume()
        unplug()
        headphones.resumes = false
        XCTAssertFalse(player.isWaitingForHeadphones)
    }
}
