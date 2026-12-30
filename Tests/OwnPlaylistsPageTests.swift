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

    /// A picture of the listener's own becomes a square of 512 among the covers.
    func testAPictureOfOnesOwn() throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString), files = MusicFiles(root: folder)
        try files.create()
        defer { try? FileManager.default.removeItem(at: folder) }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        // Red with a blue band at each side: the cut keeps the middle.
        let wide = UIGraphicsImageRenderer(size: CGSize(width: 900, height: 300), format: format).pngData { page in
            UIColor.blue.setFill()
            page.fill(CGRect(x: 0, y: 0, width: 900, height: 300))
            UIColor.red.setFill()
            page.fill(CGRect(x: 300, y: 0, width: 300, height: 300))
        }
        let name = try XCTUnwrap(files.keepPicture(wide, for: 7)), kept = try XCTUnwrap(UIImage(contentsOfFile: files.cover(name).path(percentEncoded: false)))
        XCTAssertEqual(kept.size, CGSize(width: 512, height: 512))
        for corner in [CGRect(x: 0, y: 0, width: 8, height: 8), CGRect(x: 504, y: 504, width: 8, height: 8)] {
            var pixel = [UInt8](repeating: 0, count: 4)
            let part = try XCTUnwrap(kept.cgImage?.cropping(to: corner))
            pixel.withUnsafeMutableBytes { raw in
                CGContext(data: raw.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?
                    .draw(part, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            }
            XCTAssertTrue(pixel[0] > 180 && pixel[2] < 90, "the bands are gone: \(pixel)")
        }
        XCTAssertNotEqual(files.keepPicture(wide, for: 7), name, "a new picture never has an old one's name")
        XCTAssertNil(files.keepPicture(Data("no picture".utf8), for: 7))
    }
}
