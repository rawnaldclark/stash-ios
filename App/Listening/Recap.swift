import StashKit
import SwiftUI

/// A recap while it is told: which card is on, for how long, and what sounds under it (Android's RecapViewModel).
@MainActor @Observable
final class RecapTeller {
    let period: RecapPeriod
    let source: RecapSource
    /// "Your October so far".
    let title: String
    private(set) var story: RecapStory?
    /// The plays have been read: without a story there are too few of them.
    private(set) var isRead = false
    /// While Last.fm is read: how far that is.
    private(set) var step: LastFmStep?
    /// Why Last.fm couldn't be read.
    private(set) var trouble: LastFmTrouble?
    /// The songs that the cards are about, by their ids, and the colours of the covers that dress them.
    private(set) var songs: [Int64: Track] = [:]
    private(set) var looks: [Int64: AlbumRoles] = [:]
    private(set) var card = 0
    /// How much of the card's time is over, 0 to 1.
    private(set) var past = 0.0
    private(set) var answer: RecapPlace.Answer?
    private(set) var isSaved = false
    /// Kept for the next recap. While it's on, what Stash plays goes on.
    var isMuted: Bool {
        didSet {
            guard isMuted != oldValue else { return }
            defaults.set(isMuted, forKey: "recapMuted")
            if isMuted { music.end() } else { sound() }
        }
    }
    /// A finger is on it, a picture of it is being shared, or Stash is off the screen.
    var isHeld = false { didSet { if isHeld != oldValue { sound() } } }
    /// The cards follow one another by themselves.
    @ObservationIgnored var goesOnItself = true

    @ObservationIgnored let music: RecapMusic
    @ObservationIgnored private let listening: Listening
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var place: RecapPlace?
    @ObservationIgnored private var isOver = false

    init(_ period: RecapPeriod, from source: RecapSource = .stash, _ listening: Listening, _ streams: Streams, _ player: Player, defaults: UserDefaults = .standard) {
        self.period = period
        self.source = source
        self.listening = listening
        self.defaults = defaults
        title = source.title(period.title(listening.today))
        isMuted = defaults.bool(forKey: "recapMuted")
        music = RecapMusic(library: listening.library, streams: streams, player: player)
    }

    /// Reads the plays, once there are enough of them.
    func read() async {
        guard story == nil else { return }
        if source == .lastFm { return await readLastFm() }
        guard let found = await listening.recap(period), !isOver else { return isRead = true }
        var ids = found.songs.compactMap(\.track)
        for page in found.pages { ids += ([page.tint, page.song].compactMap { $0 } + page.card.shown).compactMap(\.track) }
        await tell(found, listening.library.songs(ids))
    }

    private func readLastFm() async {
        (step, trouble) = (.reading(0, of: 0), nil)
        do {
            let found = try await listening.lastFmRecap(period) { [weak self] step in if self?.story == nil { self?.step = step } }
            guard !Task.isCancelled, !isOver else { return }
            step = nil
            await tell(found.story, found.songs)
        } catch {
            // Nobody waits for it any more.
            guard !Task.isCancelled else { return }
            (step, trouble) = (nil, error as? LastFmTrouble ?? .failed)
        }
    }

    private func tell(_ found: RecapStory, _ its: [Int64: Track]) async {
        songs = its
        (place, story, isRead) = (RecapPlace(found), found, true)
        sound()
        for heard in found.pages.compactMap(\.tint) {
            guard let id = heard.track, looks[id] == nil, let track = songs[id], let cover = await track.colours() else { continue }
            // A cover without colour would dress the card in grey.
            looks[id] = cover.isGrey ? .idle(on: .dark) : cover.roles(on: .dark)
        }
    }

    func track(_ heard: Heard?) -> Track? { heard?.track.flatMap { songs[$0] } }
    func look(of page: RecapStory.Page) -> AlbumRoles { page.tint?.track.flatMap { looks[$0] } ?? .idle(on: .dark) }
    /// The songs that can be played, the most played first.
    var tracks: [Track] { (story?.songs ?? []).compactMap { track($0) } }

    // MARK: Going through it

    func go(to card: Int) { move { $0.go(to: card) } }
    func answer(_ answer: RecapPlace.Answer) { move { $0.answer(answer) } }

    private func move(_ change: (inout RecapPlace) -> Void) {
        guard var now = place else { return }
        change(&now)
        place = now
        if past != now.past { past = now.past }
        if answer != now.answer { answer = now.answer }
        if card != now.card {
            card = now.card
            sound()
        }
    }

    /// The clock, for as long as the story is on the screen.
    func run() async {
        var last = ProcessInfo.processInfo.systemUptime
        while !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(16))
            let now = ProcessInfo.processInfo.systemUptime
            pass(now - last)
            last = now
        }
    }
    func pass(_ seconds: Double) { if goesOnItself, !isHeld, !isOver { move { $0.pass(seconds) } } }

    // MARK: Its music

    private func sound() {
        guard let story, !isMuted, !isOver, story.pages.indices.contains(card) else { return }
        music.begin()
        let song = story.pages[card].song
        if let song { music.play(track(song)) }
        music.hold(isHeld || song == nil)
    }

    /// The story leaves the screen. [goingOn]: what was playing before it goes on.
    func end(goingOn: Bool = true) {
        isOver = true
        music.end(goingOn: goingOn)
    }

    // MARK: At the end

    /// False when none of its songs can play now: why has been said.
    func playTop(isOnline: Bool, on player: Player) -> Bool {
        guard tracks.contains(where: { isOnline || $0.stream == nil }) else {
            listening.library.message = tracks.isEmpty ? "None of these songs are in your library any more." : Listening.noneHere
            return false
        }
        end(goingOn: false)
        listening.play(tracks, isOnline: isOnline, on: player)
        return true
    }

    /// As a playlist of the listener's own, "Your October 2026". The same recap again only adds what isn't on it yet.
    func save(to sync: SyncModel) async {
        guard !isSaved, !tracks.isEmpty else { return }
        isSaved = true
        await sync.load()
        let name = period.playlistName(), words: String?
        if let playlist = sync.own.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
            let there = Set(await sync.songs(in: playlist.id).flatMap { [$0.trackID, -$0.id].compactMap { $0 } }), new = tracks.filter { !there.contains($0.id) }
            let isDone = new.isEmpty ? true : await sync.save(new, to: playlist)
            words = isDone ? "Updated your playlist" : nil
        } else { words = await sync.make(name, with: tracks) == nil ? nil : "Saved to your playlists" }
        if words == nil { isSaved = false }
        listening.library.message = words ?? "Couldn't save the playlist. Try again."
    }
}

extension RecapCard {
    /// What it has covers of, apart from the one that gives it its colours.
    var shown: [Heard] {
        switch self {
        case .intro(_, let songs), .topSongs(let songs), .topArtists(let songs), .quiz(let songs, _), .streak(_, _, let songs, _): songs
        case .topArtist(let one, _, _, _), .topSong(let one, _, _), .onRepeat(let one, _): [one]
        case .new(_, let best): best.map { [$0] } ?? []
        case .summary(_, _, _, let songs, _, _): Array(songs.prefix(1))
        case .time, .genres, .clock: []
        }
    }
}
