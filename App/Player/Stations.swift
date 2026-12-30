import Foundation
import Observation
import StashKit

/// Radio: a station that starts from songs, artists or playlists and goes on by itself, and the one that follows a queue's last song (Android's Start a radio sheet and its
/// Autoplay radio).
@MainActor @Observable
final class Stations {
    /// What finds the songs, given the library's file.
    typealias Make = (_ library: String) throws -> Radio

    /// One thing a station starts from, as the sheet shows it.
    struct Pick: Identifiable, Equatable {
        /// The same for the same song, artist or playlist, however it was picked.
        let id, name: String
        /// A song's artist.
        var artist: String?
        /// The song itself, for its cover, and to play the file that is here.
        var track: Track?
        var picture: String?
        fileprivate(set) var songs: [RadioSeed.Song] = []
        var isArtist = false

        static func song(_ track: Track) -> Pick {
            let asked = track.lookedUp, song = RadioSeed.Song(asked.title, by: asked.artist, video: track.stream?.service == "youtubeMusic" ? track.asked?.song.id : nil)
            return Pick(id: "song:\(track.artist)\u{2}\(track.title)".lowercased(), name: track.title, artist: track.artist, track: track, songs: [song])
        }
        static func song(_ song: RemoteTrack) -> Pick {
            let artist = song.artists.joined(separator: ", ")
            return Pick(id: "song:\(artist)\u{2}\(song.title)".lowercased(), name: song.title, artist: artist, picture: song.artURL, songs: [.init(song.title, by: artist, video: song.id)])
        }
        static func artist(_ name: String, track: Track? = nil, picture: String? = nil) -> Pick {
            Pick(id: "artist:\(name)".lowercased(), name: name, track: track, picture: picture, isArtist: true)
        }
        /// Some of a playlist's songs, others each day.
        static func playlist(_ id: String, _ name: String, _ tracks: [Track], track: Track? = nil, picture: String? = nil) -> Pick {
            let day = Int(Date().timeIntervalSince1970 / 86_400)
            return Pick(id: "playlist:\(id)", name: name, track: track, picture: picture, songs: RadioSeed.cut(tracks, for: "\(id)@\(day)").flatMap { song($0).songs })
        }
    }

    /// What the sheet was opened on, and whether that is the song playing now, which then goes on.
    struct Opening: Identifiable, Equatable {
        let id = UUID()
        let pick: Pick
        let keepsPlaying: Bool
    }

    /// Why a station didn't start, in Android's words.
    enum Problem: Equatable {
        case nothing, offline, empty
        var words: String {
            switch self {
            case .nothing: "Couldn't find similar songs for this."
            case .offline: "Radio streams. Switch to Online to start one."
            case .empty: "That playlist has no songs to start from."
            }
        }
    }

    /// The most things a station starts from.
    static let most = 8

    var opening: Opening?
    /// One is being built after a tap that skipped the sheet.
    private(set) var isTuning = false
    /// What the station that plays is called; nil while there is none.
    var onAir: String? { station.flatMap { $0.queue == player.queueNumber ? $0.name : nil } }

    var reach: RadioReach { didSet { defaults.set(reach.rawValue, forKey: "radioReach") } }
    /// Settings › Playback: a station goes on where a queue ends.
    var followsQueue: Bool {
        didSet {
            defaults.set(followsQueue, forKey: "autoplayRadio")
            look()
        }
    }
    /// Settings › Playback: a radio button starts its station at once.
    var startsAtOnce: Bool { didSet { defaults.set(startsAtOnce, forKey: "radioAtOnce") } }
    /// Whether there can be any: a build without something to ask Last.fm with has none.
    var isPossible: Bool { make != nil }

    private struct Station { let number: Int, name: String, queue: Int }
    private var station: Station?

    @ObservationIgnored private let player: Player
    @ObservationIgnored private let library: Library
    @ObservationIgnored private let streams: Streams
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let make: Make?
    @ObservationIgnored private var radio: Radio?
    @ObservationIgnored private var growing: Task<Void, Never>?
    /// The place in the queue that a station was last looked for after: one that found nothing isn't looked for each time something moves.
    @ObservationIgnored private var tried: UUID?

    init(player: Player, library: Library, streams: Streams, defaults: UserDefaults = .standard, make: Make?) {
        self.player = player
        self.library = library
        self.streams = streams
        self.defaults = defaults
        self.make = make
        reach = defaults.string(forKey: "radioReach").flatMap(RadioReach.init) ?? .mixed
        followsQueue = defaults.object(forKey: "autoplayRadio") as? Bool ?? true
        startsAtOnce = defaults.bool(forKey: "radioAtOnce")
        open()
        player.onChange = { [weak self] in self?.look() }
    }

    static func built(_ player: Player, _ library: Library, _ streams: Streams) -> Stations {
        Stations(player: player, library: library, streams: streams, make: LastFmKeys.built().map { keys in
            { path in try Radio(path: path, keys: keys, send: Journal.shared.noting("radio", unnamed: true, Downloads.plain), youTube: Downloads.youTube) }
        })
    }

    /// Opens the library when that didn't work before: see `StashApp.openAgain`.
    func open() {
        guard radio == nil, let make else { return }
        radio = try? make(library.folder.appending(path: "library.db").path(percentEncoded: false))
    }

    /// Reads the choices again: see `StashApp.openAgain`.
    func read() {
        reach = defaults.string(forKey: "radioReach").flatMap(RadioReach.init) ?? .mixed
        followsQueue = defaults.object(forKey: "autoplayRadio") as? Bool ?? true
        startsAtOnce = defaults.bool(forKey: "radioAtOnce")
    }

    // MARK: What the buttons ask for

    /// A radio button: the sheet, or at once when the listener has chosen that. A playlist always opens the sheet.
    func ask(_ pick: Pick, keepsPlaying: Bool = false) {
        guard startsAtOnce, pick.isArtist || pick.artist != nil else { return show(pick, keepsPlaying: keepsPlaying) }
        guard !isTuning else { return }
        isTuning = true
        Task {
            if let problem = await start([pick], keepsPlaying: keepsPlaying) { library.message = problem.words }
            isTuning = false
        }
    }

    func show(_ pick: Pick, keepsPlaying: Bool = false) { opening = Opening(pick: pick, keepsPlaying: keepsPlaying) }

    /// The songs of the station stay; none come after them.
    func stop() {
        growing?.cancel()
        growing = nil
        station = nil
        tried = player.queue.entries.last?.id
    }

    /// What a station from these would open with; nil when nobody can say.
    func preview(_ picks: [Pick]) async -> Radio.Preview? {
        guard let radio, let found = try? await radio.preview(Self.seed(picks), reach), !found.firstUp.isEmpty else { return nil }
        return found
    }

    /// Starts one, and returns why it didn't.
    func start(_ picks: [Pick], keepsPlaying: Bool) async -> Problem? {
        guard let first = picks.first, let radio else { return .nothing }
        guard streams.isOnline else { return .offline }
        let seed = Self.seed(picks), playing = player.queue.current?.id
        if seed.isEmpty { return .empty }
        guard let found = try? await radio.start(seed, reach), !Task.isCancelled else { return .nothing }
        var tracks = library.file(found.songs)
        if tracks.isEmpty { return .nothing }
        growing?.cancel()
        growing = nil
        let name = picks.count == 1 ? first.name : "\(first.name) + \(picks.count - 1) more"
        if keepsPlaying, playing != nil, player.queue.current?.id == playing {
            player.lead(tracks, as: .radio(name))
        } else {
            // The song that was tapped plays from the file that is here.
            if let song = first.track, first.artist != nil, tracks[0].title == song.title { tracks[0] = library.current(song) }
            player.setShuffled(false)
            player.play(tracks, as: .radio(name))
        }
        station = Station(number: found.station, name: name, queue: player.queueNumber)
        return nil
    }

    /// What a station of this song would go on with, for a session.
    func songs(after track: Track) async -> [Track] {
        guard let radio, streams.isOnline, let found = try? await radio.start(Self.seed([.song(track)]), reach) else { return [] }
        let its = track.lookedUp
        return library.file(found.songs).filter { $0.came.title.lowercased() != its.title.lowercased() || $0.came.artist.lowercased() != its.artist.lowercased() }
    }

    private static func seed(_ picks: [Pick]) -> RadioSeed {
        var seen = Set<String>()
        return RadioSeed(songs: picks.flatMap(\.songs).filter { seen.insert("\($0.artist)\u{2}\($0.title)".lowercased()).inserted }, artists: picks.filter(\.isArtist).map(\.name))
    }

    // MARK: Going on

    /// Looks whether a station needs more songs, or whether one should follow the queue's last song.
    private func look() {
        // In a session its host's room does this.
        guard let radio, growing == nil, player.room == nil else { return }
        if let station {
            guard station.queue == player.queueNumber else { self.station = nil; return look() }
            guard streams.isOnline, player.queue.upNext.count < 5 else { return }
            growing = Task {
                let songs = await radio.more(of: station.number)
                guard !Task.isCancelled else { return }
                growing = nil
                guard self.station?.number == station.number, station.queue == player.queueNumber else { return }
                // Nothing more is like it: the station is over, and another may follow its last song.
                if player.join(library.file(songs), as: .radio(station.name)) == 0 { self.station = nil }
            }
        } else if followsQueue, streams.canStream, player.isPlaying, player.queue.repeatMode == .off, player.queue.upNext.isEmpty, let last = player.queue.current, last.id != tried,
                  !last.track.title.isEmpty, !last.track.artist.isEmpty, last.track.artist != "Unknown artist" {
            tried = last.id
            let queue = player.queueNumber, pick = Pick.song(last.track)
            growing = Task {
                let found = try? await radio.start(Self.seed([pick]), reach)
                guard !Task.isCancelled else { return }
                growing = nil
                // Only while the song is still the last one, and nothing else has taken the queue over.
                guard let found, station == nil, queue == player.queueNumber, player.queue.repeatMode == .off, player.queue.entries.last?.id == last.id else { return }
                if player.join(library.file(found.songs), as: .radio(pick.name)) > 0 { station = Station(number: found.station, name: pick.name, queue: queue) }
            }
        }
    }

    /// Waits for what is being looked for: the tests do.
    func settled() async { await growing?.value }
}
