import StashKit
import SwiftUI
import UIKit

/// Sharing playlists and mixes by link, and following somebody else's, as the screens see it.
@MainActor @Observable
final class Sharing {
    /// The links there are, by what they lead to.
    private(set) var links: [Shareable: MixLink] = [:]
    /// What is being shared.
    var opening: Opening?

    struct Opening: Identifiable, Equatable {
        let what: Shareable, name: String, count: Int, isMix: Bool
        var id: Shareable { what }
        init(_ playlist: Playlist) { (what, name, count, isMix) = (.playlist(playlist.id), playlist.name, playlist.count, playlist.kind == .mix) }
        init(_ mix: Mix) { (what, name, count, isMix) = (.mix(mix.id), mix.name, mix.songs.count, true) }
    }

    /// What makes them: the library's file.
    typealias Make = @MainActor (_ library: String) throws -> SharedMixes
    @ObservationIgnored private let make: Make
    @ObservationIgnored private var mixes: SharedMixes?
    @ObservationIgnored private let library: Library
    @ObservationIgnored private let defaults: UserDefaults
    /// One thing after the other: what is sent, looked for and taken down.
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var sending: Task<Void, Never>?
    /// So many changes in a row become one: how long after the last of them it is sent.
    @ObservationIgnored private let calm: Double
    /// Told when a playlist came, went or changed.
    @ObservationIgnored var onChange: () async -> Void = {}
    /// Looks up the covers that a link doesn't bring.
    @ObservationIgnored var findCovers: () async -> Void = {}

    init(library: Library, defaults: UserDefaults = .standard, calm: Double = 30, make: @escaping Make) {
        self.library = library
        self.defaults = defaults
        self.calm = calm
        self.make = make
        open()
    }

    /// A link is as good as a key, so the journal has only the server's name.
    static func built(_ library: Library) -> Sharing { Sharing(library: library) { try SharedMixes(path: $0, send: Journal.shared.noting("shared mixes", showsPath: false, Downloads.plain)) } }

    /// Opens the library when that didn't work before: see `StashApp.openAgain`.
    func open() {
        guard mixes == nil else { return }
        mixes = try? make(library.folder.appending(path: "library.db").path(percentEncoded: false))
        Task { await load() }
    }

    func load() async { if let now = try? await mixes?.links(), now != links { links = now } }

    /// The listener's name on shared mixes, kept from one to the next.
    var name: String {
        get { defaults.string(forKey: "shareName") ?? "" }
        set {
            let name = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            defaults.set(name.isEmpty ? nil : name, forKey: "shareName")
        }
    }

    // MARK: Keeping up

    private func then(_ next: @escaping @MainActor (SharedMixes) async -> Void) -> Task<Void, Never> {
        let before = work, task = Task { [weak self] in
            await before?.value
            guard let self, let mixes = self.mixes else { return }
            await next(mixes)
            await self.load()
        }
        work = task
        return task
    }

    /// Stash is on the screen, or [all]: a sync has just ended. What is shared goes out, and what is followed is looked at.
    func catchUp(all: Bool = false) async {
        await then { mixes in
            await mixes.tidy()
            await mixes.publish()
            if await mixes.look(all: all) { await self.onChange() }
        }.value
        await findCovers()
    }

    /// Something in the library changed. It is sent when the listener is done, and otherwise when Stash is next on the screen.
    func changed() {
        sending?.cancel()
        sending = Task {
            await load()
            try? await Task.sleep(for: .seconds(calm))
            guard !Task.isCancelled else { return }
            await then { mixes in
                await mixes.tidy()
                await mixes.publish()
            }.value
        }
    }

    // MARK: The listener's own

    /// What went wrong, or nil.
    func share(_ opening: Opening, as name: String, by: String, keepsUpdated: Bool) async -> String? {
        self.name = by
        do {
            guard let mixes else { throw ShareTrouble.notMade }
            _ = try await mixes.share(opening.what, as: name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? opening.name : name, by: by, keepsUpdated: keepsUpdated)
            await load()
            return nil
        } catch { return (error as? ShareTrouble ?? .notMade).text }
    }

    func setUpdated(_ what: Shareable, _ on: Bool) async {
        try? await mixes?.setUpdated(what, on)
        await load()
        if on { await then { await $0.publish() }.value }
    }

    func stop(_ what: Shareable) async -> String? {
        do { try await mixes?.stop(what) } catch { return (error as? ShareTrouble ?? .notStopped).text }
        await load()
        return nil
    }

    // MARK: Somebody else's

    func read(_ id: String) async throws -> SharedMix {
        guard let mixes else { throw ShareTrouble.away }
        return try await mixes.open(id)
    }
    /// The playlist it is followed in, or whether it is the listener's own.
    func place(of id: String) -> (playlist: Int64?, isMine: Bool) {
        guard let (what, link) = links.first(where: { $0.value.id == id }) else { return (nil, false) }
        if case .playlist(let playlist) = what, !link.isMine { return (playlist, false) }
        return (nil, link.isMine)
    }
    func follow(_ mix: SharedMix) async -> Int64? { await bring { try await $0.follow(mix) } }
    /// Makes a playlist of the listener's own of it.
    func copy(_ mix: SharedMix) async -> Int64? { await bring { try await $0.copy(mix) } ?? nil }
    func unfollow(_ playlist: Int64) async -> Bool { await bring { try await $0.unfollow(playlist) } != nil }

    private func bring<T: Sendable>(_ work: (SharedMixes) async throws -> T) async -> T? {
        guard let mixes, let done = try? await work(mixes) else { return nil }
        await load()
        await onChange()
        Task { await findCovers() }
        return done
    }

    /// Its songs, to play them without following it.
    func songs(of mix: SharedMix) async -> [Track] {
        guard let mixes, let ids = try? await mixes.songs(of: mix) else { return [] }
        let found = library.songs(ids)
        return ids.compactMap { found[$0] }
    }

    /// Said once on the page of a playlist that was followed.
    func news(of playlist: Int64) async -> String? { (try? await mixes?.news(of: playlist)) ?? nil }
}

/// Share mix: a link to a playlist or a mix (Android's ShareMixSheet). A followed one is shared with its owner's link.
struct ShareMixSheet: View {
    let opening: Sharing.Opening
    @Environment(Sharing.self) private var sharing
    @Environment(CommunityModel.self) private var community
    @Environment(HomeLayout.self) private var layout
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var by = ""
    @State private var keepsUpdated = true
    @State private var isWorking = false
    @State private var trouble: String?
    @State private var isStopping = false
    @State private var isCopied = false
    @State private var sent: Words?

    private struct Words: Identifiable { let text: String; var id: String { text } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("Share mix").stashFont(.title).accessibilityAddTraits(.isHeader)
                    Spacer()
                    IconButton("xmark", "Close", size: 16) { dismiss() }
                }
                if let link = sharing.links[opening.what] { shared(link) } else { notShared }
                if let trouble { Text(trouble).stashFont(.bodySmall).foregroundStyle(Color(Palette.error)) }
                if layout.hasCommunity {
                    Button {
                        dismiss()
                        // iOS shows no sheet while another one goes.
                        Task {
                            try? await Task.sleep(for: .seconds(0.6))
                            community.offering = .list(opening.what, opening.name, isMix: opening.isMix)
                        }
                    } label: {
                        Text("Post to Community").stashFont(.bodyStrong).frame(maxWidth: .infinity, minHeight: 48).overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Color(palette.glassBorderBright)) }.contentShape(Rectangle())
                    }
                    .buttonStyle(Pressed())
                    .disabled(isWorking)
                }
                AddToYouTubeSection(opening: opening)
            }
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .padding(.bottom, 24)
        }
        .scrollBounceBehavior(.basedOnSize)
        .foregroundStyle(Color(palette.text))
        .background(Color(palette.surface).ignoresSafeArea())
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .sheet(item: $sent) { SystemShare(items: [$0.text]) {}.ignoresSafeArea().presentationDetents([.medium, .large]) }
        .onAppear { (name, by) = (opening.name, sharing.name) }
        .task { await sharing.load() }
    }

    @ViewBuilder private var notShared: some View {
        field("Name", $name, most: Playlist.longestName)
        field("Show my name as (optional)", $by, most: 40)
        updated($keepsUpdated).disabled(isWorking)
        button(isWorking ? "Creating link…" : "Create link") {
            (isWorking, trouble) = (true, nil)
            Task {
                trouble = await sharing.share(opening, as: name, by: by, keepsUpdated: keepsUpdated)
                isWorking = false
                // Straight on to whom it is for.
                if let link = sharing.links[opening.what] { send(link) }
            }
        }
        .disabled(isWorking)
        Text("Anyone with the link can see the name and its songs. No sign-in and nothing else of yours goes along.").stashFont(.bodySmall).foregroundStyle(Color(palette.textTertiary))
    }

    @ViewBuilder private func shared(_ link: MixLink) -> some View {
        Text(verbatim: link.address).stashFont(.body).foregroundStyle(album.ink).textSelection(.enabled)
        HStack(spacing: 12) {
            button("Share again") { send(link) }
            Button {
                UIPasteboard.general.string = link.address
                isCopied = true
            } label: {
                Text(isCopied ? "Copied" : "Copy link").stashFont(.bodyStrong).frame(maxWidth: .infinity, minHeight: 48)
                    .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Color(palette.glassBorderBright)) }.contentShape(Rectangle())
            }
            .buttonStyle(Pressed())
        }
        if link.isMine {
            updated(Binding { link.keepsUpdated } set: { on in Task { await sharing.setUpdated(opening.what, on) } })
            Button(isStopping ? "Tap again to stop sharing" : "Stop sharing") {
                guard isStopping else { return isStopping = true }
                (isWorking, trouble) = (true, nil)
                Task {
                    trouble = await sharing.stop(opening.what)
                    isWorking = false
                    if trouble == nil { dismiss() }
                }
            }
            .stashFont(.bodyStrong).foregroundStyle(Color(Palette.error)).buttonStyle(Pressed()).frame(minHeight: 44).disabled(isWorking)
        }
    }

    private func send(_ link: MixLink) { sent = Words(text: "\(link.name): \(counted(opening.count, "track", "tracks")) on Stash · \(link.address)") }

    private func updated(_ isOn: Binding<Bool>) -> some View { Toggle(isOn: isOn) { Text("Keep it updated for followers").stashFont(.body) }.tint(album.accent).frame(minHeight: 44) }

    private func field(_ title: LocalizedStringKey, _ text: Binding<String>, most: Int) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).stashFont(.label).foregroundStyle(Color(palette.textSecondary)).accessibilityHidden(true)
            TextField("", text: Binding { text.wrappedValue } set: { text.wrappedValue = String($0.prefix(most)) })
                .stashFont(.body).submitLabel(.done).accessibilityLabel(title)
                .padding(14).background(Color(palette.elevated), in: RoundedRectangle(cornerRadius: 12))
                .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Color(palette.glassBorder)) }
        }
    }

    private func button(_ title: LocalizedStringKey, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).stashFont(.bodyStrong).foregroundStyle(album.onAccent).frame(maxWidth: .infinity, minHeight: 48).background(album.accent.opacity(isWorking ? 0.4 : 1), in: RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(Pressed())
    }
}

/// Under the header of a followed mix: whose it is, and the way out of it (Android's follow block).
struct FollowedLine: View {
    let playlist: Playlist
    /// Told once it is gone.
    let left: () -> Void
    @Environment(Sharing.self) private var sharing
    @Environment(Library.self) private var library
    @Environment(\.album) private var album
    @State private var isSure = false

    var body: some View {
        VStack(spacing: 0) {
            Text("Following · from \(sharing.links[.playlist(playlist.id)]?.by ?? "a friend")").stashFont(.label).foregroundStyle(album.ink)
            Button(isSure ? "Tap again to unfollow" : "Unfollow") {
                guard isSure else { return isSure = true }
                Task { if await sharing.unfollow(playlist.id) { left() } else { library.message = "Couldn't unfollow this mix. Try again." } }
            }
            .stashFont(.bodyStrong).foregroundStyle(Color(Palette.error)).buttonStyle(Pressed()).frame(minHeight: 44)
        }
        .frame(maxWidth: .infinity)
    }
}

/// A playlist that somebody shared: what a Stash mix link opens (Android's SharedMixScreen).
struct SharedMixPage: View {
    let id: String
    @Environment(Sharing.self) private var sharing
    @Environment(SyncModel.self) private var sync
    @Environment(Streams.self) private var streams
    @Environment(Listening.self) private var listening
    @Environment(Player.self) private var player
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album
    @Environment(\.dismiss) private var dismiss
    @State private var mix: SharedMix?
    @State private var trouble: ShareTrouble?
    @State private var tries = 0
    @State private var isBusy = false
    /// What the last button couldn't do.
    @State private var failed: String?
    @State private var isSure = false
    @State private var opened: Playlist?

    var body: some View {
        Group {
            if let mix { page(mix) } else {
                VStack(spacing: 0) {
                    HStack { IconButton("chevron.left", "Back", size: 19) { dismiss() }; Spacer() }.padding(.horizontal, 8)
                    Spacer()
                    if let trouble {
                        Text(trouble.text).stashFont(.titleSmall).multilineTextAlignment(.center).padding(.horizontal, 32)
                        if trouble.isPassing { filled("Retry") { tries += 1 }.frame(width: 160).padding(.top, 16) }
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
        .task(id: tries) {
            guard mix == nil else { return }
            trouble = nil
            await sharing.load()
            do {
                mix = try await sharing.read(id)
                #if DEBUG
                // `-follows YES`: it is followed at once, and its playlist opens, for the screenshots.
                if UserDefaults.standard.bool(forKey: "follows"), let mix { act("follow") { open(await sharing.follow(mix)) } }
                #endif
            } catch { trouble = Task.isCancelled ? nil : error as? ShareTrouble ?? .away }
        }
    }

    private func page(_ mix: SharedMix) -> some View {
        List {
            top(mix).listRowInsets(EdgeInsets()).listRowBackground(Color.clear).listRowSeparator(.hidden)
            ForEach(Array(mix.songs.enumerated()), id: \.offset) { n, song in
                row(n + 1, song).listRowInsets(EdgeInsets(top: 6, leading: 20, bottom: 6, trailing: 20)).listRowBackground(Color.clear).listRowSeparator(.hidden)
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

    private func top(_ mix: SharedMix) -> some View {
        let place = sharing.place(of: id)
        return VStack(alignment: .leading, spacing: 0) {
            cover(mix)
            VStack(alignment: .leading, spacing: 4) {
                Text(mix.by.map { "Shared by \($0)" } ?? "Shared playlist").stashFont(.label).foregroundStyle(album.ink)
                Text(verbatim: mix.name).stashFont(.headline).lineLimit(2).accessibilityAddTraits(.isHeader)
                Text(about(mix)).stashFont(.body).foregroundStyle(Color(palette.textSecondary))
                actions(mix, place).disabled(isBusy).padding(.top, 16)
                if let playlist = place.playlist {
                    Button(isSure ? "Tap again to unfollow" : "Unfollow") {
                        guard isSure else { return isSure = true }
                        act("unfollow") {
                            isSure = false
                            if !(await sharing.unfollow(playlist)) { failed = "Couldn't unfollow this mix. Try again." }
                        }
                    }
                    .stashFont(.bodyStrong).foregroundStyle(Color(palette.textSecondary)).buttonStyle(Pressed()).frame(minHeight: 44).disabled(isBusy)
                }
                if let failed { Text(failed).stashFont(.body).foregroundStyle(Color(Palette.error)).padding(.top, 4) }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 12)
        }
    }

    private func about(_ mix: SharedMix) -> String {
        let length = Duration.seconds(Double(mix.durationMs) / 1000).formatted(.units(allowed: [.hours, .minutes], width: .narrow))
        let ago = mix.updatedAt.map { Date().timeIntervalSince($0) < 60 ? "updated just now" : "updated \($0.formatted(.relative(presentation: .numeric)))" }
        return [counted(mix.songs.count, "track", "tracks"), mix.durationMs > 0 ? length : nil, ago].compactMap { $0 }.joined(separator: " · ")
    }

    @ViewBuilder private func actions(_ mix: SharedMix, _ place: (playlist: Int64?, isMine: Bool)) -> some View {
        HStack(spacing: 12) {
            filled("Play", icon: "play.fill") {
                act("play") {
                    let songs = await sharing.songs(of: mix), list = sync.followed.first { $0.id == place.playlist }
                    if songs.isEmpty { failed = "Couldn't play this mix. Try again." } else {
                        listening.play(songs, isOnline: streams.isOnline, as: list.map { .playlist($0) } ?? .alone, on: player)
                    }
                }
            }
            if place.isMine { Text("This is your mix").stashFont(.body).foregroundStyle(Color(palette.textSecondary)).frame(maxWidth: .infinity) } else if let playlist = place.playlist {
                outlined("Following", icon: "checkmark") { open(playlist) }
            } else {
                outlined("Follow") { act("follow") { open(await sharing.follow(mix)) } }
                Button { act("save") { open(await sharing.copy(mix)) } } label: {
                    Image(systemName: "text.badge.plus").font(.system(size: 18, weight: .medium)).frame(width: 48, height: 48).background(Color(palette.glass), in: RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(Pressed()).accessibilityLabel("Save a copy")
            }
        }
    }

    private func open(_ playlist: Int64?) {
        guard let playlist, let found = (sync.own + sync.followed).first(where: { $0.id == playlist }) else { return failed = "Couldn't save this mix. Try again." }
        opened = found
    }

    /// One at a time. Goes on when the listener leaves the page: half a playlist would look broken.
    private func act(_ what: String, _ work: @escaping @MainActor () async -> Void) {
        guard !isBusy else { return }
        (isBusy, failed) = (true, nil)
        Task {
            await work()
            isBusy = false
        }
    }

    /// As wide as the page, and fading into it: one cover, or four of them.
    private func cover(_ mix: SharedMix) -> some View {
        ZStack {
            LinearGradient(colors: [album.accent.opacity(0.45), Color(palette.elevated)], startPoint: .topLeading, endPoint: .bottomTrailing)
            Image(systemName: "music.note").font(.system(size: 90)).foregroundStyle(Color(palette.text).opacity(0.35))
            if mix.covers.count >= 4 {
                VStack(spacing: 0) {
                    ForEach([0, 2], id: \.self) { n in HStack(spacing: 0) { ForEach(mix.covers[n..<n + 2], id: \.self) { RemoteCover(url: $0, corner: 0, size: 200) } } }
                }
            } else if let first = mix.covers.first { RemoteCover(url: first, corner: 0, size: 400) }
            VStack(spacing: 0) {
                LinearGradient(colors: [.black.opacity(0.4), .clear], startPoint: .top, endPoint: .bottom).frame(height: 120)
                Spacer(minLength: 0)
                LinearGradient(colors: [Color(palette.background).opacity(0), Color(palette.background)], startPoint: .top, endPoint: .bottom).frame(height: 160)
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityHidden(true)
    }

    private func filled(_ title: LocalizedStringKey, icon: String? = nil, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let icon { Image(systemName: icon).font(.system(size: 14)).accessibilityHidden(true) }
                Text(title).stashFont(.bodyStrong)
            }
            .foregroundStyle(album.onAccent).frame(maxWidth: .infinity, minHeight: 48).background(album.accent, in: RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(Pressed())
    }

    private func outlined(_ title: LocalizedStringKey, icon: String? = nil, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let icon { Image(systemName: icon).font(.system(size: 14, weight: .semibold)).accessibilityHidden(true) }
                Text(title).stashFont(.bodyStrong)
            }
            .frame(maxWidth: .infinity, minHeight: 48).overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Color(palette.glassBorderBright)) }.contentShape(Rectangle())
        }
        .buttonStyle(Pressed())
    }

    private func row(_ number: Int, _ song: SharedSong) -> some View {
        HStack(spacing: 12) {
            Text("\(number)").stashFont(.body).foregroundStyle(Color(palette.textTertiary)).lineLimit(1).minimumScaleFactor(0.6).frame(width: 28).accessibilityHidden(true)
            RemoteCover(url: song.picture, corner: 6, size: 44).frame(width: 44, height: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: song.title).stashFont(.body)
                Text(verbatim: song.artist).stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary))
            }
            .lineLimit(1)
            Spacer(minLength: 0)
            if let ms = song.durationMs { Text(clock(Double(ms) / 1000)).stashFont(.bodySmall).foregroundStyle(Color(palette.textTertiary)) }
        }
        .accessibilityElement(children: .combine)
    }
}
