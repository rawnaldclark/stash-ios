import Foundation
import Observation
import StashKit

/// Stash's own mixes, as the screens see them: Daily Discover, and the ones the listener made.
@MainActor @Observable
final class Mixes {
    /// What makes them: the library's file, and what is told each time one of them has changed.
    typealias Make = @MainActor (_ library: String, _ changed: @escaping @Sendable () async -> Void) throws -> MixMaker

    private(set) var all: [Mix] = []
    /// Their songs that aren't on this phone.
    private var streams: [Int64: Track] = [:]
    /// Settings › Library & Storage › Stash Mixes. Off: they are hidden, and no new songs are looked for.
    var isOn: Bool {
        didSet {
            guard isOn != oldValue else { return }
            defaults.set(isOn, forKey: "stashMixes")
            Task { [maker, isOn] in if isOn { await self.catchUp() } else { await maker?.stop() } }
        }
    }
    /// "Minimize for now": Daily Discover is off Home until Stash starts again.
    var isMinimized = false
    /// Whether there can be any: a build without something to ask Last.fm with has none.
    var isPossible: Bool { make != nil }

    /// Told when one of them has other songs.
    @ObservationIgnored var onChange: () -> Void = {}
    @ObservationIgnored private let library: Library
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let make: Make?
    @ObservationIgnored private var maker: MixMaker?

    init(library: Library, defaults: UserDefaults = .standard, make: Make?) {
        self.library = library
        self.defaults = defaults
        self.make = make
        isOn = defaults.object(forKey: "stashMixes") as? Bool ?? true
        open()
    }

    /// The ones this build can make.
    static func built(_ library: Library, _ streams: Streams, user: @escaping @MainActor () -> String?) -> Mixes {
        Mixes(library: library, make: LastFmKeys.built().map { keys in
            { path, changed in
                try MixMaker(path: path, keys: keys, send: Journal.shared.noting("mixes", unnamed: true, Downloads.plain), isOnline: { await streams.isOnline }, user: { await user() }, changed: changed)
            }
        })
    }

    /// Opens the library when that didn't work before: see `StashApp.openAgain`.
    func open() {
        guard maker == nil, let make else { return }
        isOn = defaults.object(forKey: "stashMixes") as? Bool ?? true
        maker = try? make(library.folder.appending(path: "library.db").path(percentEncoded: false)) { [weak self] in await self?.load() }
        Task { await load() }
    }

    /// Reads the choice again: see `StashApp.readSettings`.
    func read() { isOn = defaults.object(forKey: "stashMixes") as? Bool ?? true }

    func load() async {
        guard let maker, let mixes = try? await maker.mixes(), let songs = try? await maker.streams() else { return }
        let found = Dictionary(songs.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        if found != streams { streams = found }
        if mixes != all {
            all = mixes
            onChange()
        }
    }

    /// Each day opens with other songs.
    func catchUp() async {
        guard isOn, let maker else { return }
        await maker.catchUp()
        await load()
    }

    /// Looks up the covers of the playlists' songs that came without one, as those of a followed mix do. [shown] is told as they come in.
    func coverPlaylists(_ shown: @escaping @Sendable () async -> Void) async { await maker?.coverPlaylists(shown) }

    // MARK: What there is

    /// The mixes on Home, Daily Discover first. It holds its place while it is being made, and isn't there when there is nothing to go by.
    var onHome: [Mix] {
        !isOn ? [] : all.filter { mix in
            if mix.isHidden { return false }
            guard mix.isDaily else { return true }
            return !isMinimized && (mix.state == .ready || (mix.state == .building && !library.songs.isEmpty))
        }
    }
    /// The ones that the Library lists among the playlists.
    var listed: [Mix] { isOn ? all.filter { !$0.isDaily || $0.state == .ready } : [] }

    /// Its songs as they are now: liked, or on this phone by now.
    func tracks(of mix: Mix) -> [Track] {
        let here = Dictionary(library.songs.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return mix.songs.compactMap { id in here[id] ?? streams[id].map { library.current($0) } }
    }

    /// The song whose cover the mix wears.
    func cover(of mix: Mix) -> Track? {
        for id in mix.songs { if let track = id > 0 ? library.tracks.first(where: { $0.id == id }) : streams[id], track.art != nil { return track } }
        return nil
    }

    // MARK: What the listener does with them

    func refresh(_ mix: Mix) async {
        guard let maker else { return }
        library.message = "Refreshing \(mix.name)…"
        await maker.refresh(mix.id)
        await load()
        guard let now = all.first(where: { $0.id == mix.id }) else { return }
        library.message = now.refreshedAt == mix.refreshedAt ? "Refresh failed — try again later" : "Refreshed \(mix.name)"
    }

    /// Makes a new one, or changes [mix]. Its songs come in on their own time.
    func save(_ form: MixForm, as mix: Mix?) async {
        guard let maker else { return }
        do {
            let id: Int64
            if let mix {
                try await maker.change(mix.id, to: form)
                id = mix.id
            } else { id = try await maker.make(form) }
            await load()
            Task {
                await maker.refresh(id)
                await load()
            }
        } catch { library.message = "That couldn't be saved. \(error)" }
    }

    func delete(_ mix: Mix) async {
        try? await maker?.delete(mix.id)
        await load()
        library.message = "Deleted “\(mix.name)”"
    }

    func setHidden(_ mix: Mix, _ isHidden: Bool) async {
        try? await maker?.setHidden(mix.id, isHidden)
        await load()
    }

    // MARK: For the mix builder

    func fit(_ form: MixForm) async -> MixMaker.Fit? { try? await maker?.fit(form) }
    func shelves() async -> MixMaker.Shelves? { try? await maker?.shelves() }
}

extension LastFmKeys {
    /// The ones this build was given. They are put in when the app is built, never written here.
    static func built(info: [String: Any] = Bundle.main.infoDictionary ?? [:]) -> LastFmKeys? {
        func value(_ name: String) -> String { info[name] as? String ?? "" }
        return LastFmKeys(key: value("LastFmKey"), secret: value("LastFmSecret"), server: value("LastFmServer"), version: info["CFBundleShortVersionString"] as? String ?? "0")
    }
}
