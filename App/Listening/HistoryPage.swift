import StashKit
import SwiftUI

/// Every play, the latest first, as far as it has been read: it grows page by page, both ways after a jump to a day (Android's HistoryViewModel).
@MainActor @Observable
final class HistoryList {
    private(set) var plays: [Play] = [] { didSet { days = Dictionary(grouping: plays, by: \.day).map { Section(day: $0, plays: $1) }.sorted { $0.day > $1.day } } }
    struct Section: Identifiable { let day: Day, plays: [Play]; var id: Day { day } }
    private(set) var days: [Section] = []
    /// The songs of these plays that are still there.
    private(set) var songs: [Int64: Track] = [:]
    /// How much was heard on every day there is.
    private(set) var counts: [Day: DayCount] = [:]
    private(set) var hasOlder = false
    private(set) var hasNewer = false
    private(set) var isRead = false
    private(set) var words = ""

    @ObservationIgnored private let listening: Listening
    /// Goes up with each list that is begun: a page that comes in after that is dropped.
    @ObservationIgnored private var number = 0
    @ObservationIgnored private var isReading = false
    private static let page = 200

    init(_ listening: Listening) { self.listening = listening }

    /// Begins at the latest play, or at the last one of a day.
    func begin(_ words: String = "", from day: Day? = nil) async {
        number += 1
        let mine = number
        if counts.isEmpty { await count() }
        let found = day == nil ? await listening.page(before: nil, words) : await listening.page(from: day!, words)
        guard mine == number, !Task.isCancelled else { return }
        self.words = words
        let all = found ?? []
        songs = listening.library.songs(all.compactMap(\.track))
        plays = all
        hasOlder = all.count >= Self.page
        hasNewer = false
        isRead = true
        if day != nil, let first = all.first { hasNewer = await listening.page(after: first, words)?.isEmpty == false && mine == number }
    }

    func count() async { counts = Dictionary((await listening.dayCounts() ?? []).map { ($0.day, $0) }, uniquingKeysWith: { a, _ in a }) }

    func older() async {
        guard hasOlder, !isReading, let last = plays.last else { return }
        isReading = true
        defer { isReading = false }
        let mine = number, found = await listening.page(before: last, words) ?? []
        guard mine == number else { return }
        songs.merge(listening.library.songs(found.compactMap(\.track))) { _, new in new }
        plays += found
        hasOlder = found.count >= Self.page
    }

    /// Reads the plays that follow the first one here. True when there were any.
    @discardableResult
    func newer() async -> Bool {
        guard !isReading else { return false }
        guard let first = plays.first else { await begin(words); return !plays.isEmpty }
        isReading = true
        defer { isReading = false }
        let mine = number, found = await listening.page(after: first, words) ?? []
        guard mine == number else { return false }
        hasNewer = found.count >= Self.page
        guard !found.isEmpty else { return false }
        songs.merge(listening.library.songs(found.compactMap(\.track))) { _, new in new }
        plays = found.reversed() + plays
        return true
    }

    /// A play has come, or gone.
    func changed() async {
        await count()
        if !hasNewer { await newer() }
    }

    func remove(_ play: Play) async {
        await listening.remove(play)
        plays.removeAll { $0.id == play.id }
        await count()
    }

    func remove(day: Day) async {
        await listening.remove(day: day)
        plays.removeAll { $0.day == day }
        await count()
        if plays.isEmpty { await begin(words) }
    }

    /// The list as a queue: from the play that was tapped down through the earlier ones, with a few before it. A song that was heard several times in a row is there once.
    func queue(from play: Play) -> (songs: [Track], at: Int)? {
        guard let at = plays.firstIndex(where: { $0.id == play.id }) else { return nil }
        return Self.queue(Array(plays[max(0, at - 50)..<min(plays.count, at + 501)]), songs, from: play)
    }

    static func queue(_ plays: [Play], _ songs: [Int64: Track], from play: Play?) -> (songs: [Track], at: Int)? {
        var queue: [Track] = [], at: Int?
        for one in plays {
            guard let track = one.track.flatMap({ songs[$0] }) else { continue }
            if queue.last?.id != track.id { queue.append(track) }
            if one.id == play?.id { at = queue.count - 1 }
        }
        if play != nil, at == nil { return nil }
        return queue.isEmpty ? nil : (queue, at ?? 0)
    }
}

/// History (Android's HistoryScreen): every play under its day. A tap plays on from there; the dots have the song's menu and "Remove from history".
struct HistoryPage: View {
    /// Where it opens; nil is the latest play.
    let day: Day?
    @Environment(Listening.self) private var listening
    @Environment(Player.self) private var player
    @Environment(Streams.self) private var streams
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album
    @Environment(\.dismiss) private var dismiss
    @State private var list: HistoryList?
    @State private var isSearching = false
    @State private var query = ""
    @State private var picksDay = UserDefaults.standard.string(forKey: "sheet") == "calendar"
    @State private var removing: Day?
    @FocusState private var isTyping: Bool

    var body: some View {
        let today = listening.today
        ScrollViewReader { scroll in
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    IconButton("chevron.left", "Back", size: 19) { dismiss() }
                    Text("History").stashFont(.title).accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 0)
                    IconButton(isSearching ? "xmark" : "magnifyingglass", isSearching ? "Close search" : "Search history", size: 18) {
                        if isSearching { query = "" }
                        isSearching.toggle()
                        isTyping = isSearching
                    }
                    IconButton("calendar", "Jump to a day", size: 18) { picksDay = true }.disabled(list?.counts.isEmpty != false)
                }
                .padding(.horizontal, 4)
                .padding(.vertical, 8)
                if isSearching { field }
                if let list { plays(list, today, scroll) } else { Spacer() }
            }
            .overlay(alignment: .top) {
                if list?.hasNewer == true {
                    Button { Task { await list?.begin(query) } } label: {
                        Label("Back to today", systemImage: "arrow.up").stashFont(.label).foregroundStyle(album.onAccent).padding(.horizontal, 16).frame(minHeight: 36).background(album.accent, in: Capsule())
                    }
                    .buttonStyle(Pressed())
                    .shadow(radius: 4)
                    .padding(.top, 112)
                }
            }
            .sheet(isPresented: $picksDay) {
                if let list {
                    DayPicker(counts: list.counts, today: today) { day in
                        picksDay = false
                        Task { await jump(to: day, scroll) }
                    }
                    .followsAlbum(of: player).stashTheme()
                }
            }
        }
        .background(Color(palette.background).ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .task(id: query) {
            guard let list else {
                let new = HistoryList(listening)
                await new.begin(from: day)
                return list = new
            }
            // Not at every letter: words that nothing has make it read everything.
            if !query.isEmpty { try? await Task.sleep(for: .milliseconds(250)) }
            guard !Task.isCancelled, query != list.words else { return }
            await list.begin(query)
        }
        .onChange(of: listening.changes) { Task { await list?.changed() } }
        .alert("Remove \(removing.map { HeardWords.day($0, today: today) } ?? "") from your history?", isPresented: Binding { removing != nil } set: { if !$0 { removing = nil } }, presenting: removing) { day in
            Button("Cancel", role: .cancel) {}
            Button("Remove", role: .destructive) { Task { await list?.remove(day: day) } }
        } message: { day in
            Text((list?.counts[day].map { "Its \(HeardWords.count($0.plays, "play")) leave this phone's listening history. " } ?? "") + Listening.kept)
        }
    }

    private func jump(to day: Day, _ scroll: ScrollViewProxy) async {
        guard let list else { return }
        // A day that is in what has been read is only scrolled to.
        if !list.days.contains(where: { $0.day == day }) { await list.begin(query, from: day) }
        if let there = list.days.first(where: { $0.day <= day })?.plays.first { scroll.scrollTo(there.id, anchor: .center) }
    }

    private var field: some View {
        HStack(spacing: 12) {
            Image(systemName: "magnifyingglass").foregroundStyle(Color(palette.textTertiary)).accessibilityHidden(true)
            TextField("", text: $query, prompt: Text("Search your history").foregroundStyle(Color(palette.textTertiary))).stashFont(.body).focused($isTyping).autocorrectionDisabled().submitLabel(.done)
                .accessibilityLabel("Search your history")
            if !query.isEmpty {
                Button { query = "" } label: { Image(systemName: "xmark").frame(width: 32, height: 32) }.foregroundStyle(Color(palette.textTertiary)).accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 52)
        .background(Color(palette.glass), in: RoundedRectangle(cornerRadius: 16))
        .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(Color(palette.glassBorder)) }
        .padding(.horizontal, 20)
        .padding(.bottom, 8)
    }

    private func plays(_ list: HistoryList, _ today: Day, _ scroll: ScrollViewProxy) -> some View {
        List {
            if listening.isPaused { paused.songRow() }
            if list.isRead, list.plays.isEmpty {
                if !query.isEmpty {
                    Text("No listens match “\(query.trimmingCharacters(in: .whitespaces))”").stashFont(.body).foregroundStyle(Color(palette.textSecondary)).multilineTextAlignment(.center).frame(maxWidth: .infinity).padding(.vertical, 40).songRow()
                } else if !listening.isPaused { start.songRow() }
            }
            if list.hasNewer {
                Button {
                    let first = list.plays.first?.id
                    Task { if await list.newer(), let first { scroll.scrollTo(first, anchor: .top) } }
                } label: { Text("Newer listens").stashFont(.bodyStrong).foregroundStyle(album.ink).frame(maxWidth: .infinity, minHeight: 44) }
                .songRow()
            }
            ForEach(list.days) { section in
                Section {
                    ForEach(section.plays) { play in
                        row(play, list).id(play.id).onAppear { if play.id == list.plays.last?.id || list.plays.suffix(30).first?.id == play.id { Task { await list.older() } } }
                    }
                } header: { header(section, list, today) }
            }
            if list.hasOlder { ProgressView().controlSize(.small).frame(maxWidth: .infinity).padding(.vertical, 12).songRow() }
        }
        .stashList()
        .listSectionSpacing(0)
    }

    /// "9:41 PM", as it was where the listener was.
    static func time(_ play: Play) -> String {
        let calendar = Calendar.current
        return (calendar.date(bySettingHour: play.minute / 60, minute: play.minute % 60, second: 0, of: calendar.noon(of: play.day)) ?? play.startedAt).formatted(date: .omitted, time: .shortened)
    }

    @ViewBuilder private func row(_ play: Play, _ list: HistoryList) -> some View {
        if let track = play.track.flatMap({ list.songs[$0] }) {
            SongRow(track: track, time: Self.time(play), forget: { Task { await list.remove(play) } }) {
                if let queue = list.queue(from: play) { listening.play(queue.songs, tapped: queue.at, isOnline: streams.isOnline, on: player) }
            }
        } else {
            // The song is gone from the library; that it was heard isn't.
            HStack(spacing: 12) {
                Cover(name: nil, side: 48)
                VStack(alignment: .leading, spacing: 2) {
                    Text(play.title).stashFont(.body)
                    Text(play.artist).stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary))
                }
                .lineLimit(1)
                Spacer(minLength: 0)
                Text(Self.time(play)).stashFont(.bodySmall).foregroundStyle(Color(palette.textTertiary)).padding(.trailing, 40)
            }
            .opacity(0.55)
            .contentShape(Rectangle())
            .contextMenu { ForgetButton { Task { await list.remove(play) } } }
            .accessibilityElement(children: .combine)
            .accessibilityHint("Not in your library any more")
            .songRow()
        }
    }

    private func header(_ section: HistoryList.Section, _ list: HistoryList, _ today: Day) -> some View {
        let name = HeardWords.day(section.day, today: today)
        return HStack(spacing: 10) {
            Capsule().fill(album.accent).frame(width: 3, height: 16).accessibilityHidden(true)
            // While searching, the day's own numbers would read as those of what was found.
            (Text(name).font(StashFont.section.font).foregroundStyle(Color(palette.text))
                + Text(query.isEmpty ? list.counts[section.day].map { "  ·  \(HeardWords.summary($0))" } ?? "" : "").font(StashFont.bodySmall.font).foregroundStyle(Color(palette.textSecondary)))
                .lineLimit(1)
            Spacer(minLength: 0)
            Menu {
                Button("Play this day", systemImage: "play.fill") { play(section.day) }
                Button("Remove this day", systemImage: "trash", role: .destructive) { removing = section.day }
            } label: {
                Image(systemName: "ellipsis").rotationEffect(.degrees(90)).font(.system(size: 15)).foregroundStyle(Color(palette.textTertiary)).frame(width: 32, height: 40).contentShape(Rectangle())
            }
            .accessibilityLabel("\(name) options")
        }
        .textCase(nil)
        .padding(.leading, 20)
        .padding(.trailing, 12)
        .background(Color(palette.glass))
        .background(Color(palette.background))
        .listRowInsets(EdgeInsets())
    }

    /// The day from its first song on.
    private func play(_ day: Day) {
        Task {
            let plays = await listening.plays(on: day), songs = listening.library.songs(plays.compactMap(\.track)), queue = HistoryList.queue(plays, songs, from: nil)
            listening.play(queue?.songs ?? [], isOnline: streams.isOnline, none: "None of this day's songs are downloaded. Connect to play them.", on: player)
        }
    }

    private var paused: some View {
        HStack(spacing: 12) {
            Image(systemName: "pause.circle").font(.system(size: 18)).foregroundStyle(Color(Palette.warning)).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("History is paused").stashFont(.section)
                Text("New listens aren't saved or scrobbled.").stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary))
            }
            Spacer(minLength: 0)
            Button("Resume") { listening.isPaused = false }.stashFont(.bodyStrong).foregroundStyle(album.ink).frame(minHeight: 44)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .glassCard()
    }

    private var start: some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: "clock.arrow.circlepath").font(.system(size: 20)).foregroundStyle(album.ink).frame(width: 44, height: 44).background(album.accent.opacity(0.16), in: RoundedRectangle(cornerRadius: 12)).padding(.bottom, 8).accessibilityHidden(true)
            Text("Your history starts here").stashFont(.titleSmall)
            Text("Every song you listen to lands here, newest first. A song counts once you've heard half of it: at least 30 seconds, at most 4 minutes.").stashFont(.body).foregroundStyle(Color(palette.textSecondary))
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard()
    }
}

/// A row of a song's menu in History.
struct ForgetButton: View {
    let action: () -> Void
    var body: some View { Button("Remove from history", systemImage: "minus.circle", action: action) }
}

/// Jump to a day: a month at a time, each day the darker the more was heard on it (Android's calendar sheet).
struct DayPicker: View {
    let counts: [Day: DayCount]
    let today: Day
    let pick: (Day) -> Void
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album

    /// A day's level by the quarters of this listener's own days, so that a light listener's busy day still reads as busy.
    static func level(_ plays: Int, _ sorted: [Int]) -> Int {
        guard plays > 0, !sorted.isEmpty else { return 0 }
        let last = Double(sorted.count - 1), quarters: [Double] = [0.25, 0.5, 0.75]
        let bounds: [Int] = quarters.map { sorted[Int(last * $0)] }
        return 1 + bounds.filter { plays > $0 }.count
    }

    var body: some View {
        let sorted = counts.values.map(\.plays).filter { $0 > 0 }.sorted()
        VStack(spacing: 12) {
            MonthPages(counts: counts, today: today) { day in
                let plays = counts[day]?.plays ?? 0, level = Self.level(plays, sorted)
                DayCell(day: day, today: today, plays: plays, fill: album.accent.opacity(Self.fill[level]), ink: level == 0 ? Color(palette.textTertiary) : level > 2 ? album.onAccent : Color(palette.text), isStrong: level > 0) { pick(day) }
                    .disabled(plays == 0)
            }
            HStack(spacing: 4) {
                Text("Tap a day to jump to it").stashFont(.bodySmall)
                Spacer(minLength: 8)
                Text("Less")
                ForEach(1..<5) { RoundedRectangle(cornerRadius: 3).fill(album.accent.opacity(Self.fill[$0])).frame(width: 12, height: 12) }
                Text("More")
            }
            .font(.custom("Inter-Medium", size: 11, relativeTo: .caption2))
            .foregroundStyle(Color(palette.textTertiary))
        }
        .calendarSheet(height: 520)
    }

    private static let fill = [0, 0.22, 0.42, 0.70, 1]
}

/// The days to clear: one tap is one day, a second one ends the range, and a third begins again (Android's ClearRangePicker).
struct DaysPicker: View {
    let counts: [Day: DayCount]
    let today: Day
    let pick: (ClosedRange<Day>) -> Void
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album
    @Environment(\.dismiss) private var dismiss
    @State private var picked: ClosedRange<Day>?

    /// What is picked after a tap on [day].
    static func picked(_ now: ClosedRange<Day>?, _ day: Day) -> ClosedRange<Day> {
        guard let now, now.count == 1, day > now.lowerBound else { return day...day }
        return now.lowerBound...day
    }

    var body: some View {
        let first = counts.keys.min() ?? today
        VStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Days to clear").stashFont(.label).foregroundStyle(Color(palette.textSecondary)).accessibilityAddTraits(.isHeader)
                Text(picked.map { HeardWords.span($0, today: today) } ?? "Pick the first and last day").stashFont(.titleSmall)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            MonthPages(counts: counts, today: today) { day in
                let isIn = picked?.contains(day) == true, isEnd = day == picked?.lowerBound || day == picked?.upperBound
                DayCell(day: day, today: today, plays: counts[day]?.plays ?? 0, fill: isEnd ? album.accent : isIn ? album.accent.opacity(0.28) : .clear, ink: isEnd ? album.onAccent : Color(day < first || day > today ? palette.textTertiary : palette.text),
                        isStrong: isIn) { picked = Self.picked(picked, day) }
                    .disabled(day < first || day > today)
                    .accessibilityAddTraits(isIn ? .isSelected : [])
            }
            HStack(spacing: 24) {
                Spacer(minLength: 0)
                Button("Cancel") { dismiss() }.foregroundStyle(Color(palette.textSecondary))
                Button("Next") { if let picked { pick(picked) } }.foregroundStyle(album.ink).disabled(picked == nil).opacity(picked == nil ? 0.5 : 1)
            }
            .stashFont(.bodyStrong)
            .frame(minHeight: 44)
        }
        .calendarSheet(height: 600)
    }
}

/// A month at a time, from the first play's to this one, with the plays it had.
private struct MonthPages<Cell: View>: View {
    let counts: [Day: DayCount]
    let today: Day
    @ViewBuilder let cell: (Day) -> Cell
    @Environment(\.palette) private var palette
    /// How many months back.
    @State private var month = 0

    private let calendar = Calendar.current

    var body: some View {
        let months = Days.months(from: counts.keys.min() ?? today, to: today, calendar), at = min(month, months.count - 1), first = months[months.count - 1 - at]
        let length = calendar.range(of: .day, in: .month, for: calendar.noon(of: first))?.count ?? 30, plays = (first..<first + length).reduce(0) { $0 + (counts[$1]?.plays ?? 0) }
        VStack(spacing: 12) {
            HStack {
                IconButton("chevron.left", "Previous month", size: 17) { month = at + 1 }.disabled(at == months.count - 1).opacity(at == months.count - 1 ? 0.35 : 1)
                VStack(spacing: 2) {
                    Text(HeardWords.month(first, calendar)).stashFont(.titleSmall)
                    Text(plays == 0 ? "No listens" : HeardWords.count(plays, "play")).stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary))
                }
                .frame(maxWidth: .infinity)
                IconButton("chevron.right", "Next month", size: 17) { month = at - 1 }.disabled(at == 0).opacity(at == 0 ? 0.35 : 1)
            }
            grid(first, length)
        }
    }

    /// Always six weeks, so that the sheet keeps its height from month to month.
    private func grid(_ first: Day, _ length: Int) -> some View {
        let lead = (calendar.component(.weekday, from: calendar.noon(of: first)) - calendar.firstWeekday + 7) % 7, names = calendar.veryShortStandaloneWeekdaySymbols
        return VStack(spacing: 4) {
            HStack(spacing: 0) {
                ForEach(0..<7, id: \.self) { Text(names[($0 + calendar.firstWeekday - 1) % 7]).font(.custom("Inter-Medium", size: 11, relativeTo: .caption2)).foregroundStyle(Color(palette.textTertiary)).frame(maxWidth: .infinity) }
            }
            .accessibilityHidden(true)
            ForEach(0..<6, id: \.self) { week in
                HStack(spacing: 0) {
                    ForEach(0..<7, id: \.self) { column in
                        let n = week * 7 + column - lead
                        Group { if (0..<length).contains(n) { cell(first + n) } else { Color.clear } }.frame(maxWidth: .infinity).frame(height: 44)
                    }
                }
            }
        }
    }
}

/// One day of a month: today has a ring.
private struct DayCell: View {
    let day, today: Day
    let plays: Int
    let fill, ink: Color
    let isStrong: Bool
    let tap: () -> Void
    @Environment(\.album) private var album

    var body: some View {
        Button(action: tap) {
            Text("\(Calendar.current.component(.day, from: Calendar.current.noon(of: day)))").stashFont(isStrong ? .bodyStrong : .body).foregroundStyle(ink).minimumScaleFactor(0.6).lineLimit(1)
                .frame(width: 38, height: 38)
                .background(fill, in: Circle())
                .overlay { if day == today { Circle().strokeBorder(album.ink, lineWidth: 1.5) } }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(HeardWords.date(day, today: today)), \(plays == 0 ? "no listens" : HeardWords.count(plays, "play"))")
    }
}

private struct CalendarSheet: ViewModifier {
    let height: CGFloat
    @Environment(\.palette) private var palette
    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 20)
            .padding(.top, 24)
            .frame(maxHeight: .infinity, alignment: .top)
            .foregroundStyle(Color(palette.text))
            .presentationDetents([.height(height), .large])
            .presentationDragIndicator(.visible)
            .presentationBackground(Color(palette.elevated))
    }
}

private extension View { func calendarSheet(height: CGFloat) -> some View { modifier(CalendarSheet(height: height)) } }
