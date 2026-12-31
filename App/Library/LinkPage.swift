import StashKit
import SwiftUI

/// Reads what is behind a pasted link, for its page.
@MainActor @Observable
final class Links {
    @ObservationIgnored private let reader: LinkReader
    init(_ reader: LinkReader) { self.reader = reader }

    /// Spotify gives a long playlist whole only to an account, and ListenBrainz a private one only to its owner: the ones connected here are asked with.
    static func built(_ accounts: Accounts, _ scrobbling: Scrobbling) -> Links {
        Links(LinkReader(send: Journal.shared.noting("links", unnamed: true, Downloads.plain), youTube: YouTubeSound(send: Downloads.youTube),
                         spotify: { [weak accounts] id in try? await accounts?.client(.spotify)?.tracks(of: id) }, token: { [weak scrobbling] in await scrobbling?.listenBrainzToken }))
    }

    func read(_ link: MusicLink) async throws -> FoundLink { try await reader.read(link) }
}

extension MusicLink: Identifiable { public var id: Self { self } }

/// What the page is opened with: a link, or a playlist file that was picked.
enum LinkSource: Hashable, Identifiable {
    case link(MusicLink), file(URL)
    var id: Self { self }
}

/// "+" › Add from a link (Android's PasteLinkDialog).
struct PasteLinkSheet: View {
    let open: (MusicLink) -> Void
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album
    @Environment(\.dismiss) private var dismiss
    @Environment(Sessions.self) private var sessions
    @Environment(CommunityModel.self) private var community
    @State private var text = UserDefaults.standard.string(forKey: "paste") ?? ""
    @FocusState private var isTyping: Bool

    var body: some View {
        // An invite to a session too: iOS doesn't open its link in the app by itself.
        let link = Self.link(in: text)
        let isInvite = link == nil && (Included.sessions && text.contains("/l/") && StashLinks.roomCode(text) != nil || Included.community && StashLinks.stationID(text) != nil), isWrong = link == nil && !isInvite && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Add from a link").stashFont(.title).accessibilityAddTraits(.isHeader)
                Spacer()
                Button("Cancel") { dismiss() }.font(StashFont.bodyStrong.font).foregroundStyle(Color(palette.textSecondary)).frame(minHeight: 44).buttonStyle(Pressed())
            }
            Text("A Stash, Spotify, YouTube, Deezer or ListenBrainz link.").stashFont(.body).foregroundStyle(Color(palette.textSecondary))
            HStack(spacing: 10) {
                TextField("Paste a link", text: $text)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL).submitLabel(.go).focused($isTyping).onSubmit { go(link) }
                    .padding(14).background(Color(palette.elevated), in: RoundedRectangle(cornerRadius: 12))
                    .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Color(isWrong ? Palette.error : palette.glassBorder)) }
                // iOS asks before an app may look at what was copied, but not for its own button.
                PasteButton(payloadType: String.self) { copied in
                    guard let copied = copied.first else { return }
                    Task { @MainActor in
                        text = MusicLink.address(in: copied) ?? copied
                        isTyping = false
                    }
                }
                .labelStyle(.iconOnly).buttonBorderShape(.capsule).tint(Color(palette.elevated))
            }
            if isWrong { Text("That isn't a supported music link").stashFont(.bodySmall).foregroundStyle(Color(Palette.error)) }
            Button { go(link) } label: {
                Text("Open").stashFont(.bodyStrong).foregroundStyle(album.onAccent).frame(maxWidth: .infinity, minHeight: 48).background(album.accent.opacity(link == nil && !isInvite ? 0.4 : 1), in: Capsule())
            }
            .buttonStyle(Pressed())
            .disabled(link == nil && !isInvite)
            Spacer(minLength: 0)
        }
        .foregroundStyle(Color(palette.text))
        .padding(24)
        .background(Color(palette.background).ignoresSafeArea())
        .presentationDetents([.height(320), .large])
        .onAppear { isTyping = UserDefaults.standard.string(forKey: "sheet") == nil }
    }

    private static func link(in text: String) -> MusicLink? {
        let found = MusicLink.find(in: text)
        if case .stashMix = found, !Included.shareMix { return nil }
        return found
    }

    private func go(_ link: MusicLink?) {
        guard let link else {
            if let station = StashLinks.stationID(text) {
                dismiss()
                return community.wanted = .station(station)
            }
            guard text.contains("/l/"), let code = StashLinks.roomCode(text) else { return }
            dismiss()
            Task {
                // The page comes after the sheet is gone.
                try? await Task.sleep(for: .milliseconds(600))
                _ = sessions.open(code)
            }
            return
        }
        dismiss()
        open(link)
    }
}

/// What a link or a playlist file has. A mix that somebody shared has a page of its own.
struct LinkPage: View {
    let source: LinkSource

    var body: some View { if case .link(.stashMix(let id)) = source { SharedMixPage(id: id) } else { FoundPage(source: source) } }
}

/// The songs of it, and Add to library (Android's LinkImportScreen).
private struct FoundPage: View {
    @State var source: LinkSource
    @Environment(Links.self) private var links
    @Environment(SyncModel.self) private var sync
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album
    @Environment(\.dismiss) private var dismiss
    @State private var found: FoundLink?
    @State private var trouble: LinkTrouble?
    /// The playlist that this link became before.
    @State private var before: Playlist?
    @State private var keeps = true
    @State private var isAdding = false
    @State private var added: LinkAdded?
    @State private var hasFailed = false
    @State private var opened: Playlist?
    /// Goes up with each try.
    @State private var tries = 0

    private struct Try: Equatable { let source: LinkSource, number: Int }

    var body: some View {
        Group {
            if let found { page(found) } else {
                VStack(spacing: 0) {
                    HStack { IconButton("chevron.left", "Back", size: 19) { dismiss() }; Spacer() }.padding(.horizontal, 8)
                    Spacer()
                    if let trouble {
                        Text(trouble.text).stashFont(.titleSmall).multilineTextAlignment(.center).padding(.horizontal, 32)
                        if trouble.isPassing { button("Retry") { tries += 1 }.frame(width: 160).padding(.top, 16) }
                    } else { ProgressView().accessibilityLabel("Opening") }
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            }
        }
        .foregroundStyle(Color(palette.text))
        .background(Color(palette.background).ignoresSafeArea())
        .stashPage()
        .navigationDestination(item: $opened) { PlaylistPage(playlist: $0) }
        .task(id: Try(source: source, number: tries)) { await read() }
    }

    private func read() async {
        // Back from the playlist it became.
        guard found == nil else { return }
        trouble = nil
        do {
            let new: FoundLink
            switch source {
            case .link(let link): new = try await links.read(link)
            case .file(let file):
                switch await Self.open(file) {
                case .success(.songs(let list)): new = list
                // It holds one link and nothing else: that one, as if it were pasted.
                case .success(.link(let link)): return source = .link(link)
                case .failure(let problem): throw problem
                }
            }
            before = await sync.playlist(of: new)
            found = new
            #if DEBUG
            // `-adds YES`: it is added at once, for the screenshots.
            if UserDefaults.standard.bool(forKey: "adds") { add(new) }
            #endif
        } catch let problem as LinkTrouble { trouble = problem } catch {}
    }

    private static func open(_ file: URL) async -> Result<PlaylistFile.Found, LinkTrouble> {
        await Task.detached(priority: .userInitiated) {
            do { return .success(try file.lent { try PlaylistFile.open($0) }) } catch { return .failure(error as? LinkTrouble ?? .cantOpenFile) }
        }.value
    }

    private func page(_ link: FoundLink) -> some View {
        List {
            top(link).listRowInsets(EdgeInsets()).listRowBackground(Color.clear).listRowSeparator(.hidden)
            if link.kind != .song {
                ForEach(Array(link.songs.enumerated()), id: \.offset) { n, song in
                    row(n + 1, song).listRowInsets(EdgeInsets(top: 6, leading: 20, bottom: 6, trailing: 20)).listRowBackground(Color.clear).listRowSeparator(.hidden)
                }
            }
        }
        .stashList()
        .ignoresSafeArea(edges: .top)
        .overlay(alignment: .topLeading) {
            Button { dismiss() } label: {
                Image(systemName: "chevron.left").font(.system(size: 18, weight: .medium)).foregroundStyle(.white).frame(width: 44, height: 44).background(.black.opacity(0.35), in: Circle())
            }
            .buttonStyle(Pressed()).accessibilityLabel("Back").padding(8)
        }
    }

    private func top(_ link: FoundLink) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            cover(link)
            VStack(alignment: .leading, spacing: 4) {
                Text(link.service.isEmpty ? "Playlist" : "\(link.service) \(link.kind.rawValue)").stashFont(.label).foregroundStyle(album.ink)
                Text(link.name).stashFont(.headline).lineLimit(2).accessibilityAddTraits(.isHeader)
                Text(about(link)).stashFont(.body).foregroundStyle(Color(palette.textSecondary))
                if link.isPartial {
                    Text("Only the first \(link.songs.count.formatted()) songs could be read." + (link.service == "Spotify" ? " Connect Spotify in Settings to add the whole playlist." : ""))
                        .stashFont(.bodySmall).foregroundStyle(Color(palette.textTertiary)).padding(.top, 4)
                }
                Toggle(isOn: $keeps) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Download").stashFont(.body)
                        Text(link.kind == .song ? "Keep songs from links on this phone" : "Keep these songs on this phone").stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary))
                    }
                }
                .tint(album.accent).disabled(isAdding || added != nil).padding(.top, 12)
                actions(link).padding(.top, 12)
                if let list = link.list, added == nil, !isAdding {
                    Button("Add the whole playlist instead") {
                        found = nil
                        source = .link(list)
                    }
                    .stashFont(.label).foregroundStyle(album.ink).buttonStyle(Pressed()).frame(minHeight: 44)
                }
                if hasFailed { Text("Couldn't add this. Try again.").stashFont(.body).foregroundStyle(Color(Palette.error)).padding(.top, 4) }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 12)
        }
    }

    /// As wide as the page, and fading into it.
    private func cover(_ link: FoundLink) -> some View {
        ZStack {
            LinearGradient(colors: [album.accent.opacity(0.45), Color(palette.elevated)], startPoint: .topLeading, endPoint: .bottomTrailing)
            Image(systemName: "music.note").font(.system(size: 90)).foregroundStyle(Color(palette.text).opacity(0.35))
            if let url = link.cover { RemoteCover(url: url, corner: 0, size: 400) }
            VStack(spacing: 0) {
                LinearGradient(colors: [.black.opacity(0.4), .clear], startPoint: .top, endPoint: .bottom).frame(height: 120)
                Spacer(minLength: 0)
                LinearGradient(colors: [Color(palette.background).opacity(0), Color(palette.background)], startPoint: .top, endPoint: .bottom).frame(height: 160)
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityHidden(true)
    }

    private func about(_ link: FoundLink) -> String {
        let seconds = Double(link.durationMs) / 1000, length = Duration.seconds(seconds).formatted(.units(allowed: [.hours, .minutes], width: .narrow))
        let parts = [link.by, link.kind == .song ? nil : counted(link.songs.count, "song", "songs"), seconds <= 0 ? nil : link.kind == .song ? clock(seconds) : length]
        return parts.compactMap { $0 }.joined(separator: " · ")
    }

    @ViewBuilder private func actions(_ link: FoundLink) -> some View {
        // Nothing to add then, only to download.
        let isHere = before != nil && link.kind == .album
        if isAdding {
            HStack(spacing: 10) {
                ProgressView()
                Text("Adding \(counted(link.songs.count, "song", "songs"))…").stashFont(.body).foregroundStyle(Color(palette.textSecondary))
            }
            .frame(minHeight: 48)
        } else if let added {
            Label(added.songs > 0 ? "Added \(counted(added.songs, "song", "songs")) to your library" : isHere ? keeps ? "In your library already. Downloading" : "In your library already" : "Already all in your library",
                  systemImage: "checkmark").stashFont(.body).padding(.bottom, 8)
            button("Open in your library") { opened = before }
        } else {
            HStack(spacing: 12) {
                if !isHere || keeps { button(isHere ? "Download" : before != nil && link.kind != .song ? "Add what's new" : "Add to library") { add(link) } }
                if let before {
                    Button { opened = before } label: {
                        Text("Open").stashFont(.bodyStrong).frame(maxWidth: .infinity, minHeight: 48).overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Color(palette.glassBorderBright)) }
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(Pressed())
                }
            }
        }
    }

    private func button(_ title: LocalizedStringKey, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).stashFont(.bodyStrong).foregroundStyle(album.onAccent).frame(maxWidth: .infinity, minHeight: 48).background(album.accent, in: RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(Pressed())
    }

    private func add(_ link: FoundLink) {
        (isAdding, hasFailed) = (true, false)
        // Goes on when the listener leaves the page: half a playlist would look broken.
        Task {
            added = await sync.add(link, keeps: keeps)
            hasFailed = added == nil
            if added != nil { before = await sync.playlist(of: link) }
            isAdding = false
        }
    }

    private func row(_ number: Int, _ song: RemoteTrack) -> some View {
        HStack(spacing: 12) {
            Text("\(number)").stashFont(.body).foregroundStyle(Color(palette.textTertiary)).lineLimit(1).minimumScaleFactor(0.6).frame(width: 28).accessibilityHidden(true)
            RemoteCover(url: song.artURL, corner: 6, size: 44).frame(width: 44, height: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text(song.title).stashFont(.body)
                Text(song.artists.joined(separator: ", ")).stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary))
            }
            .lineLimit(1)
            Spacer(minLength: 0)
            if song.durationMs > 0 { Text(clock(Double(song.durationMs) / 1000)).stashFont(.bodySmall).foregroundStyle(Color(palette.textTertiary)) }
        }
        .accessibilityElement(children: .combine)
    }
}
