import SwiftUI
import XCTest
@testable import Stash

/// Only on this branch, which is for testing alone: iOS's file sheets put away the moment they come, as BackupsTests did it when the app ended by itself on December 30.
@MainActor
final class FileSheetsAsBeforeTests: XCTestCase {
    func testPutAwayAtOnce() async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString), defaults = try XCTUnwrap(UserDefaults(suiteName: "file-sheets-tests"))
        let library = Library(folder: folder), backups = Backups(library: library, defaults: defaults), auto = AutoBackups(library: library, backups: backups, defaults: defaults)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        defer { UserDefaults.standard.removeObject(forKey: "sheet") }
        for sheet in ["import", "folder", "save"] {
            UserDefaults.standard.set(sheet, forKey: "sheet")
            let window = UIWindow(windowScene: scene), host = UIHostingController(rootView: BackupCard().stashTheme().environment(backups).environment(auto))
            window.rootViewController = host
            window.makeKeyAndVisible()
            for _ in 0..<100 where host.presentedViewController == nil { try await Task.sleep(for: .milliseconds(100)) }
            print("TEST \(sheet): \(type(of: host.presentedViewController))")
            host.dismiss(animated: false)
            window.isHidden = true
        }
    }
}
