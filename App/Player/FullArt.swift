import StashKit
import SwiftUI

/// Full art as the listener set it, kept on this phone (Android's NowPlayingPreference). It is on at first, fits all of a square cover, and melts into one colour.
@MainActor @Observable
final class FullArtChoice {
    var isOn: Bool { didSet { if isOn != oldValue { defaults.set(isOn, forKey: "fullArt") } } }
    var zoom: Double { didSet { if zoom != oldValue { defaults.set(zoom, forKey: "fullArtZoom") } } }
    var pan: FullArt.Pan { didSet { if pan != oldValue { defaults.set(pan.rawValue, forKey: "fullArtPan") } } }
    var blend: FullArt.Blend { didSet { if blend != oldValue { defaults.set(blend.rawValue, forKey: "fullArtBlend") } } }
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        (isOn, zoom, pan, blend) = Self.kept(in: defaults)
    }

    /// Reads it again: see `StashApp.openAgain`.
    func read() { (isOn, zoom, pan, blend) = Self.kept(in: defaults) }
    private static func kept(in defaults: UserDefaults) -> (Bool, Double, FullArt.Pan, FullArt.Blend) {
        let zoom = defaults.double(forKey: "fullArtZoom")
        return (defaults.object(forKey: "fullArt") == nil || defaults.bool(forKey: "fullArt"), FullArt.zooms.contains(zoom) ? zoom : 1,
                defaults.string(forKey: "fullArtPan").flatMap(FullArt.Pan.init) ?? .slow, defaults.string(forKey: "fullArtBlend").flatMap(FullArt.Blend.init) ?? .solid)
    }
}

/// The cover across the whole width, as far as it is out (Android's FullArtState). It grows from the square one, and only once it is in hand, so that the
/// square never leaves a gap.
@MainActor @Observable
final class FullArtState {
    struct Page: Sendable {
        let art: String
        let image: UIImage
        /// A tiny copy for the blurred blend, and the colour of its lowest edge for the solid one.
        let small: UIImage
        let edge: ARGB
        fileprivate(set) var shown = 0.0
        fileprivate(set) var goesBack = false
        var size: CGSize { image.size }
    }

    private static let growth = Animation.timingCurve(0.4, 0, 0.2, 1, duration: 0.65)

    /// It is drawn, and the square cover isn't.
    private(set) var isOut = false
    /// It has reached the whole width: nothing behind it shows.
    private(set) var isFull = false
    /// 0 the square, 1 the whole width.
    private(set) var grown = 0.0
    private(set) var page: Page?
    /// The last song's, while the new one's fades in over it.
    private(set) var last: Page?
    private(set) var fade = 1.0
    @ObservationIgnored private var wanted = false
    @ObservationIgnored private var turns = 0
    /// The pan's clock: it stands still while the music does.
    @ObservationIgnored private var played = 0.0
    private(set) var since: Date?

    /// The controls stand on the cover's dark blend, whatever the theme.
    var isDark: Bool { grown == 1 }

    func played(at date: Date) -> Double { played + (since.map { max(0, date.timeIntervalSince($0)) } ?? 0) }
    func plays(_ isPlaying: Bool, at date: Date = .now) {
        guard isPlaying != (since != nil) else { return }
        played = played(at: date)
        since = isPlaying ? date : nil
    }

    /// Out, or back into the square.
    func want(_ on: Bool, still: Bool) {
        wanted = on
        if on {
            guard page != nil else { return }
            isOut = true
            move(to: 1, still: still) { [self] in if wanted, isOut { isFull = true } }
        } else if isOut {
            isFull = false
            move(to: 0, still: still) { [self] in if !wanted { isOut = false } }
        }
    }
    /// iOS 17 never says that a move without an animation has ended.
    private func move(to end: Double, still: Bool, _ whenThere: @escaping () -> Void) {
        if still {
            withAnimation(nil) { grown = end }
            whenThere()
        } else { withAnimation(Self.growth) { grown = end } completion: { whenThere() } }
    }

    /// A song's cover is in hand. Nil: it has none, and the square takes over.
    func show(_ new: Page?, still: Bool, isSlow: Bool = false) {
        guard var new else {
            (page, last, isOut, isFull, grown) = (nil, nil, false, false, 0)
            return
        }
        guard new.art != page?.art else { return }
        new.shown = played(at: .now)
        new.goesBack = turns % 2 == 1
        turns += 1
        last = isOut && !still ? page : nil
        fade = last == nil ? 1 : 0
        page = new
        if last != nil { withAnimation(isSlow ? .easeInOut(duration: 2.2) : .easeOut(duration: 0.3)) { fade = 1 } completion: { [self] in if page?.art == new.art { last = nil } } }
        want(wanted, still: still)
    }
}

extension FullArtState.Page {
    /// Reads a song's cover, wherever it is, [side] pixels across.
    static func load(_ track: Track, side: Int) async -> FullArtState.Page? {
        guard let art = track.art, let image = await track.picture(side: side), let small = await track.picture(side: 48) else { return nil }
        return .init(art: art, image: image, small: small, edge: FullArt.solid(Covers.foot(of: small)))
    }
}

extension FullArtState.Page {
    /// One of the album's other pages.
    static func of(_ image: UIImage, name: String) async -> FullArtState.Page? {
        let scale = 48 / max(1, image.size.width, image.size.height)
        guard let small = await image.byPreparingThumbnail(ofSize: CGSize(width: image.size.width * scale, height: image.size.height * scale)) else { return nil }
        return .init(art: name, image: image, small: small, edge: FullArt.solid(Covers.foot(of: small)))
    }
}

/// Full art behind the player's controls: the cover from the square to the whole width, its foot melting into a blend of its own that runs to the bottom.
struct FullArtLayer: View {
    let state: FullArtState
    /// Where the square cover is, in the player.
    let square: CGRect
    /// The words are up: only the blend stays, under them.
    let isReading: Bool
    @Environment(Player.self) private var player
    @Environment(FullArtChoice.self) private var choice
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The cover has come to the end of its way.
    @State private var isAtRest = true

    private struct Way: Equatable { let art: String, since: Date?, ends: Double }

    var body: some View {
        GeometryReader { g in
            if state.isOut, let page = state.page {
                let corner = g.frame(in: .named(NowPlaying.space)).origin
                let (box, more) = FullArt.box(on: g.size, zoom: choice.zoom)
                let from = square.isEmpty ? box : square.offsetBy(dx: -corner.x, dy: -corner.y)
                let hold = FullArt.hold(in: player.duration), isStill = reduceMotion || ProcessInfo.processInfo.isLowPowerModeEnabled
                let speed = isStill ? 0 : choice.pan.speed
                let ends = page.shown + FullArt.panTime(page.size, over: box.size, zoom: more, hold: hold, speed: speed)
                ZStack {
                    ground(page).opacity(state.grown)
                    // Drawn anew for each picture of the screen only while the cover moves.
                    TimelineView(.animation(paused: isAtRest || isReading || state.since == nil)) { time in
                        Stage(grown: state.grown, from: from, to: box, pages: [state.last, page].compactMap { $0 }, fade: state.fade) {
                            FullArt.pan($0.size, over: box.size, zoom: more, after: state.played(at: time.date) - $0.shown, back: $0.goesBack, hold: hold, speed: speed)
                        }
                    }
                    .opacity(isReading ? 0 : 1)
                    .animation(.easeInOut(duration: isReading ? 0.18 : 0.32), value: isReading)
                    shade.opacity(state.grown)
                }
                .task(id: Way(art: page.art, since: state.since, ends: ends)) {
                    let left = ends - state.played(at: .now)
                    isAtRest = left <= 0
                    guard !isAtRest, state.since != nil else { return }
                    try? await Task.sleep(for: .seconds(left + 0.1))
                    if !Task.isCancelled { isAtRest = true }
                }
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    @ViewBuilder private func ground(_ page: FullArtState.Page) -> some View {
        ZStack {
            if let last = state.last { fill(last) }
            fill(page).opacity(state.fade)
        }
    }

    @ViewBuilder private func fill(_ page: FullArtState.Page) -> some View {
        if choice.blend == .solid { Color(page.edge) } else {
            Color.clear.overlay { Image(uiImage: page.small).resizable().scaledToFill() }.clipped().blur(radius: 28, opaque: true)
        }
    }

    /// At the top under the buttons, and from the art's middle down under the controls, so that white type reads on a white cover.
    private var shade: some View {
        ZStack(alignment: .top) {
            LinearGradient(colors: [.black.opacity(0.38), .clear], startPoint: .top, endPoint: .bottom).frame(height: 170)
            LinearGradient(stops: [.init(color: .clear, location: 0.3), .init(color: .black.opacity(0.5), location: 0.55), .init(color: .black.opacity(0.72), location: 1)],
                           startPoint: .top, endPoint: .bottom)
        }
    }

    /// The art itself, anywhere between the square and the whole width.
    private struct Stage: View, Animatable {
        var grown: Double
        let from, to: CGRect
        let pages: [FullArtState.Page]
        let fade: Double
        let place: (FullArtState.Page) -> CGRect
        nonisolated var animatableData: Double {
            get { grown }
            set { grown = newValue }
        }

        var body: some View {
            let stage = FullArt.between(from, to, grown)
            ZStack {
                ForEach(pages, id: \.art) { page in
                    let square = FullArt.crop(page.size, to: from.size).offsetBy(dx: from.minX, dy: from.minY)
                    let there = FullArt.between(square, place(page), grown)
                    Image(uiImage: page.image).resizable()
                        .frame(width: there.width, height: there.height)
                        .position(x: there.midX - stage.minX, y: there.midY - stage.minY)
                        .opacity(pages.count > 1 && page.art == pages.last?.art ? fade : 1)
                }
            }
            .frame(width: stage.width, height: stage.height)
            .clipShape(RoundedRectangle(cornerRadius: 12 * (1 - grown)))
            .mask { LinearGradient(stops: [.init(color: .black, location: 0.55), .init(color: .black.opacity(1 - grown), location: 1)], startPoint: .top, endPoint: .bottom) }
            .position(x: stage.midX, y: stage.midY)
        }
    }
}

/// The player in the dark theme's colours while Full art is out. The sheets it opens keep the phone's own.
struct FullArtTheme: ViewModifier {
    let isOn: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.ground) private var phone
    @Environment(\.album) private var album

    func body(content: Content) -> some View {
        let ground: ThemeGround = isOn ? .dark : phone
        content
            .environment(\.pageScheme, scheme)
            .environment(\.colorScheme, isOn ? .dark : scheme)
            .environment(\.ground, ground)
            .environment(\.album, album.ofSong(on: ground))
    }
}

/// Settings › Appearance, the part an iPhone has so far (Android's SettingsAppearanceScreen).
struct AppearancePage: View {
    @Environment(FullArtChoice.self) private var choice
    @Environment(ThemeChoice.self) private var theme
    @Environment(Moods.self) private var moods
    @Environment(PlayerButtons.self) private var buttons
    @Environment(HomeLayout.self) private var layout
    @Environment(AlbumPages.self) private var pages
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album
    @State private var isChoosing = false
    @State private var isArranging = ["layout", "rotation"].contains(UserDefaults.standard.string(forKey: "sheet") ?? "")

    var body: some View {
        @Bindable var choice = choice
        @Bindable var theme = theme
        @Bindable var moods = moods
        @Bindable var layout = layout
        @Bindable var pages = pages
        let zoom = choice.zoom
        VStack(spacing: 0) {
            PageHeader(title: "Appearance")
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    SettingsLabel("Theme")
                    VStack(spacing: 0) {
                        SettingsSegments(choices: ThemeChoice.Mode.allCases.map { ($0, $0.name) }, picked: $theme.mode).padding(10)
                        if theme.mode != .light {
                            SettingsLine()
                            SettingsToggleRow("Pure black (AMOLED)", "Black backgrounds in dark theme", $theme.isBlack)
                        }
                        SettingsLine()
                        row("Album colours", "Buttons, switches and highlights take the colour of the song that’s on") {
                            SettingsSegments(choices: [(true, "Follow the song"), (false, "Neutral")], picked: $theme.followsSong)
                        }
                    }
                    .glassCard()
                    SettingsLabel("Home")
                    SettingsValueRow(title: "Home layout", now: layout.summary) { isArranging = true }.glassCard()
                    SettingsLabel("Open Stash on")
                    SettingsSegments(choices: HomeLayout.firstTabs.map { ($0, $0.rawValue.capitalized) }, picked: $layout.firstTab).padding(10).glassCard()
                    SettingsLabel("Search")
                    SettingsToggleRow("Moods & genres in Search", "Tiles to browse before you type", $moods.isOn).glassCard()
                    SettingsLabel("Now Playing")
                    VStack(spacing: 0) {
                        PlayerLookRows()
                        SettingsToggleRow("Cycle album art", "Slowly show the back and inside of the album, when it has them", $pages.cycles)
                        SettingsLine()
                        SettingsValueRow(title: "Button beside the title", now: buttons.title.name) { isChoosing = true }
                    }
                    .glassCard()
                    SettingsLabel("Full art")
                    VStack(spacing: 0) {
                        row("Full art zoom", "How close full art shows the album. 1.0x fits the whole cover across the screen.") {
                            HStack(spacing: 12) {
                                Slider(value: $choice.zoom, in: FullArt.zooms, step: 0.1).tint(album.accent).accessibilityLabel("Full art zoom").accessibilityValue(times)
                                Text(times).stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary)).accessibilityHidden(true)
                                Button("Reset") { choice.zoom = 1 }.stashFont(.bodyStrong).foregroundStyle(album.ink).disabled(zoom == 1).opacity(zoom == 1 ? 0.4 : 1)
                            }
                        }
                        SettingsLine()
                        row("Full art pan", "How fast the cover drifts across the part the screen can't show") {
                            SettingsSegments(choices: FullArt.Pan.allCases.map { ($0, $0.name) }, picked: $choice.pan)
                        }
                        SettingsLine()
                        row("Full art blend", "What the art melts into under the controls") {
                            SettingsSegments(choices: FullArt.Blend.allCases.map { ($0, $0.name) }, picked: $choice.blend)
                        }
                    }
                    .glassCard()
                }
                .padding(.horizontal, 16)
            }
            .clearsChrome()
        }
        .background(Color(palette.background).ignoresSafeArea())
        .stashPage()
        .navigationDestination(isPresented: $isArranging) { HomeLayoutPage() }
        .sheet(isPresented: $isChoosing) {
            ChoiceSheet(title: "Button beside the title", choices: TitleButton.all.map { .init($0, $0.name, "") }, selected: buttons.title) { buttons.title = $0 }.stashTheme()
        }
    }

    private var times: String { String(format: "%.1fx", choice.zoom) }

    private func row(_ title: String, _ note: String, @ViewBuilder _ control: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).stashFont(.body).foregroundStyle(Color(palette.text))
            Text(note).stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary))
            control().padding(.top, 10)
        }
        .padding(.horizontal, 15)
        .padding(.vertical, 14)
    }
}
