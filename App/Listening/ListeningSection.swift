import StashKit
import SwiftUI

/// Home's "Your listening" (Android's YourListeningSection): the albums, playlists and songs heard last, the last 7 days, a recap, and the doors to the top songs and to History.
/// There from the first play on.
struct ListeningSection: View {
    @Binding var place: Listening.Place?
    @Binding var recap: RecapPeriod?
    @Environment(Listening.self) private var listening
    @Environment(Player.self) private var player
    @Environment(Streams.self) private var streams
    @Environment(SyncModel.self) private var sync
    @Environment(Mixes.self) private var mixes
    @Environment(Search.self) private var search
    @Environment(\.palette) private var palette
    @Environment(\.openPlayer) private var openPlayer
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        if let glance = listening.glance {
            let cards = listening.cards(sync.shown + sync.albums.map(\.playlist), mixes, likes: sync.serviceLikes), playing = player.isPlaying ? Recent.playing(cards.map(\.recent), player.queue.current) : nil
            VStack(alignment: .leading, spacing: 0) {
                Button { place = .numbers(.month) } label: {
                    HStack(spacing: 4) {
                        Text("Your listening").stashFont(.titleSmall)
                        Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(Color(palette.textSecondary))
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 12)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Your listening")
                .accessibilityAddTraits([.isHeader, .isButton])
                if !cards.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(alignment: .top, spacing: 12) {
                            ForEach(cards) { card in
                                Button {
                                    // What plays already would only begin again.
                                    if card.id == playing { return openPlayer() }
                                    Task { await listening.play(card, among: cards, sync, mixes, search.catalog, isOnline: streams.isOnline, on: player) }
                                } label: { RecentCard(card: card, isPlaying: card.id == playing) }
                                    .buttonStyle(Pressed())
                            }
                        }
                        .padding(.horizontal, 20)
                    }
                    .padding(.bottom, 14)
                }
                VStack(spacing: 12) {
                    Button { place = .numbers(.week) } label: { WeekCard(glance: glance) }.buttonStyle(Pressed())
                    if let offer = glance.recap { RecapDoor(offer: offer, cover: listening.recapCover) { recap = offer.period } }
                    doors(glance)
                }
                .padding(.horizontal, 20)
            }
            .padding(.top, 16)
        }
    }

    private func doors(_ glance: ListeningReader.Glance) -> some View {
        let top = Door(name: "Top songs", span: "30 days", title: glance.top?.title ?? "Nothing in 30 days", lines: 2, cover: listening.top) { place = .top(.songs, .month) }
        let line = listening.isPaused ? "Paused" : glance.today > 0 ? "\(HeardWords.count(glance.today, "play")) today" : "Last played \(HeardWords.ago(glance.latest))"
        let history = Door(name: "History", span: nil, title: line, lines: nil, cover: listening.latest) { place = .history(nil) }
        // Side by side, or one under the other where big text would squeeze them.
        return (textSize > .xxLarge ? AnyLayout(VStackLayout(spacing: 12)) : AnyLayout(HStackLayout(spacing: 12))) { top; history }.fixedSize(horizontal: false, vertical: true)
    }
}

/// A card on the rail: its cover, its name, and what it is. A list has two sleeves behind its cover.
private struct RecentCard: View {
    let card: Listening.Card
    let isPlaying: Bool
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Every card keeps the sleeves' room, so that the covers line up.
            ZStack(alignment: .top) {
                if card.isList {
                    sleeve(0.08).padding(.horizontal, 16)
                    sleeve(0.16).padding(.horizontal, 8).padding(.top, 5)
                }
                cover
                    .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(Color(palette.glassBorder)) }
                    .overlay(alignment: .topLeading) {
                        if isPlaying {
                            Label("Playing", systemImage: "waveform").font(.custom("Inter-SemiBold", size: 11, relativeTo: .caption2)).foregroundStyle(.white)
                                .padding(.horizontal, 8).frame(minHeight: 24).background(.black.opacity(0.66), in: Capsule()).padding(8)
                        }
                    }
                    .padding(.top, 10)
            }
            .padding(.bottom, 6)
            Text(card.title).stashFont(.label)
            Text(card.line).font(.custom("Inter-Regular", size: 11, relativeTo: .caption2)).foregroundStyle(Color(palette.textSecondary))
        }
        .lineLimit(1)
        .frame(width: 120, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }

    private func sleeve(_ strength: Double) -> some View {
        UnevenRoundedRectangle(topLeadingRadius: 6, topTrailingRadius: 6).fill(Color(palette.text).opacity(strength)).frame(height: 10).accessibilityHidden(true)
    }

    @ViewBuilder private var cover: some View {
        if card.covers.count == 4 {
            VStack(spacing: 0) {
                ForEach([0, 2], id: \.self) { row in
                    HStack(spacing: 0) { ForEach(card.covers[row..<row + 2]) { SongCover(track: $0, side: 60, corner: 0) } }
                }
            }
            .background(Color(palette.elevated))
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .accessibilityHidden(true)
        } else {
            // Under it nothing shows through: a sleeve ends where the cover begins.
            SongCover(track: card.covers.first ?? card.track, side: 120, corner: 10).background(Color(palette.elevated), in: RoundedRectangle(cornerRadius: 10))
        }
    }
}

/// The last 7 days in one card: the time, plays, songs and the streak, and a bar for each day.
private struct WeekCard: View {
    let glance: ListeningReader.Glance
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        Group {
            if textSize > .xxLarge { VStack(alignment: .leading, spacing: 12) { words; chart } } else { HStack(spacing: 16) { words; chart.frame(width: 128) } }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard()
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Last 7 days, \(glance.isAbout ? "about " : "")\(HeardWords.time(glance.ms)) listened. \(facts.map { "\($0) \($1)" }.joined(separator: ", ")). Opens your listening.")
        .accessibilityAddTraits(.isButton)
    }

    private var facts: [(String, String)] {
        if glance.plays == 0 { return [("Nothing", "in the last 7 days")] }
        return [(HeardWords.short(glance.plays), glance.plays == 1 ? "play" : "plays"), (HeardWords.short(glance.songs), glance.songs == 1 ? "song" : "songs")]
            + (glance.streak > 1 ? [(HeardWords.short(glance.streak), "day streak")] : [])
    }

    private var words: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Last 7 days").stashFont(.label).foregroundStyle(Color(palette.textSecondary))
            ListenTime(ms: glance.ms, isAbout: glance.isAbout)
            // On as few lines as they fit, each fact whole.
            FactLine {
                ForEach(facts, id: \.1) { number, word in
                    if glance.plays == 0 { Text("\(number) \(word)").stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary)) } else {
                        (Text(number).font(.custom("SpaceGrotesk-Medium", size: 13, relativeTo: .caption)).foregroundStyle(Color(palette.text))
                            + Text("\u{A0}\(word)").font(StashFont.bodySmall.font).foregroundStyle(Color(palette.textSecondary)))
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var chart: some View {
        let last = glance.bars.count - 1, color = album.isPlaying ? album.accent : Color(palette.text)
        return VStack(spacing: 4) {
            ListenBars(values: glance.bars.map(\.ms), lit: last, height: 48, color: color)
            HStack(spacing: 6) {
                ForEach(Array(glance.bars.enumerated()), id: \.offset) { n, bar in
                    Text(Self.initial(of: bar.days.lowerBound)).font(.custom(n == last ? "Inter-SemiBold" : "Inter-Medium", size: 11, relativeTo: .caption2))
                        .foregroundStyle(Color(n == last ? palette.text : palette.textTertiary)).lineLimit(1).frame(maxWidth: .infinity)
                }
            }
            .environment(\.layoutDirection, .leftToRight)
        }
    }

    /// "M", "T", "W".
    static func initial(of day: Day) -> String {
        let calendar = Calendar.current
        return calendar.veryShortStandaloneWeekdaySymbols[calendar.component(.weekday, from: calendar.noon(of: day)) - 1]
    }
}

/// Facts beside each other, on further lines where they don't fit.
private struct FactLine: Layout {
    var gap: CGFloat = 12

    private func lines(_ width: CGFloat, _ views: Subviews) -> (places: [CGPoint], size: CGSize) {
        var places: [CGPoint] = [], x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0, widest: CGFloat = 0
        for view in views {
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width { (x, y, row) = (0, y + row + 2, 0) }
            places.append(CGPoint(x: x, y: y))
            widest = max(widest, x + size.width)
            x += size.width + gap
            row = max(row, size.height)
        }
        return (places, CGSize(width: widest, height: y + row))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { lines(proposal.width ?? .infinity, subviews).size }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, at) in zip(subviews, lines(bounds.width, subviews).places) { view.place(at: CGPoint(x: bounds.minX + at.x, y: bounds.minY + at.y), proposal: .unspecified) }
    }
}

/// A door to a page: what it is, a line of what is there, and a cover.
private struct Door: View {
    let name: String
    let span: String?
    let title: String
    let lines: Int?
    let cover: Track?
    let open: () -> Void
    @Environment(\.palette) private var palette

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 8) {
                (Text(name).foregroundStyle(Color(palette.textSecondary)) + Text(span.map { "\u{A0}· \($0)" } ?? "").foregroundStyle(Color(palette.textTertiary))).font(StashFont.label.font)
                HStack(spacing: 10) {
                    SongCover(track: cover, side: 40, corner: 6)
                    Text(title).stashFont(.section).lineLimit(lines).multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .glassCard()
            .contentShape(Rectangle())
        }
        .buttonStyle(Pressed())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([name, span.map { "last \($0)" }].compactMap { $0 }.joined(separator: ", ") + ". \(title)")
        .accessibilityAddTraits(.isButton)
    }
}
