import StashKit
import SwiftUI
import XCTest
@testable import Stash

/// Full art: the player's cover across the whole width.
@MainActor
final class FullArtTests: XCTestCase {
    private var folder: URL!
    private var window: UIWindow!

    override func setUp() async throws { folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString) }
    override func tearDown() async throws {
        window?.isHidden = true
        try? FileManager.default.removeItem(at: folder)
    }

    /// Blue, with a red foot.
    private func picture(_ side: CGFloat, upper: UIColor = .blue) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { context in
            upper.setFill()
            context.fill(CGRect(x: 0, y: 0, width: side, height: side))
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: side * 0.8, width: side, height: side * 0.2))
        }
    }

    private func page(_ art: String, upper: UIColor = .blue) -> FullArtState.Page {
        let small = picture(48, upper: upper)
        return .init(art: art, image: picture(600, upper: upper), small: small, edge: FullArt.solid(Covers.foot(of: small)))
    }

    private func wait(_ seconds: Double = 10, for what: String, _ met: () -> Bool) async throws {
        let end = Date().addingTimeInterval(seconds)
        while !met() {
            guard Date() < end else { return XCTFail("Waited \(seconds) s for: \(what)") }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    /// What the window shows at a point of it.
    private func colour(_ x: Double, _ y: Double) throws -> (red: Double, green: Double, blue: Double) {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let shot = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }
        let one = try XCTUnwrap(shot.cgImage?.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)))
        var bytes = [UInt8](repeating: 0, count: 4)
        try bytes.withUnsafeMutableBytes { raw in
            let context = try XCTUnwrap(CGContext(data: raw.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)),
                                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(one, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        return (Double(bytes[0]) / 255, Double(bytes[1]) / 255, Double(bytes[2]) / 255)
    }

    func testItIsOnAtFirstAndWhatIsChosenIsKept() throws {
        let name = UUID().uuidString, defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let first = FullArtChoice(defaults: defaults)
        XCTAssertTrue(first.isOn)
        XCTAssertEqual(first.zoom, 1)
        XCTAssertEqual(first.pan, .slow)
        XCTAssertEqual(first.blend, .solid)
        (first.isOn, first.zoom, first.pan, first.blend) = (false, 1.4, .fast, .blurred)
        let again = FullArtChoice(defaults: defaults)
        XCTAssertFalse(again.isOn)
        XCTAssertEqual(again.zoom, 1.4)
        XCTAssertEqual(again.pan, .fast)
        XCTAssertEqual(again.blend, .blurred)
    }

    func testTheSquareStaysUntilTheCoverIsInHand() async throws {
        let state = FullArtState()
        state.want(true, still: true)
        XCTAssertFalse(state.isOut, "nothing to show yet")
        state.show(page("one"), still: true)
        XCTAssertTrue(state.isOut)
        XCTAssertTrue(state.isDark)
        state.want(false, still: true)
        XCTAssertFalse(state.isDark)
        try await wait(for: "the square to be back") { !state.isOut }
        state.want(true, still: true)
        state.show(nil, still: true)
        XCTAssertFalse(state.isOut, "a song without a cover keeps the square")
        state.show(page("two"), still: true)
        XCTAssertTrue(state.isOut, "and the next one with a cover brings it out again")
    }

    func testTheMusicMovesItsClockAndAPauseStopsIt() {
        let state = FullArtState(), start = Date()
        state.plays(true, at: start)
        XCTAssertEqual(state.played(at: start.addingTimeInterval(4)), 4, accuracy: 0.001)
        state.plays(false, at: start.addingTimeInterval(5))
        XCTAssertEqual(state.played(at: start.addingTimeInterval(60)), 5, accuracy: 0.001)
        state.plays(true, at: start.addingTimeInterval(60))
        XCTAssertEqual(state.played(at: start.addingTimeInterval(62)), 7, accuracy: 0.001)
    }

    func testTheCoverFillsTheWidthAndMeltsIntoItsOwnFoot() async throws {
        let state = FullArtState(), name = UUID().uuidString, defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let player = Player(library: Library(folder: folder), rule: PlaybackTests.rule)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        window = UIWindow(windowScene: scene)
        let size = window.bounds.size
        // The square cover: 24 points in from both sides, a sixth of the way down.
        let square = CGRect(x: 24, y: size.height / 6, width: size.width - 48, height: size.width - 48)
        window.rootViewController = UIHostingController(rootView: ZStack {
            Color.green.ignoresSafeArea()
            FullArtLayer(state: state, square: square, isReading: false)
        }
        .coordinateSpace(.named(NowPlaying.space)).environment(player).environment(FullArtChoice(defaults: defaults)))
        window.isHidden = false
        state.want(true, still: true)
        state.show(page("one"), still: true)
        try await Task.sleep(for: .milliseconds(500))

        let edge = try colour(3, 200)
        XCTAssertGreaterThan(edge.blue, 0.7, "the cover reaches the edge of the screen")
        XCTAssertLessThan(edge.green, 0.1)
        let foot = try colour(size.width / 2, size.height - 60)
        XCTAssertGreaterThan(foot.red, 0.1, "its own foot, darkened, runs to the bottom")
        XCTAssertLessThan(foot.red, 0.45)
        XCTAssertLessThan(foot.green, 0.1)
        XCTAssertLessThan(foot.blue, 0.1)
        state.want(false, still: true)
        try await wait(for: "the square to be back") { !state.isOut }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertGreaterThan(try colour(3, 200).green, 0.5, "nothing of it is left")
        // The same with the way out and back to be seen.
        state.want(true, still: false)
        try await wait(for: "the cover to be all the way out") { state.isFull }
        XCTAssertGreaterThan(try colour(3, 200).blue, 0.7)
        state.want(false, still: false)
        XCTAssertFalse(state.isFull)
        try await wait(for: "the square to be back after the way") { !state.isOut }
    }

    func testTheLookOnADarkGroundComesFromTheSameCover() throws {
        let cover = try XCTUnwrap(Covers.palette(of: picture(64)))
        let light = AlbumLook(roles: cover.roles(on: .light), isPlaying: true, cover: cover), dark = light.ofSong(on: .dark)
        XCTAssertEqual(dark.roles, cover.roles(on: .dark))
        XCTAssertTrue(dark.isPlaying)
    }
}
