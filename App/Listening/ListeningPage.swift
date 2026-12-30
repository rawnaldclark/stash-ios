import StashKit
import SwiftUI

/// Your listening (Android's ListeningStatsScreen): the time listened with its chart, the counts, the top artists, songs and albums, when you listen, your days and a few
/// highlights, with the recap that goes with the span on top and all there have been at the end.
struct ListeningPage: View {
    @State var span: Span
    @Environment(Listening.self) private var listening
    @Environment(Player.self) private var player
    @Environment(Streams.self) private var streams
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album
    @Environment(\.dismiss) private var dismiss
    @State private var now: ListeningReader.Numbers?
    @State private var songs: [Int64: Track] = [:]
    @State private var place: Listening.Place?
    @State private var recap: RecapPeriod?
    /// The recaps of the listener's Last.fm page, which are kept apart from Stash's own.
    @State private var lastFm: [Recaps.Past] = []
    @State private var lastFmRecap: RecapPeriod?

    private struct Asked: Equatable { let span: Span, changes: Int }

    init(span: Span) { _span = State(initialValue: span) }

    var body: some View {
        let today = listening.today
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                IconButton("chevron.left", "Back", size: 19) { dismiss() }
                Text("Your listening").stashFont(.title).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                IconButton("clock.arrow.circlepath", "History", size: 18) { place = .history(nil) }
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 8)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ChipRow(choices: Span.allCases.map { ($0, $0.name) }, picked: $span)
                    if let now {
                        Text(HeardWords.span(now.days, today: today)).stashFont(.bodySmall).foregroundStyle(Color(palette.textTertiary)).padding(.horizontal, 20).padding(.top, 8)
                        if let offer = now.recap { RecapDoor(offer: offer, cover: track(offer.song), above: "Watch your recap") { recap = offer.period }.padding(.horizontal, 20).padding(.top, 16) }
                        hero(now, today)
                        // Little was played here yet, but Last.fm may have years of it.
                        if now.isStart { pastRecaps([], today) } else { rest(now, today) }
                    }
                }
                .padding(.bottom, 24)
            }
            .clearsChrome()
        }
        .background(Color(palette.background).ignoresSafeArea())
        .stashPage()
        .listeningPlaces($place)
        .recaps($recap)
        .background { Color.clear.recaps($lastFmRecap, from: .lastFm) }
        .task { await listening.findGenres() }
        .task(id: listening.lastFm()?.name) {
            let read = await listening.lastFmRecaps()
            guard !Task.isCancelled else { return }
            lastFm = read
            // `-recap lastfm`: the first of them opens, for the screenshots.
            #if DEBUG
            if UserDefaults.standard.string(forKey: "recap") == "lastfm" { lastFmRecap = read.dropFirst().first?.period }
            #endif
        }
        .task(id: Asked(span: span, changes: listening.changes)) {
            let read = await listening.numbers(span)
            guard !Task.isCancelled, let read else { return }
            let shown = read.all.songs.prefix(100) + read.all.artists.prefix(10) + read.all.albums.prefix(10) + [read.onRepeat, read.bestNew, read.recap?.song].compactMap { $0 }
            songs = listening.library.songs(shown.compactMap(\.track))
            now = read
        }
    }

    private func track(_ heard: Heard?) -> Track? { heard?.track.flatMap { songs[$0] } }

    // MARK: The time

    private func hero(_ now: ListeningReader.Numbers, _ today: Day) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Time listened").stashFont(.label).foregroundStyle(Color(palette.textSecondary))
            ListenTime(ms: now.all.ms, isAbout: now.all.isAbout, size: 36).padding(.top, 2)
            if now.isStart {
                Text(now.isAll ? "Your top songs, artists and listening habits show up here after 10 listens." : "Not many listens in this period yet. Try a longer range.")
                    .stashFont(.body).foregroundStyle(Color(palette.textSecondary)).padding(.top, 10)
            } else {
                if let change = now.change { pill(change, now.span.before).padding(.top, 6) }
                chart(now, today).padding(.top, 16)
            }
        }
        .statsCard()
        .padding(.top, 16)
    }

    private func pill(_ change: Int, _ before: String) -> some View {
        let number = change > 0 ? "+\(change)%" : change < 0 ? "\u{2212}\(-change)%" : "Same", ink = change > 0 ? Color(Palette.success) : Color(palette.textSecondary)
        return HStack(spacing: 8) {
            Label(number, systemImage: change > 0 ? "arrow.up.right" : change < 0 ? "arrow.down.right" : "arrow.right").stashFont(.label).foregroundStyle(ink)
                .padding(.horizontal, 8).padding(.vertical, 3).background(ink.opacity(0.14), in: RoundedRectangle(cornerRadius: 12))
            Text(before).stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(number) \(before)")
    }

    private func chart(_ now: ListeningReader.Numbers, _ today: Day) -> some View {
        let values = now.bars.map(\.ms), most = values.max().flatMap { m in m > 0 ? values.firstIndex(of: m) : nil }
        let unit = now.step == .day ? "day" : now.step == .week ? "week" : "month"
        func name(_ n: Int) -> String { HeardWords.bar(now.bars[n], now.step, today: today) }
        return VStack(spacing: 6) {
            ListenBars(values: values, lit: most, color: album.accent) { place = .history(min(now.bars[$0].days.upperBound, today)) }
            HStack {
                Text(name(0))
                Spacer()
                Text(now.step == .day ? "Today" : name(now.bars.count - 1))
            }
            .font(.custom("Inter-Medium", size: 11, relativeTo: .caption2))
            .foregroundStyle(Color(palette.textTertiary))
            .environment(\.layoutDirection, .leftToRight)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Listening time per \(unit), \(HeardWords.span(now.days, today: today))." + (most.map { " Most: \(name($0)), \(HeardWords.time(values[$0]))." } ?? ""))
    }

    // MARK: The rest

    @ViewBuilder private func rest(_ now: ListeningReader.Numbers, _ today: Day) -> some View {
        tiles(now).padding(.top, 12)
        if !now.all.artists.isEmpty {
            title("Top artists") { place = .top(.artists, now.span) }
            artists(Array(now.all.artists.prefix(10)))
        }
        title("Top songs", play: { play(now) }) { place = .top(.songs, now.span) }
        ForEach(Array(now.all.songs.prefix(5).enumerated()), id: \.element.id) { n, row in
            RankedRow(rank: n + 1, title: row.title, subtitle: row.artist, heard: row, isPlaying: track(row) != nil && player.current?.id == track(row)?.id) { SongCover(track: track(row), side: 48) } tap: { play(now, from: row) }
        }
        if !now.all.albums.isEmpty {
            title("Top albums") { place = .top(.albums, now.span) }
            albums(Array(now.all.albums.prefix(10)))
        }
        if now.genres.isShown {
            title("Top genres") { place = .top(.genres, now.span) }
            genres(now.genres)
        }
        title("When you listen")
        clock(now)
        title("Your days")
        days(now, today)
        if now.onRepeat != nil || now.new > 0 {
            title("Highlights")
            highlights(now, today)
        }
        pastRecaps(now.pastRecaps, today)
        if now.all.isAbout { AboutNote().padding(.top, 16) }
    }

    @ViewBuilder private func pastRecaps(_ own: [Recaps.Past], _ today: Day) -> some View {
        if !own.isEmpty || !lastFm.isEmpty { title("Past recaps") }
        if !own.isEmpty { PastRecaps(all: own, today: today) { recap = $0 } }
        if !lastFm.isEmpty {
            Text("On Last.fm").stashFont(.label).foregroundStyle(Color(palette.textTertiary)).accessibilityAddTraits(.isHeader)
                .padding(.horizontal, 20).padding(.top, 12).padding(.bottom, 8)
            PastRecaps(all: lastFm, today: today, source: .lastFm) { lastFmRecap = $0 }
        }
    }

    private func play(_ now: ListeningReader.Numbers, from row: Heard? = nil) {
        let there = now.all.songs.prefix(100).compactMap { r in track(r).map { (r.id, $0) } }, at = row.flatMap { r in there.firstIndex { $0.0 == r.id } }
        if let row, at == nil { return listening.library.message = "\(row.title) isn't in your library any more" }
        listening.play(there.map(\.1), tapped: at, isOnline: streams.isOnline, on: player)
    }

    private func open(_ heard: Heard, isAlbum: Bool) {
        if let group = listening.group(of: heard, isAlbum: isAlbum) { place = .group(group) } else { listening.library.message = "\(heard.title) isn't in your library any more" }
    }

    private func title(_ text: String, play: (() -> Void)? = nil, all: (() -> Void)? = nil) -> some View {
        HStack(spacing: 12) {
            Text(text).stashFont(.titleSmall).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            if let play {
                Button(action: play) {
                    Label("Play", systemImage: "play.fill").stashFont(.label).foregroundStyle(album.onAccent).padding(.horizontal, 12).frame(minHeight: 28).background(album.accent, in: Capsule())
                }
                .buttonStyle(Pressed())
            }
            if let all { Button("See all", action: all).stashFont(.label).foregroundStyle(album.ink).buttonStyle(.plain).frame(minHeight: 32) }
        }
        .padding(.horizontal, 20)
        .padding(.top, 28)
        .padding(.bottom, 10)
    }

    private func tiles(_ now: ListeningReader.Numbers) -> some View {
        func tile(_ n: Int, _ one: String, _ many: String, _ spoken: String? = nil) -> some View {
            VStack(alignment: .leading, spacing: 0) {
                Text(HeardWords.short(n)).font(.custom("SpaceGrotesk-Medium", size: 28, relativeTo: .title))
                Text(n == 1 ? one : many).stashFont(.label).foregroundStyle(Color(palette.textSecondary))
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(spoken ?? "\(n) \(n == 1 ? one : many)")
        }
        return Grid(horizontalSpacing: 0, verticalSpacing: 0) {
            GridRow { tile(now.all.plays, "play", "plays"); tile(now.all.songs.count, "song", "songs") }
            Rectangle().fill(Color(palette.glassBorder)).frame(height: 1).padding(.horizontal, 14).gridCellUnsizedAxes(.horizontal)
            GridRow { tile(now.all.artists.count, "artist", "artists"); tile(now.streak, "day streak", "days streak", "\(now.streak)-day streak") }
        }
        .overlay { Rectangle().fill(Color(palette.glassBorder)).frame(width: 1).padding(.vertical, 14) }
        .glassCard()
        .padding(.horizontal, 20)
    }

    private func artists(_ all: [Heard]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .bottom, spacing: 14) {
                ForEach(Array(all.enumerated()), id: \.element.id) { n, artist in
                    let side: CGFloat = n == 0 ? 112 : 84
                    Button { open(artist, isAlbum: false) } label: {
                        VStack(spacing: 2) {
                            SongCover(track: track(artist), side: side, corner: side / 2).padding(.bottom, 6)
                            Text(artist.title).stashFont(n == 0 ? .section : .label)
                            Text(HeardWords.count(artist.plays, "play")).stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary))
                        }
                        .lineLimit(1)
                        .frame(width: side)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(Pressed())
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Number \(n + 1), \(artist.title), \(HeardWords.count(artist.plays, "play"))")
                    .accessibilityAddTraits(.isButton)
                }
            }
            .padding(.horizontal, 20)
        }
        // Another span's row begins at its first.
        .id(span)
    }

    private func albums(_ all: [Heard]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .top, spacing: 12) {
                ForEach(Array(all.enumerated()), id: \.element.id) { n, one in
                    Button { open(one, isAlbum: true) } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            SongCover(track: track(one), side: 132, corner: 10)
                                .overlay(alignment: .topLeading) { Text("\(n + 1)").stashFont(.label).foregroundStyle(.white).frame(width: 24, height: 24).background(.black.opacity(0.55), in: Circle()).padding(6) }
                                .padding(.bottom, 4)
                            Text(one.title).stashFont(.label)
                            Text(one.artist).stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary))
                        }
                        .lineLimit(1)
                        .frame(width: 132, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(Pressed())
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Number \(n + 1), \(one.title) by \(one.artist), \(HeardWords.count(one.plays, "play"))")
                    .accessibilityAddTraits(.isButton)
                }
            }
            .padding(.horizontal, 20)
        }
        .id(span)
    }

    private func genres(_ top: Genres.Top) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(spacing: 14) { ForEach(Array(top.all.prefix(5).enumerated()), id: \.element.id) { n, one in GenreBar(genre: one, of: top.all[0].share, isFirst: n == 0) } }.statsCard()
            Text(top.credit).stashFont(.bodySmall).foregroundStyle(Color(palette.textTertiary)).padding(.horizontal, 20)
        }
    }

    // MARK: When, and which days

    /// "9 PM", or "21" where the phone tells the time that way.
    static func hour(_ h: Int) -> String {
        let calendar = Calendar.current
        return (calendar.date(bySettingHour: h, minute: 0, second: 0, of: calendar.noon(of: 20_000)) ?? Date()).formatted(.dateTime.hour())
    }

    private func clock(_ now: ListeningReader.Numbers) -> some View {
        let peak = now.all.peak.map(Self.hour) ?? "", parts = now.all.parts ?? [], names = ["Morning", "Afternoon", "Evening", "Night"], most = parts.max()
        return VStack(spacing: 12) {
            ListenClock(hours: now.all.hours, peak: now.all.peak, labels: [0, 6, 12, 18].map(Self.hour), value: peak).frame(maxWidth: 280)
            HStack(spacing: 0) {
                ForEach(Array(zip(names, parts)), id: \.0) { name, part in
                    VStack(spacing: 2) {
                        Text("\(part)%").stashFont(.titleSmall).foregroundStyle(part == most ? album.ink : Color(palette.text)).fontWeight(part == most ? .bold : nil)
                        Text(name).font(.custom("Inter-Medium", size: 11, relativeTo: .caption2)).foregroundStyle(Color(palette.textSecondary)).lineLimit(1).minimumScaleFactor(0.7)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Listening clock. You listen most around \(peak). " + zip(names, parts).map { "\($0) \($1)%" }.joined(separator: ", ") + ".")
        .statsCard()
    }

    private func days(_ now: ListeningReader.Numbers, _ today: Day) -> some View {
        func fact(_ name: String, _ value: String) -> some View {
            VStack(alignment: .leading, spacing: 2) {
                Text(value).stashFont(.titleSmall)
                Text(name).font(.custom("Inter-Medium", size: 11, relativeTo: .caption2)).foregroundStyle(Color(palette.textSecondary))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
        }
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                fact("Current streak", HeardWords.count(now.streak, "day"))
                fact("Longest streak", HeardWords.count(now.longest, "day"))
                fact("Days listened", "\(now.daysHeard)")
            }
            if let busiest = now.busiest {
                Button { place = .history(busiest.day) } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Busiest day").font(.custom("Inter-Medium", size: 11, relativeTo: .caption2)).foregroundStyle(Color(palette.textSecondary))
                            Text(HeardWords.date(busiest.day, today: today)).stashFont(.section)
                        }
                        Spacer(minLength: 8)
                        Text(HeardWords.summary(busiest)).stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary))
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(Color(palette.glass), in: RoundedRectangle(cornerRadius: 10))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            if !now.calendar.isEmpty { HeatMap(weeks: now.calendar) { place = .history($0) }.accessibilityElement(children: .ignore).accessibilityLabel("Calendar of listening days, \(now.daysHeard) days with listens.") }
        }
        .statsCard()
    }

    private func highlights(_ now: ListeningReader.Numbers, _ today: Day) -> some View {
        func line(_ name: String, _ title: String, _ note: String, _ heard: Heard?) -> some View {
            HStack(spacing: 12) {
                SongCover(track: track(heard), side: 52)
                VStack(alignment: .leading, spacing: 2) {
                    Text(name).font(.custom("Inter-Medium", size: 11, relativeTo: .caption2)).foregroundStyle(album.ink)
                    Text(title).stashFont(.section)
                    Text(note).stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary))
                }
                .lineLimit(1)
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
            .accessibilityElement(children: .combine)
        }
        return VStack(alignment: .leading, spacing: 20) {
            if let song = now.onRepeat {
                Button { place = .history(now.onRepeatDay) } label: { line("On repeat", song.title, "\(HeardWords.count(song.plays, "time")) on \(HeardWords.shortDate(now.onRepeatDay, today: today))", song) }.buttonStyle(.plain)
            }
            if now.new > 0 { line("New to you", HeardWords.count(now.new, "new song"), now.bestNew.map { "Best find: \($0.title) · \($0.artist)" } ?? "First heard in this period", now.bestNew) }
        }
        .statsCard()
    }
}

/// One genre: its name and its share, over a bar as long as that is next to the strongest one's.
struct GenreBar: View {
    let genre: Genres.Share
    let of: Double
    let isFirst: Bool
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                Text(genre.name).stashFont(.section).lineLimit(1)
                Spacer(minLength: 0)
                Text(Genres.percent(genre.share)).stashFont(.label).foregroundStyle(Color(palette.textSecondary))
            }
            GeometryReader { room in
                Capsule().fill(Color(palette.glassBorderBright)).overlay(alignment: .leading) {
                    Capsule().fill(album.accent.opacity(isFirst ? 1 : 0.6)).frame(width: room.size.width * max(0.02, of > 0 ? genre.share / of : 0))
                }
            }
            .frame(height: 6)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(genre.name), \(Genres.percent(genre.share)) of your listening")
    }
}

private extension View {
    /// A card with the page's margins round it.
    func statsCard() -> some View { padding(16).frame(maxWidth: .infinity, alignment: .leading).glassCard().padding(.horizontal, 20) }
}

/// The hours of a day as a dial, midnight at the top: each as long as its share of the busiest one, which is lit.
struct ListenClock: View {
    let hours: [Int]
    let peak: Int?
    /// At the top, the right, the bottom and the left.
    let labels: [String]
    private static let sides: [Alignment] = [.top, .trailing, .bottom, .leading]
    let value: String
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album
    @ScaledMetric(relativeTo: .caption2) private var room = 42.0

    var body: some View {
        let ring = Color(palette.glassBorderBright), accent = album.accent
        ZStack {
            Canvas { context, size in draw(in: context, size, ring: ring, accent: accent) }
            VStack(spacing: 0) {
                Text("Peak").font(.custom("Inter-Medium", size: 11, relativeTo: .caption2)).foregroundStyle(Color(palette.textTertiary))
                Text(value).stashFont(.title)
            }
            ForEach(Self.sides.indices, id: \.self) { side in
                Text(labels[side]).font(.custom("Inter-Medium", size: 11, relativeTo: .caption2)).foregroundStyle(Color(palette.textTertiary)).lineLimit(1).fixedSize()
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: Self.sides[side])
            }
        }
        .aspectRatio(1, contentMode: .fit)
    }

    /// Every type spelled out: older Xcodes give up on it otherwise.
    private func draw(in context: GraphicsContext, _ size: CGSize, ring: Color, accent: Color) {
        let middle = CGPoint(x: size.width / 2, y: size.height / 2)
        let longest: CGFloat = min(size.width, size.height) / 2 - room, inner: CGFloat = longest * 0.46, most = CGFloat(max(hours.max() ?? 0, 1))
        let width: CGFloat = 2 * .pi * inner / 24 * 0.52, radius: CGFloat = inner - width
        let circle = CGRect(x: middle.x - radius, y: middle.y - radius, width: 2 * radius, height: 2 * radius)
        context.stroke(Path(ellipseIn: circle), with: .color(ring), lineWidth: 1)
        for (hour, plays) in hours.enumerated() {
            let angle: CGFloat = CGFloat(hour) / 24 * 2 * .pi - .pi / 2, long: CGFloat = (longest - inner) * CGFloat(plays) / most
            let end: CGFloat = inner + max(0.5, long), across: CGFloat = cos(angle), down: CGFloat = sin(angle)
            var line = Path()
            line.move(to: CGPoint(x: middle.x + across * inner, y: middle.y + down * inner))
            line.addLine(to: CGPoint(x: middle.x + across * end, y: middle.y + down * end))
            let colour = plays == 0 ? ring : accent.opacity(hour == peak ? 1 : 0.5)
            context.stroke(line, with: .color(colour), style: StrokeStyle(lineWidth: width, lineCap: .round))
        }
    }
}

/// A square for each day, a column for each week. It opens on the latest weeks.
private struct HeatMap: View {
    let weeks: [[Days.Square?]]
    let tap: (Day) -> Void
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album
    /// How strongly a level is filled.
    static let fill = [0, 0.22, 0.42, 0.70, 1]

    var body: some View {
        ScrollViewReader { scroll in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(Array(weeks.enumerated()), id: \.offset) { n, week in
                        VStack(spacing: 4) {
                            ForEach(0..<7, id: \.self) { d in
                                let shape = RoundedRectangle(cornerRadius: 4)
                                if let square = week[d] {
                                    shape.fill(square.level == 0 ? Color(palette.text).opacity(0.06) : album.accent.opacity(Self.fill[square.level])).frame(width: 18, height: 18)
                                        .onTapGesture { if square.plays > 0 { tap(square.day) } }
                                } else { Color.clear.frame(width: 18, height: 18) }
                            }
                        }
                        .id(n)
                    }
                }
            }
            .onAppear { scroll.scrollTo(weeks.count - 1, anchor: .trailing) }
        }
        .environment(\.layoutDirection, .leftToRight)
    }
}
