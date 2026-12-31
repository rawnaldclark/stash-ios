import SwiftUI
import UniformTypeIdentifiers

extension URL {
    /// Another app's file, which iOS lends for a moment. One that is only in iCloud is fetched first, so this takes a while: never on the main thread.
    func lent<T>(_ use: (URL) throws -> T) throws -> T {
        let isOutside = startAccessingSecurityScopedResource()
        defer { if isOutside { stopAccessingSecurityScopedResource() } }
        var refused: NSError?, done: Result<T, Error>?
        NSFileCoordinator().coordinate(readingItemAt: self, options: [], error: &refused) { url in done = Result { try use(url) } }
        if let refused { throw refused }
        guard let done else { throw CocoaError(.fileReadUnknown) }
        return try done.get()
    }
}

/// Words on their way into a file that the listener puts where they want it.
struct TextFile: FileDocument {
    static let readableContentTypes: [UTType] = [.plainText]
    let text: String
    init(_ text: String) { self.text = text }
    init(configuration: ReadConfiguration) throws { text = String(decoding: configuration.file.regularFileContents ?? Data(), as: UTF8.self) }
    func fileWrapper(configuration: WriteConfiguration) -> FileWrapper { FileWrapper(regularFileWithContents: Data(text.utf8)) }
}
