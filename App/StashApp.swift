import AVFoundation
import MetricKit
import StashKit
import SwiftUI

@main
struct StashApp: App {
    @State private var library: Library
    @State private var player: Player
    @State private var sleep: Sleep
    @State private var sound: Sound
    @State private var crossfading: Crossfading
    @State private var headphones: Headphones
    @State private var evenness: Evenness
    @State private var tuner: Tuner
    @State private var match: BetterMatch
    @State private var review: Review
    @State private var fullArt: FullArtChoice
    @State private var albumPages: AlbumPages
    @State private var buttons: PlayerButtons
    @State private var look: PlayerLook
    @State private var hearts: HeartsElsewhere
    @State private var theme: ThemeChoice
    @State private var layout: HomeLayout
    @State private var stations: Stations
    @State private var community: CommunityModel
    @State private var sessions: Sessions
    @State private var onAir: OnAir
    /// The listener's station goes on the air by itself, for as long as Stash runs.
    private let selfLive: SelfLive
    @State private var listening: Listening
    @State private var accounts: Accounts
    @State private var sync: SyncModel
    @State private var downloads: Downloads
    @State private var downloadSettings: DownloadSettings
    @State private var streams: Streams
    @State private var mixes: Mixes
    @State private var lyrics: LyricsModel
    @State private var scrobbling: Scrobbling
    @State private var links: Links
    @State private var sharing: Sharing
    @State private var toYouTube: ToYouTube
    @State private var backups: Backups
    @State private var autoBackups: AutoBackups
    @State private var search: Search
    @State private var moods: Moods
    @State private var because: Because
    @State private var releases: Releases
    @State private var pages: Pages
    @State private var updates: Updates
    @Environment(\.scenePhase) private var scene
    /// iOS can start Stash before the phone is unlocked for the first time after a restart: ahead of time, or because downloads have come in.
    /// Nothing Stash keeps can be read then, and the listener is later shown that same start. So each time Stash comes on the screen or
    /// leaves it, and when iOS wakes it for a sync, what couldn't be opened is opened. What is open stays as it is.
    private let openAgain: @MainActor () -> Void

    init() {
        let library = Library()
        _library = State(initialValue: library)
        Journal.shared.open(in: library.folder.appending(path: "log"))
        let ended = Crashes.shared.isOnScreen ? "; the last time it ended while it was on the screen" : ""
        Journal.shared.note("app", "started: \(Diagnostics.version) (\(Diagnostics.build)), \(Diagnostics.model), iOS \(ProcessInfo.processInfo.operatingSystemVersionString)\(ended)")
        MXMetricManager.shared.add(Crashes.shared)
        #if DEBUG
        let accounts = DebugLaunch.accounts() ?? Accounts(isFresh: library.isNew), client = DebugLaunch.client()
        #else
        let accounts = Accounts(isFresh: library.isNew), client: ((Service) -> (any MusicService)?)? = nil
        #endif
        _accounts = State(initialValue: accounts)
        let sync = SyncModel(folder: library.folder, accounts: accounts, client: client)
        _sync = State(initialValue: sync)
        #if DEBUG
        let downloadSettings = DownloadSettings(source: DebugLaunch.lossless() ?? Lossless.built(send: Downloads.tidal))
        let downloads = DebugLaunch.downloads(library, downloadSettings) ?? Downloads(library: library, settings: downloadSettings)
        #else
        let downloadSettings = DownloadSettings(source: Lossless.built(send: Downloads.tidal))
        let downloads = Downloads(library: library, settings: downloadSettings)
        #endif
        _downloadSettings = State(initialValue: downloadSettings)
        #if DEBUG
        let streams = DebugLaunch.streams(downloadSettings.source) ?? Streams(source: downloadSettings.source)
        #else
        let streams = Streams(source: downloadSettings.source)
        #endif
        _streams = State(initialValue: streams)
        #if DEBUG
        let scrobbling = DebugLaunch.scrobbling(library) ?? .built(library)
        let mixes = DebugLaunch.mixes(library, streams) ?? .built(library, streams) { scrobbling.user }
        #else
        let scrobbling = Scrobbling.built(library)
        let mixes = Mixes.built(library, streams) { scrobbling.user }
        #endif
        _scrobbling = State(initialValue: scrobbling)
        #if DEBUG
        _links = State(initialValue: DebugLaunch.links() ?? .built(accounts, scrobbling))
        #else
        _links = State(initialValue: Links.built(accounts, scrobbling))
        #endif
        #if DEBUG
        let sharing = DebugLaunch.sharing(library) ?? .built(library)
        #else
        let sharing = Sharing.built(library)
        #endif
        _sharing = State(initialValue: sharing)
        #if DEBUG
        _toYouTube = State(initialValue: DebugLaunch.toYouTube(sync, library) ?? .built(accounts, sync, library))
        #else
        _toYouTube = State(initialValue: .built(accounts, sync, library))
        #endif
        sharing.onChange = { [weak sync] in await sync?.followedChanged() }
        sharing.findCovers = { [weak mixes, weak sync] in await mixes?.coverPlaylists { [weak sync] in await sync?.followedChanged() } }
        mixes.onChange = { [weak sharing] in sharing?.changed() }
        #if DEBUG
        let listening = DebugLaunch.listening(library) ?? .built(library)
        #else
        let listening = Listening.built(library)
        #endif
        _listening = State(initialValue: listening)
        listening.lastFm = { scrobbling.lastFmAccount }
        scrobbling.onLastFmGone = { listening.forgetLastFm() }
        library.keepsPlays = { !listening.isPaused }
        library.onStart = { if !listening.isPaused { scrobbling.started($0, seconds: $1) } }
        library.onPlay = {
            listening.changed()
            Task { await scrobbling.send() }
        }
        #if DEBUG
        let hearts = DebugLaunch.hearts(library) ?? .built(accounts, library)
        #else
        let hearts = HeartsElsewhere.built(accounts, library)
        #endif
        _hearts = State(initialValue: hearts)
        library.onHeart = {
            scrobbling.hearted($0, $1)
            hearts.hearted($0, $1)
        }
        _mixes = State(initialValue: mixes)
        let player = Player(library: library, streams: streams)
        _player = State(initialValue: player)
        let sleep = Sleep(player: player)
        // `-sleep 45`: a timer of so many minutes runs, for the screenshots.
        #if DEBUG
        if UserDefaults.standard.integer(forKey: "sleep") > 0 { sleep.start(minutes: UserDefaults.standard.integer(forKey: "sleep")) }
        #endif
        _sleep = State(initialValue: sleep)
        let sound = Sound(player: player)
        // `-look bass`: the equalizer is on with this look, for the screenshots.
        #if DEBUG
        if let look = UserDefaults.standard.string(forKey: "look") { sound.edit { $0.pick(look) } }
        #endif
        _sound = State(initialValue: sound)
        let crossfading = Crossfading(player: player)
        _crossfading = State(initialValue: crossfading)
        let headphones = Headphones(player: player)
        _headphones = State(initialValue: headphones)
        UIDevice.current.isBatteryMonitoringEnabled = true
        let evenness = Evenness(player: player, library: library)
        _evenness = State(initialValue: evenness)
        let tuner = Tuner(player: player, library: library)
        _tuner = State(initialValue: tuner)
        #if DEBUG
        let versions = DebugLaunch.versions() ?? .youTube(send: Downloads.plain)
        #else
        let versions = VersionSource.youTube(send: Downloads.plain)
        #endif
        _match = State(initialValue: BetterMatch(source: versions, player: player, library: library, streams: streams))
        _review = State(initialValue: Review(source: versions, player: player, library: library, streams: streams, downloads: downloads))
        streams.picked = { library.picked(for: $0) }
        let counted = library.onStart
        library.onStart = { track, seconds in
            counted(track, seconds)
            evenness.measureSoon(track)
            tuner.measureSoon(track)
        }
        let fullArt = FullArtChoice()
        _fullArt = State(initialValue: fullArt)
        #if DEBUG
        let albumPages = DebugLaunch.albumPages() ?? .built(library)
        #else
        let albumPages = AlbumPages.built(library)
        #endif
        _albumPages = State(initialValue: albumPages)
        let buttons = PlayerButtons()
        _buttons = State(initialValue: buttons)
        let theme = ThemeChoice()
        _theme = State(initialValue: theme)
        let playerLook = PlayerLook()
        _look = State(initialValue: playerLook)
        let layout = HomeLayout()
        _layout = State(initialValue: layout)
        #if DEBUG
        let stations = DebugLaunch.stations(player, library, streams) ?? .built(player, library, streams)
        #else
        let stations = Stations.built(player, library, streams)
        #endif
        _stations = State(initialValue: stations)
        #if DEBUG
        let community = DebugLaunch.community(library, player, streams, stations, layout) ?? .built(library, player, streams, stations, layout, isFresh: library.isNew)
        #else
        let community = CommunityModel.built(library, player, streams, stations, layout, isFresh: library.isNew)
        #endif
        _community = State(initialValue: community)
        #if DEBUG
        let sessions = PretendRoom.sessions(library, player, stations, community) ?? .built(library, player, stations, community)
        #else
        let sessions = Sessions.built(library, player, stations, community)
        #endif
        _sessions = State(initialValue: sessions)
        let hearted = library.onHeart
        library.onHeart = { [weak player] track, isOn in
            hearted(track, isOn)
            if isOn, track.id == player?.current?.id { sessions.kept() }
        }
        let onAir = OnAir(community: community, sessions: sessions, library: library, layout: layout), notice = OnAirNotice(end: { sessions.session.end() })
        _onAir = State(initialValue: onAir)
        selfLive = SelfLive(onAir: onAir, sessions: sessions, streams: streams, layout: layout, isPlaying: { [weak player] in player?.isPlaying ?? false }) { station in
            notice.show(station)
            if let station { library.message = "\(station.name) is on the air" }
        }
        community.onChange = { [weak sync] in await sync?.followedChanged() }
        #if DEBUG
        let lyrics = DebugLaunch.lyrics() ?? .built(library)
        #else
        let lyrics = LyricsModel.built(library)
        #endif
        _lyrics = State(initialValue: lyrics)
        let arrived = library.onArrival
        library.onArrival = { song, track in
            arrived(song, track)
            lyrics.fetch(track)
            evenness.catchUp()
            tuner.catchUp()
        }
        #if DEBUG
        let search = Search(catalog: DebugLaunch.catalog() ?? .youTube(send: Downloads.youTube))
        #else
        let search = Search(catalog: .youTube(send: Downloads.youTube))
        #endif
        _search = State(initialValue: search)
        #if DEBUG
        let moods = DebugLaunch.moods(streams) ?? .built(streams)
        #else
        let moods = Moods.built(streams)
        #endif
        _moods = State(initialValue: moods)
        #if DEBUG
        let because = DebugLaunch.because(library, streams) ?? .built(library, streams)
        #else
        let because = Because.built(library, streams)
        #endif
        _because = State(initialValue: because)
        #if DEBUG
        let releases = DebugLaunch.releases(library, streams) ?? .built(library, streams)
        #else
        let releases = Releases.built(library, streams)
        #endif
        _releases = State(initialValue: releases)
        // A single play that goes says nothing about whom the listener hears.
        listening.onTaken = { all in Task { await because.forget(); if all { await releases.forget() } } }
        _pages = State(initialValue: Pages(library: library, catalog: search.catalog, links: StashLinks(send: Journal.shared.noting("links", Downloads.plain))) { streams.isOnline })
        #if DEBUG
        _updates = State(initialValue: DebugLaunch.updates() ?? Updates())
        #else
        _updates = State(initialValue: Updates())
        #endif
        _downloads = State(initialValue: downloads)
        sync.onChange = {
            downloads.start()
            sharing.changed()
            Task { await mixes.catchUp() }
        }
        sync.onReorder = { sharing.changed() }
        sync.onSynced = { Task { await sharing.catchUp(all: true) } }
        sync.onLeave = { downloads.letGo() }
        sync.onRefreshed = { library.clearLeft(sparing: Set(player.queue.entries.map(\.track.id))) }
        sync.isOnline = { streams.isOnline }
        sync.onStreams = {
            library.show(streams: $0)
            Task { await mixes.load() }
        }
        streams.onModeChange = {
            Task {
                await sync.modeChanged()
                await mixes.catchUp()
            }
        }
        streams.aacWhenNoFlac = { downloadSettings.choice.aacWhenNoFlac }
        library.onDelete = {
            // One that was blocked while it came in needn't.
            downloads.letGo()
            Task {
                await sync.load()
                await sync.loadStreams()
                await mixes.load()
            }
            sharing.changed()
        }
        Task { await sync.loadStreams() }
        downloads.onArrival = { Task { await sync.load() } }
        let readSettings = {
            downloadSettings.read()
            streams.read()
            search.read()
            moods.read()
            sound.read()
            crossfading.read()
            headphones.read()
            evenness.read()
            tuner.read()
            fullArt.read()
            albumPages.read()
            buttons.read()
            playerLook.read()
            theme.read()
            layout.read()
            stations.read()
            listening.read()
        }
        let backups = Backups(library: library)
        backups.isBusy = { sync.isSyncing }
        backups.onReplace = { player.empty() }
        backups.onRestore = { hasLibrary, hasSettings in
            if hasSettings {
                readSettings()
                mixes.read()
                sync.read()
                lyrics.read()
                scrobbling.read()
            }
            guard hasLibrary else { return }
            library.readAgain()
            await sync.load()
            await sync.loadStreams()
            await mixes.load()
            await sharing.load()
            await because.forget()
            await releases.forget()
            listening.changed()
            downloads.start()
        }
        _backups = State(initialValue: backups)
        let autoBackups = AutoBackups(library: library, backups: backups)
        _autoBackups = State(initialValue: autoBackups)
        openAgain = {
            let isBack = library.open()
            if isBack { UserDefaults.standard.fallBack(on: UserDefaults.file) }
            accounts.open()
            sync.open()
            downloads.open()
            mixes.open()
            lyrics.open()
            scrobbling.open()
            hearts.open()
            sharing.open()
            stations.open()
            community.open()
            listening.open()
            because.open()
            releases.open()
            guard isBack else { return }
            Journal.shared.open(in: library.folder.appending(path: "log"))
            Journal.shared.note("app", "the library couldn't be opened at the start, and is open now")
            evenness.open()
            tuner.open()
            readSettings()
            autoBackups.read()
            player.restore()
        }
        sync.openAgain = openAgain
        AutoSync.register(sync, downloads) {
            await autoBackups.saveIfDue()
            await evenness.finish()
            await tuner.finish()
        }
    }

    var body: some Scene {
        WindowGroup {
            Shell()
                .followsAlbum(of: player)
                .stashTheme()
                .environment(library)
                .environment(player)
                .environment(sleep)
                .environment(sound)
                .environment(crossfading)
                .environment(headphones)
                .environment(evenness)
                .environment(tuner)
                .environment(match)
                .environment(review)
                .environment(fullArt)
                .environment(albumPages)
                .environment(buttons)
                .environment(look)
                .environment(links)
                .environment(sharing)
                .environment(toYouTube)
                .environment(backups)
                .environment(autoBackups)
                .environment(theme)
                .environment(layout)
                .preferredColorScheme(theme.mode.scheme)
                .environment(stations)
                .environment(community)
                .environment(sessions)
                .environment(onAir)
                .environment(listening)
                .environment(accounts)
                .environment(sync)
                .environment(downloads)
                .environment(downloadSettings)
                .environment(streams)
                .environment(mixes)
                .environment(lyrics)
                .environment(scrobbling)
                .environment(hearts)
                .environment(search)
                .environment(moods)
                .environment(because)
                .environment(releases)
                .environment(pages)
                .environment(updates)
                .onChange(of: scene, initial: true) { _, now in
                    openAgain()
                    Crashes.shared.isOnScreen = now == .active
                    if now != .inactive { Journal.shared.note("app", now == .active ? "on the screen" : "in the background") }
                    switch now {
                    case .active:
                        downloads.start()
                        Task { await sync.comeBack() }
                        Task { await mixes.catchUp() }
                        Task { await sharing.catchUp() }
                        Task { await scrobbling.comeBack() }
                        Task { await listening.findGenres(unasked: true) }
                        evenness.catchUp()
                        tuner.catchUp()
                        Task {
                            // After what the first screen needs.
                            try? await Task.sleep(for: .seconds(5))
                            await autoBackups.saveIfDue()
                        }
                        Task { await updates.lookNowAndThen() }
                    // Asked again each time: iOS forgets a request once it has been used.
                    case .background: sync.plan()
                    default: break
                    }
                }
                #if DEBUG
                .task {
                    await DebugLaunch.run(library, player, sync)
                    await DebugLaunch.heard(library, listening, sync)
                    await DebugLaunch.backUp(autoBackups)
                    await DebugLaunch.shareMix(sharing, sync, toYouTube)
                    await PretendRoom.show(sessions, onAir)
                    // `-view artist`, `-view album`: the page of the song playing. `-share YES`: its Share.
                    if let track = player.current {
                        if let kind = UserDefaults.standard.string(forKey: "view") { pages.view(kind == "artist" ? .artist : .album, of: track) }
                        if UserDefaults.standard.bool(forKey: "share") { pages.sharing = track }
                        // `-edit YES`: its details are open, as it came. `-edit done`: they were changed before.
                        if let how = UserDefaults.standard.string(forKey: "edit") {
                            _ = library.edit(track, how == "done" ? SongEdit(title: "Low Tide (live)", artist: "Marlow Vane & Friends", album: "Night Work") : nil)
                            library.editing = track
                        }
                    }
                    // `-radio YES`: a station from the song playing. `-radio sheet`: the sheet it is started on.
                    guard let how = UserDefaults.standard.string(forKey: "radio"), let track = player.current else { return }
                    if how == "YES" { _ = await stations.start([.song(track)], keepsPlaying: true) } else { stations.show(.song(track), keepsPlaying: true) }
                }
                #endif
        }
        // iOS woke Stash because files have come in: time to file them and ask for the next ones.
        .backgroundTask(.urlSession(Fetcher.id)) {
            await Fetcher.shared.delivered()
            try? await Task.sleep(for: .seconds(15))
        }
    }
}

extension UserDefaults {
    /// Where iOS keeps this app's settings.
    static var file: URL { .libraryDirectory.appending(path: "Preferences/\(Bundle.main.bundleIdentifier ?? "").plist") }

    /// Takes from [file] what isn't known here, without writing anything. An app that was started before the first unlock can go on being told
    /// that it has no settings, for as long as it runs.
    func fallBack(on file: URL) { if let kept = NSDictionary(contentsOf: file) as? [String: Any] { register(defaults: kept) } }
}

#if DEBUG
/// What the screenshots need: `-demo YES` imports the files in Documents/Demo and plays one from partway in.
@MainActor
enum DebugLaunch {
    /// `-accounts YES`: one account connected and one expired (both connected with `-connected YES`), without asking either service.
    static func accounts() -> Accounts? {
        guard UserDefaults.standard.bool(forKey: "accounts") else { return nil }
        struct Pretend: SignInStore {
            func read(_ name: String) -> Data? {
                Data(#"{"secret":"x","profile":{"id":"demo","name":"Demo"},"expired":\#(name == "youtubeMusic" && !UserDefaults.standard.bool(forKey: "connected"))}"#.utf8)
            }
            func save(_ data: Data, as name: String) {}
            func remove(_ name: String) {}
        }
        return Accounts(store: Pretend(), isFresh: false) { service, _ in PretendService(service: service, isSlow: false) }
    }

    /// `-pretend YES`: a made-up library behind both accounts. `-pretend slow` stays in the middle of a sync, `-pretend waits` before one.
    private static var pretend: String? { UserDefaults.standard.string(forKey: "pretend") }

    static func client() -> ((Service) -> (any MusicService)?)? {
        guard let how = pretend else { return nil }
        return { PretendService(service: $0, isSlow: how == "slow") }
    }

    /// `-lossless YES`: a Stash Tidal that has no song, with some of today's allowance used. `-lossless spent`: with all of it used.
    /// `-lossless busy`: one that is too busy. `-lossless check`: one with its quick check to pass.
    static func lossless() -> Lossless? {
        guard let how = UserDefaults.standard.string(forKey: "lossless") else { return nil }
        let isSpent = how == "spent"
        // At the next full hour, so the screenshots say a whole one.
        let resets = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 / 3600).rounded(.up) * 3600 + 3600)
        return Lossless(find: { song in
            if how == "busy" { throw TidalProblem.busy(seconds: 240) }
            return isSpent ? TidalTrack(id: "td:1", song: song, best: "lossless") : nil
        }, sound: { _, _ in throw TidalProblem.spent(until: resets) }, pieces: { _ in "" },
           allowance: { _ in Allowance(used: isSpent ? 300 : 212, limit: 300, resetsAt: resets) },
           checkPage: { how == "check" ? URL(string: "https://check.invalid/register") : nil })
    }

    /// `-update YES`: a newer Stash is out. Otherwise no screenshot and no test looks for one by itself.
    static func updates() -> Updates? {
        let isOut = UserDefaults.standard.bool(forKey: "update")
        guard isOut || UserDefaults.standard.string(forKey: "tab") != nil || NSClassFromString("XCTestCase") != nil else { return nil }
        let nobody = UserDefaults(suiteName: "pretend-updates")!
        nobody.removePersistentDomain(forName: "pretend-updates")
        return Updates(defaults: nobody) {
            guard isOut else { throw URLError(.notConnectedToInternet) }
            return Data(#"{"apps":[{"versions":[{"version":"9.0.0","buildVersion":"900","size":4200000,"localizedDescription":"Songs play right away, without a download first.","downloadURL":"https://github.com/rawnaldclark/stash-ios/releases/download/v9/Stash.ipa"}]}]}"#.utf8)
        }
    }

    /// `-online YES`: songs stream, and every one of them is three minutes of silence. No screenshot may ask the real YouTube, or Tidal.
    static func streams(_ source: Lossless?) -> Streams? {
        guard UserDefaults.standard.string(forKey: "tab") != nil else { return nil }
        let file = URL.temporaryDirectory.appending(path: "silence.m4a"), format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
        let silence = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44_100 * 180)!
        silence.frameLength = silence.frameCapacity
        try? AVAudioFile(forWriting: file, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 1]).write(from: silence)
        let sound = (try? Data(contentsOf: file)) ?? Data()
        let finder = StreamFinder(tidal: nil, youtube: { _, _ in SoundFile(url: URL(string: "https://stash.invalid/silence")!, length: sound.count) }, send: { request in
            let bounds = request.value(forHTTPHeaderField: "Range")?.dropFirst(6).split(separator: "-").compactMap { Int($0) } ?? [0, sound.count - 1]
            return (sound.subdata(in: bounds[0]..<min(bounds[1] + 1, sound.count)), HTTPURLResponse(url: request.url!, statusCode: 206, httpVersion: nil, headerFields: nil)!)
        }, cache: SongCache(folder: .temporaryDirectory.appending(path: "Songs"), limit: 500 << 20))
        return Streams(source: source, finder: finder, watchesNetwork: false)
    }

    /// `-mixes YES`: a made-up Last.fm, where every artist is like six others. `-mixes slow`: one that takes its time. Without it there are none, and no screenshot asks the
    /// real one.
    static func mixes(_ library: Library, _ streams: Streams) -> Mixes? {
        guard UserDefaults.standard.string(forKey: "tab") != nil || NSClassFromString("XCTestCase") != nil else { return nil }
        guard let how = UserDefaults.standard.string(forKey: "mixes") else { return Mixes(library: library, make: nil) }
        let covers = (0..<12).map { PretendService.art($0 + 60) }
        return Mixes(library: library) { path, changed in
            try MixMaker(path: path, keys: LastFmKeys(key: "pretend", secret: "", server: "", version: "0")!, send: { request in
                if how == "slow" { try await Task.sleep(for: .seconds(600)) }
                let asked = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
                func value(_ name: String) -> String { asked.first { $0.name == name }?.value ?? "" }
                let artists = ["Ines Okoro", "The Lanterns", "Halden Row", "Vesper Line", "Coral Static", "Tomas Reyl"]
                func songs(_ artist: String) -> [[String: Any]] { ["Low Tide", "Paper Moon", "Second Sun"].map { ["name": "\($0) \(artist.count % 9 + 1)", "artist": ["name": artist], "playcount": 9000] } }
                let answer: [String: Any]
                switch value("method") {
                case "artist.getSimilar": answer = ["similarartists": ["artist": artists.map { ["name": $0] }]]
                case "artist.getTopTracks": answer = ["toptracks": ["track": songs(value("artist"))]]
                case "tag.getTopTracks": answer = ["tracks": ["track": artists.flatMap(songs)]]
                case "tag.getTopArtists": answer = ["topartists": ["artist": artists.map { ["name": $0] }]]
                case "track.getInfo": answer = ["track": ["duration": "214000", "album": ["image": [["size": "large", "#text": covers[(value("track") + value("artist")).unicodeScalars.reduce(0) { $0 + Int($1.value) } % 12]]]]]]
                case "track.getTopTags", "artist.getTopTags":
                    answer = ["toptags": ["tag": [["name": ["dream pop", "indie rock", "shoegaze", "ambient"][value("track").count % 4], "count": 100], ["name": "chill", "count": 60], ["name": "90s", "count": 40]]]]
                default: throw URLError(.notConnectedToInternet)
                }
                return (try JSONSerialization.data(withJSONObject: answer), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }, isOnline: { await streams.isOnline }, changed: changed)
        }
    }

    /// `-radio YES` or `sheet`: a made-up Last.fm and YouTube, where every artist is like sixteen others. Without it there is no radio, and no screenshot asks the real ones.
    static func stations(_ player: Player, _ library: Library, _ streams: Streams) -> Stations? {
        guard UserDefaults.standard.string(forKey: "tab") != nil || NSClassFromString("XCTestCase") != nil else { return nil }
        guard UserDefaults.standard.string(forKey: "radio") != nil else { return Stations(player: player, library: library, streams: streams, make: nil) }
        return Stations(player: player, library: library, streams: streams) { path in
            try Radio(path: path, keys: LastFmKeys(key: "pretend", secret: "", server: "", version: "0")!, send: PretendRadio.lastFm, youTube: PretendRadio.youTube)
        }
    }

    /// `-scrobbling YES`: both accounts connected. `-scrobbling new`: neither. `-scrobbling approve`: Last.fm waits to be approved. No screenshot and no test may ask the real ones.
    static func scrobbling(_ library: Library) -> Scrobbling? {
        guard UserDefaults.standard.string(forKey: "tab") != nil || NSClassFromString("XCTestCase") != nil else { return nil }
        struct Pretend: SignInStore {
            let isConnected: Bool
            func read(_ name: String) -> Data? { isConnected ? Data((name == "lastFm" ? #"{"name":"demo","key":"x"}"# : #"{"token":"x","since":0}"#).utf8) : nil }
            func save(_ data: Data, as name: String) {}
            func remove(_ name: String) {}
        }
        let how = UserDefaults.standard.string(forKey: "scrobbling")
        let scrobbling = Scrobbling(.init(keys: how.flatMap { _ in LastFmKeys(key: "pretend", secret: "pretend", server: "", version: "0") }, send: { request in
            // `-weekly YES`: this week's playlists of ListenBrainz are there. `-weekly none`: it hasn't made any yet.
            if let weekly = UserDefaults.standard.string(forKey: "weekly"), request.url?.host == "api.listenbrainz.org" { return try PretendLinks.weekly(request, isNone: weekly == "none") }
            guard request.url?.query?.contains("auth.getToken") == true else { throw URLError(.notConnectedToInternet) }
            return (Data(#"{"token":"pretend"}"#.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }, path: library.folder.appending(path: "library.db").path(percentEncoded: false)), store: Pretend(isConnected: how == "YES"), isFresh: false)
        if how == "approve" { Task { _ = await scrobbling.connectLastFm() } }
        return scrobbling
    }

    /// A pasted link leads to something made up: no screenshot and no test may ask the real services.
    static func links() -> Links? {
        guard UserDefaults.standard.string(forKey: "tab") != nil || NSClassFromString("XCTestCase") != nil else { return nil }
        return Links(LinkReader(send: PretendLinks.send, youTube: YouTubeSound(send: PretendLinks.send)))
    }

    /// A made-up server for shared mixes: no screenshot and no test may ask the real one, or make a link there.
    static func sharing(_ library: Library) -> Sharing? {
        guard UserDefaults.standard.string(forKey: "tab") != nil || NSClassFromString("XCTestCase") != nil else { return nil }
        return Sharing(library: library) { try SharedMixes(path: $0, send: PretendLinks.mixes) }
    }

    /// A made-up Community: no screenshot and no test may ask the real one, or vote there.
    static func community(_ library: Library, _ player: Player, _ streams: Streams, _ stations: Stations, _ layout: HomeLayout) -> CommunityModel? {
        guard UserDefaults.standard.string(forKey: "tab") != nil || NSClassFromString("XCTestCase") != nil else { return nil }
        return CommunityModel(library: library, player: player, streams: streams, stations: stations, layout: layout) {
            try Community(path: $0, key: CommunityKey(read: { String(repeating: "k", count: 43) }, save: { _ in }), send: PretendCommunity.send)
        }
    }

    /// A made-up YouTube Music that takes every song but two. No screenshot and no test may make a playlist in the real one.
    /// Services that take every like, and tell nobody. `-heartsToo waits`: one that can't be reached.
    static func hearts(_ library: Library) -> HeartsElsewhere? {
        guard UserDefaults.standard.string(forKey: "tab") != nil || NSClassFromString("XCTestCase") != nil else { return nil }
        struct Pretend: LikeTaker {
            let isThere: Bool
            func isLiked(_ song: String) async -> Bool? { false }
            func setLiked(_ song: String, _ isLiked: Bool) async throws { if !isThere { throw URLError(.notConnectedToInternet) } }
            func find(_ song: RemoteTrack) async throws -> String? { song.title }
        }
        let how = UserDefaults.standard.string(forKey: "heartsToo"), hearts = HeartsElsewhere(path: library.folder.appending(path: "library.db").path(percentEncoded: false), taker: { _ in Pretend(isThere: how != "waits") })
        if how == "ask" { hearts.asks = .spotify } else if how != nil { for service in Service.allCases { hearts.set(service, true) } }
        return hearts
    }

    static func toYouTube(_ sync: SyncModel, _ library: Library) -> ToYouTube? {
        guard UserDefaults.standard.string(forKey: "tab") != nil || NSClassFromString("XCTestCase") != nil else { return nil }
        struct Pretend: PlaylistMaker {
            func make(_ name: String, with videos: [String]) async -> PlaylistEdit { .done("PLpretend") }
            func add(_ videos: [String], to playlist: String) async -> PlaylistEdit { .done(playlist) }
        }
        return ToYouTube(sync: sync, library: library, maker: { Pretend() }) { asked in
            let words = asked.song.title.unicodeScalars.reduce(0) { $0 + Int($1.value) }
            if words % 3 == 0 { throw SoundProblem.noMatch }
            return String(format: "video%06d", words)
        }
    }

    /// `-sharemix new`: Share mix is open for the first of the listener's own playlists. `-sharemix YES`: it has its link already.
    static func shareMix(_ sharing: Sharing, _ sync: SyncModel, _ toYouTube: ToYouTube) async {
        guard let how = UserDefaults.standard.string(forKey: "sharemix"), let playlist = sync.own.first(where: { $0.count > 0 }) else { return }
        let opening = Sharing.Opening(playlist)
        if how == "YES" { _ = await sharing.share(opening, as: playlist.name, by: "", keepsUpdated: true) }
        // `-copies YES`: it was added to YouTube Music too.
        if UserDefaults.standard.bool(forKey: "copies") { toYouTube.start(opening.what, as: playlist.name) { await sync.songs(in: playlist.id).map { Track(streaming: $0) } } }
        sharing.opening = opening
    }

    /// `-lyrics words`, `lines`, `plain`, `none` or `fails`: the same made-up words for every song. No screenshot and no test may ask the real sites.
    static func lyrics() -> LyricsModel? {
        guard UserDefaults.standard.string(forKey: "tab") != nil || NSClassFromString("XCTestCase") != nil else { return nil }
        let how = UserDefaults.standard.string(forKey: "lyrics") ?? "none"
        return LyricsModel(output: { (LyricsModel.Output(key: "pretend", name: "Studio headphones"), delay: 0) }) { PretendLyrics(how: how) }
    }

    /// `-backs YES`: every album has a back and three pages inside. Without it none has any: no screenshot and no test may ask the real archive.
    static func albumPages() -> AlbumPages? {
        guard UserDefaults.standard.string(forKey: "tab") != nil || NSClassFromString("XCTestCase") != nil else { return nil }
        guard UserDefaults.standard.bool(forKey: "backs") else { return AlbumPages(finder: nil) }
        let all = AlbumBack(back: PretendService.art(50), inside: (51...53).map(PretendService.art))
        return AlbumPages(finder: .init(known: { _ in all }, find: { _, _ in all }))
    }

    /// `-because YES`: a made-up YouTube Music that relates ten songs to every one. Without it there are no such rows: no screenshot and no test may ask the real one.
    static func because(_ library: Library, _ streams: Streams) -> Because? {
        guard UserDefaults.standard.string(forKey: "tab") != nil || NSClassFromString("XCTestCase") != nil else { return nil }
        guard UserDefaults.standard.bool(forKey: "because") else { return Because(library: library, streams: streams) }
        return Because(library: library, streams: streams) { path in
            try BecauseMaker(path: path, file: .temporaryDirectory.appending(path: "\(UUID().uuidString).json"), chance: 4, find: { "video of \($0.title)" }, related: { video in
                let names = ["Low Tide", "Paper Moon", "Second Sun", "Cold Harbor", "Long Division", "Salt Flats", "Tin Roof", "Sundial", "Ferry Lights", "Clear Out"]
                let artists = ["Ines Okoro", "The Lanterns", "Halden Row", "Vesper Line", "Coral Static", "Tomas Reyl"]
                return names.enumerated().map { n, name in
                    RemoteTrack(id: "\(video)\(n)", title: "\(name) \(video.count % 7 + 1)", artists: [artists[(n + video.count) % 6]], album: name, artURL: PretendService.art(n * 3 + video.count), durationMs: 200_000)
                }
            })
        }
    }

    /// `-releases YES`: a made-up YouTube Music where every artist has something new. Without it there is no such row: no screenshot and no test may ask the real one.
    static func releases(_ library: Library, _ streams: Streams) -> Releases? {
        guard UserDefaults.standard.string(forKey: "tab") != nil || NSClassFromString("XCTestCase") != nil else { return nil }
        guard UserDefaults.standard.bool(forKey: "releases") else { return Releases(library: library, streams: streams) }
        return Releases(library: library, streams: streams) { path in
            try ReleaseMaker(path: path, file: .temporaryDirectory.appending(path: "\(UUID().uuidString).json"), find: { (FoundArtist(id: "UC" + $0, name: $0), true) }, page: { id in
                let name = String(id.dropFirst(2)), year = Calendar.current.component(.year, from: Date())
                let albums = ["Slow Weather", "The Long Room", "Northern Line", "Everything After"], n = name.count
                return ArtistPage(artist: FoundArtist(id: id, name: name), singles: (0..<2).map {
                    FoundAlbum(id: "MPREb_\(name)\($0)", title: albums[(n + $0) % 4], artist: "", cover: PretendService.art(n * 5 + $0), year: String(year - $0), kind: "Single")
                })
            })
        }
    }

    nonisolated private static func version(_ n: Int, _ words: String, _ label: String, _ by: String, _ seconds: Int, isSong: Bool) -> SongVersion {
        SongVersion(song: RemoteTrack(id: "pretendver\(n)", title: words + label, artists: [by], artURL: PretendService.art(n * 7), durationMs: seconds * 1000), isSong: isSong)
    }

    /// Made-up versions of whatever is on: no screenshot and no test may ask the real YouTube.
    static func versions() -> VersionSource? {
        guard UserDefaults.standard.string(forKey: "tab") != nil || NSClassFromString("XCTestCase") != nil else { return nil }
        return VersionSource(songs: { words in
            [version(1, words, "", "Marlow Vane", 187, isSong: true), version(2, words, " (Live)", "Marlow Vane", 251, isSong: true), version(3, words, " (Acoustic)", "Ines Okoro", 204, isSong: true)]
        }, videos: { words in
            [version(4, words, " (Official Video)", "Marlow Vane", 233, isSong: false), version(5, words, " full album version", "Slow Uploads", 0, isSong: false)]
        })
    }

    /// `-moods YES`: made-up moods and genres. Without it there are none: no screenshot and no test may ask the real YouTube.
    static func moods(_ streams: Streams) -> Moods? {
        guard UserDefaults.standard.string(forKey: "tab") != nil || NSClassFromString("XCTestCase") != nil else { return nil }
        guard UserDefaults.standard.bool(forKey: "moods") else { return Moods(book: nil, streams: streams) }
        func tiles(_ titles: [String], _ colors: [UInt32]) -> [MoodTile] { titles.enumerated().map { MoodTile(title: $1, params: $1, color: 0xFF00_0000 | colors[$0 % colors.count]) } }
        let colors: [UInt32] = [0xA4DEFF, 0xFFB100, 0x4CAF50, 0xE53935, 0x8E24AA, 0x00897B]
        let grids = MoodGrids(moods: tiles(["Chill", "Commute", "Energize", "Feel good", "Focus", "Party", "Romance", "Sleep", "Workout"], colors),
                              genres: tiles(["African", "Country & Americana", "Folk & acoustic", "Hip-hop", "Indie & alternative", "Rock", "Songwriters"], colors.reversed()))
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return Moods(book: MoodBook(folder: folder, grids: { grids }, page: { tile in
            let first = tile.title.count
            func cards(_ names: [String], _ by: String, _ kind: String, _ page: String) -> [FoundAlbum] {
                names.enumerated().map { n, name in FoundAlbum(id: "\(page)pretend\(n)", title: name, artist: by, cover: PretendService.art(first * 5 + n), kind: kind) }
            }
            let lists = cards(["\(tile.title) classics", "Late and quiet", "Open windows"], "YouTube Music", "Playlist", "VL")
            guard grids.genres.contains(tile) else { return MoodPage(title: tile.title, shelves: [MoodShelf(title: "Slow mornings", cards: lists), MoodShelf(title: "Unwind", cards: lists.reversed())]) }
            let songs = ["Glass Hours", "Signal Fire", "Quiet Machines", "Half Light"].enumerated().map { n, name in
                RemoteTrack(id: "pretendsng\(n + 2)", title: name, artists: ["Marlow Vane"], album: "Switchboard", artURL: PretendService.art(first + n), durationMs: 200_000)
            }
            return MoodPage(title: tile.title, shelves: [MoodShelf(title: "Songs", songs: songs), MoodShelf(title: "Featured playlists", cards: lists),
                                                         MoodShelf(title: "Albums", cards: cards(["Switchboard", "Night Drive"], "Marlow Vane", "Album", "MPREb_"))])
        }), streams: streams)
    }

    /// A made-up catalogue: no screenshot may ask the real YouTube.
    static func catalog() -> Catalog? {
        guard UserDefaults.standard.string(forKey: "tab") != nil else { return nil }
        func song(_ n: Int, _ title: String, album: String = "Switchboard") -> RemoteTrack {
            RemoteTrack(id: "pretendsng\(n)", title: title, artists: n == 2 ? ["Marlow Vane", "Ines Okoro"] : ["Marlow Vane"], album: album, artURL: PretendService.art(n + 30),
                        durationMs: 180_000 + n * 7000, explicit: n == 3 ? true : nil)
        }
        let artist = FoundArtist(id: "UCpretend", name: "Marlow Vane", picture: PretendService.art(41), audience: "2.4M monthly audience")
        let albums = ["Switchboard", "Night Drive", "Paper Lanterns", "Low Tide"].enumerated().map { n, title in
            FoundAlbum(id: "MPREb_pretend\(n)", title: title, artist: "Marlow Vane", cover: PretendService.art(n + 50), year: "\(2024 - n)", kind: n == 3 ? "EP" : "Album", explicit: n == 0)
        }
        let titles = ["Switchboard", "Glass Hours", "Signal Fire", "Quiet Machines", "Half Light", "Northbound", "Static Bloom", "Afterimage"]
        let songs = titles.enumerated().map { song($0 + 1, $1) }
        return Catalog(search: { words in
            if words.lowercased().contains("nothing") { return Found() }
            if words.lowercased().contains("offline") { throw URLError(.notConnectedToInternet) }
            return Found(top: .artist(artist), songs: songs, artists: [FoundArtist(id: "UCpretend2", name: "Ines Okoro", picture: PretendService.art(44)),
                                                                   FoundArtist(id: "UCpretend3", name: "The Lanterns", picture: nil)], albums: albums)
        }, album: { id in
            let album = albums.first { $0.id == id } ?? albums[0]
            return AlbumPage(album: album, artistID: artist.id, songs: songs.map { var s = $0; s.album = album.title; s.artURL = album.cover; return s }, length: "8 songs \u{2022} 27 minutes",
                             about: "The third album by Marlow Vane, recorded over one winter.")
        }, artist: { _ in
            ArtistPage(artist: artist, about: "Marlow Vane writes slow songs for late drives.", songs: songs.prefix(5).map { var s = $0; s.durationMs = 0; return s },
                       albums: Array(albums.prefix(3)), singles: Array(albums.suffix(1)))
        }, artistOf: { _ in artist }, albumOf: { _ in albums[0] })
    }

    /// Downloads that ask nobody: four songs come in, one can't be found, and the rest stay partway. Liked songs come in.
    static func downloads(_ library: Library, _ settings: DownloadSettings) -> Downloads? {
        // Every screenshot names its tab. None of them may look for the made-up songs on the real YouTube.
        guard UserDefaults.standard.string(forKey: "tab") != nil else { return nil }
        let comesIn = pretend != nil
        let downloads = Downloads(library: library, settings: settings, sound: { song, _ in
            // `-youtube busy`: YouTube asks to wait.
            if UserDefaults.standard.string(forKey: "youtube") == "busy" { throw SoundProblem.busy }
            if song.song.id.hasSuffix("3") { throw SoundProblem.noMatch }
            return SoundFile(url: URL(string: "https://stash.invalid/\(song.song.id.hasPrefix("liked") ? 1 : song.id)")!, length: nil)
        }, fetch: { request, progress in
            await progress(0.4)
            if !comesIn || (Int(request.url!.lastPathComponent) ?? 9) > 5 { try await Task.sleep(for: .seconds(600)) }
            let file = URL.temporaryDirectory.appending(path: UUID().uuidString + ".m4a")
            let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
            let silence = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 88_200)!
            silence.frameLength = 88_200
            try AVAudioFile(forWriting: file, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 1]).write(from: silence)
            return file
        }, watchesNetwork: false)
        // `-metered YES`: the phone is on mobile data.
        if UserDefaults.standard.bool(forKey: "metered") { downloads.changed(to: .metered) }
        return downloads
    }

    /// `-genres YES`: a made-up Last.fm that knows four genres. Without it nobody is asked: no screenshot and no test may ask the real one.
    static func listening(_ library: Library) -> Listening? {
        guard UserDefaults.standard.string(forKey: "tab") != nil || NSClassFromString("XCTestCase") != nil else { return nil }
        let history = UserDefaults.standard.string(forKey: "scrobbling") == "YES" ? Listening.history(of: library, keys: LastFmKeys(key: "pretend", secret: "pretend", server: "", version: "0")!, send: PretendLastFm.send) : nil
        guard UserDefaults.standard.bool(forKey: "genres") else { return Listening(library: library, history: history) }
        return Listening(library: library, history: history) { path in
            try GenreFinder(path: path, keys: LastFmKeys(key: "pretend", secret: "", server: "", version: "0")!) { request in
                let artist = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "artist" }?.value ?? ""
                let names = ["dream pop", "indie rock", "shoegaze", "ambient"], n = artist.count % 4
                let answer = ["toptags": ["tag": [["name": names[n], "count": 100], ["name": names[(n + 1) % 4], "count": 60], ["name": "seen live", "count": 90]]]]
                return (try JSONSerialization.data(withJSONObject: answer), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
        }
    }

    /// `-heard YES`: what was played in the last 130 days, made up, and the same each time.
    static func heard(_ library: Library, _ listening: Listening, _ sync: SyncModel) async {
        await listening.load()
        guard UserDefaults.standard.bool(forKey: "heard"), listening.glance == nil, !library.tracks.isEmpty else { return }
        let songs = library.tracks.sorted { $0.title < $1.title }, now = Date(), midnight = Calendar.current.startOfDay(for: now), told = library.onPlay
        library.onPlay = {}
        for day in (0..<130).reversed() {
            for n in 0..<[4, 7, 3, 0, 11, 6, 9][(day + day / 9) % 7] {
                let track = songs[(day * 3 + n * n) % (n % 2 == 0 ? min(3, songs.count) : songs.count)], length = Double(track.durationMs) / 1000
                let at = day == 0 ? now.addingTimeInterval(-600 * Double(n + 1)) : midnight.addingTimeInterval(-86_400 * Double(day) + 3600 * Double([8, 12, 18, 17, 21, 22][(day + n) % 6]) + 240 * Double(n))
                // Some with an album, some with a playlist of the listener's own, and some from Liked Songs.
                let list: PlayedFrom = switch (day + n) % 6 {
                case 0, 1: .album(track.album, track.artist)
                case 2: sync.own.first.map { .playlist($0) } ?? .alone
                case 3 where day % 4 == 1: .liked
                default: .alone
                }
                var listen = Listen(track, length: length, at: at, from: list)
                _ = listen.sounded(length * (n % 4 == 3 ? 0.6 : 1))
                _ = library.add(listen)
            }
        }
        library.onPlay = told
        listening.changed()
    }

    private static func pretendSync(_ sync: SyncModel) async {
        guard let how = pretend, how != "waits" else { return }
        sync.start()
        if how == "slow" { try? await Task.sleep(for: .seconds(1)) } else { await sync.finish() }
        // Online every playlist is there without being picked.
        if sync.picked.isEmpty, !UserDefaults.standard.bool(forKey: "online") { await sync.pick(sync.playlists(of: .spotify).filter { $0.kind == .playlist }.prefix(3).map(\.id), true) }
        // `-likes YES`: Spotify's liked songs are kept too.
        if UserDefaults.standard.bool(forKey: "likes") { await sync.pick(sync.playlists(of: .spotify).filter { $0.kind == .liked }.map(\.id), true) }
    }

    /// `-autobackup YES`: they are on, into a folder of the app's own. `-autobackup gone`: a folder that isn't there any more.
    static func backUp(_ auto: AutoBackups) async {
        guard let how = UserDefaults.standard.string(forKey: "autobackup") else { return }
        let folder = URL.temporaryDirectory.appending(path: "Backups of Stash")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        await auto.use(folder, every: .day)
        guard how == "gone" else { return }
        try? FileManager.default.removeItem(at: folder)
        await auto.saveIfDue(at: Date(timeIntervalSinceNow: 86_400))
    }

    static func run(_ library: Library, _ player: Player, _ sync: SyncModel) async {
        await pretendSync(sync)
        // `-stream YES`: the first song that isn't on this phone plays, from partway in.
        if UserDefaults.standard.bool(forKey: "stream") {
            await sync.loadStreams()
            player.play(Array(library.streams.sorted { $0.title < $1.title }.prefix(20)))
            for _ in 0..<50 where player.isBuffering { try? await Task.sleep(for: .milliseconds(100)) }
            player.seek(to: player.duration * 0.4)
        }
        // `-block YES`: a few songs of the first playlist are kept out.
        if UserDefaults.standard.bool(forKey: "block"), library.blocked.isEmpty, let first = sync.picked.first { library.block(await sync.songs(in: first.id).prefix(5).map { Track(streaming: $0) }) }
        guard UserDefaults.standard.bool(forKey: "demo") else { return }
        let files = (try? FileManager.default.contentsOfDirectory(at: .documentsDirectory.appending(path: "Demo"), includingPropertiesForKeys: nil)) ?? []
        if library.tracks.isEmpty {
            await library.add(files.sorted { $0.lastPathComponent < $1.lastPathComponent })
            for t in library.tracks.prefix(2) { library.toggleLike(t) }
        }
        // `-own YES`: two playlists the listener made, one still empty. `-own save`: a song is being saved to one.
        if let own = UserDefaults.standard.string(forKey: "own") {
            await sync.load()
            if sync.own.isEmpty {
                _ = await sync.make("Late Drives", with: Array(library.tracks.sorted { $0.title < $1.title }.prefix(4)))
                _ = await sync.make("Sunday Morning")
            }
            if own == "save" { sync.saving = Saving(library.tracks.first) }
        }
        player.play(library.tracks, from: 1)
        player.seek(to: player.duration * 0.4)
        library.message = nil
        // `-home full`: every rail of Home has something on it.
        guard UserDefaults.standard.string(forKey: "home") == "full" else { return }
        await sync.load()
        await sync.pick(sync.playlists.filter { $0.kind == .mix && !$0.isOn }.map(\.id), true)
        // `-favorite YES`: the last mix of each rail is one, and the last playlist is pinned.
        if UserDefaults.standard.bool(forKey: "favorite") {
            for rail in MixRail.allCases { if let mix = sync.playlists.last(where: { $0.rail == rail }) { await sync.place(mix.id, .first) } }
            if let last = sync.shown.last(where: { $0.kind == .playlist }) { await sync.setPinned(last.id, true) }
        }
        if !library.tracks.contains(where: \.isLiked) { for t in library.tracks.prefix(2) { library.toggleLike(t) } }
    }
}

/// A Last.fm and a YouTube Music that know sixteen artists, and have any song.
/// A made-up listener's page on Last.fm, more than a year of it and the same each time. `-lastFm waits`: its second page never comes. `-lastFm fails`: it only says how much there is.
enum PretendLastFm {
    private static let songs = [("Paper Moon", "Ines Okoro"), ("Second Sun", "The Lanterns"), ("Low Tide", "Ines Okoro"), ("Salt Flats", "Halden Row"), ("Ferry Lights", "Vesper Line"),
                                ("Tin Roof", "Coral Static"), ("Sundial", "Halden Row"), ("Cold Harbor", "Tomas Reyl"), ("Long Division", "Vesper Line"), ("Clear Out", "The Lanterns")]
    private static let covers = songs.indices.map { PretendService.art($0 * 7 + 2) }

    static let send: Send = { request in
        func answer(_ object: [String: Any]) throws -> (Data, HTTPURLResponse) {
            (try JSONSerialization.data(withJSONObject: object), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        let asked = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String { asked.first { $0.name == name }?.value ?? "" }
        func number(_ name: String) -> Int { Int(value(name)) ?? 0 }
        switch value("method") {
        case "user.getInfo": return try answer(["user": ["registered": ["unixtime": "\(Int(Date().timeIntervalSince1970) - 400 * 86_400)"]]])
        case "artist.getTopTags":
            let names = ["dream pop", "indie rock", "shoegaze", "ambient"], n = value("artist").count % 4
            return try answer(["toptags": ["tag": [["name": names[n], "count": 100], ["name": names[(n + 1) % 4], "count": 60]]]])
        case "user.getRecentTracks":
            let how = UserDefaults.standard.string(forKey: "lastFm"), (from, to, page, limit) = (number("from"), number("to"), number("page"), number("limit"))
            if how == "fails", limit > 1 { throw URLError(.notConnectedToInternet) }
            if how == "waits", page > 1 { try await Task.sleep(for: .seconds(600)) }
            var all: [(at: Int, song: Int)] = []
            for day in from / 86_400...to / 86_400 {
                let hours = [13, 17, 22, 23, 2, 3], count = 6 + day * 7 % 6
                for n in 0..<count {
                    let hour: Int = hours[(day + n) % 6], most: Int = n % 2 == 0 ? 3 : 10
                    let at: Int = day * 86_400 + hour * 3600 + n * 240, song: Int = (day * 3 + n * n) % most
                    all.append((at, song))
                }
            }
            all = all.filter { (from...to).contains($0.at) }.sorted { $0.at > $1.at }
            let shown = all.dropFirst((page - 1) * limit).prefix(limit).map { play -> [String: Any] in
                let song = songs[play.song]
                return ["name": song.0, "artist": ["#text": song.1], "album": ["#text": song.0], "date": ["uts": "\(play.at)"], "image": [["size": "large", "#text": covers[play.song]]]]
            }
            return try answer(["recenttracks": ["track": shown, "@attr": ["totalPages": "\((all.count + limit - 1) / limit)", "total": "\(all.count)"]] as [String: Any]])
        default: return try answer(["error": 6])
        }
    }
}

enum PretendLinks {
    static func file(_ what: String) -> URL {
        let file = URL.temporaryDirectory.appending(path: "road_trip.csv")
        let songs: [String] = (0..<40).map { n in
            let artist = PretendRadio.artists[(n * 7) % PretendRadio.artists.count], ms = 150_000 + n * 4_000
            return "\(artist),Song \(n + 1),\(ms)"
        }
        let text: String
        switch what {
        case "links": text = "https://open.spotify.com/playlist/0000000000000000000000\nhttps://open.spotify.com/playlist/A000000000000000000000"
        case "none": text = "Milk\nBread"
        default: text = "Artist,Title,Duration (ms)\n" + songs.joined(separator: "\n")
        }
        try? Data(text.utf8).write(to: file)
        return file
    }

    /// Spotify's embed pages, for a playlist with an A in front as long as the page can hold, one with a B that is private, and one song at Deezer.
    // Written out one step at a time: all of it at once is more than the compiler can take.
    static let send: Send = { request in try answer(request) }

    private static func answer(_ request: URLRequest) throws -> (Data, HTTPURLResponse) {
        guard let url = request.url else { throw URLError(.badURL) }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        if url.host == "api.deezer.com" {
            let people: [[String: Any]] = [["name": "Vesper Line"], ["name": "Ada Voss"]], album: [String: Any] = ["title": "Harbour", "cover_xl": PretendService.art(66)]
            let song: [String: Any] = ["id": 7, "title": "Night Ferry", "duration": 214, "artist": people[0], "contributors": people, "album": album]
            return (try JSONSerialization.data(withJSONObject: song), response)
        }
        let id = url.lastPathComponent
        if url.host == "stashfm.app" { return (try JSONSerialization.data(withJSONObject: ["track": song(4)]), response) }
        guard url.host == "open.spotify.com", !id.hasPrefix("B") else { throw URLError(.notConnectedToInternet) }
        let isAlbum = url.path.contains("/album/"), count = isAlbum ? 9 : id.hasPrefix("A") ? 100 : 14
        let rows: [[String: Any]] = (0..<count).map { row($0, isAlbum) }, picture: [String: Any] = ["url": PretendService.art(63), "width": 640]
        let entity: [String: Any] = ["type": isAlbum ? "album" : "playlist", "name": isAlbum ? "Switchboard" : "Songs for the drive home", "subtitle": isAlbum ? "Halden Row" : "Ines", "trackList": rows,
                                     "coverArt": ["sources": [picture]] as [String: Any]]
        let data: [String: Any] = ["entity": entity], state: [String: Any] = ["data": data], page: [String: Any] = ["state": state], props: [String: Any] = ["pageProps": page], all: [String: Any] = ["props": props]
        let words = String(decoding: try JSONSerialization.data(withJSONObject: all), as: UTF8.self)
        return (Data("<script id=\"__NEXT_DATA__\" type=\"application/json\">\(words)</script>".utf8), response)
    }

    /// Stash's server for shared mixes, with one mix that somebody else shares. One whose id ends in 0 isn't shared any more.
    static let mixes: Send = { request in try mix(request) }

    private static func mix(_ request: URLRequest) throws -> (Data, HTTPURLResponse) {
        guard let url = request.url else { throw URLError(.badURL) }
        var fields: [String: Any] = ["version": 1], code = 200
        if url.lastPathComponent.hasSuffix("0") { code = 410 } else if request.httpMethod == "POST" { fields["id"] = "Pretend3" } else if request.httpMethod == "GET", url.lastPathComponent != "version" {
            let covers: [String] = (0..<4).map { PretendService.art($0 * 5 + 60) }, songs: [[String: Any]] = (0..<14).map(song)
            fields = ["v": 1, "version": 1, "name": "Slow Sunday Morning", "sharedBy": "Ines", "covers": covers, "tracks": songs, "updatedAt": Date().timeIntervalSince1970 - 7_300]
        }
        return (try JSONSerialization.data(withJSONObject: fields), HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: nil)!)
    }

    private static func song(_ n: Int) -> [String: Any] {
        let title = n < 9 ? titles[n] : "\(titles[n % 9]) \(n / 9 + 1)", artist = PretendRadio.artists[(n * 3) % PretendRadio.artists.count], ms = 171_000 + (n * 9_000) % 100_000
        return ["t": title, "a": artist, "d": ms, "sp": String(format: "%022d", n + 700)]
    }

    private static let titles = ["Paper Moon", "Second Sun", "Low Tide", "Salt Flats", "Ferry Lights", "Tin Roof", "Sundial", "Cold Harbor", "Long Division"]

    private static func row(_ n: Int, _ isAlbum: Bool) -> [String: Any] {
        let number = String(format: "%022d", isAlbum ? n + 500 : n), title = n < 9 ? titles[n] : "\(titles[n % 9]) \(n / 9 + 1)"
        let artist = isAlbum ? "Halden Row" : PretendRadio.artists[(n * 5) % PretendRadio.artists.count], ms = 171_000 + (n * 9_000) % 100_000
        return ["uri": "spotify:track:\(number)", "title": title, "subtitle": artist, "duration": ms, "entityType": "track"]
    }

    static func weekly(_ request: URLRequest, isNone: Bool) throws -> (Data, HTTPURLResponse) {
        let lists: [[String: Any]] = ["Weekly Jams", "Weekly Exploration"].enumerated().map { n, name in
            let playlist: [String: Any] = ["title": "\(name) for demo", "identifier": "https://listenbrainz.org/playlist/00000000-0000-4000-8000-00000000000\(n)", "date": "2026-12-28"]
            return ["playlist": playlist]
        }
        let answer: [String: Any] = request.url!.path.contains("createdfor") ? ["playlists": isNone ? [] : lists] : ["valid": true, "user_name": "demo"]
        return (try JSONSerialization.data(withJSONObject: answer), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
}

enum PretendRadio {
    static let artists = ["Ines Okoro", "The Lanterns", "Halden Row", "Vesper Line", "Coral Static", "Tomas Reyl", "Mira Solberg", "Low Harbour", "Night Ferry", "Otto Lund", "Paper Atlas",
                          "June Calloway", "Fallow Fields", "Signal Hill", "Ada Voss", "Quiet Motors"]

    private static func answer(_ request: URLRequest, _ object: [String: Any]) throws -> (Data, HTTPURLResponse) {
        (try JSONSerialization.data(withJSONObject: object), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }

    static let lastFm: Send = { request in
        guard request.url?.host != "musicbrainz.org" else { return try answer(request, ["artists": [Any]()]) }
        let asked = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String { asked.first { $0.name == name }?.value ?? "" }
        switch value("method") {
        case "artist.getSimilar": return try answer(request, ["similarartists": ["artist": artists.map { ["name": $0, "match": "0.8"] }]])
        case "track.getSimilar": return try answer(request, ["similartracks": ["track": artists.flatMap { artist in ["Paper Moon", "Second Sun"].map { ["name": $0, "match": 0.7, "artist": ["name": artist]] } }]])
        case "artist.getTopTracks":
            return try answer(request, ["toptracks": ["track": ["Low Tide", "Harbour", "Slow Signal", "Salt and Wire", "Morning Room"].map { ["name": $0, "playcount": "900", "artist": ["name": value("artist")]] }]])
        default: throw URLError(.notConnectedToInternet)
        }
    }

    /// A search finds the song that was asked for: its artist is one of the sixteen, or whoever the first two words name.
    static let youTube: Send = { request in
        let body = (request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) }) as? [String: Any], query = body?["query"] as? String ?? ""
        let artist = artists.first { query.hasPrefix($0) } ?? query.split(separator: " ").prefix(2).joined(separator: " ")
        let title = String(query.dropFirst(artist.count)).trimmingCharacters(in: .whitespaces), number = query.unicodeScalars.reduce(7) { ($0 &* 31 &+ Int($1.value)) % 99_999_999 }
        func column(_ runs: [[String: Any]]) -> [String: Any] { ["musicResponsiveListItemFlexColumnRenderer": ["text": ["runs": runs]]] }
        let row: [String: Any] = ["musicResponsiveListItemRenderer": [
            "playlistItemData": ["videoId": "pr" + String(format: "%09d", number)],
            "thumbnail": ["musicThumbnailRenderer": ["thumbnail": ["thumbnails": [["url": PretendService.art(number % 12 + 60), "width": 120]]]]],
            "flexColumns": [column([["text": title]]), column([["text": artist, "navigationEndpoint": ["browseEndpoint": ["browseId": "UCpretend"]]]])],
        ]]
        let list = ["sectionListRenderer": ["contents": [["musicShelfRenderer": ["contents": title.isEmpty ? [] : [row]]]]]]
        return try answer(request, ["contents": ["tabbedSearchResultsRenderer": ["tabs": [["tabRenderer": ["content": list]]]]]])
    }
}

/// Words that nobody has written a song to.
struct PretendLyrics: LyricsGiver {
    let how: String
    static let lines = ["Leave a light on by the window", "I will be there when it is late", "(late, late)", "", "Every station has a number", "Every number has a name", "Say it slowly", "Say it over",
                        "Till the static sounds the same"]

    var lyrics: Lyrics {
        // One line every four seconds, over and over. The second of each four is sung by someone else.
        let all = (0..<60).map { ($0 * 4000, Self.lines[$0 % Self.lines.count]) }
        switch how {
        case "words":
            func time(_ ms: Int) -> String { String(format: "%d.%03ds", ms / 1000, ms % 1000) }
            let rows = all.filter { !$0.1.isEmpty && !$0.1.hasPrefix("(") }.map { from, line in
                let words = line.split(separator: " "), each = 3600 / words.count
                let spans = words.enumerated().map { #"<span begin="\#(time(from + $0 * each))" end="\#(time(from + ($0 + 1) * each))">\#($1)</span>"# }.joined(separator: " ")
                let behind = line.hasPrefix("I will") ? #"<span ttm:role="x-bg"><span begin="\#(time(from + 2800))" end="\#(time(from + 3300))">late,</span> <span begin="\#(time(from + 3300))" end="\#(time(from + 3900))">late</span></span>"# : ""
                return #"<p begin="\#(time(from))" end="\#(time(from + 3600))" ttm:agent="\#(line.hasPrefix("Every number") ? "v2" : "v1")">\#(spans)\#(behind)</p>"#
            }
            return Lyrics(ttml: #"<tt xmlns:ttm="x"><head><metadata><ttm:agent type="person" xml:id="v1"/><ttm:agent type="person" xml:id="v2"/></metadata></head><body><div>\#(rows.joined())</div></body></tt>"#, source: "pretend")
        case "lines": return Lyrics(lrc: all.map { String(format: "[%02d:%02d.00]", $0.0 / 60_000, $0.0 / 1000 % 60) + $0.1 }.joined(separator: "\n"), source: "pretend")
        case "plain": return Lyrics(plain: (Self.lines + [""] + Self.lines).joined(separator: "\n"), source: "pretend")
        case "instrumental": return Lyrics(isInstrumental: true, source: "pretend")
        default: return Lyrics()
        }
    }

    func kept(for track: Track) async -> Lyrics? { nil }
    func find(_ track: Track, isWatched: Bool) async throws -> Lyrics {
        if how == "fails" { throw URLError(.notConnectedToInternet) }
        return lyrics
    }
    func withWordTimes(_ track: Track, byHand: Bool) async throws -> Lyrics? { nil }
    func setOffset(_ ms: Int, of track: Track) async {}
}
#endif
