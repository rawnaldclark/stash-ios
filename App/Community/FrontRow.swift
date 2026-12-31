import StashKit
import SwiftUI

/// Community's front row (Android's FrontRow): what others posted and who is on the air, one at a time. The cover fills it and fades into the page, a sentence on it says who made what, and it plays right there. Three
/// more wait under it, and one that is tapped comes to the front. Left alone it moves on by itself, slowly, until someone touches it.
struct FrontRow<Header: View>: View {
    let items: [FrontItem]
    let top: CoverFade.Top
    /// What the cover also stands behind, above its own height: the status bar on a page of its own.
    var above: CGFloat = 0
    let open: (CommunityPlace) -> Void
    /// Where few wait, a last row to post something.
    let post: () -> Void
    @ViewBuilder let header: Header
    @Environment(CommunityModel.self) private var community
    @Environment(OnAir.self) private var onAir
    @Environment(\.palette) private var palette
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var isSpoken
    @ScaledMetric(relativeTo: .body) private var row = 62.0
    @State private var front: String?
    @State private var isTouched = false
    @State private var hasMoved = false
    /// How many rows the waiting ones still have to slide up by.
    @State private var slide = 0.0
    @State private var width = 0.0
    /// How tall the words and the buttons are.
    @State private var words = 0.0

    private static var waiting: Int { 3 }
    private static var patience: Double { 7 }

    var body: some View {
        let at = items.firstIndex { $0.id == front } ?? 0, now = items[at], next = (1..<max(1, items.count)).prefix(Self.waiting).map { items[(at + $0) % items.count] }
        let height = CoverStage.height(width, top) + above
        CoverLook(url: now.cover) { roles in
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 0) {
                    header.padding(.top, above)
                    Spacer(minLength: 24)
                    VStack(alignment: .leading, spacing: 14) {
                        said(now)
                        go(now, roles)
                    }
                    .padding(.horizontal, 20)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { new in withAnimation(reduceMotion || words == 0 ? nil : .easeInOut(duration: 0.9)) { words = new } }
                }
                .frame(minHeight: max(0, height - 4))
                .contentShape(Rectangle())
                .onTapGesture { touched { open(now.place) } }
                waiting(next)
            }
            .background(alignment: .top) { CoverStage(url: now.cover, height: height, text: max(0, height - 4 - words), top: top, fallback: ground(now, roles)) }
        }
        .padding(.top, -above)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .foregroundStyle(Color(palette.text))
        .task(id: Moment(item: now.id, isMoving: items.count > 1 && phase == .active && !isTouched && !reduceMotion && !isSpoken)) {
            guard items.count > 1, phase == .active, !isTouched, !reduceMotion, !isSpoken else { return }
            // Loaded ahead, the next cover comes up whole.
            if let cover = next.first?.cover { _ = await RemoteCovers.shared.load(cover, side: Int(height * 3)) }
            try? await Task.sleep(for: .seconds(Self.patience))
            if !Task.isCancelled { bring(items[(at + 1) % items.count]) }
        }
    }
    private struct Moment: Equatable { let item: String, isMoving: Bool }

    private func touched(_ work: () -> Void) {
        isTouched = true
        work()
    }

    /// A station whose song has no cover stands on its own colour.
    private func ground(_ item: FrontItem, _ roles: AlbumRoles) -> Color {
        if case .live(let station) = item { RoomInk.of(station.id) } else { Color(roles.accent) }
    }

    private func bring(_ item: FrontItem) {
        let from = items.firstIndex { $0.id == front } ?? 0, to = items.firstIndex { $0.id == item.id } ?? 0
        (hasMoved, slide) = (true, reduceMotion ? 0 : Double((to - from + items.count) % items.count))
        front = item.id
        // They stand where they were for one frame, and go up from there.
        Task { withAnimation(.timingCurve(0.3, 0.75, 0.2, 1, duration: 0.9)) { slide = 0 } }
    }

    private func said(_ item: FrontItem) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            switch item {
            case .post(let post): Text(verbatim: CommunityAge.words(post.postedAt, now: community.now)).stashFont(.label).onCover()
            case .live: LiveWords("Live now")
            }
            LitSentence(pieces: item.sentence, lightsUp: hasMoved)
            Text(verbatim: item.line).stashFont(.body).foregroundStyle(Color(palette.textSecondary)).lineLimit(1).onCover()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .id(item.id)
        .transition(.opacity)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityHint(item.isLive ? "Open station" : "Open post")
        .accessibilityAction { touched { open(item.place) } }
    }

    @ViewBuilder private func go(_ item: FrontItem, _ roles: AlbumRoles) -> some View {
        switch item {
        case .post(let post): go(post, roles)
        case .live(let station):
            HStack(spacing: 8) {
                Button { touched { onAir.tuneIn(station) } } label: {
                    Group {
                        if onAir.tuning == station.id { ProgressView().tint(Color(roles.onAccent)) } else { Image(systemName: "dot.radiowaves.left.and.right").font(.system(size: 22)) }
                    }
                    .foregroundStyle(Color(roles.onAccent)).frame(width: 52, height: 52).background(Color(roles.accent), in: Circle())
                }
                .buttonStyle(Pressed())
                .disabled(onAir.tuning != nil)
                .accessibilityLabel("Tune in")
                KeepButton(isKept: station.isFollowed, isBusy: false, staysOn: true, accent: Color(roles.accent), label: station.isFollowed ? "Following" : "Follow") { touched { onAir.follow(station) } }
                Spacer(minLength: 8)
            }
        }
    }

    private func go(_ post: CommunityPost, _ roles: AlbumRoles) -> some View {
        let isPlaying = community.isPlaying(post), isSaved = community.saved.contains(post.id)
        return HStack(spacing: 8) {
            Button { touched { community.playOrPause(post) } } label: {
                Group {
                    if community.starting == post.id { ProgressView().tint(Color(roles.onAccent)) } else {
                        Image(systemName: isPlaying ? "pause.fill" : "play.fill").font(.system(size: 22)).contentTransition(.symbolEffect(.replace))
                    }
                }
                .foregroundStyle(Color(roles.onAccent)).frame(width: 52, height: 52).background(Color(roles.accent), in: Circle())
            }
            .buttonStyle(Pressed())
            .disabled(community.starting != nil)
            .accessibilityLabel(isPlaying ? "Pause" : "Play")
            KeepButton(isKept: isSaved, isBusy: community.saving.contains(post.id), accent: Color(roles.accent), label: post.kind == .song ? (isSaved ? "Liked" : "Like") : (isSaved ? "Saved" : "Save a copy")) {
                touched { community.save(post) }
            }
            Spacer(minLength: 8)
            PostVotes(post: post, accent: Color(roles.accent)) { isTouched = true }
        }
    }

    private func waiting(_ next: [FrontItem]) -> some View {
        VStack(spacing: 0) {
            VStack(spacing: 0) {
                ForEach(next) { one in
                    Button { touched { bring(one) } } label: {
                        SentenceLabel(pieces: one.sentence, line: one.line, isLive: one.isLive) { PostCover(covers: [one.cover].compactMap(\.self), side: 46, isMosaic: false) }.frame(height: row)
                    }
                    .buttonStyle(Pressed())
                    .accessibilityHint("Bring to the front")
                }
            }
            .offset(y: slide * row)
            .clipped()
            if next.count < Self.waiting {
                Button { touched(post) } label: {
                    SentenceLabel(pieces: [.init(text: "Post something", isName: true)], line: "A song or one of your playlists") {
                        Image(systemName: "plus").font(.system(size: 18, weight: .medium)).frame(width: 46, height: 46).background(Color(palette.text).opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                    }
                    .frame(height: row)
                }
                .buttonStyle(Pressed())
            }
        }
        .padding(.horizontal, 20)
    }
}

extension FrontItem {
    var isLive: Bool { if case .live = self { true } else { false } }
    var place: CommunityPlace {
        switch self {
        case .post(let post): .post(post.id)
        case .live(let station): .station(station.id)
        }
    }
}

/// On the air.
struct LiveDot: View {
    var side: CGFloat = 8
    var body: some View { Circle().fill(RoomInk.live).frame(width: side, height: side).accessibilityHidden(true) }
}

/// "Live now", over a station's sentence on its cover.
struct LiveWords: View {
    let words: String
    init(_ words: String) { self.words = words }
    var body: some View { HStack(spacing: 7) { LiveDot(); Text(verbatim: words).stashFont(.label).onCover() } }
}

/// The app's plus in a ring, and its tick once a post is kept.
struct KeepButton: View {
    let isKept, isBusy: Bool
    /// A second tap undoes it.
    var staysOn = false
    let accent: Color
    let label: LocalizedStringKey
    let action: () -> Void
    @Environment(\.palette) private var palette

    var body: some View {
        Button(action: action) {
            Group {
                if isBusy { ProgressView() } else {
                    Image(systemName: isKept ? "checkmark.circle.fill" : "plus.circle").font(.system(size: 29, weight: .light)).foregroundStyle(isKept ? accent : Color(palette.text)).contentTransition(.symbolEffect(.replace))
                }
            }
            .frame(width: 48, height: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(Pressed())
        .disabled(isBusy || isKept && !staysOn)
        .accessibilityLabel(label)
    }
}

/// A row that reads as a sentence: its cover, who made what, and what that is.
struct SentenceLabel<Lead: View>: View {
    let pieces: [CommunityPost.Piece]
    let line: String
    var lines = 1
    var warning: LocalizedStringKey?
    /// On the air: a red dot stands before it.
    var isLive = false
    @ViewBuilder let lead: Lead
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(spacing: 13) {
            lead
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 7) {
                    if isLive { LiveDot(side: 7) }
                    pieces.reduce(Text(verbatim: "")) { all, piece in
                        all + Text(verbatim: piece.text).foregroundColor(Color(piece.isName ? palette.text : palette.textSecondary))
                    }
                    .stashFont(.bodyStrong).lineLimit(lines)
                }
                Text(verbatim: line).stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary)).lineLimit(lines)
                if let warning { Text(warning).stashFont(.bodySmall).foregroundStyle(Color(Palette.error)) }
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .contentShape(Rectangle())
    }
}

/// Its cover, or four of them.
struct PostCover: View {
    let covers: [String]
    let side: CGFloat
    var isMosaic = true
    @Environment(\.palette) private var palette

    var body: some View {
        ZStack {
            Color(palette.elevated)
            Image(systemName: "music.note").font(.system(size: side * 0.4)).foregroundStyle(Color(palette.textTertiary))
            if isMosaic, covers.count >= 4 {
                VStack(spacing: 0) {
                    ForEach([0, 2], id: \.self) { n in HStack(spacing: 0) { ForEach(covers[n..<n + 2], id: \.self) { RemoteCover(url: $0, corner: 0, size: side / 2) } } }
                }
            } else if let first = covers.first { RemoteCover(url: first, corner: 0, size: side) }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .accessibilityHidden(true)
    }
}

// MARK: Votes

/// A post's votes: only their number until half a minute of it was heard, with a line under it that fills with that; then the arrows. One's own keeps the number.
struct PostVotes: View {
    let post: CommunityPost
    let accent: Color
    var isSmall = false
    var touched: () -> Void = {}
    @Environment(CommunityModel.self) private var community
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album

    var body: some View {
        // One from before listening counted can still be taken back.
        if !post.isMine, post.isHeard || post.myVote != 0 { pill.transition(.opacity) } else { quiet }
    }

    private var pill: some View {
        let isLit = post.myVote != 0
        return HStack(spacing: 0) {
            arrow("chevron.up", "Vote up", 1)
            Text(verbatim: "\(post.score)").stashFont(.bodyStrong).monospacedDigit().foregroundStyle(isLit ? album.ink : Color(palette.text)).contentTransition(.numericText(value: Double(post.score)))
                .frame(minWidth: 14).accessibilityLabel(counted(post.score, "vote", "votes"))
            arrow("chevron.down", "Vote down", -1)
        }
        .frame(height: isSmall ? 32 : 36)
        .background(isLit ? album.accent.opacity(0.18) : Color(palette.glass), in: Capsule())
        .overlay { Capsule().strokeBorder(isLit ? album.accent.opacity(0.55) : Color(palette.glassBorder)) }
        // A near miss shouldn't open the post.
        .contentShape(Capsule())
        .onTapGesture {}
        .animation(.easeInOut(duration: 0.2), value: post.myVote)
    }

    private func arrow(_ icon: String, _ label: LocalizedStringKey, _ way: Int) -> some View {
        let isLit = post.myVote == way, isDim = !post.isHeard && !isLit
        return Button {
            touched()
            community.vote(post, way)
        } label: {
            Image(systemName: icon).font(.system(size: isSmall ? 12 : 14, weight: .bold)).foregroundStyle(isLit ? album.accent : Color(palette.textSecondary).opacity(isDim ? 0.38 : 1))
                .frame(width: isSmall ? 30 : 40, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityHint(isDim ? "Listen first" : "")
        .accessibilityAddTraits(isLit ? .isSelected : [])
    }

    @ViewBuilder private var quiet: some View {
        let progress = post.isMine ? nil : community.progress[post.id]
        let words = Text(counted(post.score, "vote", "votes")).stashFont(.label).foregroundStyle(Color(palette.textSecondary)).lineLimit(1).fixedSize()
        if post.isMine { words.padding(.horizontal, 4).frame(minHeight: 44) } else {
            Button {
                touched()
                community.wake(post)
            } label: {
                words
                    .overlay(alignment: .bottom) {
                        if let progress {
                            TimelineView(.animation(minimumInterval: 1 / 15, paused: progress.since == nil)) { _ in
                                GeometryReader { room in
                                    Capsule().fill(Color(palette.text).opacity(0.18))
                                    Capsule().fill(accent).frame(width: room.size.width * progress.part(at: CommunityModel.clock))
                                }
                            }
                            .frame(height: 2)
                            .offset(y: 5)
                        }
                    }
                    .padding(.horizontal, 4)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Listen first")
        }
    }
}

// MARK: Instead of posts

/// What stands where there are no posts: a glass card with a line, a quieter one, and what can be done.
struct CommunityCard: View {
    let icon: String
    let title, words: LocalizedStringKey
    var action: LocalizedStringKey?
    var act: () -> Void = {}
    var other: LocalizedStringKey?
    var otherAct: () -> Void = {}
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album

    var body: some View {
        VStack(spacing: 4) {
            Image(systemName: icon).font(.system(size: 21)).foregroundStyle(album.ink).frame(width: 48, height: 48).background(album.accent.opacity(0.18), in: Circle()).padding(.bottom, 8).accessibilityHidden(true)
            Text(title).stashFont(.titleSmall).accessibilityAddTraits(.isHeader)
            Text(words).stashFont(.body).foregroundStyle(Color(palette.textSecondary))
            if let action {
                Button(action: act) { Text(action).stashFont(.bodyStrong).foregroundStyle(album.onAccent).padding(.horizontal, 22).frame(minHeight: 40).background(album.accent, in: Capsule()) }
                    .buttonStyle(Pressed()).padding(.top, 12)
            }
            if let other { Button(other, action: otherAct).stashFont(.bodyStrong).foregroundStyle(album.ink).buttonStyle(Pressed()).frame(minHeight: 44) }
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 20)
        .padding(.vertical, 24)
        .frame(maxWidth: .infinity)
        .glassCard()
    }

    static func failed(retry: @escaping () -> Void, post: (() -> Void)? = nil) -> CommunityCard {
        CommunityCard(icon: "icloud.slash", title: "Couldn't load Community", words: "Check your connection and try again.", action: "Retry", act: retry, other: post == nil ? nil : "Share something", otherAct: post ?? {})
    }
    /// [list]: nil on Home.
    static func empty(_ list: CommunityList?, post: @escaping () -> Void) -> CommunityCard {
        list == .yours ? CommunityCard(icon: "music.note.list", title: "You have no posts up", words: "A post stays up for 90 days.", action: "Share something", act: post)
            : CommunityCard(icon: "bubble.left.and.bubble.right", title: list == .new ? "Nothing new yet" : "Nothing posted this week yet", words: "Share a song or playlist you love.", action: "Be the first", act: post)
    }
}

/// Bars where words will be, as tall as the real thing, so that nothing under it moves when that comes.
struct FrontSkeleton: View {
    let top: CoverFade.Top
    @Environment(\.palette) private var palette
    @State private var width = 0.0

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Spacer(minLength: 0)
            bar(84, 12)
            bar(width * 0.75, 26)
            bar(width * 0.5, 26)
            bar(132, 12)
            Circle().fill(Color(palette.text).opacity(0.08)).frame(width: 52, height: 52)
            ForEach(0..<3, id: \.self) { _ in PostSkeleton(side: 46).padding(.top, 6) }
        }
        .padding(.horizontal, 20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: max(0, CoverStage.height(width, top) + 150))
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .accessibilityElement()
        .accessibilityLabel("Loading")
    }
    private func bar(_ width: CGFloat, _ height: CGFloat) -> some View { RoundedRectangle(cornerRadius: 4).fill(Color(palette.text).opacity(0.08)).frame(width: max(0, width), height: height) }
}

struct PostSkeleton: View {
    var side: CGFloat = 58
    @Environment(\.palette) private var palette
    var body: some View {
        let ink = Color(palette.text).opacity(0.08)
        HStack(spacing: 13) {
            RoundedRectangle(cornerRadius: 8).fill(ink).frame(width: side, height: side)
            VStack(alignment: .leading, spacing: 8) {
                RoundedRectangle(cornerRadius: 4).fill(ink).frame(width: 180, height: 13)
                RoundedRectangle(cornerRadius: 4).fill(ink).frame(width: 110, height: 10)
            }
            Spacer(minLength: 0)
        }
    }
}
