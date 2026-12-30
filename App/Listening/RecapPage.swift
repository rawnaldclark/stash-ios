import StashKit
import SwiftUI

/// A recap, told card by card over the whole screen (Android's RecapScreen): a tap goes on, one on the left goes back, a finger that stays holds it, and a pull down
/// closes it. It is dark whatever the theme.
struct RecapPage: View {
    let period: RecapPeriod
    var source = RecapSource.stash
    @Environment(Listening.self) private var listening
    @Environment(Library.self) private var library
    @Environment(Streams.self) private var streams
    @Environment(Player.self) private var player
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var speaks
    @State private var teller: RecapTeller?
    /// How often Last.fm was asked again.
    @State private var tries = 0

    static let ground = Color(ARGB(0xFF07_070D))

    var body: some View {
        ZStack {
            if let teller, let story = teller.story {
                RecapStoryView(teller: teller, story: story) {
                    teller.end()
                    dismiss()
                }
            } else {
                Self.ground.ignoresSafeArea()
                if let teller, let step = teller.step {
                    quiet(teller.title) {
                        HStack(spacing: 12) {
                            ProgressView().tint(RecapInk.third)
                            Text(step.words).recapFont(.body).foregroundStyle(RecapInk.second)
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityAddTraits(.updatesFrequently)
                    }
                } else if let teller, let trouble = teller.trouble {
                    quiet(teller.title) {
                        Text(trouble.words).recapFont(.body).foregroundStyle(RecapInk.second)
                        if trouble.canRetry { RecapPill("Try again") { tries += 1 }.padding(.top, 10) }
                    }
                } else if let teller, teller.isRead {
                    quiet(teller.title) {
                        Text("Not enough listening here for a recap yet. Recaps show up once a month has \(Recaps.least) listens.").recapFont(.body).foregroundStyle(RecapInk.second)
                    }
                } else { ProgressView().tint(RecapInk.third) }
            }
        }
        .overlay(alignment: .bottom) { if let message = library.message { Notice(message: message) { library.message = nil }.padding(.bottom, 76) } }
        .environment(\.ground, .dark)
        .environment(\.colorScheme, .dark)
        .environment(\.recapMoves, moves)
        .foregroundStyle(RecapInk.first)
        .presentationBackground(.clear)
        // Before it was read, or with too few plays then: again with each play that comes. Last.fm is asked again only when the listener says so.
        .task(id: source == .stash ? listening.changes : tries) {
            let teller = opened()
            #if DEBUG
            // `-card 7`: a screenshot of that one, which stays.
            if let card = UserDefaults.standard.object(forKey: "card") {
                teller.goesOnItself = false
                await teller.read()
                teller.go(to: Int("\(card)") ?? 0)
                if UserDefaults.standard.bool(forKey: "answered") { teller.answer(.picked(1)) }
                return
            }
            #endif
            await teller.read()
        }
        .task { await opened().run() }
        .onChange(of: moves) { _, now in teller?.goesOnItself = now }
        // Something else has begun to play in Stash, from the lock screen say.
        .onChange(of: player.isPlaying) { _, now in if now { teller?.music.silence() } }
        .onDisappear { teller?.end() }
    }

    private func opened() -> RecapTeller {
        if let teller { return teller }
        let new = RecapTeller(period, from: source, listening, streams, player)
        new.goesOnItself = moves
        teller = new
        return new
    }

    /// With VoiceOver, or with less motion asked for, nothing moves and no card goes away by itself, as on Android.
    private var moves: Bool { !speaks && !reduceMotion }

    /// What there is to say in place of a story.
    private func quiet(_ title: String, @ViewBuilder _ words: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack { Spacer(); IconButton("xmark", "Close", size: 18) { dismiss() } }
            Spacer()
            Text(title).recapFont(.statement)
            words()
            Spacer()
            Spacer()
        }
        .padding(.horizontal, 28)
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
    }
}

/// The story itself: its bars, its cards, and what can be done with each.
private struct RecapStoryView: View {
    let teller: RecapTeller
    let story: RecapStory
    let close: () -> Void
    @Environment(SyncModel.self) private var sync
    @Environment(Streams.self) private var streams
    @Environment(Player.self) private var player
    @Environment(Library.self) private var library
    @Environment(\.scenePhase) private var scene
    @Environment(\.recapMoves) private var moves
    @State private var pull: CGFloat = 0
    @State private var touch = Touch()
    @GestureState private var isTouched = false
    @State private var picture: Picture?
    @State private var isDrawing = false

    private struct Picture: Identifiable { let file: URL; var id: URL { file } }
    /// What the finger is doing. A pull and a hold both stop the story.
    private struct Touch { var isDown = false, isHeld = false, isPulling = false, hold: Task<Void, Never>? }

    var body: some View {
        let card = min(teller.card, story.pages.count - 1), page = story.pages[card], look = teller.look(of: page)
        GeometryReader { room in
            let small = 1 - min(0.2, pull / max(1, room.size.height)) * 0.3
            ZStack {
                RecapGround(look: look).ignoresSafeArea().animation(.easeInOut(duration: 0.9), value: look)
                VStack(spacing: 0) {
                    RecapBars(teller: teller, count: story.pages.count)
                    top
                    ZStack {
                        RecapCardView(page: page, story: story, look: look, songs: teller.songs, answer: teller.answer) { teller.answer(.picked($0)) }
                            .padding(.horizontal, 28)
                            .id(card)
                            .transition(.opacity)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .animation(moves ? .easeInOut(duration: 0.3) : nil, value: card)
                    .contentShape(Rectangle())
                    .gesture(touching(room.size.width))
                    actions(page.card)
                }
            }
            .scaleEffect(small)
            .offset(y: pull)
        }
        // The cards are set like a poster: words much larger than this wouldn't fit on them.
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .sensoryFeedback(trigger: teller.answer) { _, now in
            guard case .picked(let choice)? = now, case .quiz(_, let right) = page.card else { return nil }
            return choice == right ? .success : .error
        }
        .onChange(of: isTouched) { _, now in if !now { letGo() } }
        .onChange(of: scene != .active || picture != nil || isDrawing || touch.isHeld, initial: true) { _, now in teller.isHeld = now }
        .sheet(item: $picture) { picture in SystemShare(items: [picture.file]) { self.picture = nil }.ignoresSafeArea().presentationDetents([.medium, .large]) }
    }

    private var top: some View {
        HStack(spacing: 0) {
            Text(story.title).recapFont(.small, size: 14).foregroundStyle(RecapInk.second).lineLimit(1)
            Spacer(minLength: 8)
            IconButton(teller.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill", teller.isMuted ? "Turn story music on" : "Mute story music", size: 17) { teller.isMuted.toggle() }
            IconButton("xmark", "Close", size: 18, action: close)
        }
        .padding(.leading, 24)
        .padding(.trailing, 8)
    }

    // MARK: The finger

    private func touching(_ width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .updating($isTouched) { _, state, _ in state = true }
            .onChanged { drag in
                let (x, y) = (drag.translation.width, drag.translation.height)
                if !touch.isDown {
                    touch.isDown = true
                    touch.hold = Task {
                        try? await Task.sleep(for: .milliseconds(220))
                        if !Task.isCancelled { touch.isHeld = true }
                    }
                }
                if !touch.isPulling, y > 10, y > abs(x) { (touch.isPulling, touch.isHeld) = (true, true) }
                if !touch.isPulling, !touch.isHeld, abs(x) > 10 || abs(y) > 10 { touch.hold?.cancel() }
                if touch.isPulling { pull = max(0, y) }
            }
            .onEnded { drag in
                let isTap = !touch.isPulling && !touch.isHeld && abs(drag.translation.width) < 10 && abs(drag.translation.height) < 10, isClosed = touch.isPulling && drag.translation.height > 140
                if isClosed {
                    // It leaves from where it was pulled to.
                    touch = Touch()
                    return close()
                }
                letGo()
                if isTap { teller.go(to: teller.card + (drag.startLocation.x < width / 3 ? -1 : 1)) }
            }
    }

    /// Also when iOS took the touch away, which ends no gesture.
    private func letGo() {
        guard touch.isDown else { return }
        touch.hold?.cancel()
        touch = Touch()
        if pull > 0 { withAnimation(.spring(duration: 0.3, bounce: 0)) { pull = 0 } }
    }

    // MARK: Under the card

    @ViewBuilder private func actions(_ card: RecapCard) -> some View {
        Group {
            switch card {
            case .quiz where teller.answer == nil: RecapPill("Skip") { teller.answer(.skipped) }
            case .summary where story.source.hasEnd:
                VStack(spacing: 10) {
                    Button { if teller.playTop(isOnline: streams.isOnline, on: player) { close() } } label: {
                        Label("Play your top songs", systemImage: "play.fill").recapFont(.name, size: 16).foregroundStyle(RecapPage.ground)
                            .frame(maxWidth: .infinity).frame(height: 48).background(RecapInk.first, in: Capsule())
                    }
                    .buttonStyle(Pressed())
                    HStack(spacing: 10) {
                        RecapPill(teller.isSaved ? "Saved" : "Save as playlist", teller.isSaved ? "checkmark" : "text.badge.plus", isWide: true) { Task { await teller.save(to: sync) } }
                        RecapPill("Share", "square.and.arrow.up", isWide: true, action: share)
                    }
                }
            default: RecapPill("Share", "square.and.arrow.up", action: share)
            }
        }
        .padding(.horizontal, 24)
        .frame(height: height(card))
    }
    private func height(_ card: RecapCard) -> CGFloat { if case .summary = card, story.source.hasEnd { return 132 } else { return 76 } }

    private func share() {
        guard !isDrawing, picture == nil else { return }
        isDrawing = true
        let card = teller.card
        Task {
            let file = await RecapPicture.file(of: card, in: story, teller)
            isDrawing = false
            if let file { picture = Picture(file: file) } else { library.message = "Couldn't make the image. Try again." }
        }
    }
}

/// One bar for each card: those that were on are full, and the one that is on fills up.
private struct RecapBars: View {
    let teller: RecapTeller
    let count: Int

    var body: some View {
        let card = teller.card, past = teller.past
        HStack(spacing: 4) {
            ForEach(0..<count, id: \.self) { n in
                Capsule().fill(.white.opacity(0.24)).overlay(alignment: .leading) {
                    GeometryReader { room in Capsule().fill(.white).frame(width: room.size.width * (n < card ? 1 : n == card ? past : 0)) }
                }
            }
        }
        .frame(height: 3)
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 6)
        .environment(\.layoutDirection, .leftToRight)
        // With VoiceOver a swipe up or down goes from card to card.
        .accessibilityElement()
        .accessibilityLabel("Card")
        .accessibilityValue("\(card + 1) of \(count)")
        .accessibilityAdjustableAction { way in
            switch way {
            case .increment: teller.go(to: card + 1)
            case .decrement: teller.go(to: card - 1)
            @unknown default: break
            }
        }
    }
}

/// A button of glass.
private struct RecapPill: View {
    let name: String
    let icon: String?
    let isWide: Bool
    let action: () -> Void

    init(_ name: String, _ icon: String? = nil, isWide: Bool = false, action: @escaping () -> Void) { (self.name, self.icon, self.isWide, self.action) = (name, icon, isWide, action) }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if let icon { Image(systemName: icon).font(.system(size: 15, weight: .medium)) }
                Text(name).recapFont(.name, size: 14).lineLimit(1).minimumScaleFactor(0.8)
            }
            .padding(.horizontal, 16)
            .frame(maxWidth: isWide ? .infinity : nil)
            .frame(height: 44)
            .background(RecapInk.glass, in: Capsule())
            .overlay { Capsule().strokeBorder(RecapInk.glassEdge) }
            .contentShape(Capsule())
        }
        .buttonStyle(Pressed())
    }
}

/// A card as a picture to share, 1080 by 1920, with room for what other apps put over a story (Android's ShareCard).
struct RecapPicture: View {
    let page: RecapStory.Page
    let story: RecapStory
    let look: AlbumRoles
    let answer: RecapPlace.Answer?
    let songs: [Int64: Track]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            RecapCardView(page: page, story: story, look: look, songs: songs, answer: answer) { _ in }.frame(maxHeight: .infinity)
            Text(story.source.footer(story.period)).recapFont(.small, size: 14).foregroundStyle(RecapInk.second)
        }
        .padding(.horizontal, 26)
        .padding(.top, 100)
        .padding(.bottom, 136)
        .frame(width: 432, height: 768, alignment: .leading)
        .background { RecapGround(look: look) }
        .foregroundStyle(RecapInk.first)
    }

    /// Nil when it couldn't be drawn.
    @MainActor static func file(of card: Int, in story: RecapStory, _ teller: RecapTeller) async -> URL? {
        guard story.pages.indices.contains(card) else { return nil }
        let page = story.pages[card]
        // A picture is drawn at once: its covers have to be there.
        var covers: [String: UIImage] = [:]
        for track in ([page.tint].compactMap { $0 } + page.card.shown).compactMap({ teller.track($0) }) { if let art = track.art, covers[art] == nil, let image = await track.picture(side: 640) { covers[art] = image } }
        let view = RecapPicture(page: page, story: story, look: teller.look(of: page), answer: teller.answer, songs: teller.songs)
            .environment(\.recapCovers, covers)
            .environment(\.recapMoves, false)
            .environment(\.ground, .dark)
            .environment(\.colorScheme, .dark)
            .environment(\.dynamicTypeSize, .large)
        let drawing = ImageRenderer(content: view)
        drawing.scale = 2.5
        drawing.isOpaque = true
        guard let data = drawing.uiImage?.pngData() else { return nil }
        let name = "\(story.source.file) \(story.title) \(page.card.name).png".replacingOccurrences(of: "/", with: " "), file = URL.temporaryDirectory.appending(path: name)
        return (try? data.write(to: file, options: .atomic)) == nil ? nil : file
    }
}

/// The colours of the card's cover, in two lights on nearly black (Android's drawStoryBackground).
struct RecapGround: View {
    let look: AlbumRoles

    var body: some View {
        GeometryReader { room in
            let height = room.size.height, glow = Color(look.vib), deep = Color(look.dom)
            ZStack {
                RecapPage.ground
                RadialGradient(colors: [glow.opacity(0.62), glow.opacity(0.18), glow.opacity(0)], center: UnitPoint(x: 0.15, y: 0.02), startRadius: 0, endRadius: height * 0.62)
                RadialGradient(colors: [deep.opacity(0.5), deep.opacity(0)], center: UnitPoint(x: 0.95, y: 0.98), startRadius: 0, endRadius: height * 0.55)
                // So that light words hold on the brightest covers.
                LinearGradient(colors: [.black.opacity(0.10), .black.opacity(0.32)], startPoint: .top, endPoint: .bottom)
            }
        }
    }
}
