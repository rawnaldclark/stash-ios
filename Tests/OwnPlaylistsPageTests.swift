import SwiftUI
import XCTest
@testable import Stash

/// The dialog that asks for a playlist's name.
@MainActor
final class OwnPlaylistsPageTests: XCTestCase {
    private struct Asks: View {
        let before: String
        @State private var isAsking = false
        var body: some View {
            Color.clear.asksForName("Rename Playlist", "Rename", before: before, isPresented: $isAsking) { _ in }
                .task {
                    try? await Task.sleep(for: .milliseconds(200))
                    isAsking = true
                }
        }
    }

    func testRenamingStartsFromTheNameItHas() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene), page = UIHostingController(rootView: Asks(before: "Late Drives"))
        window.rootViewController = page
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        for _ in 0..<200 where page.presentedViewController == nil { try await Task.sleep(for: .milliseconds(50)) }
        let dialog = try XCTUnwrap(page.presentedViewController as? UIAlertController)
        XCTAssertEqual(dialog.title, "Rename Playlist")
        XCTAssertEqual(dialog.textFields?.map(\.text), ["Late Drives"])
        // iOS decides which comes first.
        XCTAssertEqual(Set(dialog.actions.map(\.title)), ["Cancel", "Rename"])
        dialog.dismiss(animated: false)
    }
}
