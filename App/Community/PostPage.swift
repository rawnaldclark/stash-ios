import StashKit
import SwiftUI

/// One post (Android's CommunityPostScreen): its cover up to the top edge, who made it and when, what can be done with it, and its songs as they were posted. A song has its artist's page, and more
/// posts under it.
struct PostPage: View {
    let id: String
    @Environment(CommunityModel.self) private var community
    @Environment(HomeLayout.self) private var layout
    @Environment(SyncModel.self) private var sync
    @Environment(Pages.self) private var pages
    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss
    @State private var trouble: CommunityTrouble?
    @State private var tries = 0
    @State private var opened: CommunityPlace?
    @State private var copied: Playlist?
    @State private var isTakingDown = false
    @State private var clock = 0.0
    @State private var width = 0.0

    var body: some View {
        Group {
            if let post = community.opened[id] { page(post) } else {
                VStack(spacing: 0) {
                    HStack { IconButton("chevron.left", "Back", size: 19) { dismiss() }; Spacer() }.padding(.horizontal, 8)
                    Spacer()
                    if let trouble {
                        Text(trouble.text).stashFont(.titleSmall).multilineTextAlignment(.center).padding(.horizontal, 32)
                        if !trouble.isGone { Button("Retry") { tries += 1 }.stashFont(.bodyStrong).buttonStyle(Pressed()).frame(minHeight: 48).padding(.top, 8) }
                    } else { ProgressView().accessibilityLabel("Opening") }
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            }
        }
        .foregroundStyle(Color(palette.text))
        .background { GeometryReader { Color(palette.background).ignoresSafeArea().preference(key: Clock.self, value: $0.safeAreaInsets.top) } }
        .onPreferenceChange(Clock.self) { clock = $0 }
        .stashPage()
        .navigationDestination(item: $opened) { $0.page }
        .navigationDestination(item: $copied) { PlaylistPage(playlist: $0) }
        .onChange(of: layout.hasCommunity) { if !layout.hasCommunity { dismiss() } }
        .task(id: tries) {
            trouble = nil
            do { _ = try await community.open(id) } catch { if !Task.isCancelled { trouble = error as? CommunityTrouble ?? .away } }
            if community.posts == nil { await community.look() }
        }
    }

    private struct Clock: PreferenceKey {
        static let defaultValue = 0.0
        static func reduce(value: inout Double, nextValue: () -> Double) { value = max(value, nextValue()) }
    }

    private func page(_ post: CommunityPost) -> some View {
        // The words start here, however long they are: the page goes on under them.
        let height = CoverStage.height(width, .back) + clock, text = height * 0.7
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                CoverLook(url: post.covers.first) { roles in
                    VStack(alignment: .leading, spacing: 16) {
                        words(post)
                        go(post, roles)
                        if post.kind != .song {
                            Text("As posted. \(post.by)'s later changes don't show here.").stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary))
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, max(0, text - clock))
                    .padding(.bottom, 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(alignment: .top) { CoverStage(url: post.covers.first, height: height, text: text, top: .back, fallback: Color(roles.accent)).offset(y: -clock) }
                }
                if post.kind != .song { ForEach(Array(post.songs.enumerated()), id: \.offset) { row($0.element) } } else { more(than: post) }
            }
            .padding(.bottom, 24)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .clearsChrome()
        .overlay(alignment: .top) {
            HStack {
                StageButton(icon: "chevron.left", label: "Back") { dismiss() }
                Spacer()
                if post.isMine {
                    Menu { Button("Take down my post", systemImage: "trash", role: .destructive) { isTakingDown = true } } label: {
                        Image(systemName: "ellipsis").font(.system(size: 17, weight: .medium)).frame(width: 40, height: 40).background(Color(palette.background).opacity(0.6), in: Circle()).frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("More options")
                }
            }
            .padding(.horizontal, 8)
        }
        .alert("Take down this post?", isPresented: $isTakingDown) {
            Button("Take down", role: .destructive) { Task { if await community.takeDown(post) { dismiss() } } }
            Button("Cancel", role: .cancel) {}
        } message: { Text(whatGoes(post)) }
    }

    /// The server counts it for a day, whether it is still there or not.
    private func whatGoes(_ post: CommunityPost) -> LocalizedStringKey {
        Date().timeIntervalSince(post.postedAt) < 86_400 ? "It leaves Community for everyone. It still counts toward today's posts." : "It leaves Community for everyone."
    }

    @ViewBuilder private func words(_ post: CommunityPost) -> some View {
        let length = Duration.seconds(Double(post.durationMs) / 1000).formatted(.units(allowed: [.hours, .minutes], width: .narrow))
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: post.made(now: community.now)).stashFont(.label).onCover()
            Text(verbatim: post.title).font(.custom("SpaceGrotesk-Bold", size: 34, relativeTo: .largeTitle)).tracking(-0.85).lineLimit(3).minimumScaleFactor(0.7).onCover().accessibilityAddTraits(.isHeader)
            if post.kind == .song, let song = post.songs.first {
                Button { pages.view(.artist, of: PageSong(song.title, by: song.artist, album: song.album ?? "")) } label: {
                    HStack(spacing: 6) {
                        Text(verbatim: song.artist).stashFont(.titleSmall).lineLimit(1)
                        Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).accessibilityHidden(true)
                    }
                    .frame(minHeight: 40)
                    .contentShape(Rectangle())
                }
                .buttonStyle(Pressed())
                .onCover()
                .accessibilityHint("View Artist")
            } else { Text(verbatim: post.durationMs >= 60_000 ? "\(post.facts) · \(length)" : post.facts).stashFont(.body).foregroundStyle(Color(palette.textSecondary)).onCover() }
        }
    }

    private func go(_ post: CommunityPost, _ roles: AlbumRoles) -> some View {
        HStack(spacing: 8) {
            Button { community.play(post) } label: {
                HStack(spacing: 6) {
                    if community.starting == post.id { ProgressView().tint(Color(roles.onAccent)) } else { Image(systemName: "play.fill").font(.system(size: 16)).accessibilityHidden(true) }
                    Text("Play").stashFont(.bodyStrong)
                }
                .foregroundStyle(Color(roles.onAccent)).padding(.horizontal, 22).frame(minHeight: 48).background(Color(roles.accent), in: Capsule())
            }
            .buttonStyle(Pressed())
            .disabled(community.starting != nil)
            if post.kind == .song {
                KeepButton(isKept: community.saved.contains(post.id), isBusy: community.saving.contains(post.id), accent: Color(roles.accent), label: community.saved.contains(post.id) ? "Liked" : "Like") { community.save(post) }
            } else {
                ring("shuffle", "Shuffle") { community.play(post, isShuffled: true) }.disabled(community.starting != nil)
                ring("text.badge.plus", "Save a copy") {
                    Task { if let number = await community.copy(post) { copied = sync.own.first { $0.id == number } } }
                }
                .disabled(community.saving.contains(post.id))
            }
            Spacer(minLength: 8)
            PostVotes(post: post, accent: Color(roles.accent))
        }
    }

    private func ring(_ icon: String, _ label: LocalizedStringKey, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 17)).frame(width: 44, height: 44).overlay { Circle().strokeBorder(Color(palette.text).opacity(0.22)) }.contentShape(Circle())
        }
        .buttonStyle(Pressed())
        .accessibilityLabel(label)
    }

    private func row(_ song: SharedSong) -> some View {
        HStack(spacing: 12) {
            RemoteCover(url: song.picture, corner: 6, size: 46).frame(width: 46, height: 46)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: song.title).stashFont(.body)
                Text(verbatim: song.artist).stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary))
            }
            .lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }

    /// Some of the others, to go on with.
    @ViewBuilder private func more(than post: CommunityPost) -> some View {
        let others = (community.posts ?? []).filter { $0.id != post.id }.prefix(5)
        if !others.isEmpty {
            Text("More from Community").stashFont(.titleSmall).accessibilityAddTraits(.isHeader).padding(.horizontal, 20).padding(.top, 14).padding(.bottom, 6)
            ForEach(others) { PostRow(post: $0, hasVotes: false) { opened = .post($0.id) } }
        }
    }
}
