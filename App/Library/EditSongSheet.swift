import PhotosUI
import StashKit
import SwiftUI

struct EditButton: View {
    let action: () -> Void
    var body: some View { Button("Edit details", systemImage: "pencil", action: action) }
}

/// "Edit details": a song's title, artist, album and cover, as the listener wants them (Android's EditSongSheet).
struct EditSongSheet: View {
    let track: Track
    @Environment(Library.self) private var library
    @Environment(Search.self) private var search
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album
    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var artist: String
    @State private var record: String
    @State private var cover = NewCover.same
    @State private var others = Others.notAsked
    @State private var problem: String?
    @State private var isSaving = false
    @State private var asksToDiscard = false
    @State private var picksPhoto = false
    @State private var photo: PhotosPickerItem?

    private enum NewCover: Equatable { case same, photo(Data), found(String) }
    private enum Others: Equatable { case notAsked, looking, none, failed, found([RemoteTrack]) }

    init(track: Track) {
        self.track = track
        _title = State(initialValue: track.title)
        _artist = State(initialValue: track.artist)
        _record = State(initialValue: track.album)
    }

    private var isChanged: Bool { title != track.title || artist != track.artist || record != track.album || cover != .same }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Save stays above what scrolls.
            HStack(spacing: 0) {
                Text("Edit details").stashFont(.titleSmall).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                if isSaving { ProgressView().controlSize(.small).frame(width: 64, height: 44) } else {
                    Button { save() } label: { Text("Save").stashFont(.bodyStrong).foregroundStyle(album.ink).frame(minWidth: 64, minHeight: 44).contentShape(Rectangle()) }
                        .buttonStyle(.plain).disabled(!isChanged).opacity(isChanged ? 1 : 0.4)
                }
            }
            .padding(.leading, 20).padding(.trailing, 8).padding(.top, 20)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        picture.frame(width: 112, height: 112).clipShape(RoundedRectangle(cornerRadius: 12)).accessibilityLabel("Cover")
                        VStack(alignment: .leading, spacing: 0) {
                            link("Choose from photos") { picksPhoto = true }
                            link("Find other covers") { Task { await look() } }.disabled(others == .looking)
                            if cover != .same { link("Keep the first cover") { cover = .same } }
                        }
                    }
                    found
                    if let problem { Text(verbatim: problem).stashFont(.body).foregroundStyle(Color(Palette.error)) }
                    field("Title", $title)
                    field("Artist", $artist)
                    field("Album", $record)
                    if track.isEdited { link("Put the original back") { putBack() }.foregroundStyle(Color(palette.textSecondary)) }
                }
                .padding(.horizontal, 20).padding(.vertical, 8)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .foregroundStyle(Color(palette.text))
        .background(Color(palette.elevated).ignoresSafeArea())
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        // Put away with a change on it: nothing is lost before that is answered.
        .interactiveDismissDisabled(isChanged)
        .safeAreaInset(edge: .bottom) { if isChanged { link("Discard changes") { asksToDiscard = true }.padding(.leading, 20) } }
        .confirmationDialog("Discard your changes?", isPresented: $asksToDiscard, titleVisibility: .visible) {
            Button("Discard", role: .destructive) { dismiss() }
            Button("Keep editing", role: .cancel) {}
        } message: { Text("They aren't saved yet.") }
        .photosPicker(isPresented: $picksPhoto, selection: $photo, matching: .images)
        .onChange(of: photo) { _, now in
            guard let now else { return }
            photo = nil
            Task {
                // Nil: what was picked can't be read as a picture.
                guard let data = try? await now.loadTransferable(type: Data.self), UIImage(data: data) != nil else { return problem = "Couldn't read that picture. Try another." }
                (cover, problem) = (.photo(data), nil)
            }
        }
    }

    @ViewBuilder private var picture: some View {
        switch cover {
        case .same: SongCover(track: track, side: 112, corner: 12)
        case .photo(let data): if let image = UIImage(data: data) { Image(uiImage: image).resizable().scaledToFill() }
        case .found(let url): RemoteCover(url: url, corner: 12, size: 112)
        }
    }

    @ViewBuilder private var found: some View {
        switch others {
        case .notAsked: EmptyView()
        case .looking: quiet("Looking for covers…")
        case .none: quiet("No other covers found for this title and artist.")
        case .failed: quiet("Couldn't look for covers. Check your connection and try again.")
        case .found(let songs):
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(songs, id: \.id) { song in
                        let url = song.artURL ?? "", isPicked = cover == .found(url)
                        Button { (cover, problem) = (.found(url), nil) } label: {
                            RemoteCover(url: url, corner: 10, size: 76).overlay { if isPicked { RoundedRectangle(cornerRadius: 10).strokeBorder(album.accent, lineWidth: 2) } }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(song.album.isEmpty ? "Another cover" : "Cover of \(song.album)")
                        .accessibilityAddTraits(isPicked ? .isSelected : [])
                    }
                }
            }
        }
    }

    private func quiet(_ words: String) -> some View { Text(verbatim: words).stashFont(.body).foregroundStyle(Color(palette.textSecondary)) }
    private func link(_ words: String, _ act: @escaping () -> Void) -> some View {
        Button(action: act) { Text(verbatim: words).stashFont(.bodyStrong).foregroundStyle(album.ink).frame(minHeight: 40).contentShape(Rectangle()) }.buttonStyle(.plain).disabled(isSaving)
    }
    private func field(_ name: String, _ text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: name).stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary)).accessibilityHidden(true)
            TextField("", text: text).stashFont(.body).textInputAutocapitalization(.words).autocorrectionDisabled().submitLabel(.done).accessibilityLabel(Text(verbatim: name))
        }
        .padding(.horizontal, 14).padding(.vertical, 8).frame(minHeight: 56)
        .background(Color(palette.glass), in: RoundedRectangle(cornerRadius: 14))
        .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(Color(palette.glassBorder)) }
    }

    /// The covers that YouTube Music has for this title and artist, each once.
    private func look() async {
        (others, problem) = (.looking, nil)
        do {
            var known = Set<String>()
            let songs = try await search.catalog.search(YouTubeSound.words(for: title, by: artist)).songs.filter { song in song.artURL.map { known.insert($0).inserted } ?? false }
            others = songs.isEmpty ? .none : .found(Array(songs.prefix(12)))
        } catch { others = .failed }
    }

    private func save() {
        (isSaving, problem) = (true, nil)
        Task {
            defer { isSaving = false }
            var edit = SongEdit(track)
            (edit.title, edit.artist, edit.album) = (title, artist, record)
            if cover != .same {
                guard let name = await kept() else { return problem = "Couldn't get that cover, so nothing was changed. Try again or choose another." }
                edit.artName = name
            }
            guard library.edit(track, edit) else {
                if cover != .same, let name = edit.artName { library.musicFiles.deleteCover(name) }
                return problem = "Couldn't save. Try again."
            }
            library.message = "Saved"
            dismiss()
        }
    }

    /// The new cover among the others here; nil when it can't be had.
    private func kept() async -> String? {
        var data: Data?
        switch cover {
        case .same: return nil
        case .photo(let photo): data = photo
        case .found(let url): data = await RemoteCovers.shared.load(url, side: 1200)?.jpegData(compressionQuality: 0.95)
        }
        guard let data else { return nil }
        let files = library.musicFiles, id = track.id
        return await Task.detached(priority: .userInitiated) { files.keepPicture(data, for: id, side: 1000, as: "song") }.value
    }

    private func putBack() {
        guard library.edit(track, nil) else { return problem = "Couldn't save. Try again." }
        library.message = "The original is back"
        dismiss()
    }
}
