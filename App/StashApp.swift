import AVFoundation
import MetricKit
import StashKit
import SwiftUI

@main
struct StashApp: App {
    @State private var library: Library
    @State private var player: Player
    @State private var accounts: Accounts
    @State private var sync: SyncModel
    @State private var downloads: Downloads
    @State private var downloadSettings: DownloadSettings
    @State private var search: Search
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
        let player = Player(library: library)
        _player = State(initialValue: player)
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
        let search = Search(catalog: DebugLaunch.catalog() ?? .youTube(send: Downloads.youTube))
        #else
        let search = Search(catalog: .youTube(send: Downloads.youTube))
        #endif
        _search = State(initialValue: search)
        #if DEBUG
        _updates = State(initialValue: DebugLaunch.updates() ?? Updates())
        #else
        _updates = State(initialValue: Updates())
        #endif
        _downloads = State(initialValue: downloads)
        sync.onChange = { downloads.start() }
        sync.onLeave = { downloads.letGo() }
        downloads.onArrival = { Task { await sync.load() } }
        openAgain = {
            let isBack = library.open()
            if isBack { UserDefaults.standard.fallBack(on: UserDefaults.file) }
            accounts.open()
            sync.open()
            downloads.open()
            guard isBack else { return }
            Journal.shared.open(in: library.folder.appending(path: "log"))
            Journal.shared.note("app", "the library couldn't be opened at the start, and is open now")
            downloadSettings.read()
            search.read()
            player.restore()
        }
        sync.openAgain = openAgain
        AutoSync.register(sync, downloads)
    }

    var body: some Scene {
        WindowGroup {
            Shell()
                .followsAlbum(of: player)
                .stashTheme()
                .environment(library)
                .environment(player)
                .environment(accounts)
                .environment(sync)
                .environment(downloads)
                .environment(downloadSettings)
                .environment(search)
                .environment(updates)
                .onChange(of: scene, initial: true) { _, now in
                    openAgain()
                    Crashes.shared.isOnScreen = now == .active
                    if now != .inactive { Journal.shared.note("app", now == .active ? "on the screen" : "in the background") }
                    switch now {
                    case .active:
                        downloads.start()
                        Task { await sync.comeBack() }
                        Task { await updates.lookNowAndThen() }
                    // Asked again each time: iOS forgets a request once it has been used.
                    case .background: sync.plan()
                    default: break
                    }
                }
                #if DEBUG
                .task { await DebugLaunch.run(library, player, sync) }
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
    /// `-lossless busy`: one that is too busy.
    static func lossless() -> Lossless? {
        guard let how = UserDefaults.standard.string(forKey: "lossless") else { return nil }
        let isSpent = how == "spent"
        // At the next full hour, so the screenshots say a whole one.
        let resets = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 / 3600).rounded(.up) * 3600 + 3600)
        return Lossless(find: { song in
            if how == "busy" { throw TidalProblem.busy(seconds: 240) }
            return isSpent ? TidalTrack(id: "td:1", song: song, best: "lossless") : nil
        }, sound: { _, _ in throw TidalProblem.spent(until: resets) }, pieces: { _ in "" },
           allowance: { _ in Allowance(used: isSpent ? 300 : 212, limit: 300, resetsAt: resets) })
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
        })
    }

    /// Downloads that ask nobody: four songs come in, one can't be found, and the rest stay partway. Liked songs come in.
    static func downloads(_ library: Library, _ settings: DownloadSettings) -> Downloads? {
        // Every screenshot names its tab. None of them may look for the made-up songs on the real YouTube.
        guard UserDefaults.standard.string(forKey: "tab") != nil else { return nil }
        let comesIn = pretend != nil
        let downloads = Downloads(library: library, settings: settings, sound: { song in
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

    private static func pretendSync(_ sync: SyncModel) async {
        guard let how = pretend, how != "waits" else { return }
        sync.start()
        if how == "slow" { try? await Task.sleep(for: .seconds(1)) } else { await sync.finish() }
        if sync.picked.isEmpty { await sync.pick(sync.playlists(of: .spotify).filter { $0.kind == .playlist }.prefix(3).map(\.id), true) }
        // `-likes YES`: Spotify's liked songs are kept too.
        if UserDefaults.standard.bool(forKey: "likes") { await sync.pick(sync.playlists(of: .spotify).filter { $0.kind == .liked }.map(\.id), true) }
    }

    static func run(_ library: Library, _ player: Player, _ sync: SyncModel) async {
        await pretendSync(sync)
        guard UserDefaults.standard.bool(forKey: "demo") else { return }
        let files = (try? FileManager.default.contentsOfDirectory(at: .documentsDirectory.appending(path: "Demo"), includingPropertiesForKeys: nil)) ?? []
        if library.tracks.isEmpty {
            await library.add(files.sorted { $0.lastPathComponent < $1.lastPathComponent })
            for t in library.tracks.prefix(2) { library.toggleLike(t.id) }
        }
        player.play(library.tracks, from: 1)
        player.seek(to: player.duration * 0.4)
        library.message = nil
        // `-home full`: every rail of Home has something on it.
        guard UserDefaults.standard.string(forKey: "home") == "full" else { return }
        await sync.load()
        await sync.pick(sync.playlists.filter { $0.kind == .mix && !$0.isOn }.map(\.id), true)
        if !library.tracks.contains(where: \.isLiked) { for t in library.tracks.prefix(2) { library.toggleLike(t.id) } }
    }
}
#endif
