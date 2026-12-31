import StashKit
import SwiftUI

/// The colours of a recap's words, on its nearly black ground.
enum RecapInk {
    static let first = Color(ARGB(0xFFF5_F3FB)), second = first.opacity(0.74), third = first.opacity(0.52)
    static let faint = Color.white.opacity(0.14), glass = Color.white.opacity(0.09), glassEdge = Color.white.opacity(0.16)
}

/// The type a recap is set in (Android's RecapType).
enum RecapFont {
    case above, body, small, statement, name, number, rank

    fileprivate var face: (name: String, size: CGFloat, tracking: CGFloat, relativeTo: Font.TextStyle) {
        switch self {
        case .above: ("Inter-Medium", 15, 0.2, .subheadline)
        case .body: ("Inter-Regular", 18, 0, .body)
        case .small: ("Inter-Medium", 13, 0.2, .caption)
        case .statement: ("SpaceGrotesk-Bold", 34, -0.6, .title)
        // The semibold file calls itself "SpaceGrotesk-Medium" inside.
        case .name: ("SpaceGrotesk-Medium", 20, 0, .headline)
        case .number: ("SpaceGrotesk-Bold", 120, -5, .largeTitle)
        case .rank: ("SpaceGrotesk-Bold", 26, 0, .title2)
        }
    }
}

private struct RecapType: ViewModifier {
    let font: RecapFont
    let size: CGFloat?
    func body(content: Content) -> some View {
        let face = font.face, size = size ?? face.size
        // Big letters stand close, and their lines closer than the typeface has them.
        content.font(.custom(face.name, size: size, relativeTo: face.relativeTo)).tracking(size > 60 ? size * -0.035 : face.tracking).padding(.vertical, size > 60 ? size * -0.14 : 0)
    }
}

extension View {
    func recapFont(_ font: RecapFont, size: CGFloat? = nil) -> some View { modifier(RecapType(font: font, size: size)) }
}

private struct RecapMovesKey: EnvironmentKey { static let defaultValue = false }
private struct RecapCoversKey: EnvironmentKey { static let defaultValue: [String: UIImage]? = nil }

extension EnvironmentValues {
    /// Things come in one after the other, and numbers count up.
    var recapMoves: Bool {
        get { self[RecapMovesKey.self] }
        set { self[RecapMovesKey.self] = newValue }
    }
    /// The covers of a card that is drawn as a picture, by `Track.art`: there is no time to load one then.
    var recapCovers: [String: UIImage]? {
        get { self[RecapCoversKey.self] }
        set { self[RecapCoversKey.self] = newValue }
    }
}

// MARK: What moves

private extension Animation {
    static func recap(_ seconds: Double, after delay: Double) -> Animation { .timingCurve(0.4, 0, 0.2, 1, duration: seconds).delay(delay) }
}

/// Fades in and rises a little, [delay] seconds after the card came. [scale]: a cover grows from there instead.
private struct Rises: ViewModifier {
    let delay, seconds: Double
    let scale: CGFloat?
    @Environment(\.recapMoves) private var moves
    @State private var isThere = false

    func body(content: Content) -> some View {
        let there = isThere || !moves
        content
            .opacity(there ? 1 : 0)
            .offset(y: there || scale != nil ? 0 : 16)
            .scaleEffect(there ? 1 : scale ?? 1)
            .onAppear { if moves { withAnimation(.recap(seconds, after: delay)) { isThere = true } } else { isThere = true } }
    }
}

private extension View {
    func rises(_ delay: Double = 0, _ seconds: Double = 0.52, from scale: CGFloat? = nil) -> some View { modifier(Rises(delay: delay, seconds: seconds, scale: scale)) }
}

/// Something that grows from 0 to 1.
private struct Grows<Content: View>: View {
    let delay, seconds: Double
    @ViewBuilder let content: (Double) -> Content
    @Environment(\.recapMoves) private var moves
    @State private var grown = 0.0

    var body: some View {
        content(moves ? grown : 1).onAppear { if moves { withAnimation(.recap(seconds, after: delay)) { grown = 1 } } else { grown = 1 } }
    }
}

/// A number that counts up to what it is.
private struct Counts: View {
    let to: Int
    let delay: Double
    var body: some View { Grows(delay: delay, seconds: 0.9) { Counting(value: Double(to) * $0) } }

    private struct Counting: View, Animatable {
        var value: Double
        nonisolated var animatableData: Double {
            get { value }
            set { value = newValue }
        }
        var body: some View { Text(HeardWords.grouped(Int(value.rounded()))).monospacedDigit() }
    }
}

// MARK: Where things are

/// Its content, with so much of the room that is left above it: Android's weighted spacers.
private struct Placed<Content: View>: View {
    let above: CGFloat
    @ViewBuilder let content: Content

    var body: some View { Placing(above: above) { VStack(alignment: .leading, spacing: 0) { content }.frame(maxWidth: .infinity, alignment: .leading) } }

    private struct Placing: Layout {
        let above: CGFloat
        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
            let own = subviews.first?.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil)) ?? .zero
            return CGSize(width: proposal.width ?? own.width, height: proposal.height ?? own.height)
        }
        func placeSubviews(in room: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
            guard let view = subviews.first else { return }
            // Where it doesn't fit, its words get smaller.
            let whole = view.sizeThatFits(ProposedViewSize(width: room.width, height: nil)), height = min(whole.height, room.height)
            view.place(at: CGPoint(x: room.minX, y: room.minY + (room.height - height) * above), proposal: ProposedViewSize(width: room.width, height: height))
        }
    }
}

/// A cover, or a picture's own copy of it.
private struct RecapCover: View {
    let track: Track?
    let side: CGFloat
    var corner: CGFloat = 8
    var isArtist = false
    @Environment(\.recapCovers) private var covers

    var body: some View {
        if let covers {
            ZStack {
                Color.white.opacity(0.08)
                if let image = track?.art.flatMap({ covers[$0] }) { Image(uiImage: image).resizable().scaledToFill() } else {
                    Image(systemName: isArtist ? "person.fill" : "music.note").font(.system(size: side * 0.4)).foregroundStyle(RecapInk.third)
                }
            }
            .frame(width: side, height: side)
            .clipShape(RoundedRectangle(cornerRadius: corner))
        } else { SongCover(track: track, side: side, corner: corner) }
    }
}

// MARK: The cards

/// One card, as it is on the screen and as it is shared (Android's RecapCardContent).
struct RecapCardView: View {
    let page: RecapStory.Page
    let story: RecapStory
    let look: AlbumRoles
    let songs: [Int64: Track]
    let answer: RecapPlace.Answer?
    let pick: (Int) -> Void

    private var accent: Color { Color(look.accent) }
    private func track(_ heard: Heard?) -> Track? { heard?.track.flatMap { songs[$0] } }
    private func gap(_ height: CGFloat) -> some View { Color.clear.frame(height: height) }
    private var line: some View { Rectangle().fill(RecapInk.faint).frame(height: 1) }

    var body: some View {
        switch page.card {
        case .intro(let plays, let shown): intro(plays, shown)
        case .time(let time, let isAbout, let like): self.time(time, isAbout, like)
        case .genres(let all): genres(all)
        case .topArtist(let artist, let days, let of, let isAbout): topArtist(artist, days, of, isAbout)
        case .topArtists(let all): ranks("Your top artists", all, isArtists: true)
        case .quiz(let options, let right): quiz(options, right)
        case .topSong(let song, let first, let isAbout): topSong(song, first, isAbout)
        case .topSongs(let all): ranks("Your top songs", all, isArtists: false)
        case .onRepeat(let song, let day): onRepeat(song, day)
        case .clock(let hours, let peak, let name): clock(hours, peak, name)
        case .streak(let longest, let busiest, let shown, let isAbout): streak(longest, busiest, shown, isAbout)
        case .new(let count, let best): new(count, best)
        case .summary(let time, let isAbout, let artists, let shown, let genre, let clock): summary(time, isAbout, artists, shown, genre, clock)
        }
    }

    private func intro(_ plays: Int, _ shown: [Heard]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Placed(above: 0.5) {
                Text("\(story.period.name()).").recapFont(.number, size: 64).lineLimit(1).minimumScaleFactor(0.6).rises()
                gap(28)
                VStack(alignment: .leading, spacing: 4) {
                    Text(story.source.lead).recapFont(.body, size: 22).foregroundStyle(RecapInk.second)
                    Counts(to: plays, delay: 0.5).recapFont(.number).foregroundStyle(accent).lineLimit(1).minimumScaleFactor(0.4)
                    Text("times.").recapFont(.body, size: 22).foregroundStyle(RecapInk.second)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(story.source.lead) \(plays) times.")
                .rises(0.35)
            }
            HStack(spacing: 10) {
                ForEach(Array(Listening.covers(shown.compactMap { track($0) }, most: 5).enumerated()), id: \.element.id) { n, cover in RecapCover(track: cover, side: 54, corner: 10).rises(0.9 + Double(n) * 0.11) }
            }
            if let credit = story.source.credit { Text(credit).recapFont(.small).foregroundStyle(RecapInk.third).padding(.top, 14).rises(1.4) }
            gap(8)
        }
    }

    private func time(_ time: BigTime, _ isAbout: Bool, _ like: String) -> some View {
        Placed(above: 0.435) {
            VStack(alignment: .leading, spacing: 4) {
                Text(isAbout ? "You listened for about" : "You listened for").recapFont(.above).foregroundStyle(RecapInk.second).rises()
                Counts(to: time.value, delay: 0.3).recapFont(.number, size: 136).foregroundStyle(accent).lineLimit(1).minimumScaleFactor(0.4)
                Text(time.unit).recapFont(.statement, size: 40)
                gap(20)
                Text(like).recapFont(.body, size: 21).foregroundStyle(RecapInk.second).rises(1.2)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("You listened for \(isAbout ? "about " : "")\(time.value) \(time.unit). \(like)")
        }
    }

    private func genres(_ all: [Genres.Share]) -> some View {
        let most = all.map(\.share).max() ?? 1
        return VStack(alignment: .leading, spacing: 0) {
            Placed(above: 0.5) {
                Text("Your top genres").recapFont(.above).foregroundStyle(RecapInk.second).rises()
                gap(22)
                ForEach(Array(all.enumerated()), id: \.element.id) { n, genre in
                    let isFirst = n == 0, percent = Genres.percent(genre.share)
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(alignment: .lastTextBaseline, spacing: 10) {
                            Text(genre.name).recapFont(.statement, size: isFirst ? 38 : 28).foregroundStyle(isFirst ? RecapInk.first : RecapInk.second).lineLimit(1).minimumScaleFactor(0.6)
                            Spacer(minLength: 0)
                            Text(percent).recapFont(.name).foregroundStyle(isFirst ? accent : RecapInk.second)
                        }
                        Grows(delay: 0.25 + Double(n) * 0.26, seconds: 0.52) { grown in
                            Capsule().fill(RecapInk.faint).frame(height: 6).overlay(alignment: .leading) {
                                GeometryReader { room in Capsule().fill(accent.opacity(isFirst ? 1 : 0.55)).frame(width: room.size.width * max(0.015, min(1, genre.share / most) * grown)) }
                            }
                        }
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Number \(n + 1), \(genre.name), \(percent) of your listening")
                    .rises(0.25 + Double(n) * 0.26)
                    .padding(.bottom, 26)
                }
            }
            Text("Share of your listening time · Genres from Last.fm").recapFont(.small).foregroundStyle(RecapInk.third)
        }
    }

    private func topArtist(_ artist: Heard, _ days: Set<Day>, _ of: Int, _ isAbout: Bool) -> some View {
        Placed(above: 0.41) {
            Text("Your top artist").recapFont(.above).foregroundStyle(RecapInk.second).rises()
            gap(18)
            RecapCover(track: track(artist), side: 156, corner: 78, isArtist: true).rises(0, 0.7, from: 0.9)
            gap(18)
            Text(artist.title).recapFont(.statement, size: 40).lineLimit(2).minimumScaleFactor(0.7).rises(0.25)
            gap(8)
            (Text("You played them on ") + Text("\(days.count) of \(of)").font(.custom("Inter-SemiBold", size: 18, relativeTo: .body)).foregroundStyle(RecapInk.first) + Text(" days"))
                .recapFont(.body).foregroundStyle(RecapInk.second).rises(0.5)
            gap(16)
            Grows(delay: 0.7, seconds: 0.9) { DayDots(days: story.period.allDays, heard: days, today: story.today, accent: accent, grown: $0) }.accessibilityHidden(true)
            gap(16)
            Text(Recaps.plays(artist.plays, artist.ms, isAbout: isAbout)).recapFont(.small).foregroundStyle(RecapInk.third).rises(0.9)
        }
    }

    /// The first five, the last of them first.
    private func ranks(_ above: String, _ all: [Heard], isArtists: Bool) -> some View {
        Placed(above: 0.444) {
            Text(above).recapFont(.above).foregroundStyle(RecapInk.second).rises()
            gap(20)
            ForEach(Array(all.enumerated()), id: \.element.id) { n, one in
                let isFirst = n == 0, side: CGFloat = isFirst ? 60 : 50
                HStack(spacing: 0) {
                    Text("\(n + 1)").recapFont(.rank).foregroundStyle(isFirst ? accent : RecapInk.third).frame(width: 34, alignment: .leading)
                    // Room for the biggest, so that every name begins at one line.
                    RecapCover(track: track(one), side: side, corner: isArtists ? side / 2 : 8, isArtist: isArtists).frame(width: 60, alignment: .leading)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(isArtists ? one.title : Recaps.title(one.title)).recapFont(.name, size: isFirst ? 22 : 18)
                        if !isArtists { Text(one.artist).recapFont(.small).foregroundStyle(RecapInk.third) }
                    }
                    .lineLimit(1)
                    .padding(.leading, 14)
                    Spacer(minLength: 10)
                    Text(HeardWords.count(one.plays, "play")).recapFont(.small).foregroundStyle(RecapInk.second).lineLimit(1).fixedSize()
                }
                .accessibilityElement(children: .combine)
                .rises(0.3 + Double(all.count - 1 - n) * 0.52, 0.56)
                .padding(.bottom, 14)
            }
        }
    }

    private func quiz(_ options: [Heard], _ right: Int) -> some View {
        let picked: Int? = if case .picked(let choice)? = answer { choice } else { nil }
        let song = Recaps.title(options[right].title)
        let verdict: String = answer == nil ? " " : picked == right ? "You got it." : (picked == nil ? "It was " : "Not quite. It was ") + song + "."
        func spoken(_ one: Heard, _ n: Int) -> String {
            let name = Recaps.title(one.title) + " by " + one.artist
            return answer != nil && n == right ? name + ", your number one" : n == picked ? name + ", your pick" : name
        }
        return Placed(above: 0.41) {
            Text("Quick question").recapFont(.above).foregroundStyle(RecapInk.second).rises()
            gap(8)
            Text("Which song did you play the most?").recapFont(.statement).fixedSize(horizontal: false, vertical: true).rises(0.12)
            gap(24)
            ForEach(Array(options.enumerated()), id: \.element.id) { n, one in
                Button { pick(n) } label: { option(one, isRight: answer != nil && n == right, isPicked: n == picked, isDim: answer != nil && n != right && n != picked) }
                    .buttonStyle(.plain)
                    .disabled(answer != nil)
                    .accessibilityLabel(spoken(one, n))
                    .rises(0.26 + Double(n) * 0.09)
                    .padding(.bottom, 10)
            }
            gap(10)
            // Its line is there from the start, so that the choices don't move when the answer comes.
            Text(verdict).recapFont(.name).lineLimit(1).frame(minHeight: 28)
        }
    }

    private func option(_ song: Heard, isRight: Bool, isPicked: Bool, isDim: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 16)
        return HStack(spacing: 12) {
            RecapCover(track: track(song), side: 46)
            VStack(alignment: .leading, spacing: 0) {
                Text(Recaps.title(song.title)).recapFont(.name, size: 17)
                Text(song.artist).recapFont(.small).foregroundStyle(RecapInk.third)
            }
            .lineLimit(1)
            Spacer(minLength: 0)
            if isRight || isPicked { Image(systemName: isRight ? "checkmark" : "xmark").font(.system(size: 17, weight: .semibold)).foregroundStyle(isRight ? accent : RecapInk.second) }
        }
        .padding(10)
        .background(isRight ? accent.opacity(0.22) : RecapInk.glass, in: shape)
        .overlay { shape.strokeBorder(isRight ? accent : isPicked ? RecapInk.second : RecapInk.glassEdge, lineWidth: isRight ? 2 : 1) }
        .contentShape(shape)
        .opacity(isDim ? 0.45 : 1)
    }

    private func topSong(_ song: Heard, _ first: FirstPlay?, _ isAbout: Bool) -> some View {
        Placed(above: 0.375) {
            Text("Your #1 song").recapFont(.above).foregroundStyle(RecapInk.second).rises()
            gap(18)
            RecapCover(track: track(song), side: 232, corner: 16).rises(0.15, 0.8, from: 0.86)
            gap(22)
            Text(Recaps.title(song.title)).recapFont(.statement, size: 36).lineLimit(2).minimumScaleFactor(0.7).rises(0.7)
            Text(song.artist).recapFont(.body).foregroundStyle(RecapInk.second).lineLimit(1).rises(0.8)
            gap(14)
            VStack(alignment: .leading, spacing: 4) {
                Text(Recaps.plays(song.plays, song.ms, isAbout: isAbout)).recapFont(.name, size: 17).foregroundStyle(accent)
                if let first { Text("First played \(HeardWords.shortDate(first.day, today: story.today)) at \(Self.time(first.minute))").recapFont(.small).foregroundStyle(RecapInk.third) }
            }
            .rises(1.1)
        }
    }

    /// "8:11 PM", or "20:11" where the phone tells the time that way.
    private static func time(_ minute: Int) -> String {
        let calendar = Calendar.current
        return (calendar.date(bySettingHour: minute / 60 % 24, minute: minute % 60, second: 0, of: calendar.noon(of: 20_000)) ?? Date()).formatted(date: .omitted, time: .shortened)
    }

    private func onRepeat(_ song: Heard, _ day: Day) -> some View {
        Placed(above: 0.455) {
            Text("On repeat").recapFont(.above).foregroundStyle(RecapInk.second).rises()
            gap(10)
            Text("On \(HeardWords.shortDate(day, today: story.today)) you played").recapFont(.body, size: 22).foregroundStyle(RecapInk.second).rises(0.15)
            gap(16)
            HStack(spacing: 16) {
                RecapCover(track: track(song), side: 72, corner: 12)
                VStack(alignment: .leading, spacing: 2) {
                    Text(Recaps.title(song.title)).recapFont(.statement, size: 28).lineLimit(2).minimumScaleFactor(0.7)
                    Text(song.artist).recapFont(.small).foregroundStyle(RecapInk.third).lineLimit(1)
                }
            }
            .rises(0.35)
            gap(14)
            Counts(to: song.plays, delay: 0.7).recapFont(.number, size: 136).foregroundStyle(accent).lineLimit(1).minimumScaleFactor(0.4)
            Text("times in one day.").recapFont(.statement, size: 30)
        }
    }

    private func clock(_ hours: [Int], _ peak: Int, _ name: ClockName) -> some View {
        let at = ListeningPage.hour(peak)
        return Placed(above: 0.375) {
            Text("When you listen").recapFont(.above).foregroundStyle(RecapInk.second).rises()
            gap(6)
            Text(name.title).recapFont(.statement, size: 44).lineLimit(1).minimumScaleFactor(0.6).rises(0.15)
            gap(6)
            (Text("\(name.percent)%").font(.custom("Inter-SemiBold", size: 18, relativeTo: .body)).foregroundStyle(accent) + Text(" of your listening \(name.when)"))
                .recapFont(.body).foregroundStyle(RecapInk.second).fixedSize(horizontal: false, vertical: true).rises(0.3)
            gap(18)
            ListenClock(hours: hours, peak: peak, labels: [0, 6, 12, 18].map(ListeningPage.hour), value: at)
                // It is drawn in the album's colour: the card's, here.
                .environment(\.album, AlbumLook(roles: look))
                .frame(maxWidth: 300)
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Listening clock. You listen most around \(at). \(name.title): \(name.line).")
                .rises(0.5, 0.9)
        }
    }

    private func streak(_ longest: Days.Streak?, _ busiest: DayCount?, _ shown: [Heard], _ isAbout: Bool) -> some View {
        Placed(above: 0.455) {
            if let longest {
                Text("Your longest streak").recapFont(.above).foregroundStyle(RecapInk.second).rises()
                gap(6)
                HStack(alignment: .lastTextBaseline, spacing: 12) {
                    Counts(to: longest.length, delay: 0.3).recapFont(.number).foregroundStyle(accent).lineLimit(1).minimumScaleFactor(0.4)
                    Text("days in a row").recapFont(.statement, size: 28).lineLimit(1).minimumScaleFactor(0.6)
                }
                .accessibilityElement(children: .combine)
                gap(4)
                Text(HeardWords.span(longest.days, today: story.today)).recapFont(.small).foregroundStyle(RecapInk.third)
                if busiest != nil { line.padding(.vertical, 26) }
            }
            if let busiest {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Your busiest day").recapFont(.above).foregroundStyle(RecapInk.second)
                    Text(HeardWords.date(busiest.day, today: story.today)).recapFont(.statement).lineLimit(1).minimumScaleFactor(0.7)
                    Text(Recaps.plays(busiest.plays, busiest.ms, isAbout: isAbout)).recapFont(.body).foregroundStyle(RecapInk.second)
                    if !shown.isEmpty {
                        Text("Most played that day").recapFont(.small).foregroundStyle(RecapInk.third).padding(.top, 12)
                        if shown.count == 1 { dayRow(shown[0]) } else { dayCovers(shown) }
                    }
                }
                .rises(longest == nil ? 0 : 0.7)
            }
        }
    }

    private func dayRow(_ song: Heard) -> some View {
        HStack(spacing: 12) {
            RecapCover(track: track(song), side: 48)
            VStack(alignment: .leading, spacing: 0) {
                Text(Recaps.title(song.title)).recapFont(.name, size: 17)
                Text(HeardWords.count(song.plays, "time")).recapFont(.small).foregroundStyle(RecapInk.third)
            }
            .lineLimit(1)
        }
        .accessibilityElement(children: .combine)
    }

    private func dayCovers(_ all: [Heard]) -> some View {
        HStack(alignment: .top, spacing: 14) {
            ForEach(all) { song in
                VStack(alignment: .leading, spacing: 6) {
                    RecapCover(track: track(song), side: 76, corner: 10)
                    Text(HeardWords.count(song.plays, "time")).recapFont(.small).foregroundStyle(RecapInk.second).lineLimit(1)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(Recaps.title(song.title)), \(HeardWords.count(song.plays, "time"))")
            }
        }
    }

    private func new(_ count: Int, _ best: Heard?) -> some View {
        Placed(above: 0.455) {
            Text("New to you").recapFont(.above).foregroundStyle(RecapInk.second).rises()
            gap(6)
            Counts(to: count, delay: 0.3).recapFont(.number).foregroundStyle(accent).lineLimit(1).minimumScaleFactor(0.4)
            Text(count == 1 ? "new song found" : "new songs found").recapFont(.statement)
            if let best {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Best find").recapFont(.above).foregroundStyle(RecapInk.second)
                    HStack(spacing: 14) {
                        RecapCover(track: track(best), side: 60, corner: 10)
                        VStack(alignment: .leading, spacing: 0) {
                            Text(Recaps.title(best.title)).recapFont(.name)
                            Text(best.artist).recapFont(.small).foregroundStyle(RecapInk.third)
                        }
                        .lineLimit(1)
                        Spacer(minLength: 0)
                        Text(HeardWords.count(best.plays, "play")).recapFont(.small).foregroundStyle(RecapInk.second).lineLimit(1).fixedSize()
                    }
                    .accessibilityElement(children: .combine)
                }
                .padding(.top, 34)
                .rises(1)
            }
        }
    }

    private func summary(_ time: BigTime, _ isAbout: Bool, _ artists: [Heard], _ shown: [Heard], _ genre: String?, _ clock: ClockName?) -> some View {
        Placed(above: 0.333) {
            Text(story.title).recapFont(.statement, size: 28).lineLimit(2).minimumScaleFactor(0.7)
            gap(14)
            if isAbout { Text("About").recapFont(.small).foregroundStyle(RecapInk.third) }
            HStack(alignment: .bottom, spacing: 10) {
                Counts(to: time.value, delay: 0.2).recapFont(.statement, size: 60).foregroundStyle(accent).lineLimit(1).minimumScaleFactor(0.5)
                Text("\(time.unit) listened").recapFont(.name, size: 18).padding(.bottom, 12)
                Spacer(minLength: 0)
                RecapCover(track: track(shown.first), side: 72, corner: 12)
            }
            line.padding(.top, 18).padding(.bottom, 16)
            HStack(alignment: .top, spacing: 16) {
                list("Top artists", artists.map(\.title))
                list("Top songs", shown.map { Recaps.title($0.title) })
            }
            if genre != nil || clock != nil {
                line.padding(.top, 16).padding(.bottom, 14)
                HStack(alignment: .top, spacing: 16) {
                    if let genre { fact("Top genre", genre) }
                    if let clock { fact(clock.title, "\(clock.percent)% \(clock.when)") }
                }
            }
            if let credit = story.source.credit { Text(credit).recapFont(.small).foregroundStyle(RecapInk.third).padding(.top, 16) }
        }
    }

    private func list(_ name: String, _ all: [String]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(name).recapFont(.small).foregroundStyle(RecapInk.third).padding(.bottom, 4)
            ForEach(Array(all.enumerated()), id: \.offset) { n, one in
                HStack(spacing: 0) {
                    Text("\(n + 1)").foregroundStyle(n == 0 ? accent : RecapInk.third).frame(width: 18, alignment: .leading)
                    Text(one).lineLimit(1)
                }
                .recapFont(.name, size: 15)
                .accessibilityElement(children: .combine)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func fact(_ name: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(name).recapFont(.small).foregroundStyle(RecapInk.third)
            Text(value).recapFont(.name, size: 17).minimumScaleFactor(0.7)
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// A dot for each day, a month as its weeks and a year as a strip of them: those on which the artist was heard are lit (Android's DayDots).
private struct DayDots: View, Animatable {
    let days: ClosedRange<Day>
    let heard: Set<Day>
    let today: Day
    let accent: Color
    var grown: Double
    nonisolated var animatableData: Double {
        get { grown }
        set { grown = newValue }
    }

    var body: some View {
        // January 1, 1970 was a Thursday.
        let first = (days.lowerBound + 4) % 7, before = (first - (Calendar.current.firstWeekday - 1) + 7) % 7, cells = before + days.count, isYear = days.count > 40
        let columns = isYear ? (cells + 6) / 7 : 7, rows = isYear ? 7 : (cells + 6) / 7
        Canvas { context, size in
            let step: CGFloat = isYear ? size.width / CGFloat(columns) : 20, dot: CGFloat = isYear ? step * 0.72 : 11, shown = Int(Double(days.count) * grown)
            for n in 0..<days.count {
                let cell = before + n, day = days.lowerBound + n
                let column = isYear ? cell / 7 : cell % 7, row = isYear ? cell % 7 : cell / 7
                let colour: Color = day > today ? .white.opacity(0.05) : heard.contains(day) && n <= shown ? accent : RecapInk.faint
                let middle = CGPoint(x: (CGFloat(column) + 0.5) * step, y: (CGFloat(row) + 0.5) * step)
                context.fill(Path(ellipseIn: CGRect(x: middle.x - dot / 2, y: middle.y - dot / 2, width: dot, height: dot)), with: .color(colour))
            }
        }
        .aspectRatio(isYear ? CGFloat(columns) / CGFloat(rows) : nil, contentMode: .fit)
        .frame(width: isYear ? nil : 140, height: isYear ? nil : CGFloat(rows) * 20)
        .environment(\.layoutDirection, .leftToRight)
    }
}
