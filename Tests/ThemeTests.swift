import StashKit
import SwiftUI
import XCTest
@testable import Stash

/// Settings › Appearance › Theme.
@MainActor
final class ThemeTests: XCTestCase {
    private var window: UIWindow!
    override func tearDown() async throws { window?.isHidden = true }

    private func choice() throws -> (ThemeChoice, UserDefaults, String) {
        let name = UUID().uuidString, defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        return (ThemeChoice(defaults: defaults), defaults, name)
    }

    func testItOpensAsAndroidDoesAndKeepsWhatIsChosen() throws {
        let (theme, defaults, name) = try choice()
        defer { defaults.removePersistentDomain(forName: name) }
        XCTAssertEqual(theme.mode, .system)
        XCTAssertNil(theme.mode.scheme)
        XCTAssertTrue(theme.isBlack)
        XCTAssertTrue(theme.followsSong)
        XCTAssertEqual(theme.summary, "Follow system · Pure black")
        (theme.mode, theme.isBlack, theme.followsSong) = (.dark, false, false)
        XCTAssertEqual(theme.summary, "Dark")
        let again = ThemeChoice(defaults: defaults)
        XCTAssertEqual(again.mode, .dark)
        XCTAssertFalse(again.isBlack)
        XCTAssertFalse(again.followsSong)
        (again.isBlack, again.mode) = (true, .light)
        XCTAssertEqual(again.summary, "Light", "black is for the dark alone")
    }

    /// What a page under the theme is told.
    @MainActor private final class Told { var ground: ThemeGround?; var scheme: ColorScheme? }
    private struct Page: View {
        let told: Told
        @Environment(\.ground) private var ground
        @Environment(\.colorScheme) private var scheme
        var body: some View {
            let _ = (told.ground = ground, told.scheme = scheme)
            Color(ground.palette.background)
        }
    }

    private func see(_ theme: ThemeChoice, _ style: UIUserInterfaceStyle, darkArt: Bool = false) async throws -> Told {
        let told = Told()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        window = UIWindow(windowScene: scene)
        window.overrideUserInterfaceStyle = style
        window.rootViewController = UIHostingController(rootView: Page(told: told).modifier(FullArtTheme(isOn: darkArt)).stashTheme().environment(theme))
        window.isHidden = false
        for _ in 0..<100 where told.ground == nil { try await Task.sleep(for: .milliseconds(20)) }
        try await Task.sleep(for: .milliseconds(100))
        return told
    }

    func testTheGroundFollowsThePhoneAndTheChoice() async throws {
        let (theme, defaults, name) = try choice()
        defer { defaults.removePersistentDomain(forName: name) }
        let night = try await see(theme, .dark)
        XCTAssertEqual(night.ground, .black)
        theme.isBlack = false
        for _ in 0..<100 where night.ground != .dark { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(night.ground, .dark, "it changes while it is open")
        let day = try await see(theme, .light)
        XCTAssertEqual(day.ground, .light)
        let player = try await see(theme, .light, darkArt: true)
        XCTAssertEqual(player.ground, .dark, "Full art stands on the cover's dark blend")
        XCTAssertEqual(player.scheme, .dark)
    }

    func testANeutralAppKeepsTheSongForThePlayer() throws {
        let cover = try XCTUnwrap(CoverPalette(pixels: [UInt32](repeating: 0xFFE05020, count: 100)))
        let neutral = AlbumLook(roles: .idle(on: .black), isPlaying: true, cover: cover)
        XCTAssertEqual(neutral.roles.accent, Palette.black.accent)
        XCTAssertEqual(neutral.ofSong(on: .black).roles, cover.roles(on: .black))
        XCTAssertNotEqual(neutral.ofSong(on: .black).roles.accent, Palette.black.accent)
    }
}
