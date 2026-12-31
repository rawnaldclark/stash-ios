import StashKit
import SwiftUI

/// What was listened to, as the screens show it: Home's section, Your listening, the top lists and History (Android's feature/listening).
@MainActor @Observable
final class Listening {
    /// What Home shows; nil while nothing has been played.
    private(set) var glance: ListeningReader.Glance?
    /// The songs that Home shows of it, by their ids.
    private var songs: [Int64: Track] = [:]
    /// The most played song of the last 30 days, for its cover.
    private(set) var top: Track?
    /// The most played song of the recap that Home offers.
    private(set) var recapCover: Track?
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
    /// What asks Last.fm for the artists' genres: the library's file. Nil in a build without something to ask with.
    typealias Make = @MainActor (_ library: String) throws -> GenreFinder
    @ObservationIgnored private let make: Make?
    @ObservationIgnored private var finder: GenreFinder?
    /// What reads the recaps of the listener's Last.fm page. Nil in a build that can't.
    @ObservationIgnored private let history: LastFmHistory?
    /// The Last.fm account that is connected now.
    @ObservationIgnored var lastFm: () -> LastFm.Session? = { nil }

    init(library: Library, defaults: UserDefaults = .standard, history: LastFmHistory? = nil, make: Make? = nil) {
        self.library = library
        self.defaults = defaults
        self.history = history
        self.make = make
        isPaused = defaults.bool(forKey: "historyPaused")
        open()
    }

    /// Opens the library when that didn't work before: see `StashApp.openAgain`.
    func open() {
        let path = library.folder.appending(path: "library.db").path(percentEncoded: false)
        if reader == nil { reader = try? ListeningReader(path: path) }
        if finder == nil { finder = try? make?(path) }
    }

    /// The one this build can have.
    static func built(_ library: Library) -> Listening {
        let keys = LastFmKeys.built()
        return Listening(library: library, history: keys.map { history(of: library, keys: $0, send: Journal.shared.noting("recaps", unnamed: true, Downloads.plain)) },
                         make: keys.map { keys in { try GenreFinder(path: $0, keys: keys, send: Journal.shared.noting("genres", unnamed: true, Downloads.plain)) } })
    }
    /// It keeps what it read beside the library.
    static func history(of library: Library, keys: LastFmKeys, send: @escaping Send) -> LastFmHistory {
        LastFmHistory(library: library.folder.appending(path: "library.db").path(percentEncoded: false), folder: library.folder.appending(path: "lastfm"), keys: keys, send: send)
    }

    // MARK: Last.fm's recaps

    /// The recaps that the listener's Last.fm page has. None without an account, and none when it can't be read: the row just isn't there.
    func lastFmRecaps() async -> [Recaps.Past] {
        guard let history, let session = lastFm() else { return [] }
        return (try? await history.recaps(of: session)) ?? []
    }
    /// Throws `LastFmTrouble`. [told] hears how far it is.
    func lastFmRecap(_ period: RecapPeriod, _ told: @escaping @MainActor @Sendable (LastFmStep) -> Void) async throws -> LastFmRecap {
        guard let history, let session = lastFm() else { throw LastFmTrouble.signedOut }
        return try await history.recap(period, of: session) { await told($0) }
    }
    /// The account has gone, and what was read of it goes too.
    func forgetLastFm() { Task { await history?.forget() } }

    // MARK: Genres

    /// Asks for the genres of artists that were heard since. A page that shows them has it at once; [unasked], nobody waits for it: once a day, and on Wi-Fi.
    /// [library]: also those of the library that were never heard, for its songs by genre.
    func findGenres(unasked: Bool = false, library: Bool = false, isOnWifi: @escaping @Sendable () async -> Bool = { await AutoSync.isOnWifi() }) async {
        guard let finder else { return }
        if unasked {
            guard defaults.integer(forKey: "genresDay") != today, await isOnWifi() else { return }
            defaults.set(today, forKey: "genresDay")
        }
        await finder.look(library: library) { [weak self] in await self?.foundGenres() }
    }
    private func foundGenres() { changes += 1 }
    /// What the Library's sorts and filters ask of the library.
    func facts(plays: Bool, services: Bool, genres: Bool) async -> SongFacts { await ask { reader, _ in try await reader.facts(plays: plays, services: services, genres: genres) } ?? SongFacts() }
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
        guard found != glance || songs.isEmpty else { return }
        var ids: [Int64] = (found?.last ?? []).compactMap(\.track)
        for covers in (found?.covers ?? [:]).values { ids += covers }
        ids += [found?.top?.track, found?.recap?.song?.track].compactMap { $0 }
        songs = library.songs(ids)
        top = found?.top?.track.flatMap { songs[$0] }
        recapCover = found?.recap?.song?.track.flatMap { songs[$0] }
        glance = found
    }

    /// The song heard last that is still there.
    var latest: Track? { glance?.last.lazy.compactMap { $0.track.flatMap { self.songs[$0] } }.first }

    func numbers(_ span: Span) async -> ListeningReader.Numbers? { await ask { try await $0.numbers(span, today: $1) } }
    func listened(_ span: Span) async -> ListeningReader.Top? { await ask { try await $0.top(span, today: $1) } }
    /// Nil when there are too few plays for it.
    func recap(_ period: RecapPeriod) async -> RecapStory? { await ask { try await $0.recap(period, today: $1) } ?? nil }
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
    func clear(_ days: ClosedRange<Day>?) async { await take(all: days == nil) { if let days { try await $0.remove(days) } else { try await $0.removeAll() } } }
    /// Told when plays were taken out, and whether that was all of them: what Home made from them goes too.
    @ObservationIgnored var onTaken: (_ all: Bool) -> Void = { _ in }

    /// Only this phone's own copy goes, and with it these plays in the songs' numbers.
    private func take(_ words: String? = nil, all: Bool = false, _ work: @Sendable (ListeningReader) async throws -> Int) async {
        guard let plays = await ask({ reader, _ in try await work(reader) }) else { return library.message = "Couldn't clear your history. Try again." }
        library.message = plays == 0 ? "Nothing to clear" : words ?? "Cleared \(HeardWords.count(plays, "play"))"
        library.countAgain()
        if plays > 0 { onTaken(all) }
        changed()
    }

    nonisolated static let kept = "This doesn't remove anything already sent to Last.fm or ListenBrainz."

    // MARK: Playing

    nonisolated static let noneHere = "None of these songs are downloaded. Connect to play them."

    /// Plays what was heard, from one of the songs or from the top. Offline only what is on this phone plays, and the reason is said when nothing does.
    /// [tapped]: the listener chose this very place in the list, so no other song plays instead.
    func play(_ tracks: [Track], tapped: Int? = nil, isOnline: Bool, isShuffled: Bool = false, none: String = Listening.noneHere, as list: PlayedFrom = .alone, on player: Player) {
        func isHere(_ track: Track) -> Bool { isOnline || track.stream == nil }
        if let tapped, !isHere(tracks[tapped]) { return library.message = "No internet connection, and this song isn't downloaded." }
        let here = tracks.filter(isHere)
        guard !here.isEmpty else { return library.message = none }
        if isShuffled { return player.shuffle(here) }
        player.setShuffled(false)
        player.play(here, from: tapped.map { tracks[..<$0].filter(isHere).count } ?? 0, as: list)
    }

    // MARK: Home's rail

    /// One of the things heard last: an album, a playlist, a mix, Liked Songs or a song.
    struct Card: Identifiable {
        let recent: Recent
        /// The song of its latest play.
        let track: Track
        let title, line: String
        /// A list's first covers, no two the same: four make a mosaic.
        var covers: [Track] = []
        var isList = false
        var id: String { recent.id }
    }

    /// [playlists] and [mixes]: those that are there now. What was heard from others counts by its songs.
    func cards(_ playlists: [Playlist], _ mixes: Mixes, likes: [Int64]) -> [Card] {
        let lists = Dictionary(playlists.map { (String($0.id), $0) }, uniquingKeysWith: { a, _ in a }), made = Dictionary(mixes.all.map { (PlayedFrom.mix($0).id ?? "", $0) }, uniquingKeysWith: { a, _ in a })
        let found = Recent.cards(glance?.last ?? [], most: 40) { from in
            from.kind == .playlist || from.kind == .mix ? from.page != nil || from.id.map { lists[$0] != nil || made[$0] != nil } == true : true
        }
        func line(_ count: Int) -> String { "Playlist · \(HeardWords.count(count, "song"))" }
        return Array(found.compactMap { one -> Card? in
            guard let track = songs[one.track] else { return nil }
            switch one.from.kind {
            case .album:
                let artist = one.from.artist ?? ""
                return Card(recent: one, track: track, title: one.from.name ?? track.album, line: "Album · \(artist.isEmpty ? track.artist : artist)")
            case .liked:
                let all = library.songs.liked(and: likes)
                return Card(recent: one, track: track, title: "Liked Songs", line: line(all.count), covers: Self.covers(all), isList: true)
            case .playlist, .mix:
                if let list = one.from.id.flatMap({ lists[$0] }) {
                    return Card(recent: one, track: track, title: list.name, line: line(list.count), covers: (glance?.covers[list.id] ?? []).compactMap { songs[$0] }, isList: true)
                }
                // One of YouTube Music's own, which was looked up.
                if one.from.page != nil {
                    let by = one.from.artist ?? ""
                    return Card(recent: one, track: track, title: one.from.name ?? "Playlist", line: by.isEmpty ? "Playlist" : "Playlist · \(by)", covers: [track], isList: true)
                }
                guard let mix = one.from.id.flatMap({ made[$0] }) else { return nil }
                return Card(recent: one, track: track, title: mix.name, line: line(mix.songs.count), covers: Self.covers(mixes.tracks(of: mix)), isList: true)
            default: return Card(recent: one, track: track, title: track.title, line: "Song · \(track.artist)")
            }
        }.prefix(Self.railLimit))
    }

    static func covers(_ tracks: [Track], most: Int = 4) -> [Track] {
        var seen = Set<String>(), covers: [Track] = []
        for track in tracks where covers.count < most { if let art = track.art, seen.insert(art).inserted { covers.append(track) } }
        return covers
    }

    /// A tap on one that doesn't play now. A list plays from its start, or goes on where it was paused; a song has the rail's other songs around it.
    func play(_ card: Card, among cards: [Card], _ sync: SyncModel, _ mixes: Mixes, _ catalog: Catalog, isOnline: Bool, on player: Player) async {
        guard let key = card.recent.from.key else {
            let songs = cards.filter { $0.recent.from.key == nil }
            return play(songs.map(\.track), tapped: songs.firstIndex { $0.id == card.id }, isOnline: isOnline, on: player)
        }
        if player.queue.current?.from.key == key { return player.resume() }
        let found = await songs(of: card.recent.from, sync, mixes, catalog, isOnline: isOnline)
        play(found, isOnline: isOnline, none: isOnline ? "Its songs aren't available anymore." : Self.noneHere, as: card.recent.from, on: player)
    }

    /// What a list has now, in its page's order.
    func songs(of list: PlayedFrom, _ sync: SyncModel, _ mixes: Mixes, _ catalog: Catalog, isOnline: Bool) async -> [Track] {
        switch list.kind {
        case .album:
            if isOnline, let page = list.page, let found = try? await catalog.album(page), !found.songs.isEmpty { return library.file(found.songs) }
            return library.songs.byAlbum().first { PlayedFrom.album($0.name, $0.artist ?? "").key == list.key }?.tracks.sorted(by: .album) ?? []
        case .liked: return library.songs.liked(and: sync.serviceLikes)
        case .playlist, .mix:
            if let page = list.page { return isOnline ? library.file((try? await catalog.album(page))?.songs ?? []) : [] }
            if let mix = mixes.all.first(where: { PlayedFrom.mix($0).id == list.id }) { return mixes.tracks(of: mix) }
            guard let id = list.id.flatMap({ Int64($0) }) else { return [] }
            let found = await sync.songs(in: id), here = Dictionary(library.songs.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            return found.compactMap { song in song.trackID.flatMap { here[$0] } ?? (isOnline ? here[-song.id] ?? Track(streaming: song) : nil) }
        default: return []
        }
    }

    /// The library's own page of an artist or an album that was heard; nil when none of its songs are there any more.
    func group(of heard: Heard, isAlbum: Bool) -> SongGroup? {
        isAlbum ? library.songs.byAlbum().first { $0.id == heard.id } : library.songs.songs(of: heard.title)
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
    var sides: CGFloat = 20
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
            .padding(.horizontal, sides)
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
