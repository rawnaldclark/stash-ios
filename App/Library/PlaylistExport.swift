import StashKit
import SwiftUI

/// Save as text file (Android's, in the share sheet of a playlist): a song a line, "Artist - Title", which other apps and playlist converters can read.
struct SaveAsText: View {
    @Binding var text: TextFile?
    let songs: () -> [Track]

    var body: some View {
        Button("Save as text file", systemImage: "doc.text") { text = TextFile(PlaylistExport.of(songs())) }
    }
}

private struct SavesText: ViewModifier {
    @Binding var text: TextFile?
    let name: String
    @Environment(Library.self) private var library

    func body(content: Content) -> some View {
        content.fileExporter(isPresented: Binding { text != nil } set: { if !$0 { text = nil } }, document: text, contentType: .plainText, defaultFilename: PlaylistExport.fileName(name)) { result in
            switch result {
            case .success: library.message = "Saved to a text file."
            case .failure: library.message = "Couldn't save the file."
            }
        }
    }
}

extension View {
    /// Asks where the file goes as soon as there is [text].
    func savesText(_ text: Binding<TextFile?>, as name: String) -> some View { modifier(SavesText(text: text, name: name)) }
}
