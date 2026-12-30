import Foundation
import Observation
import StashKit

/// What was listened to, as the screens show it: Home's section, Your listening, the top lists and History (Android's feature/listening).
@MainActor @Observable
final class Listening {
    /// What Home shows; nil while nothing has been played.
    private(set) var glance: ListeningReader.Glance?
    /// The songs heard last, each once.
    private(set) var recent: [Track] = []
    /// The most played song of the last 30 days, for its cover.
    private(set) var top: Track?
    /// Goes up each time a play comes or goes, so that a page that is open reads again.
    private(set) var changes = 0
    /// Settings › Library & Storage: nothing that plays is kept, and nothing is sent to Last.fm or ListenBrainz.
    var isPaused: Bool { didSet { defaults.set(isPaused, forKey: "historyPaused") } }
    /// Which page of its own a tap on Home opens.
    enum Place: Hashable {
        case numbers(Span), top(TopPage.Kind, Span), history(Day?), group(SongGroup)

        /// `-page numbers`, `top` or `plays`: what a screenshot wants to see.
        static var asked: Place? {
            switch UserDefaults.standard.string(forKey: "page") {
            case "numbers": .numbers(.quarter)
            case "top": .top(TopPage.Kind(rawValue: UserDefaults.standard.string(forKey: "list") ?? "") ?? .songs, .month)
            case "plays": .history(nil)
            default: nil
            }
        }
    }

    /// How many covers Home's rail has.
    private static let railLimit = 12

    @ObservationIgnored let library: Library
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var reader: ListeningReader?

    init(library: Library, defaults: UserDefaults = .standard) {
        self.library = library
        self.defaults = defaults
        isPaused = defaults.bool(forKey: "historyPaused")
        open()
    }

    /// Opens the library when that didn't work before: see `StashApp.openAgain`.
    func open() { if reader == nil { reader = try? ListeningReader(path: library.folder.appending(path: "library.db").path(percentEncoded: false)) } }
    /// Reads the choices again: see `StashApp.openAgain`.
    func read() { isPaused = defaults.bool(forKey: "historyPaused") }

    var today: Day { Calendar.current.day(of: Date()) }

    /// A play has come or gone.
    func changed() {
        changes += 1
        Task { await load() }
    }

    /// Reads what Home shows.
    func load() async {
        let found = await ask { try await $0.glance(today: $1) } ?? nil
        guard found != glance || recent.isEmpty else { return }
        let songs = library.songs(Array((found?.recent ?? []).prefix(60)) + [found?.top?.track].compactMap { $0 })
        // One song can be in the library twice, as two services have it.
        var seen = Set<String>()
        recent = Array((found?.recent ?? []).compactMap { songs[$0] }.filter { seen.insert("\($0.artist)\u{1}\($0.title)".lowercased()).inserted }.prefix(Self.railLimit))
        top = found?.top?.track.flatMap { songs[$0] }
        glance = found
    }

    func numbers(_ span: Span) async -> ListeningReader.Numbers? { await ask { try await $0.numbers(span, today: $1) } }
    func listened(_ span: Span) async -> Listened? { await ask { try await $0.listened(span, today: $1) } }
    func dayCounts() async -> [DayCount]? { await ask { reader, _ in try await reader.dayCounts() } }
    func plays(on day: Day) async -> [Play] { await ask { reader, _ in try await reader.plays(on: day) } ?? [] }
    func page(before play: Play?, _ words: String) async -> [Play]? { await ask { reader, _ in try await reader.history(before: play, words) } }
    func page(after play: Play, _ words: String) async -> [Play]? { await ask { reader, _ in try await reader.history(after: play, words) } }
    func page(from day: Day, _ words: String) async -> [Play]? { await ask { reader, _ in try await reader.history(from: day, words) } }

    private func ask<T: Sendable>(_ work: @Sendable (ListeningReader, Day) async throws -> T) async -> T? {
        guard let reader else { return nil }
        return try? await work(reader, today)
    }

    // MARK: Taking out

    func remove(_ play: Play) async { await take("Removed from history") { try await $0.remove(play.id); return 1 } }
    func remove(day: Day) async { await take { try await $0.remove(day...day) } }
    /// Settings: some days, or everything there is with nil.
    func clear(_ days: ClosedRange<Day>?) async { await take { if let days { try await $0.remove(days) } else { try await $0.removeAll() } } }

    /// Only this phone's own copy goes, and with it these plays in the songs' numbers.
    private func take(_ words: String? = nil, _ work: @Sendable (ListeningReader) async throws -> Int) async {
        guard let plays = await ask({ reader, _ in try await work(reader) }) else { return library.message = "Couldn't clear your history. Try again." }
        library.message = plays == 0 ? "Nothing to clear" : words ?? "Cleared \(HeardWords.count(plays, "play"))"
        library.countAgain()
        changed()
    }

    nonisolated static let kept = "This doesn't remove anything already sent to Last.fm or ListenBrainz."

    // MARK: Playing

    static let noneHere = "None of these songs are downloaded. Connect to play them."

    /// Plays what was heard, from one of the songs or from the top. Offline only what is on this phone plays, and the reason is said when nothing does.
    /// [tapped]: the listener chose this very place in the list, so no other song plays instead.
    func play(_ tracks: [Track], tapped: Int? = nil, isOnline: Bool, isShuffled: Bool = false, none: String = Listening.noneHere, on player: Player) {
        func isHere(_ track: Track) -> Bool { isOnline || track.stream == nil }
        if let tapped, !isHere(tracks[tapped]) { return library.message = "No internet connection, and this song isn't downloaded." }
        let here = tracks.filter(isHere)
        guard !here.isEmpty else { return library.message = none }
        if isShuffled { return player.shuffle(here) }
        player.setShuffled(false)
        player.play(here, from: tapped.map { tracks[..<$0].filter(isHere).count } ?? 0)
    }

    /// The library's own page of an artist or an album that was heard; nil when none of its songs are there any more.
    func group(of heard: Heard, isAlbum: Bool) -> SongGroup? {
        let songs = library.songs
        return (isAlbum ? songs.byAlbum() : songs.byArtist()).first { $0.id == heard.id }
    }
}

/// How the pages say a time: the numbers big, their units small, and "about" before one that is partly a guess.
struct ListenTime: View {
    let ms: Int
    var isAbout = false
    var size: CGFloat = 28
    @Environment(\.palette) private var palette

    var body: some View {
        let words = HeardWords.time(ms).split(separator: " ")
        let time = words.reduce(Text("")) { line, word in
            word.first?.isNumber == true ? line + Text(line == Text("") ? "" : " ").font(small) + Text(word).font(.custom("SpaceGrotesk-Medium", size: size, relativeTo: .title))
                : line + Text("\u{A0}\(word)").font(small).foregroundStyle(Color(palette.textSecondary))
        }
        (isAbout && ms > 0 ? Text("about ").font(small).foregroundStyle(Color(palette.textSecondary)) + time : time)
            .accessibilityElement()
            .accessibilityLabel((isAbout && ms > 0 ? "about " : "") + HeardWords.time(ms))
    }

    private var small: Font { .custom("Inter-Medium", size: size / 2, relativeTo: .title) }
}

/// Bars over time: one is lit, the others are a step softer.
struct ListenBars: View {
    let values: [Int]
    var lit: Int?
    var height: CGFloat = 96
    let color: Color
    var tap: ((Int) -> Void)?

    var body: some View {
        let most = max(values.max() ?? 0, 1), gap: CGFloat = values.count > 40 ? 1 : values.count > 16 ? 3 : 6
        HStack(alignment: .bottom, spacing: gap) {
            ForEach(Array(values.enumerated()), id: \.offset) { n, value in
                let bar = RoundedRectangle(cornerRadius: values.count > 16 ? 2 : 4)
                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    bar.fill(value == 0 ? color.opacity(0.12) : color.opacity(n == lit ? 1 : 0.45)).frame(height: value == 0 ? 3 : max(6, height * CGFloat(value) / CGFloat(most)))
                }
                .frame(maxWidth: 28)
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
                .onTapGesture { if value > 0 { tap?(n) } }
            }
        }
        .frame(height: height)
        // A time axis reads from the oldest to the newest in every language.
        .environment(\.layoutDirection, .leftToRight)
        .accessibilityHidden(true)
    }
}

/// One line of a top list: its place, its cover, what it is and how often it was heard.
struct RankedRow<Cover: View>: View {
    let rank: Int
    let title, subtitle: String
    let heard: Heard
    var isPlaying = false
    @ViewBuilder let cover: Cover
    let tap: () -> Void
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album
    @ScaledMetric(relativeTo: .title2) private var width = 34.0

    var body: some View {
        Button(action: tap) {
            HStack(spacing: 10) {
                Text("\(rank)").font(.custom("SpaceGrotesk-Medium", size: rank >= 100 ? 17 : 20, relativeTo: .title2)).foregroundStyle(rank == 1 ? album.ink : Color(palette.textTertiary))
                    .lineLimit(1).frame(width: width)
                cover
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).stashFont(isPlaying ? .bodyStrong : .body).foregroundStyle(isPlaying ? album.ink : Color(palette.text))
                    if !subtitle.isEmpty { Text(subtitle).stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary)) }
                }
                .lineLimit(1)
                Spacer(minLength: 2)
                VStack(alignment: .trailing, spacing: 2) {
                    Text(HeardWords.count(heard.plays, "play")).stashFont(.label)
                    if heard.ms > 0 { Text(HeardWords.time(heard.ms)).stashFont(.bodySmall).foregroundStyle(Color(palette.textTertiary)) }
                }
                .lineLimit(1)
                .fixedSize()
            }
            .padding(.vertical, 7)
            .padding(.horizontal, 20)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(["Number \(rank), \(title)", subtitle, HeardWords.count(heard.plays, "play"), heard.ms > 0 ? HeardWords.time(heard.ms) : ""].filter { !$0.isEmpty }.joined(separator: ", "))
        .accessibilityAddTraits(.isButton)
    }
}

/// 7 days, 30 days, 3 months, 12 months, All time: chips in a row.
struct ChipRow<Value: Hashable>: View {
    let choices: [(Value, String)]
    @Binding var picked: Value
    @Environment(\.palette) private var palette

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 7) {
                ForEach(choices, id: \.0) { value, name in
                    let lit = value == picked
                    Button { picked = value } label: {
                        Text(name).stashFont(.bodyStrong).foregroundStyle(Color(lit ? palette.surface : palette.text)).padding(.horizontal, 16).frame(minHeight: 38)
                            .background(lit ? Color(palette.text) : .clear, in: Capsule())
                            .overlay { if !lit { Capsule().strokeBorder(Color(palette.text).opacity(0.2)) } }
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(lit ? .isSelected : [])
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 1)
        }
    }
}

extension View {
    /// Where the pages of Your listening lead.
    func listeningPlaces(_ place: Binding<Listening.Place?>) -> some View {
        navigationDestination(item: place) { place in
            switch place {
            case .numbers(let span): ListeningPage(span: span)
            case .top(let kind, let span): TopPage(kind: kind, span: span)
            case .history(let day): HistoryPage(day: day)
            case .group(let group): GroupPage(group: group)
            }
        }
    }
}
