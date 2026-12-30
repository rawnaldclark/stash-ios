import StashKit
import SwiftUI

/// Playlists on their way to the listener's own YouTube Music, and what came of each (Android's PlaylistYouTubeExports). A long one takes a while, so it goes on when its sheet is closed, and the
/// sheet shows how far it is when it is opened again.
@MainActor @Observable
final class ToYouTube {
    struct Run: Equatable {
        var done = 0, total = 0
        /// Nil while it is at work.
        var text: String?
        var isError = false
        /// The new playlist's page.
        var address: URL?
        var missingTitle = "", missing: [String] = []
        var isWorking: Bool { text == nil }
    }
    private(set) var runs: [Shareable: Run] = [:]

    /// The listener's YouTube Music; nil without a sign-in.
    @ObservationIgnored private let maker: @MainActor () -> (any PlaylistMaker)?
    /// Finds a song's video, signed out: nothing looked for lands in the listener's history.
    @ObservationIgnored private let find: @Sendable (SyncedSong) async throws -> String
    @ObservationIgnored private let sync: SyncModel
    @ObservationIgnored private let library: Library

    init(sync: SyncModel, library: Library, maker: @escaping @MainActor () -> (any PlaylistMaker)?, find: @escaping @Sendable (SyncedSong) async throws -> String) {
        self.sync = sync
        self.library = library
        self.maker = maker
        self.find = find
    }

    static func built(_ accounts: Accounts, _ sync: SyncModel, _ library: Library) -> ToYouTube {
        let youTube = YouTubeSound(send: Downloads.youTube)
        return ToYouTube(sync: sync, library: library, maker: { accounts.client(.youtubeMusic) as? YouTubeMusicClient }) { try await youTube.video(of: $0) }
    }

    /// Makes [what] a private playlist there, unless that is under way already.
    func start(_ what: Shareable, as name: String, songs: @escaping @MainActor () async -> [Track]) {
        guard runs[what]?.isWorking != true else { return }
        guard let maker = maker() else { return runs[what] = Run(text: "Sign in to YouTube in Stash's settings to add playlists there.", isError: true) }
        runs[what] = Run()
        Task {
            // Minutes at most. Left on the way, what is there stays.
            let background = UIApplication.shared.beginBackgroundTask()
            defer { UIApplication.shared.endBackgroundTask(background) }
            let list = await songs().map { AddToYouTube.Song($0, video: video(of: $0)) }
            guard !list.isEmpty else { return runs[what] = Run(text: "This playlist has no songs to add.", isError: true) }
            runs[what]?.total = list.count
            let outcome = await AddToYouTube(maker, find: find).add(list, as: name, made: { [sync] in await sync.keep(copy: $0, of: what) }, progress: { [weak self] in await self?.looked(at: $0, what) })
            runs[what] = Run(done: list.count, total: list.count, text: outcome.text, isError: outcome.isError, address: outcome.address.flatMap { URL(string: $0) }, missingTitle: outcome.missingTitle,
                             missing: outcome.missing.map(\.song.words))
        }
    }

    /// The one that the listener picked for it, the one its file is from, or the one it is.
    private func video(of track: Track) -> String? {
        if let stream = track.stream, let picked = library.picked(for: stream.id) { return picked }
        return library.video(of: track) ?? library.ids(of: track).ids["youtubeMusic"]
    }

    private func looked(at done: Int, _ what: Shareable) { if runs[what]?.isWorking == true { runs[what]?.done = done } }
}

/// In the share sheet: Add to YouTube Music, for whoever is signed in there.
struct AddToYouTubeSection: View {
    let opening: Sharing.Opening
    @Environment(ToYouTube.self) private var toYouTube
    @Environment(Accounts.self) private var accounts
    @Environment(SyncModel.self) private var sync
    @Environment(Mixes.self) private var mixes
    @Environment(Search.self) private var search
    @Environment(Listening.self) private var listening
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album
    @Environment(\.openURL) private var openURL
    @State private var isCopied = false

    private static let mostShown = 8

    var body: some View {
        let run = toYouTube.runs[opening.what], isSignedIn = accounts.client(.youtubeMusic) != nil
        if isSignedIn || run != nil {
            VStack(alignment: .leading, spacing: 10) {
                Divider().overlay(Color(palette.glassBorder))
                Text("Export").stashFont(.titleSmall).accessibilityAddTraits(.isHeader)
                Button { toYouTube.start(opening.what, as: opening.name) { await songs() } } label: {
                    Text(title(run)).stashFont(.bodyStrong).monospacedDigit().frame(maxWidth: .infinity, minHeight: 48)
                        .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Color(palette.glassBorderBright)) }.contentShape(Rectangle())
                }
                .buttonStyle(Pressed()).disabled(run?.isWorking == true)
                if let run, let text = run.text { ended(run, text) }
            }
            .padding(.top, 8)
        }
    }

    private func title(_ run: ToYouTube.Run?) -> String {
        guard let run, run.isWorking else { return run?.address == nil ? "Add to YouTube Music" : "Add another copy to YouTube Music" }
        return run.total > 0 ? "Finding songs \(run.done) of \(run.total)…" : "Adding…"
    }

    @ViewBuilder private func ended(_ run: ToYouTube.Run, _ text: String) -> some View {
        Text(text).stashFont(.body).foregroundStyle(Color(run.isError ? Palette.error : palette.textSecondary))
        if let address = run.address { Button("Open in YouTube Music") { openURL(address) }.stashFont(.bodyStrong).foregroundStyle(album.ink).buttonStyle(Pressed()).frame(minHeight: 44) }
        if !run.missing.isEmpty {
            Text("\(run.missingTitle) (\(run.missing.count)):").stashFont(.label)
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(run.missing.prefix(Self.mostShown).enumerated()), id: \.offset) { Text(verbatim: $0.element).stashFont(.bodySmall) }
                if run.missing.count > Self.mostShown { Text("and \(run.missing.count - Self.mostShown) more").stashFont(.bodySmall) }
            }
            .foregroundStyle(Color(palette.textSecondary))
            Button(isCopied ? "Copied" : "Copy the list") {
                UIPasteboard.general.string = run.missing.joined(separator: "\n")
                isCopied = true
            }
            .stashFont(.bodyStrong).foregroundStyle(album.ink).buttonStyle(Pressed()).frame(minHeight: 44)
        }
    }

    /// All of them, those too that only stream.
    private func songs() async -> [Track] {
        switch opening.what {
        case .playlist(let id):
            guard let playlist = sync.shown.first(where: { $0.id == id }) else { return [] }
            return await listening.songs(of: .playlist(playlist), sync, mixes, search.catalog, isOnline: true)
        case .mix(let id): return mixes.all.first { $0.id == id }.map(mixes.tracks) ?? []
        }
    }
}
