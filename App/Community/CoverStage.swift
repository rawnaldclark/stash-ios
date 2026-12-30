import StashKit
import SwiftUI

/// A cover as the ground of a page, with words standing on it (Android's CoverStage): it fades into the page under them, and the next one comes up over it.
struct CoverStage: View {
    let url: String?
    let height: CGFloat
    /// Where the words start.
    let text: CGFloat
    let top: CoverFade.Top
    /// For what has no cover.
    let fallback: Color
    /// One from this phone's own library in place of an address.
    var track: Track?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var scale
    @State private var shown: [Shown] = []

    private struct Shown: Identifiable { let id: Int, image: UIImage? }
    static let dissolve = 1.8

    /// As wide as the page and a little taller, but never past this.
    static func height(_ width: CGFloat, _ top: CoverFade.Top) -> CGFloat { top == .header ? min(width * 1.1, 440) : min(width * 1.14, 480) }

    var body: some View {
        let stops = CoverFade.stops(height: height, text: text, top: top).map { Gradient.Stop(color: .black.opacity($0.shown), location: $0.place) }
        ZStack {
            ForEach(shown) { one in
                Color.clear.overlay {
                    if let image = one.image { Image(uiImage: image).resizable().scaledToFill() } else {
                        LinearGradient(colors: [fallback.opacity(0.75), fallback.opacity(0.25)], startPoint: .top, endPoint: .bottom)
                    }
                }
                .clipped()
                .transition(.opacity)
            }
        }
        .frame(height: height)
        .frame(maxWidth: .infinity)
        .mask { LinearGradient(stops: stops, startPoint: .top, endPoint: .bottom) }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: url ?? track?.art) {
            let side = Int(height * scale)
            var image: UIImage?
            if let track { image = await track.picture(side: side) } else if let url { image = await RemoteCovers.shared.load(url, side: side) }
            if Task.isCancelled { return }
            let next = Shown(id: (shown.last?.id ?? 0) + 1, image: image)
            if shown.isEmpty || reduceMotion { return shown = [next] }
            // The old one stays whole under the new until that is up: two half ones would let the page through.
            withAnimation(.easeInOut(duration: Self.dissolve)) { shown.append(next) }
            try? await Task.sleep(for: .seconds(Self.dissolve + 0.1))
            if !Task.isCancelled { shown = shown.suffix(1) }
        }
    }
}

/// The colours of a cover, for the buttons that stand on it. Until they are known, the ones before.
struct CoverLook<Content: View>: View {
    let url: String?
    var track: Track?
    @ViewBuilder let content: (AlbumRoles) -> Content
    @Environment(\.ground) private var ground
    @State private var colours: CoverPalette?

    var body: some View {
        content(colours?.roles(on: ground) ?? .idle(on: ground))
            .animation(.easeInOut(duration: 0.9), value: colours)
            .task(id: url ?? track?.art) {
                var found: CoverPalette?
                if let track { found = await track.colours() } else if let url { found = await RemoteCovers.shared.load(url, side: 64).flatMap { Covers.palette(of: $0) } }
                if !Task.isCancelled { colours = found }
            }
    }
}

/// A sentence on a cover, its names bright. With [lightsUp] its words come up one after the other, as lyrics do.
struct LitSentence: View {
    let pieces: [CommunityPost.Piece]
    var lightsUp = false
    var size: CGFloat = 29
    var lines: Int? = 3
    @Environment(\.palette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var began = Date()
    @State private var isDone = false

    var body: some View {
        let words = LitWords.words(pieces), length = LitWords.length(words.count), isStill = !lightsUp || reduceMotion || isDone
        TimelineView(.animation(minimumInterval: 1 / 30, paused: isStill)) { moment in
            text(words, at: isStill ? length : moment.date.timeIntervalSince(began))
                .font(.custom("SpaceGrotesk-Bold", size: size, relativeTo: .title))
                .tracking(-size * 0.025)
                .lineLimit(lines)
                .multilineTextAlignment(.leading)
                .onCover()
        }
        .accessibilityElement()
        .accessibilityLabel(Text(verbatim: pieces.map(\.text).joined()))
        .task {
            try? await Task.sleep(for: .seconds(length))
            isDone = true
        }
    }

    private func text(_ words: [CommunityPost.Piece], at seconds: Double) -> Text {
        words.enumerated().reduce(Text(verbatim: "")) { all, word in
            let light = LitWords.light(word.offset, at: seconds) * (word.element.isName ? 1 : 0.8)
            return all + Text(verbatim: word.element.text).foregroundColor(Color(palette.text).opacity(light))
        }
    }
}

private struct OnCover: ViewModifier {
    @Environment(\.palette) private var palette
    func body(content: Content) -> some View { content.shadow(color: Color(palette.background).opacity(0.55), radius: 5) }
}

extension View {
    /// Words that stand on a cover, with a soft pool of the page's own colour behind them.
    func onCover() -> some View { modifier(OnCover()) }
}

/// A round button on a cover: a disc in the page's own colour, so that it can be seen on any.
struct StageButton: View {
    let icon: String, label: LocalizedStringKey
    let action: () -> Void
    @Environment(\.palette) private var palette

    var body: some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 17, weight: .medium)).foregroundStyle(Color(palette.text)).frame(width: 40, height: 40)
                .background(Color(palette.background).opacity(0.6), in: Circle()).frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(Pressed())
        .accessibilityLabel(label)
    }
}
