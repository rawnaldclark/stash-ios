import StashKit
import SwiftUI

/// What of Community opens as a page.
enum CommunityPlace: Hashable {
    case all(CommunityList), post(String), station(String), mine
    @ViewBuilder @MainActor var page: some View {
        switch self {
        case .all(let list): CommunityPage(list: list)
        case .post(let id): PostPage(id: id)
        case .station(let id): StationPage(id: id)
        case .mine: YourStationPage()
        }
    }
}

/// Home's part of Community (Android's CommunitySection): Front row with the most liked posts of the week.
struct CommunitySection: View {
    let open: (CommunityPlace) -> Void
    @Environment(CommunityModel.self) private var community
    @Environment(OnAir.self) private var onAir
    @Environment(\.scenePhase) private var phase

    var body: some View {
        let chart = community.posts.map { CommunityChart($0, nil, now: community.now) }, items = FrontItem.row(chart?.posts ?? [], onAir.front)
        VStack(alignment: .leading, spacing: 8) {
            if chart != nil, !items.isEmpty { FrontRow(items: items, top: .header, open: open, post: { community.offering = .pick }) { header } } else {
                header
                Group {
                    if chart != nil { CommunityCard.empty(nil) { community.offering = .pick } } else if community.hasFailed {
                        // There is always a way to post.
                        CommunityCard.failed(retry: { Task { await community.load() } }, post: { community.offering = .pick })
                    } else { FrontSkeleton(top: .header) .padding(.horizontal, -20) }
                }
                .padding(.horizontal, 20)
            }
        }
        .padding(.top, 10)
        // Each time Home is there again: opened, come back to, or back from the background.
        .onAppear(perform: look)
        .onChange(of: phase) { _, now in if now == .active { look() } }
    }

    private func look() {
        Task { await community.look() }
        Task { await onAir.look() }
    }

    private var header: some View {
        HStack {
            Text("Community").stashFont(.titleSmall).onCover().accessibilityAddTraits(.isHeader)
            Spacer()
            Button("Post") { community.offering = .pick }.stashFont(.bodyStrong).onCover().buttonStyle(Pressed()).padding(.horizontal, 10).frame(minHeight: 44)
            Button("See all") { open(.all(.everything)) }.stashFont(.bodyStrong).onCover().buttonStyle(Pressed()).padding(.horizontal, 10).frame(minHeight: 44)
        }
        .padding(.leading, 20)
        .padding(.trailing, 10)
        .padding(.top, 8)
    }
}

/// Community's page (Android's CommunityScreen): Front row up to the top edge, then the lists behind their chips, which stay at the top with the way back.
struct CommunityPage: View {
    @State var list: CommunityList
    @Environment(CommunityModel.self) private var community
    @Environment(OnAir.self) private var onAir
    @Environment(\.scenePhase) private var phase
    @Environment(HomeLayout.self) private var layout
    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss
    @State private var opened: CommunityPlace?
    /// How high the clock's part of the screen is, and how far the chips are from it.
    @State private var clock = 0.0
    @State private var chips = Double.infinity

    private static let inFront = 3

    var body: some View {
        let isMine = list == .yours, everyone = community.posts.map { CommunityChart($0, .everything, now: community.now) }
        let front = FrontItem.row(everyone?.posts ?? [], onAir.front, mostPosts: Self.inFront, mostLive: 1), isPinned = chips <= clock + 1
        ScrollViewReader { reader in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0, pinnedViews: .sectionHeaders) {
                    Group {
                        if !front.isEmpty { FrontRow(items: front, top: .title, above: clock, open: { opened = $0 }, post: { community.offering = .pick }) { header } } else {
                            header
                            if community.posts == nil, !community.hasFailed { FrontSkeleton(top: .title) }
                        }
                    }
                    .padding(.bottom, 12)
                    Section {
                        if list == .live { LiveList { opened = $0 } } else {
                            rows(isMine ? community.mine.map { CommunityChart($0, .yours, now: community.now) } : community.posts.map { CommunityChart($0, list, now: community.now) },
                                 hasFailed: isMine ? community.hasMineFailed : community.hasFailed, without: list == .everything ? Set(everyone?.posts.prefix(Self.inFront).map(\.id) ?? []) : [])
                        }
                    } header: {
                        bar(isPinned) { new in
                            guard new != list else { return }
                            list = new
                            if isPinned { reader.scrollTo("chips", anchor: .top) }
                        }
                        .id("chips")
                        .onGeometryChange(for: Double.self) { $0.frame(in: .global).minY } action: { chips = $0 }
                    }
                }
                .padding(.bottom, 24)
            }
        }
        .clearsChrome()
        .background { GeometryReader { Color(palette.background).ignoresSafeArea().preference(key: ClockHeight.self, value: $0.safeAreaInsets.top) } }
        .onPreferenceChange(ClockHeight.self) { clock = $0 }
        .foregroundStyle(Color(palette.text))
        .stashPage()
        .navigationDestination(item: $opened) { $0.page }
        .refreshable {
            if list == .live { return await onAir.load(isAsked: true) }
            await community.load(mine: list == .yours, isAsked: true)
            if list != .yours { await onAir.look(all: true) }
        }
        .task { await community.look() }
        // Who is on the air changes quickly: also when Stash is come back to.
        .onAppear { Task { await onAir.look(all: true) } }
        .onChange(of: phase) { _, now in if now == .active { Task { await onAir.look(all: true) } } }
        .task(id: list) { if list == .yours { await community.load(mine: true) } }
        .onChange(of: layout.hasCommunity) { if !layout.hasCommunity { dismiss() } }
    }

    private struct ClockHeight: PreferenceKey {
        static let defaultValue = 0.0
        static func reduce(value: inout Double, nextValue: () -> Double) { value = max(value, nextValue()) }
    }

    private var header: some View {
        HStack(spacing: 4) {
            StageButton(icon: "chevron.left", label: "Back") { dismiss() }
            Text("Community").stashFont(.title).onCover().accessibilityAddTraits(.isHeader)
            Spacer()
            if onAir.isPossible {
                Button { onAir.goLive() } label: {
                    HStack(spacing: 6) {
                        if onAir.isGoing { ProgressView().controlSize(.mini) } else { LiveDot(side: 7) }
                        Text(onAir.isMineOn ? "On the air" : "Go live").stashFont(.bodyStrong)
                    }
                    .padding(.horizontal, 14).frame(minHeight: 34).background(Color(palette.background).opacity(0.6), in: Capsule())
                    .overlay { Capsule().strokeBorder(Color(palette.text).opacity(0.16)) }.frame(minHeight: 44)
                }
                .buttonStyle(Pressed())
            }
            Button { community.offering = .pick } label: {
                Text("Post").stashFont(.bodyStrong).padding(.horizontal, 14).frame(minHeight: 34).background(Color(palette.background).opacity(0.6), in: Capsule())
                    .overlay { Capsule().strokeBorder(Color(palette.text).opacity(0.16)) }.frame(minHeight: 44)
            }
            .buttonStyle(Pressed())
        }
        .padding(.leading, 8)
        .padding(.trailing, 14)
    }

    /// Without sessions on the server there is no list of them, but for a page that was opened on it: that says so.
    private var lists: [CommunityList] { CommunityList.allCases.filter { $0 != .live || onAir.isOn != false || list == .live } }

    /// The chips, which make room for the way back once they are at the top, on a ground that covers what goes by under them.
    private func bar(_ isPinned: Bool, _ pick: @escaping (CommunityList) -> Void) -> some View {
        HStack(spacing: 0) {
            if isPinned { IconButton("chevron.left", "Back", size: 19) { dismiss() }.padding(.leading, 8).transition(.move(edge: .leading).combined(with: .opacity)) }
            ChipRow(choices: lists.map { ($0, $0.name) }, picked: Binding { list } set: { pick($0) }, sides: isPinned ? 8 : 20)
        }
        .frame(minHeight: 52)
        .background { if isPinned { Color(palette.background).padding(.top, -clock) } }
        .animation(.easeInOut(duration: 0.26), value: isPinned)
    }

    @ViewBuilder private func rows(_ chart: CommunityChart?, hasFailed: Bool, without: Set<String>) -> some View {
        if let chart {
            if chart.isEmpty { CommunityCard.empty(list) { community.offering = .pick }.padding(.horizontal, 20).padding(.top, 10) }
            let shown = chart.posts.filter { !without.contains($0.id) }
            if !shown.isEmpty, chart.rows.first?.rank != nil {
                HStack(spacing: 0) {
                    label(chart.isWeek ? "This week" : "Top posts")
                    Spacer()
                    if list == .everything { play(chart) }
                }
            }
            ForEach(shown) { PostRow(post: $0, isOwnList: list == .yours, open: open) }
            if !chart.earlier.isEmpty {
                label("Earlier")
                ForEach(chart.earlier) { PostRow(post: $0, open: open) }
            }
        } else if hasFailed { CommunityCard.failed(retry: { Task { await community.load(mine: list == .yours) } }).padding(.horizontal, 20).padding(.top, 10) } else {
            ForEach(0..<5, id: \.self) { _ in PostSkeleton().padding(.horizontal, 20).padding(.vertical, 8) }
        }
    }
    private func open(_ post: CommunityPost) { opened = .post(post.id) }

    private func label(_ title: LocalizedStringKey) -> some View {
        Text(title).stashFont(.titleSmall).accessibilityAddTraits(.isHeader).padding(.horizontal, 20).padding(.top, 14).padding(.bottom, 6)
    }

    /// Play all and Shuffle: a taste of the chart, those in front included.
    private func play(_ chart: CommunityChart) -> some View {
        HStack(spacing: 0) {
            if community.isChartStarting { ProgressView().frame(width: 44, height: 44) } else { IconButton("play.fill", "Play all", size: 18) { community.playChart(chart.posts, isShuffled: false) } }
            IconButton("shuffle", "Shuffle", size: 17) { community.playChart(chart.posts, isShuffled: true) }.disabled(community.isChartStarting)
        }
        .padding(.trailing, 12)
        .padding(.top, 8)
    }
}

/// One post in a list: its cover, which plays it there, the sentence, and its votes.
struct PostRow: View {
    let post: CommunityPost
    /// Among the listener's own: it says how long it stays, and whether the votes have hidden it.
    var isOwnList = false
    var hasVotes = true
    let open: (CommunityPost) -> Void
    @Environment(CommunityModel.self) private var community
    @Environment(\.album) private var album

    var body: some View {
        let leaves = isOwnList ? post.leavesAt.map { CommunityAge.leaves($0, now: community.now) } : nil
        let line = [post.line, CommunityAge.words(post.postedAt, now: community.now, short: true), leaves].compactMap(\.self).joined(separator: " · ")
        HStack(spacing: 8) {
            SentenceLabel(pieces: post.sentence, line: line, lines: 2, warning: post.isHidden ? "Hidden by votes" : nil) { cover }
                .onTapGesture { open(post) }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { open(post) }
                .accessibilityAction(named: community.isPlaying(post) ? "Pause" : "Play") { community.playOrPause(post) }
            if hasVotes { PostVotes(post: post, accent: album.accent, isSmall: true) }
        }
        .padding(.leading, 20)
        .padding(.trailing, 16)
        .padding(.vertical, 8)
    }

    private var cover: some View {
        Button { community.playOrPause(post) } label: {
            PostCover(covers: post.covers, side: 58)
                .overlay(alignment: .bottomTrailing) {
                    Group {
                        if community.starting == post.id { ProgressView().controlSize(.mini).tint(.white) } else {
                            Image(systemName: community.isPlaying(post) ? "pause.fill" : "play.fill").font(.system(size: 10)).foregroundStyle(.white)
                        }
                    }
                    .frame(width: 22, height: 22).background(.black.opacity(0.6), in: Circle()).padding(4)
                }
        }
        .buttonStyle(Pressed())
        .disabled(community.starting != nil)
    }
}

/// Before Community is on: Front row with the listener's own last song in it, once (Android's CommunityInvite). Nothing about it is sent anywhere.
struct CommunityInvite: View {
    let track: Track
    @Environment(HomeLayout.self) private var layout
    @Environment(\.palette) private var palette
    @State private var width = 0.0
    @State private var words = 0.0

    var body: some View {
        let title = track.title.count > 42 ? track.title.prefix(41).trimmingCharacters(in: .whitespaces) + "…" : track.title, height = CoverStage.height(width, .header)
        CoverLook(url: nil, track: track) { roles in
            VStack(alignment: .leading, spacing: 0) {
                Spacer(minLength: 0)
                VStack(alignment: .leading, spacing: 8) {
                    LitSentence(pieces: [.init(text: "You just played ", isName: false), .init(text: title, isName: true), .init(text: ". What's everyone else playing?", isName: false)], size: 27, lines: 5)
                        .accessibilityAddTraits(.isHeader)
                    Text("Community is songs and playlists from other listeners. It's off, and nothing is sent until you turn it on.").stashFont(.body).foregroundStyle(Color(palette.textSecondary)).onCover()
                    HStack(spacing: 8) {
                        Button { layout.setShown(.community, true) } label: {
                            Text("Turn on").stashFont(.bodyStrong).foregroundStyle(Color(roles.onAccent)).padding(.horizontal, 22).frame(minHeight: 48).background(Color(roles.accent), in: Capsule())
                        }
                        Button { layout.leaveCommunity() } label: { Text("Not now").stashFont(.bodyStrong).padding(.horizontal, 14).frame(minHeight: 48) }
                    }
                    .buttonStyle(Pressed())
                    .padding(.top, 6)
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 10)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { words = $0 }
            }
            .frame(minHeight: height)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(alignment: .top) { CoverStage(url: nil, height: height, text: max(0, height - words), top: .header, fallback: Color(roles.accent), track: track) }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .foregroundStyle(Color(palette.text))
        .padding(.top, 10)
    }
}
