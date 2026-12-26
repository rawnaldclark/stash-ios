import StashKit
import SwiftUI

/// Android's LyricsPane: the words in the album's light. The line that is being sung stands near the top, and the rest waits dimmed and out of focus.
struct LyricsPane: View {
    @Environment(LyricsModel.self) private var lyrics
    @Environment(Player.self) private var player
    @Environment(\.palette) private var palette
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        GeometryReader { g in
            let look = LyricLook(room: g.size, ink: Color(palette.text), isLight: scheme == .light)
            ZStack(alignment: .topLeading) {
                switch lyrics.state {
                case .looking: message("Looking for lyrics", look, isQuiet: true)
                case .failed: message("Couldn't load lyrics", look, canRetry: true)
                // Nobody had them when they were last asked, and somebody can have them by now.
                case .found(.none): message("No lyrics for this song", look, canRetry: true)
                case .found(.instrumental): message("♪ Instrumental", look)
                case .found(.plain(let lines)): PlainLyrics(lines: lines, look: look)
                case .found(.words(let rows)): TimedLyrics(rows: rows, isByWord: true, look: look)
                case .found(.lines(let rows)): TimedLyrics(rows: rows, isByWord: false, look: look)
                }
            }
            .frame(width: g.size.width, height: g.size.height, alignment: .topLeading)
            .id(player.current?.id)
            .transition(.opacity)
        }
        .mask {
            VStack(spacing: 0) {
                LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: LyricLook.fadeTop)
                Color.black
                LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: LyricLook.fadeBottom)
            }
        }
        .animation(.easeInOut(duration: 0.25), value: lyrics.state)
        // The phone doesn't lock itself while someone reads along.
        .onChange(of: player.isPlaying, initial: true) { _, isPlaying in UIApplication.shared.isIdleTimerDisabled = isPlaying }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
    }

    private func message(_ text: String, _ look: LyricLook, isQuiet: Bool = false, canRetry: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(text).font(.custom("SpaceGrotesk-Medium", size: 18, relativeTo: .title3)).foregroundStyle(look.ink.opacity(isQuiet ? 0.5 : 0.72))
            if canRetry { TryAgain { lyrics.tryAgain() } }
        }
        .padding(.horizontal, LyricLook.side)
        .padding(.top, look.anchor)
    }
}

private struct TryAgain: View {
    let action: () -> Void
    @Environment(\.album) private var album
    var body: some View {
        Button("Try again", action: action).font(.custom("Inter-SemiBold", size: 14, relativeTo: .body)).foregroundStyle(album.ink).frame(minHeight: 44).buttonStyle(Pressed())
    }
}

/// Sizes and inks, from the room there is.
struct LyricLook: Equatable {
    static let side: CGFloat = 24, fadeTop: CGFloat = 24, fadeBottom: CGFloat = 120
    /// About fourteen letters' widths make a line.
    let size: CGFloat
    /// Where the live line's top stands.
    let anchor: CGFloat
    /// What is left below it, so that the last line can come up there too.
    let below: CGFloat
    let ink, bright, dim: Color

    init(room: CGSize, ink: Color, isLight: Bool) {
        size = max(12, min(34, (room.width - 2 * Self.side) / 14))
        anchor = max(1.2 * size, 0.16 * room.height)
        below = max(0, room.height - anchor)
        self.ink = ink
        bright = isLight ? ink : ink.opacity(0.85)
        dim = ink.opacity(isLight ? 0.38 : 0.35)
    }

    /// Lines out of focus: a little two lines away from the live one, more beyond.
    func blur(_ distance: Int) -> CGFloat { distance <= 1 ? 0 : (distance == 2 ? 0.04 : 0.09) * size }
}

// MARK: Words without times

private struct PlainLyrics: View {
    let lines: [String]
    let look: LyricLook

    var body: some View {
        ScrollView(showsIndicators: false) {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    Text(verbatim: line.isEmpty ? " " : line)
                        .font(.custom("SpaceGrotesk-Medium", size: 18, relativeTo: .title3))
                        .foregroundStyle(look.bright)
                        .padding(.vertical, 4)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.horizontal, LyricLook.side)
            .padding(.top, LyricLook.fadeTop + 8)
            .padding(.bottom, LyricLook.fadeBottom)
        }
    }
}

// MARK: Words that follow the song

/// Where the song is among the rows.
private struct Place: Equatable {
    /// The row that stands at the anchor.
    var current = 0
    /// The rows that are lit, and those with voices sounding in them. Two singers can be at it at once.
    var live: Set<Int> = [], sounding: Set<Int> = []
    /// The last row that has begun.
    var begun = -1

    init() {}
    init(_ rows: [LyricsRow], at ms: Int, isByWord: Bool) {
        current = LyricsRow.current(in: rows, at: ms)
        begun = isByWord ? rows.lastIndex { $0.from <= ms } ?? -1 : current
        live = isByWord ? Set(rows.filter { $0.isLive(at: ms) }.map(\.id)) : [current]
        if isByWord { sounding = Set(rows.filter { $0.isSounding(at: ms) }.map(\.id)) }
    }
}

private struct TimedLyrics: View {
    let rows: [LyricsRow]
    let isByWord: Bool
    let look: LyricLook
    @Environment(Player.self) private var player
    @Environment(LyricsModel.self) private var lyrics
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Nil until the song's place is known.
    @State private var place: Place?
    /// A finger is on the list, and when the last one left it.
    @State private var isHeld = false
    @State private var leftAt = Date.distantPast
    @State private var isPlaced = false

    private struct Follow: Equatable { let row: Int?, isHeld: Bool, leftAt: Date }
    /// How long the list stays where the listener has moved it.
    private static let grace = 5.0

    var body: some View {
        // As it is now: what a task reads later can have moved on, and the next one is on its way for that.
        let shown = place ?? Place(), now = Follow(row: place?.current, isHeld: isHeld, leftAt: leftAt)
        ScrollViewReader { list in
            ScrollView(showsIndicators: false) {
                VStack(spacing: 0) {
                    ForEach(rows) { row in
                        LyricRow(row: row, isByWord: isByWord, look: look, phase: shown.live.contains(row.id) ? .live : row.id <= shown.begun ? .sung : .coming,
                                 isSounding: shown.sounding.contains(row.id), blur: look.blur(abs(row.id - shown.current))) { player.seek(to: lyrics.seek(to: row.from)) }
                            .id(row.id)
                    }
                    Color.clear.frame(height: look.below)
                }
                .background { Fingers { isHeld = $0; if !$0 { leftAt = .now } } }
            }
            .safeAreaPadding(.top, look.anchor)
            .background { TimelineView(.animation(minimumInterval: 1 / 30, paused: !player.isPlaying)) { Tick(date: $0.date, rows: rows, isByWord: isByWord, place: $place) } }
            .task(id: now) {
                guard let row = now.row, !now.isHeld else { return }
                // Opened in the middle of a song, it starts at the live line.
                if !isPlaced {
                    isPlaced = true
                    return list.scrollTo(row, anchor: .top)
                }
                let wait = Self.grace - Date().timeIntervalSince(now.leftAt)
                if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
                if Task.isCancelled { return }
                withAnimation(reduceMotion ? nil : .timingCurve(0.4, 0, 0.2, 1, duration: 0.4)) { list.scrollTo(row, anchor: .top) }
            }
        }
    }
}

/// Looks where the song is, and says so only when that has changed: the rows are drawn anew for nothing less.
private struct Tick: View {
    let date: Date
    let rows: [LyricsRow]
    let isByWord: Bool
    @Binding var place: Place?
    @Environment(Player.self) private var player
    @Environment(LyricsModel.self) private var lyrics

    var body: some View {
        // `position` too: it is what changes when a paused song is moved.
        let now = Place(rows, at: lyrics.clock(player.isPlaying ? player.heard : player.position), isByWord: isByWord)
        Color.clear.onChange(of: now, initial: true) { place = now }
    }
}

/// Knows when a finger moves the list it lies in, which SwiftUI tells only from iOS 18 on.
private struct Fingers: UIViewRepresentable {
    let changed: (Bool) -> Void

    final class Finder: UIView {
        var changed: (Bool) -> Void = { _ in }
        private var isFound = false

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil, !isFound else { return }
            var above = superview
            while let view = above, !isFound {
                if let list = view as? UIScrollView {
                    list.panGestureRecognizer.addTarget(self, action: #selector(moved))
                    isFound = true
                }
                above = view.superview
            }
        }

        @objc private func moved(_ finger: UIPanGestureRecognizer) {
            switch finger.state {
            case .began: changed(true)
            case .ended, .cancelled, .failed: changed(false)
            default: break
            }
        }
    }

    func makeUIView(context: Context) -> Finder { Finder() }
    func updateUIView(_ view: Finder, context: Context) { view.changed = changed }
}

private struct LyricRow: View {
    enum Phase { case coming, live, sung }
    let row: LyricsRow
    let isByWord: Bool
    let look: LyricLook
    let phase: Phase
    let isSounding: Bool
    let blur: CGFloat
    let play: () -> Void

    var body: some View {
        content
            .frame(maxWidth: .infinity, alignment: row.isOpposite ? .trailing : .leading)
            .padding(.horizontal, LyricLook.side)
            .opacity(phase == .live ? 1 : phase == .sung ? 0.497 : 0.51)
            .animation(.easeInOut(duration: 0.3), value: phase)
            .blur(radius: phase == .live ? 0 : blur)
            .animation(.easeInOut(duration: 0.15), value: blur)
            .environment(\.layoutDirection, row.isRightToLeft ? .rightToLeft : .leftToRight)
            .contentShape(Rectangle())
            .onTapGesture(perform: play)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(row.isRest ? "Instrumental break" : row.text)
            .accessibilityHint("Play from this line")
            .accessibilityAddTraits(phase == .live ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction(.default, play)
    }

    @ViewBuilder private var content: some View {
        switch row.content {
        case .line(let text):
            Text(verbatim: text).font(.custom("SpaceGrotesk-Bold", fixedSize: look.size))
                .foregroundStyle(phase == .coming ? look.dim : look.bright).padding(.vertical, look.size * 0.2)
        case .words(let line): SungLine(row: row, line: line, look: look, isSounding: isSounding, isSung: phase == .sung)
        case .rest:
            if isByWord { RestDots(row: row, look: look, isLive: phase == .live) } else {
                RestNotes(row: row, size: look.size * 0.8, isLive: phase == .live).foregroundStyle(phase == .coming ? look.dim : look.bright).padding(.vertical, look.size * 0.2)
            }
        }
    }
}

// MARK: Word by word

/// A line whose words light up as they are sung, with the voices behind it below, smaller.
private struct SungLine: View {
    let row: LyricsRow
    let line: Lyrics.Line
    let look: LyricLook
    let isSounding, isSung: Bool
    @Environment(Player.self) private var player
    @Environment(LyricsModel.self) private var lyrics

    var body: some View {
        // Only the lines that are being sung are drawn over and over.
        TimelineView(.animation(paused: !isSounding || !player.isPlaying)) { context in
            Voices(row: row, line: line, look: look, date: context.date, ms: isSounding ? nil : isSung ? Int.max : 0)
        }
        .padding(.vertical, look.size * 0.2)
    }

    private struct Voices: View {
        let row: LyricsRow
        let line: Lyrics.Line
        let look: LyricLook
        let date: Date
        /// Before or after the line; nil while it is sung.
        let ms: Int?
        @Environment(Player.self) private var player
        @Environment(LyricsModel.self) private var lyrics

        var body: some View {
            let at = ms ?? lyrics.clock(player.isPlaying ? player.heard : player.position)
            VStack(alignment: row.isOpposite ? .trailing : .leading, spacing: 4) {
                if row.isRightToLeft {
                    // Joined letters can't be taken apart, so these light up a word at a time.
                    LitText(words: row.lit(at: at), ink: look.bright).font(.custom("SpaceGrotesk-Bold", fixedSize: look.size))
                } else {
                    if !line.lead.syllables.isEmpty { VoiceLine(voice: line.lead, ms: at, size: look.size, font: "SpaceGrotesk-Bold", bright: look.bright, dim: look.dim, isTrailing: row.isOpposite) }
                    ForEach(Array(line.backing.enumerated()), id: \.offset) { _, voice in
                        VoiceLine(voice: voice, ms: at, size: look.size * 0.72, font: "SpaceGrotesk-Medium", bright: look.bright.opacity(0.82), dim: look.dim.opacity(0.8), isTrailing: row.isOpposite)
                    }
                }
            }
        }
    }
}

private struct VoiceLine: View {
    let voice: Lyrics.Voice
    let ms: Int
    let size: CGFloat
    let font: String
    let bright, dim: Color
    let isTrailing: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        WordFlow(gap: size * 0.28, isTrailing: isTrailing) {
            ForEach(Array(voice.words.enumerated()), id: \.offset) { _, word in
                HStack(spacing: 0) { ForEach(Array(word.syllables.enumerated()), id: \.offset) { _, syllable in sung(syllable) } }.layoutValue(key: Joined.self, value: word.isJoined)
            }
        }
    }

    @ViewBuilder private func sung(_ syllable: Lyrics.Syllable) -> some View {
        if reduceMotion { glyphs(syllable.text, .still(syllable, at: ms)) } else if WordLook.isHeld(syllable) {
            ForEach(Array(zip(syllable.text.map(String.init), WordLook.letters(syllable, at: ms)).enumerated()), id: \.offset) { _, letter in glyphs(letter.0, letter.1, glow: 12) }
        } else { glyphs(syllable.text, .of(syllable, at: ms), glow: 2) }
    }

    private func glyphs(_ text: String, _ look: WordLook, glow: Double = 0) -> some View {
        Text(verbatim: text).font(.custom(font, fixedSize: size)).fixedSize()
            .foregroundStyle(LinearGradient(colors: [bright, dim], startPoint: UnitPoint(x: look.light, y: 0.5), endPoint: UnitPoint(x: look.light + WordLook.edge, y: 0.5)))
            .shadow(color: bright.opacity(look.glow * 0.35), radius: CGFloat(look.glow > 0 ? 4 + glow * look.glow : 0))
            .scaleEffect(look.scale)
            .offset(y: look.drop * size)
    }
}

private struct Joined: LayoutValueKey { static let defaultValue = false }

/// Words after one another, on as many lines as they need. Between two that are joined there is no gap.
private struct WordFlow: Layout {
    let gap: CGFloat
    let isTrailing: Bool

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { place(subviews, in: proposal.width ?? .infinity).size }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, at) in zip(subviews, place(subviews, in: bounds.width).at) { view.place(at: CGPoint(x: bounds.minX + at.x, y: bounds.minY + at.y), proposal: .unspecified) }
    }

    private func place(_ views: Subviews, in width: CGFloat) -> (at: [CGPoint], size: CGSize) {
        var lines: [(first: Int, width: CGFloat, top: CGFloat)] = [], at: [CGPoint] = [], x: CGFloat = 0, bottom: CGFloat = 0
        for (n, view) in views.enumerated() {
            let size = view.sizeThatFits(.unspecified), before = n > 0 && !views[n - 1][Joined.self] ? gap : 0
            if lines.isEmpty || x + before + size.width > width + 0.5 { lines.append((n, size.width, bottom)); x = 0 } else { x += before }
            at.append(CGPoint(x: x, y: lines[lines.count - 1].top))
            x += size.width
            lines[lines.count - 1].width = x
            bottom = max(bottom, lines[lines.count - 1].top + size.height)
        }
        let widest = lines.map(\.width).max() ?? 0
        if isTrailing { for (n, line) in lines.enumerated() { for i in line.first..<(n + 1 < lines.count ? lines[n + 1].first : at.count) { at[i].x += widest - line.width } } }
        return (at, CGSize(width: widest, height: bottom))
    }
}

/// A line as one text whose words have their own brightness.
struct LitText: View {
    let words: [LyricsRow.Lit]
    let ink: Color
    var body: some View {
        words.enumerated().reduce(Text(verbatim: "")) { line, word in
            line + Text(verbatim: word.element.text + (word.element.isPart || word.offset == words.count - 1 ? "" : " ")).foregroundColor(ink.opacity(word.element.light))
        }
    }
}

// MARK: Music without words

/// Three notes that come up one after another, so a glance says how soon the singing is back.
struct RestNotes: View {
    let row: LyricsRow
    let size: CGFloat
    let isLive: Bool
    @Environment(Player.self) private var player
    @Environment(LyricsModel.self) private var lyrics
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !isLive || !player.isPlaying)) { context in
            let done = row.progress(at: lyrics.clock(player.isPlaying ? player.heard : player.position)) ?? 1
            let breath = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 2.4) / 2.4
            HStack(spacing: size * 0.56) {
                ForEach(0..<3, id: \.self) { n in
                    Text(verbatim: "♪").font(.custom("SpaceGrotesk-Bold", fixedSize: size)).opacity(light(n, done, breath))
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Instrumental break")
    }

    /// A note that has come up breathes slowly, each a step behind the one before.
    private func light(_ n: Int, _ done: Double, _ breath: Double) -> Double {
        if !isLive { return 1 }
        if done < Double(n) / 3 { return 0.35 }
        if reduceMotion { return 1 }
        let phase = 2 * Double.pi * (breath - Double(n) / 6)
        return 0.8 + 0.2 * sin(phase)
    }
}

/// Three dots that are only there while the rest lasts, and fill one by one.
private struct RestDots: View {
    let row: LyricsRow
    let look: LyricLook
    let isLive: Bool
    @Environment(Player.self) private var player
    @Environment(LyricsModel.self) private var lyrics
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let side = look.size * 0.42
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !isLive || !player.isPlaying)) { _ in
            let ms = lyrics.clock(player.isPlaying ? player.heard : player.position)
            HStack(spacing: look.size * 0.24) {
                ForEach(Array(WordLook.dots(from: row.from, to: row.to ?? row.from, at: isLive ? ms : row.from).enumerated()), id: \.offset) { _, light in
                    Circle().fill(look.ink.opacity(0.35 + 0.5 * light)).frame(width: side, height: side).scaleEffect(0.75 + 0.25 * light)
                }
            }
        }
        .padding(.vertical, 8 + look.size * 0.2)
        .scaleEffect(isLive ? 1 : 0.01, anchor: row.isOpposite ? .topTrailing : .topLeading)
        .frame(height: isLive ? nil : 0, alignment: .top)
        .clipped()
        .animation(reduceMotion ? nil : .spring(duration: 0.35, bounce: 0.25), value: isLive)
    }
}
