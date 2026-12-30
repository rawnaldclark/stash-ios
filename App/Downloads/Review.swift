import StashKit
import SwiftUI

/// Songs to Review (Android's FailedMatchesViewModel): what Resync found for them, and the search under the one that is open.
@MainActor @Observable
final class Review {
    /// A song on the page: one that wasn't found, or a file that is the wrong one.
    enum Item: Identifiable, Equatable {
        case unmatched(SyncedSong), flagged(Track)

        var id: String {
            switch self {
            case .unmatched(let song): "song \(song.id)"
            case .flagged(let track): "file \(track.id)"
            }
        }
        var title: String {
            switch self {
            case .unmatched(let song): song.song.title
            case .flagged(let track): track.title
            }
        }
        var artist: String {
            switch self {
            case .unmatched(let song): song.song.artists.joined(separator: ", ")
            case .flagged(let track): track.artist
            }
        }
        var length: Int {
            switch self {
            case .unmatched(let song): song.song.durationMs
            // The file's own length is that of the wrong song.
            case .flagged: 0
            }
        }
        var words: String { YouTubeSound.words(for: title, by: artist) }
        /// The album to look on first. A song that wasn't found was looked for there already.
        var onAlbum: PageSong? {
            if case .flagged(let track) = self, !track.album.isEmpty { PageSong(track.came.title, by: track.came.artist, album: track.came.album) } else { nil }
        }
    }

    /// The versions that Resync offers, by item.
    private(set) var offers: [String: SongVersion] = [:]
    private(set) var isResyncing = false
    /// "3 of 12", and that Resync has been here.
    private(set) var progress = ""
    /// The item whose search is open.
    private(set) var open: String?
    let search: VersionSearch
    let preview: VersionPreview

    private let library: Library, downloads: Downloads
    @ObservationIgnored private var resyncing: Task<Void, Never>?

    init(source: VersionSource, player: Player, library: Library, streams: Streams, downloads: Downloads) {
        (self.library, self.downloads) = (library, downloads)
        search = VersionSearch(source)
        preview = VersionPreview(player: player, library: library, streams: streams)
    }

    var unmatched: [Item] { library.unmatched.map(Item.unmatched) }
    var flagged: [Item] { library.flagged.map(Item.flagged) }
    var all: [Item] { unmatched + flagged }

    func isSwapping(_ item: Item) -> Bool { if case .flagged(let track) = item { downloads.swapping.contains(track.id) } else { false } }

    // MARK: Resync

    private struct Ask: Sendable { let id, words, title, artist: String, length: Int, wrong: String?, onAlbum: PageSong? }

    /// Looks for every song again, four at a time.
    func resync() {
        resyncing?.cancel()
        let asks = all.map { item in
            let wrong: String? = if case .flagged(let track) = item { library.video(of: track) } else { nil }
            return Ask(id: item.id, words: item.words, title: item.title, artist: item.artist, length: item.length, wrong: wrong, onAlbum: item.onAlbum)
        }
        guard !asks.isEmpty else { return }
        (offers, isResyncing, progress) = ([:], true, "0 of \(asks.count)")
        resyncing = Task { [source = search.source] in
            await withTaskGroup(of: (String, SongVersion?).self) { group in
                var next = 0, done = 0
                while done < asks.count {
                    while next < asks.count, next - done < 4 {
                        let ask = asks[next]
                        group.addTask { (ask.id, await Self.best(source, ask)) }
                        next += 1
                    }
                    guard let (id, version) = await group.next(), !Task.isCancelled else { return group.cancelAll() }
                    done += 1
                    progress = "\(done) of \(asks.count)"
                    offers[id] = version
                }
            }
            guard !Task.isCancelled else { return }
            isResyncing = false
            library.message = offers.isEmpty ? "No new matches found." : "Found \(counted(offers.count, "replacement", "replacements"))."
        }
    }

    /// The song's own album first, then YouTube Music's songs, then its videos (Android's findReplacement).
    private nonisolated static func best(_ source: VersionSource, _ ask: Ask) async -> SongVersion? {
        func best(_ found: [SongVersion]) -> SongVersion? { SongVersion.best(found, of: ask.title, by: ask.artist, length: ask.length, but: ask.wrong) }
        if let album = ask.onAlbum, let found = best(await source.album(album)) { return found }
        guard !Task.isCancelled else { return nil }
        let songs = (try? await source.songs(ask.words)) ?? []
        if let found = best(songs) { return found }
        guard !Task.isCancelled else { return nil }
        return best(songs + ((try? await source.videos(ask.words)) ?? []))
    }

    // MARK: Find it yourself

    /// One search is open at a time; a second tap on its song closes it.
    func toggle(_ item: Item) {
        let wasOpen = open == item.id
        close()
        guard !wasOpen, !isSwapping(item) else { return }
        open = item.id
        search.look(item.words)
    }

    func look(for typed: String) {
        let words = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty, open != nil else { return }
        preview.stop()
        search.look(words)
    }

    func close() {
        open = nil
        search.stop()
        preview.stop()
    }

    /// The page is gone.
    func leave() {
        close()
        resyncing?.cancel()
        (offers, isResyncing, progress) = ([:], false, "")
    }

    // MARK: The answers

    func use(_ version: SongVersion, for item: Item) {
        preview.stop()
        if open == item.id { close() }
        offers[item.id] = nil
        switch item {
        case .unmatched(let song): downloads.pick(version, for: song.id)
        case .flagged(let track): Task { await downloads.swap(track, for: version) }
        }
    }

    func useAll() { for item in unmatched { if let version = offers[item.id] { use(version, for: item) } } }

    func dismiss(_ item: Item) {
        if open == item.id { close() }
        offers[item.id] = nil
        switch item {
        case .unmatched(let song): downloads.dismiss([song.id])
        case .flagged(let track): library.flag(track, false)
        }
    }

    func dismissAll() {
        close()
        downloads.dismiss(library.unmatched.map(\.id))
    }
}

/// The songs that weren't found, and those that the listener called wrong, each with a way to find the right one (Android's FailedMatchesScreen).
struct ReviewPage: View {
    /// The file that the player sent here: its search opens by itself.
    var focus: Int64?
    @Environment(Review.self) private var review
    @Environment(Library.self) private var library
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album
    @Environment(\.dismiss) private var dismiss
    @State private var dismissing: Review.Item?
    @State private var typed = ""

    private static let right = Color(red: 0.3, green: 0.69, blue: 0.31)
    private var soft: Color { Color(palette.textSecondary) }

    var body: some View {
        let unmatched = review.unmatched, flagged = review.flagged
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                IconButton("chevron.left", "Back", size: 19) { dismiss() }
                Text(title(unmatched, flagged)).stashFont(.title).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 8)
            if unmatched.isEmpty, flagged.isEmpty { none } else {
                ScrollViewReader { scroll in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            head(unmatched, flagged)
                            ForEach(unmatched) { row($0) }
                            if !flagged.isEmpty {
                                Text("You flagged these as wrong").stashFont(.titleSmall).accessibilityAddTraits(.isHeader).padding(.horizontal, 20).padding(.top, 16)
                                Text("Tap resync above to find replacements, then approve to swap.").stashFont(.bodySmall).foregroundStyle(soft).padding(.horizontal, 20).padding(.top, 2).padding(.bottom, 8)
                                ForEach(flagged) { row($0) }
                            }
                        }
                        .padding(.bottom, 24)
                    }
                    .scrollDismissesKeyboard(.interactively)
                    .clearsChrome()
                    .onChange(of: review.open) { _, now in
                        guard let now else { return }
                        typed = review.all.first { $0.id == now }?.words ?? ""
                        withAnimation(.easeOut(duration: 0.25)) { scroll.scrollTo(now, anchor: .top) }
                    }
                }
            }
        }
        .foregroundStyle(Color(palette.text))
        .background(Color(palette.background).ignoresSafeArea())
        .stashPage()
        .task {
            library.readReviews()
            if let focus, review.open == nil, let item = review.flagged.first(where: { $0.id == "file \(focus)" }) { review.toggle(item) }
            // `-ask find`: the first song's search is open.
            if UserDefaults.standard.string(forKey: "ask") == "find", let first = review.all.first, review.open == nil { review.toggle(first) }
        }
        .onDisappear { review.leave() }
        .alert("Stop retrying this song?", isPresented: Binding { dismissing != nil } set: { if !$0 { dismissing = nil } }, presenting: dismissing) { item in
            Button("Cancel", role: .cancel) {}
            Button("Confirm") { review.dismiss(item) }
        } message: { item in
            Text("'\(item.artist) — \(item.title)' won't be downloaded during future syncs. To pick the right version instead, tap the song and find it yourself.")
        }
    }

    private func title(_ unmatched: [Review.Item], _ flagged: [Review.Item]) -> String { flagged.isEmpty ? "Unmatched Songs" : unmatched.isEmpty ? "Flagged Songs" : "Songs to Review" }

    private var none: some View {
        VStack(spacing: 4) {
            Image(systemName: "checkmark.circle.fill").font(.system(size: 64)).foregroundStyle(album.ink.opacity(0.4)).padding(.bottom, 12).accessibilityHidden(true)
            Text("All caught up!").stashFont(.titleSmall)
            Text("No unmatched songs.").stashFont(.body).foregroundStyle(soft)
        }
        .padding(.horizontal, 32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func head(_ unmatched: [Review.Item], _ flagged: [Review.Item]) -> some View {
        let words = flagged.isEmpty ? "These songs couldn't be found on YouTube during sync."
            : unmatched.isEmpty ? "Songs you flagged from Now Playing. Pick a replacement below." : "These songs couldn't be matched during sync, or you flagged them as wrong."
        let count = flagged.isEmpty ? counted(unmatched.count, "unmatched song", "unmatched songs")
            : unmatched.isEmpty ? counted(flagged.count, "flagged track", "flagged tracks") : "\(unmatched.count) unmatched · \(flagged.count) flagged · \(unmatched.count + flagged.count) total"
        let ready = unmatched.filter { review.offers[$0.id] != nil }.count
        return VStack(alignment: .leading, spacing: 8) {
            Text(words).stashFont(.body)
            Text("Tap a song to find it yourself.").stashFont(.body)
            Text(count).stashFont(.bodySmall)
            HStack(spacing: 8) {
                Button { review.resync() } label: {
                    HStack(spacing: 8) {
                        if review.isResyncing { ProgressView().controlSize(.small) } else { Image(systemName: "arrow.clockwise").accessibilityHidden(true) }
                        Text(review.isResyncing ? "Searching \(review.progress)..." : "Resync").stashFont(.bodyStrong)
                    }
                    .padding(.horizontal, 16)
                    .frame(minHeight: 44)
                    .background(Color(palette.glass), in: Capsule())
                    .contentShape(Capsule())
                }
                .buttonStyle(Pressed())
                .disabled(review.isResyncing)
                if ready > 0 { text("Approve All (\(ready))") { review.useAll() } }
                if !unmatched.isEmpty { text("Dismiss All") { review.dismissAll() } }
            }
            .foregroundStyle(Color(palette.text))
        }
        .foregroundStyle(soft)
        .padding(.horizontal, 20)
        .padding(.bottom, 8)
    }

    private func text(_ title: String, _ act: @escaping () -> Void) -> some View {
        Button(action: act) { Text(title).stashFont(.bodyStrong).foregroundStyle(album.ink).padding(.horizontal, 8).frame(minHeight: 44).contentShape(Rectangle()) }.buttonStyle(Pressed())
    }

    // MARK: A song

    private func row(_ item: Review.Item) -> some View {
        let isOpen = review.open == item.id
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Button { review.toggle(item) } label: {
                    HStack(spacing: 12) {
                        cover(item)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: item.title).stashFont(.body).lineLimit(1)
                            Text(verbatim: item.artist).stashFont(.bodySmall).foregroundStyle(soft).lineLimit(1)
                            if let line = state(item) { Text(verbatim: line).stashFont(.label).foregroundStyle(review.offers[item.id] == nil ? soft : album.ink).lineLimit(2) }
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(Pressed())
                .accessibilityHint("Find it yourself")
                if review.isSwapping(item) { ProgressView().frame(width: 44, height: 44) } else {
                    if let offer = review.offers[item.id] {
                        listen(offer, "Preview match")
                        check("Approve match") { review.use(offer, for: item) }
                    }
                    switch item {
                    case .unmatched: IconButton("xmark", "Dismiss \(item.title)", size: 14) { dismissing = item }.foregroundStyle(soft)
                    case .flagged: IconButton("flag.slash", "Unflag \(item.title) (keep current match)", size: 16) { review.dismiss(item) }.foregroundStyle(soft)
                    }
                }
            }
            .padding(.leading, 20)
            .padding(.trailing, 8)
            .padding(.vertical, 10)
            if isOpen { finder(item) }
            Color(palette.glassBorder).frame(height: 1).padding(.leading, 80).padding(.trailing, 20)
        }
        .background(isOpen ? Color(palette.glass) : .clear)
        .id(item.id)
    }

    @ViewBuilder private func cover(_ item: Review.Item) -> some View {
        switch item {
        case .unmatched(let song): RemoteCover(url: song.song.artURL, size: 48).frame(width: 48, height: 48)
        case .flagged(let track): SongCover(track: track, side: 48)
        }
    }

    private func state(_ item: Review.Item) -> String? {
        if review.isSwapping(item) { return "Swapping…" }
        if let offer = review.offers[item.id] { return "→ \(offer.song.title) — \(offer.song.artists.joined(separator: ", "))" }
        let hasLooked = !review.progress.isEmpty && !review.isResyncing
        switch item {
        case .unmatched: return hasLooked ? "No match found" : nil
        case .flagged: return hasLooked ? "No replacement found" : "Tap Resync to find replacements"
        }
    }

    // MARK: Find it yourself

    private func finder(_ item: Review.Item) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(review.offers[item.id] == nil ? "Find it yourself" : "Or find it yourself").stashFont(.titleSmall).foregroundStyle(soft).padding(.horizontal, 20).padding(.bottom, 8)
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").font(.system(size: 16)).foregroundStyle(soft).accessibilityHidden(true)
                TextField("", text: $typed, prompt: Text("Artist and song").foregroundStyle(soft)).stashFont(.body).autocorrectionDisabled().submitLabel(.search)
                    .accessibilityLabel("Artist and song")
                    .onSubmit { review.look(for: typed) }
                if !typed.isEmpty {
                    Button { typed = "" } label: { Image(systemName: "xmark").font(.system(size: 13)).frame(width: 44, height: 44).contentShape(Rectangle()) }
                        .buttonStyle(.plain).foregroundStyle(soft).accessibilityLabel("Clear search")
                }
            }
            .padding(.leading, 14)
            .frame(minHeight: 44)
            .background(Color(palette.text).opacity(0.08), in: Capsule())
            .padding(.horizontal, 20)
            .padding(.bottom, 4)
            ForEach(review.search.found) { found($0, for: item) }
            switch review.search.looking {
            case .music: line("Searching…", isBusy: true)
            case .youTube: line("Searching all of YouTube…", isBusy: true)
            case .no:
                if review.search.found.isEmpty { line(review.search.hasFailed ? "Couldn't search right now. Check your connection, then try again." : "Nothing found. Try other words.") }
            }
        }
        .padding(.bottom, 8)
    }

    private func found(_ version: SongVersion, for item: Review.Item) -> some View {
        let song = version.song, names = song.artists.joined(separator: ", ")
        return HStack(spacing: 12) {
            RemoteCover(url: song.artURL, size: 48).frame(width: 48, height: 48)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: names.isEmpty ? song.title : "\(song.title) — \(names)").stashFont(.body).lineLimit(1)
                Text(verbatim: (version.isSong ? "Song" : "Video") + (song.durationMs > 0 ? " · " + clock(Double(song.durationMs) / 1000) : "")).stashFont(.bodySmall).foregroundStyle(soft)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
            listen(version, "Preview this version")
            check("Use this version") { review.use(version, for: item) }
        }
        .padding(.leading, 20)
        .padding(.trailing, 8)
        .padding(.vertical, 8)
    }

    @ViewBuilder private func listen(_ version: SongVersion, _ name: LocalizedStringKey) -> some View {
        if review.preview.loading == version.id { ProgressView().frame(width: 44, height: 44) } else {
            let isOn = review.preview.sounding == version.id
            IconButton(isOn ? "stop.fill" : "play.fill", isOn ? "Stop preview" : name, size: 15) { if isOn { review.preview.stop() } else { review.preview.play(version) } }
                .foregroundStyle(isOn ? album.ink : soft)
        }
    }

    private func check(_ name: LocalizedStringKey, _ act: @escaping () -> Void) -> some View { IconButton("checkmark", name, size: 16, action: act).foregroundStyle(Self.right) }

    private func line(_ words: String, isBusy: Bool = false) -> some View {
        HStack(spacing: 10) {
            if isBusy { ProgressView().controlSize(.small) }
            Text(words).stashFont(.bodySmall).foregroundStyle(soft)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }
}

extension View {
    /// "What's wrong with this song?" (Android's wrong-match dialog). Delete asks once more, and there the song can be blocked too.
    func asksWhatIsWrong(_ track: Track?, isPresented: Binding<Bool>) -> some View { modifier(AsksWhatIsWrong(track: track, isPresented: isPresented)) }
}

private struct AsksWhatIsWrong: ViewModifier {
    let track: Track?
    @Binding var isPresented: Bool
    @Environment(Library.self) private var library
    @Environment(Player.self) private var player
    @Environment(Downloads.self) private var downloads
    @State private var isDeleting = false
    @State private var reviewing: Track?

    func body(content: Content) -> some View {
        content
            .confirmationDialog("What's wrong with this song?", isPresented: $isPresented, titleVisibility: .visible, presenting: track) { track in
                if downloads.canFindInFlac(track) { Button("Find in FLAC") { Task { await downloads.findInFlac(track) } } }
                Button("Find a better match") {
                    library.flag(track)
                    reviewing = track
                }
                Button("Delete from library", role: .destructive) { isDeleting = true }
                Button("Cancel", role: .cancel) {}
            } message: { track in Text("Pick what should happen to '\(track.title)'.") }
            .background { Color.clear.asksToDelete(track.map { [$0] } ?? [], isPresented: $isDeleting) }
            .sheet(item: $reviewing) { track in NavigationStack { ReviewPage(focus: track.id) }.followsAlbum(of: player).stashTheme() }
    }
}
