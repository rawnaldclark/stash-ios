import StashKit
import SwiftUI

/// The pages of the album that plays: its front, its back and what is inside it (Android's ArtCycle and SwipeableArt). They are looked for while Stash is on the screen, and a tap turns the cover over once the back is in hand.
@MainActor @Observable
final class AlbumPages {
    /// Where they are looked for. The app's asks the Cover Art Archive.
    struct Finder {
        var known: (BackAlbum) async -> AlbumBack?
        /// The closure gets the back alone, while the rest is still looked for.
        var find: (BackAlbum, @escaping @Sendable (AlbumBack) async -> Void) async -> AlbumBack?
    }

    /// "Cycle album art": the pages take turns by themselves.
    var cycles: Bool { didSet { if cycles != oldValue { defaults.set(cycles, forKey: Self.setting) } } }
    /// Ready to be turned to.
    private(set) var back: UIImage?
    private(set) var inside: [String] = []
    /// The one that shows: 0 is the front, 1 the back, and then the inside.
    private(set) var page = 0
    /// The back is up, by hand; and the page it opened on, counted from the back.
    private(set) var isTurned = false
    private(set) var opensOn = 0
    /// A finger was on the cover: the page that shows stays for as long as a new one.
    private(set) var touches = 0
    var count: Int { back == nil ? 1 : 2 + inside.count }

    @ObservationIgnored private let finder: Finder?
    @ObservationIgnored private let load: (String) async -> UIImage?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var album: BackAlbum?
    @ObservationIgnored private var backURL: String?
    @ObservationIgnored private var work: Task<Void, Never>?
    /// How far a page turned by hand has put the song's own turns off.
    @ObservationIgnored private var ahead = 0
    @ObservationIgnored private var song: Int64?
    private static let setting = "cycleAlbumArt"
    static let frontHolds = 12.0, pageHolds = 7.0

    init(finder: Finder?, defaults: UserDefaults = .standard, load: @escaping (String) async -> UIImage? = { await RemoteCovers.shared.load($0, side: 1200) }) {
        (self.finder, self.defaults, self.load) = (finder, defaults, load)
        cycles = defaults.object(forKey: Self.setting) as? Bool ?? true
    }
    static func built(_ library: Library) -> AlbumPages {
        let send: Send = { request in
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw ServiceProblem.unreadable }
            return (data, http)
        }
        let backs = try? AlbumBacks(path: library.folder.appending(path: "library.db").path(percentEncoded: false), brain: MusicBrainz(send: send), send: send)
        return AlbumPages(finder: backs.map { backs in Finder(known: { await backs.known($0) }, find: { await backs.find($0, early: $1) }) })
    }
    /// Reads it again: see `StashApp.openAgain`.
    func read() { cycles = defaults.object(forKey: Self.setting) as? Bool ?? true }

    // MARK: Finding them

    /// [next]: the song after this one, whose album is looked for once this one's is known.
    func follow(_ track: Track?, isOnScreen: Bool, next: @escaping () -> Track?, isSaving: @escaping () -> Bool) {
        if track?.id != song { (song, ahead) = (track?.id, 0) }
        let now = track.flatMap(BackAlbum.init)
        if now?.key != album?.key {
            work?.cancel()
            (work, album, back, backURL, inside, page, isTurned, opensOn) = (nil, now, nil, nil, [], 0, false, 0)
        }
        guard let now, isOnScreen, let finder else {
            work?.cancel()
            return work = nil
        }
        guard work == nil else { return }
        work = Task { [weak self] in
            if let known = await finder.known(now) { await self?.show(known, of: now) }
            // A skip through the queue looks nothing up, and neither does mobile data under Data saver.
            try? await Task.sleep(for: .milliseconds(1800))
            guard !Task.isCancelled, !isSaving() else { return }
            func find() async -> AlbumBack? { await finder.find(now) { [weak self] in await self?.show($0, of: now) } }
            var found = await find()
            for _ in 0..<3 where found == nil && !Task.isCancelled {
                try? await Task.sleep(for: .seconds(AlbumBacks.pause + 1))
                if !Task.isCancelled { found = await find() }
            }
            if let found { await self?.show(found, of: now) }
            guard !Task.isCancelled, let other = next().flatMap(BackAlbum.init), other.key != now.key, let theirs = await finder.find(other, { _ in }), let url = theirs.back else { return }
            _ = await self?.load(url)
        }
    }

    private func show(_ found: AlbumBack, of album: BackAlbum) async {
        guard album.key == self.album?.key else { return }
        inside = found.inside
        guard let url = found.back, url != backURL else { return }
        // The archive's server answers now and then only when it is asked again.
        for attempt in 1...4 {
            let image = await load(url)
            guard album.key == self.album?.key, !Task.isCancelled else { return }
            if let image {
                (back, backURL) = (image, url)
                #if DEBUG
                if UserDefaults.standard.string(forKey: "ask") == "back" { isTurned = true }
                #endif
                return
            }
            try? await Task.sleep(for: .seconds(2 * attempt))
        }
    }

    /// Page [n]'s picture. The front is the player's own.
    func picture(_ n: Int) async -> UIImage? { n == 1 ? back : inside.indices.contains(n - 2) ? await load(inside[n - 2]) : nil }
    /// What VoiceOver says for it.
    func words(_ n: Int) -> String { n == 0 ? "Album art" : n == 1 ? "Back cover" : "Inside page \(n - 1) of \(inside.count)" }

    // MARK: Turning them

    /// A tap. From a page that shows by itself it turns over to the front, not to the same picture again.
    func turnOver() {
        guard back != nil else { return }
        // Full art's page isn't the square's, unless its own take turns too.
        let page = cycles ? page : 0
        if isTurned { (isTurned, self.page) = (false, 0) } else if page > 0 {
            var quick = Transaction()
            quick.disablesAnimations = true
            withTransaction(quick) { (opensOn, isTurned, self.page) = (page - 1, true, 0) }
            Task { isTurned = false }
        } else { (opensOn, isTurned) = (0, true) }
        touches += 1
    }
    func touch() { touches += 1 }

    /// The square cover's pages take turns until this is called off. One that can't be loaded is passed over.
    func turnByThemselves() async {
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(page == 0 ? Self.frontHolds : Self.pageHolds))
            if Task.isCancelled { return }
            let next = await after(page, 1)
            if !Task.isCancelled { page = next }
        }
    }
    private func after(_ page: Int, _ step: Int) async -> Int {
        var next = page
        for _ in 0..<count {
            next = (next + step + count) % count
            if next == 0 { return 0 }
            if await picture(next) != nil { return next }
        }
        return 0
    }

    /// Full art: the song has come to a stretch that shows page [wanted].
    func come(to wanted: Int) { page = (wanted + ahead) % count }
    /// Full art: a swipe turns the page, and the song's own go on from it.
    func turn(_ step: Int, from wanted: Int) {
        guard count > 1 else { return }
        page = (page + step + count) % count
        ahead = (page - wanted + count) % count
    }
}

/// The square cover, which turns over to the album's back, and with it in hand its pages are swiped through (Android's SwipeableArt and AlbumPackage).
struct TurningCover: View {
    let track: Track
    let side: CGFloat
    let hand: CoverInHand
    /// A listener of somebody else's session can turn it over, but not seek.
    let seeks: Bool
    /// Its pages take turns now.
    let isLive: Bool
    @Environment(AlbumPages.self) private var pages
    @Environment(\.palette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown: Int?

    private struct Run: Equatable { let isLive: Bool, count, touches: Int }

    var body: some View {
        let page = pages.cycles ? min(pages.page, pages.count - 1) : 0
        Turning(angle: pages.isTurned ? 180 : 0) {
            ZStack { if page == 0 { SongCover(track: track, side: side, corner: 12).transition(.opacity) } else { ScanPage(number: page, side: side).id(page).transition(.opacity) } }
                .animation(reduceMotion ? nil : .easeInOut(duration: 1.4), value: page)
                .frame(width: side, height: side)
                .overlay { sides }
        } back: { package }
            .animation(reduceMotion ? nil : .timingCurve(0.4, 0, 0.2, 1, duration: 0.45), value: pages.isTurned)
            .onChange(of: pages.isTurned) { _, now in if now { shown = pages.opensOn } }
            .task(id: Run(isLive: isLive && pages.cycles && !pages.isTurned, count: pages.count, touches: pages.touches)) { if isLive, pages.cycles, !pages.isTurned, pages.count > 1 { await pages.turnByThemselves() } }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(pages.words(pages.isTurned ? (shown ?? 0) + 1 : page))
            .accessibilityAddTraits(.isImage)
            .modifier(TurnsForVoiceOver(isFront: !pages.isTurned && page == 0))
    }

    private var sides: some View { CoverSides(hand: hand, seeks: seeks, turn: pages.back == nil ? nil : { pages.turnOver() }) }

    /// The back, and the inside beside it.
    private var package: some View {
        let count = pages.count - 1, now = shown ?? pages.opensOn
        return ScrollView(.horizontal) {
            LazyHStack(spacing: 24) { ForEach(0..<max(1, count), id: \.self) { n in ScanPage(number: n + 1, side: side).overlay { sides } } }.scrollTargetLayout()
        }
        .scrollTargetBehavior(.viewAligned).scrollPosition(id: $shown).scrollIndicators(.hidden).scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .frame(width: side, height: side)
        .overlay(alignment: .bottom) { if count > 1 { place(now, of: count).offset(y: 14) } }
    }

    /// Dots up to ten pages, and past that a line with the page's place on it.
    @ViewBuilder private func place(_ now: Int, of count: Int) -> some View {
        let ink = Color(palette.text)
        if count <= 10 { HStack(spacing: 7) { ForEach(0..<count, id: \.self) { n in Circle().fill(ink.opacity(n == now ? 0.9 : 0.3)).frame(width: 6, height: 6) } } } else {
            let thumb = max(8, 72 / CGFloat(count))
            Capsule().fill(ink.opacity(0.25)).frame(width: 72, height: 4).overlay(alignment: .leading) { Capsule().fill(ink.opacity(0.9)).frame(width: thumb).offset(x: (72 - thumb) * CGFloat(now) / CGFloat(count - 1)) }
        }
    }

    /// The cover on its way round: past the edge the other face shows, and its own half turn undoes the mirror.
    private struct Turning<Front: View, Back: View>: View, Animatable {
        var angle: Double
        @ViewBuilder let front: Front
        @ViewBuilder let back: Back
        nonisolated var animatableData: Double {
            get { angle }
            set { angle = newValue }
        }
        var body: some View {
            ZStack {
                front.opacity(angle < 90 ? 1 : 0).allowsHitTesting(angle < 90)
                if angle > 0 { back.rotation3DEffect(.degrees(180), axis: (x: 0, y: 1, z: 0)).opacity(angle >= 90 ? 1 : 0).allowsHitTesting(angle >= 90) }
            }
            .rotation3DEffect(.degrees(angle), axis: (x: 0, y: 1, z: 0), perspective: 0.4)
        }
    }
}

private struct TurnsForVoiceOver: ViewModifier {
    let isFront: Bool
    @Environment(AlbumPages.self) private var pages
    func body(content: Content) -> some View { if pages.back == nil { content } else { content.accessibilityAction(named: isFront ? "Show back cover" : "Show front cover") { pages.turnOver() } } }
}

/// A scan, whole: a CD's back isn't square. Two fingers hold it closer.
struct ScanPage: View {
    let number: Int
    let side: CGFloat
    @Environment(AlbumPages.self) private var pages
    @Environment(\.palette) private var palette
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            if let image = number == 1 ? pages.back : image { Image(uiImage: image).resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius: 8)) } else {
                RoundedRectangle(cornerRadius: 12).fill(Color(palette.elevated))
            }
        }
        .frame(width: side, height: side)
        .task(id: number) { image = await pages.picture(number) }
    }
}

/// Holds a cover or a page as close as two fingers want it, and lets it back.
struct HeldCloser: ViewModifier {
    @GestureState private var held = Held()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private struct Held: Equatable { var scale = 1.0, anchor = UnitPoint.center }

    func body(content: Content) -> some View {
        content.scaleEffect(held.scale, anchor: held.anchor)
            .animation(reduceMotion ? nil : .spring(duration: 0.3), value: held.scale == 1)
            .simultaneousGesture(MagnifyGesture().updating($held) { now, held, _ in held = Held(scale: min(4, max(1, now.magnification)), anchor: now.startAnchor) })
            .zIndex(held.scale == 1 ? 0 : 1)
    }
}

/// Full art: tells the pages which one the song has come to. A view of its own, so that only it is drawn again as the song goes on.
struct PagesPace: View {
    @Environment(Player.self) private var player
    @Environment(AlbumPages.self) private var pages

    private struct Place: Equatable { let song: UUID?, stretch, count: Int, cycles: Bool }

    static func turns(_ player: Player, _ pages: AlbumPages) -> FullArt.Turns { FullArt.Turns(length: player.duration, pages: pages.count, cycles: pages.cycles) }
    static func wanted(_ player: Player, _ pages: AlbumPages) -> Int {
        let turns = turns(player, pages)
        return turns.page(turns.stretch(at: player.position))
    }

    var body: some View {
        let turns = Self.turns(player, pages), stretch = turns.stretch(at: player.position)
        Color.clear.allowsHitTesting(false)
            .onChange(of: Place(song: player.queue.current?.id, stretch: stretch, count: pages.count, cycles: pages.cycles)) { was, now in
                // It opened on the page that the square cover showed.
                if was.song != now.song || was.stretch != now.stretch { pages.come(to: turns.page(now.stretch)) }
            }
    }
}
