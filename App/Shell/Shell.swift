import StashKit
import SwiftUI

/// The app's frame: one navigation stack per tab, kept alive while another tab shows, under the mini player and the tab bar.
struct Shell: View {
    @Environment(\.palette) private var palette
    @Environment(Player.self) private var player
    @Environment(Library.self) private var library
    @Environment(Updates.self) private var updates
    @Environment(LyricsModel.self) private var lyrics
    @Environment(AlbumPages.self) private var albumPages
    @Environment(Streams.self) private var streams
    @Environment(SyncModel.self) private var sync
    @Environment(Stations.self) private var stations
    @Environment(Pages.self) private var pages
    @Environment(Sharing.self) private var sharing
    @Environment(CommunityModel.self) private var community
    @Environment(Sessions.self) private var sessions
    @Environment(\.scenePhase) private var scene
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var tab: StashTab = Shell.firstTab
    /// Tabs opened so far: a tab is built the first time it shows.
    @State private var opened: Set<StashTab> = [Shell.firstTab]
    @State private var playerOpen = Shell.firstSheet == "player"
    @State private var queueOpen = false

    var body: some View {
        // A session has its player also before its first song.
        let playing = player.current != nil || sessions.now != nil
        ZStack(alignment: .bottom) {
            Color(palette.background).ignoresSafeArea()
            ForEach(StashTab.allCases) { t in
                if opened.contains(t) || t == tab {
                    NavigationStack { TabRoot(tab: t, openTab: { tab = $0 }).background { if UserDefaults.standard.integer(forKey: "behind") == 2 { Behind(is: t != tab) } } }
                        .opacity(t == tab ? 1 : 0)
                        .allowsHitTesting(t == tab)
                        .modifier(TryBehind(is: t != tab))
                        .environment(\.tab, t)
                }
            }
            .environment(\.openPlayer, { playerOpen = true })
            .environment(\.bottomChrome, TabBar.height + (playing ? MiniPlayer.height + MiniPlayer.margin : 0))
            VStack(spacing: 0) {
                if !playerOpen, let message = library.message { Notice(message: message, undo: library.undo(of: message)) { library.message = nil } }
                // While songs are picked, what can be done with them takes their place.
                if playing, !pages.isPicking {
                    MiniPlayer(open: { playerOpen = true }, openQueue: openQueue)
                        .wearsTheSong()
                        .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                }
                if !pages.isPicking { TabBar(selection: $tab) }
            }
            .animation(.easeOut(duration: 0.25), value: playing)
            .animation(.easeOut(duration: 0.2), value: pages.isPicking)
            .animation(.easeOut(duration: 0.2), value: library.message)
            if playerOpen, playing {
                NowPlaying(close: { playerOpen = false }, openQueue: openQueue)
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom))
                    .zIndex(1)
            }
            if playerOpen, let message = library.message { Notice(message: message, undo: library.undo(of: message)) { library.message = nil }.zIndex(2) }
        }
        .overlay(alignment: .top) { if UserDefaults.standard.bool(forKey: "tellBehind") { TellBehind() } }
        .animation(.spring(duration: 0.35, bounce: 0), value: playerOpen)
        .ignoresSafeArea(.keyboard, edges: .bottom)
        .onChange(of: tab, initial: true) { _, new in opened.insert(new); pages.tab = new }
        .onChange(of: playerOpen, initial: true) { _, now in pages.isPlayerOpen = now }
        // The page a song's menu found is behind the player: it steps aside.
        .onChange(of: pages.opening) { playerOpen = false }
        .onChange(of: playing) { _, now in
            if !now { playerOpen = false; queueOpen = false } else if Shell.firstSheet == "queue" { queueOpen = true }
        }
        .onChange(of: Listening(song: player.current?.id, isWatched: playerOpen, isOnScreen: scene == .active), initial: true) { _, now in
            lyrics.follow(player.current, isWatched: now.isWatched, isOnScreen: now.isOnScreen)
            albumPages.follow(player.current, isOnScreen: now.isOnScreen, next: { player.queue.following()?.track }, isSaving: { !streams.hasNetwork || streams.isSaving })
        }
        .onChange(of: player.speed, initial: true) { _, now in lyrics.speed = now }
        .sheet(isPresented: $queueOpen) { QueueSheet().followsAlbum(of: player).stashTheme() }
        // On a view of its own: one view shows one sheet.
        .background {
            @Bindable var updates = updates
            Color.clear.sheet(item: $updates.offered) { UpdateSheet(update: $0).followsAlbum(of: player).stashTheme() }
        }
        .background {
            @Bindable var sync = sync
            Color.clear.sheet(item: $sync.saving) { SaveToPlaylistSheet(saving: $0).followsAlbum(of: player).stashTheme() }
        }
        .background {
            @Bindable var stations = stations
            Color.clear.sheet(item: $stations.opening) { RadioSheet(opening: $0).followsAlbum(of: player).stashTheme() }
        }
        .background {
            @Bindable var library = library
            Color.clear.sheet(item: $library.editing) { EditSongSheet(track: library.current($0)).followsAlbum(of: player).stashTheme() }
        }
        .background {
            @Bindable var pages = pages
            Color.clear.sheet(item: $pages.sharing) { ShareSheet(track: $0).followsAlbum(of: player).stashTheme() }
        }
        .background {
            @Bindable var community = community
            Color.clear.sheet(item: $community.offering) { PostSheet(offer: $0).followsAlbum(of: player).stashTheme() }
        }
        .modifier(ShowsSessions(playerOpen: $playerOpen, queueOpen: $queueOpen))
        .onChange(of: community.wanted) { if community.wanted != nil { (tab, playerOpen) = (.home, false) } }
        .background {
            @Bindable var sharing = sharing
            Color.clear.sheet(item: $sharing.opening) { ShareMixSheet(opening: $0).followsAlbum(of: player).stashTheme() }
        }
    }

    /// In a session what comes next is the room's.
    private func openQueue() { if sessions.now == nil { queueOpen = true } else { sessions.sheet = .upNext } }

    /// What decides when the words of a song are looked for.
    private struct Listening: Equatable { let song: Int64?, isWatched, isOnScreen: Bool }

    /// `-tab library -sheet player` opens there: the screenshots in CI use it.
    private static var firstTab: StashTab {
        UserDefaults.standard.string(forKey: "tab").flatMap(StashTab.init) ?? HomeLayout().firstTab
    }
    private static var firstSheet: String? { UserDefaults.standard.string(forKey: "sheet") }
}

/// What a session opens over the app, and when the player comes up for it.
private struct ShowsSessions: ViewModifier {
    @Binding var playerOpen: Bool
    @Binding var queueOpen: Bool
    @Environment(Sessions.self) private var sessions
    @Environment(OnAir.self) private var onAir
    @Environment(Player.self) private var player
    @Environment(\.scenePhase) private var scene

    func body(content: Content) -> some View {
        @Bindable var sessions = sessions
        @Bindable var onAir = onAir
        content
            .modifier(AsksForName())
            .background { Color.clear.sheet(item: $onAir.recap) { RecapSheet(recap: $0).followsAlbum(of: player).stashTheme() } }
            .background { Color.clear.sheet(item: $onAir.parting) { PartingSheet(leaving: $0).followsAlbum(of: player).stashTheme() } }
            .background { Color.clear.sheet(item: $sessions.sheet) { SessionSheets(sheet: $0).followsAlbum(of: player).stashTheme() } }
            .background { Color.clear.fullScreenCover(item: $sessions.joining) { JoinPage(invite: $0).followsAlbum(of: player).stashTheme() } }
            .onChange(of: sessions.wantsPlayer) { _, now in if now { (playerOpen, sessions.wantsPlayer) = (true, false) } }
            .onChange(of: sessions.now?.code) { _, now in if now != nil { queueOpen = false } }
            // Whoever comes back to the player finds the room closed.
            .onChange(of: playerOpen) { _, now in if !now { sessions.isUp = false } }
            .onChange(of: scene, initial: true) { _, now in sessions.session.isThere = now != .background }
    }
}

/// The first time ever that this phone tunes in.
private struct AsksForName: ViewModifier {
    @Environment(OnAir.self) private var onAir
    @Environment(Sessions.self) private var sessions
    @State private var name = ""
    private var isAsking: Binding<Bool> { Binding { onAir.naming != nil } set: { if !$0 { onAir.naming = nil } } }
    private var words: Binding<String> { Binding { name } set: { name = String($0.prefix(40)) } }

    func body(content: Content) -> some View {
        content
            .onChange(of: onAir.naming) { _, now in if now != nil { name = sessions.name } }
            .alert("Tune in", isPresented: isAsking, presenting: onAir.naming) { station in
                TextField("Show my name as", text: words).textInputAutocapitalization(.words)
                Button("Cancel", role: .cancel) {}
                Button("Tune in") { onAir.tuneIn(station, as: name) }
            } message: { _ in Text("Everyone in a session sees your name.") }
    }
}

private struct BottomChromeKey: EnvironmentKey { static let defaultValue: CGFloat = 0 }
private struct OpenPlayerKey: EnvironmentKey { static let defaultValue: @MainActor () -> Void = {} }

extension EnvironmentValues {
    /// How much of a page's bottom the mini player and the tab bar cover.
    var bottomChrome: CGFloat {
        get { self[BottomChromeKey.self] }
        set { self[BottomChromeKey.self] = newValue }
    }
    /// Opens Now Playing.
    var openPlayer: @MainActor () -> Void {
        get { self[OpenPlayerKey.self] }
        set { self[OpenPlayerKey.self] = newValue }
    }
}

private struct ClearsChrome: ViewModifier {
    @Environment(\.bottomChrome) private var height
    func body(content: Content) -> some View {
        content.safeAreaInset(edge: .bottom, spacing: 0) { Color.clear.frame(height: height) }
    }
}

/// Test only: what UIKit has been told of each tab that is built, as VoiceOver reads it: whether it, or anything around it, is hidden from it.
private struct TellBehind: View {
    @State private var words = "TELL nothing yet"
    var body: some View {
        Text(verbatim: words).font(.system(size: 8)).padding(.top, 60).allowsHitTesting(false)
            .task { while !Task.isCancelled { words = Self.look(); try? await Task.sleep(for: .seconds(0.5)) } }
    }
    private static func look() -> String {
        var out: [String] = []
        func walk(_ view: UIView, _ isHidden: Bool, _ isClear: Bool) {
            let hidden = isHidden || view.accessibilityElementsHidden, clear = isClear || view.isHidden || view.alpha < 0.01 || view.layer.opacity < 0.01
            if let stack = view.next as? UINavigationController, stack.view === view { out.append("hidden \(hidden) clear \(clear)") }
            for inside in view.subviews { walk(inside, hidden, clear) }
        }
        for window in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).flatMap(\.windows) { walk(window, false, false) }
        return "TELL " + out.joined(separator: "; ")
    }
}

/// Test only: three ways to keep the tabs behind from VoiceOver, by `-behind`.
private struct TryBehind: ViewModifier {
    let isBehind: Bool
    init(is isBehind: Bool) { self.isBehind = isBehind }
    func body(content: Content) -> some View {
        switch UserDefaults.standard.integer(forKey: "behind") {
        case 1: content.accessibilityElement(children: isBehind ? .ignore : .contain).accessibilityHidden(isBehind)
        case 3: content.accessibilityElement(children: .contain).accessibilityHidden(isBehind)
        default: content.accessibilityHidden(isBehind)
        }
    }
}
private struct Behind: UIViewRepresentable {
    let isBehind: Bool
    init(is isBehind: Bool) { self.isBehind = isBehind }
    func makeUIView(context: Context) -> UIView { UIView() }
    func updateUIView(_ view: UIView, context: Context) {
        let isBehind = isBehind
        Task { @MainActor in
            var next: UIResponder? = view
            while let now = next { if let stack = now as? UINavigationController { stack.view.accessibilityElementsHidden = isBehind; return }; next = now.next }
        }
    }
}

extension View {
    /// Lets a page scroll clear of the mini player and the tab bar.
    func clearsChrome() -> some View { modifier(ClearsChrome()) }
}

/// A line about what just happened; a tap or four seconds puts it away. One that can be undone stays for ten.
struct Notice: View {
    let message: String
    var undo: (@MainActor () -> Void)?
    let dismiss: () -> Void
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(spacing: 12) {
            Text(message).stashFont(.body).frame(maxWidth: .infinity, alignment: .leading)
            if let undo {
                Button { dismiss(); undo() } label: { Text("Undo").stashFont(.body).foregroundStyle(Color(palette.accent)).padding(.vertical, 6).contentShape(Rectangle()) }.buttonStyle(.plain)
            }
        }
            .padding(14)
            .background(Color(palette.elevated), in: RoundedRectangle(cornerRadius: 12))
            .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Color(palette.glassBorderBright)) }
            .padding(8)
            .onTapGesture(perform: dismiss)
            .transition(.opacity)
            .task(id: message) {
                UIAccessibility.post(notification: .announcement, argument: message)
                try? await Task.sleep(for: .seconds(undo == nil ? 4 : 10))
                if !Task.isCancelled { dismiss() }
            }
    }
}

/// A tab's first page.
private struct TabRoot: View {
    let tab: StashTab
    let openTab: (StashTab) -> Void
    @Environment(\.palette) private var palette

    var body: some View {
        Group {
            switch tab {
            case .home: HomePage(openTab: openTab)
            case .library: LibraryPage(openTab: openTab)
            case .search: SearchPage()
            case .sync: SyncPage()
            case .settings: SettingsPage()
            }
        }
        .background(Color(palette.background).ignoresSafeArea())
        .stashPage()
    }
}
