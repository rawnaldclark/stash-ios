import Foundation
import Observation
import StashKit

/// Community, as the screens see it: what others posted, playing and keeping it, and voting on it once it was listened to. Off until the listener turns it on, and until then nothing is asked.
@MainActor @Observable
final class CommunityModel {
    /// What everyone posted, and what the listener did; nil until they have been read.
    private(set) var posts: [CommunityPost]?
    private(set) var mine: [CommunityPost]?
    /// They have not been read, and the last try didn't work.
    private(set) var hasFailed = false
    private(set) var hasMineFailed = false
    /// Those whose page was opened, with their songs.
    private(set) var opened: [String: CommunityPost] = [:]
    /// The post whose songs are being fetched to play.
    private(set) var starting: String?
    private(set) var isChartStarting = false
    /// The ones being kept, and those that were.
    private(set) var saving: Set<String> = []
    private(set) var saved: Set<String> = []
    /// How far each is into the half minute after which it can be voted on.
    private(set) var progress: [String: PostListening.Progress] = [:]
    /// What the ages of the posts are counted from.
    private(set) var now = Date()
    /// The last song that played since Stash was opened, for Home's card about Community: only until the listener has answered it.
    private(set) var played: Track?

    /// What the listener is about to post, or that they still have to pick it.
    enum Offer: Identifiable {
        case pick, song(Track), list(Shareable, String, isMix: Bool)
        var id: String {
            switch self {
            case .pick: "pick"
            case .song(let track): "song \(track.id)"
            case .list(.playlist(let id), _, _): "playlist \(id)"
            case .list(.mix(let id), _, _): "mix \(id)"
            }
        }
    }
    var offering: Offer?
    /// A page of Community that something outside of it leads to: Home opens it.
    var wanted: CommunityPlace?

    /// What asks the server, given the library's file.
    typealias Make = @MainActor (_ library: String) throws -> Community
    @ObservationIgnored private let make: Make
    @ObservationIgnored private var community: Community?
    /// Stations ask the same server, with the same key.
    var kit: Community? { community }
    /// Told when the listener turns Community off.
    @ObservationIgnored var onOff: () -> Void = {}
    @ObservationIgnored private let library: Library
    @ObservationIgnored private let player: Player
    @ObservationIgnored private let streams: Streams
    @ObservationIgnored private let stations: Stations
    @ObservationIgnored private let layout: HomeLayout
    /// Told when a playlist came.
    @ObservationIgnored var onChange: () async -> Void = {}

    @ObservationIgnored private var loadedAt = Date.distantPast
    @ObservationIgnored private var votedAt = Date.distantPast
    /// The vote that was last asked for, while the server is told of one.
    @ObservationIgnored private var voting: [String: Int] = [:]
    /// Those looked for in the listener's plays.
    @ObservationIgnored private var checking: Set<String> = []
    @ObservationIgnored private var listening = PostListening()
    @ObservationIgnored private var due: Task<Void, Never>?

    init(library: Library, player: Player, streams: Streams, stations: Stations, layout: HomeLayout, make: @escaping Make) {
        self.library = library
        self.player = player
        self.streams = streams
        self.stations = stations
        self.layout = layout
        self.make = make
        layout.onCommunity = { [weak self] on in self?.turn(on: on) }
        open()
        watch()
    }

    /// [isFresh]: the Keychain outlives a deleted app, and whoever installs Stash anew is somebody new here, as on Android.
    static func built(_ library: Library, _ player: Player, _ streams: Streams, _ stations: Stations, _ layout: HomeLayout, isFresh: Bool) -> CommunityModel {
        if isFresh { try? Keychain().remove(keyName) }
        let key = CommunityKey(read: { try Keychain().read(keyName).map { String(decoding: $0, as: UTF8.self) } }, save: { try Keychain().save(Data($0.utf8), as: keyName) })
        // A post's address is nobody's secret, but which ones somebody opened needn't be in a report.
        return CommunityModel(library: library, player: player, streams: streams, stations: stations, layout: layout) {
            try Community(path: $0, key: key, send: Journal.shared.noting("community", showsPath: false, send))
        }
    }
    nonisolated private static let keyName = "community"

    /// The key goes to Stash's server alone: an answer that leads elsewhere isn't followed.
    private final class NoDetour: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
    nonisolated private static let send: Send = {
        let c = URLSessionConfiguration.ephemeral
        c.httpCookieStorage = nil
        c.urlCache = nil
        let session = URLSession(configuration: c, delegate: NoDetour(), delegateQueue: nil)
        return { request in
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw ServiceProblem.unreadable }
            return (data, http)
        }
    }()

    /// Opens the library when that didn't work before: see `StashApp.openAgain`.
    func open() {
        guard community == nil else { return }
        community = try? make(library.folder.appending(path: "library.db").path(percentEncoded: false))
        turn(on: layout.hasCommunity)
    }

    private func turn(on: Bool) {
        let community = community
        Task { await community?.turn(on: on) }
        if on { return }
        (posts, mine, opened, hasFailed, hasMineFailed, loadedAt) = (nil, nil, [:], false, false, .distantPast)
        onOff()
    }

    // MARK: Reading

    /// Home shows: what is there is read again, but for one that is only seconds old, unless the listener voted since.
    func look() async {
        now = Date()
        if (0..<30).contains(now.timeIntervalSince(loadedAt)), votedAt < loadedAt { return }
        await load()
    }

    /// Both lists stay as they are until there is an answer. Says why there is none when [isAsked].
    func load(mine isMine: Bool = false, isAsked: Bool = false) async {
        // On its own: a page that goes, or a list that is let go of, shouldn't leave it half done.
        await Task {
            guard let community, layout.hasCommunity else { return }
            await community.turn(on: true)
            let asked = Date()
            do {
                let found = try await isMine ? community.mine() : community.feed()
                // Turned off meanwhile.
                guard layout.hasCommunity else { return }
                if isMine { (mine, hasMineFailed) = (found, false) } else {
                    // A vote that is on its way stays as it was tapped.
                    (posts, hasFailed, loadedAt) = (found.map { post in voting[post.id].map(post.voted) ?? post }, false, asked)
                }
                now = Date()
            } catch {
                if isMine { hasMineFailed = mine == nil } else { hasFailed = posts == nil }
                if isAsked, (isMine ? mine : posts) != nil { library.message = Self.trouble(error).text }
            }
        }.value
    }

    /// A post with its songs, for its page.
    func open(_ id: String) async throws -> CommunityPost {
        guard let community else { throw CommunityTrouble.away }
        await community.turn(on: layout.hasCommunity)
        let post = try await community.open(id)
        opened[id] = voting[id].map(post.voted) ?? post
        now = Date()
        return post
    }

    /// The post as it is now, wherever it was read last.
    func post(_ id: String) -> CommunityPost? { opened[id] ?? posts?.first { $0.id == id } ?? mine?.first { $0.id == id } }

    private static func trouble(_ error: any Error) -> CommunityTrouble { error as? CommunityTrouble ?? .away }

    private func change(_ id: String, _ work: (CommunityPost) -> CommunityPost) {
        if let n = posts?.firstIndex(where: { $0.id == id }) { posts![n] = work(posts![n]) }
        if let n = mine?.firstIndex(where: { $0.id == id }) { mine![n] = work(mine![n]) }
        if let post = opened[id] { opened[id] = work(post) }
    }

    // MARK: Voting

    /// Shows at once, and is taken back when it doesn't go through. One at a time for each post: what is tapped meanwhile is sent after it.
    func vote(_ post: CommunityPost, _ tapped: Int) {
        guard let community, !post.isMine else { return }
        if post.needsListening(tapped) { return listenFirst(post, tapped) }
        let wanted = post.next(tapped)
        votedAt = Date()
        change(post.id) { $0.voted(wanted) }
        if voting.updateValue(wanted, forKey: post.id) != nil { return }
        Task {
            var sure = post.myVote
            while let sent = voting[post.id] {
                do {
                    let count = try await community.vote(post.id, sent)
                    sure = count.mine
                    guard voting[post.id] == sent else { continue }
                    change(post.id) { $0.counted(up: count.up, down: count.down, mine: count.mine) }
                    voting[post.id] = nil
                } catch {
                    let trouble = Self.trouble(error)
                    voting[post.id] = nil
                    change(post.id) { trouble == .listenFirst ? $0.voted(sure).heard(false) : $0.voted(sure) }
                    library.message = trouble.text
                    if trouble.isGone { await load() }
                }
            }
        }
    }

    /// The votes of one that wasn't listened to were tapped.
    func wake(_ post: CommunityPost) { if !post.isMine, !post.isHeard { listenFirst(post, 0) } }

    /// One of its songs may have been played elsewhere in Stash since: then the vote goes on. Else it is said what is missing.
    private func listenFirst(_ post: CommunityPost, _ tapped: Int) {
        guard let community, checking.insert(post.id).inserted else { return }
        Task {
            let isHeard = await community.wasHeard(post)
            checking.remove(post.id)
            guard isHeard else { return library.message = CommunityTrouble.listenFirst.text }
            change(post.id) { $0.heard() }
            if tapped != 0 { vote(post.heard(), tapped) }
        }
    }

    // MARK: Playing

    /// The post that the player is on.
    var current: String? { player.queue.current.flatMap { $0.from.kind == .post ? $0.from.id : nil } }
    func isPlaying(_ post: CommunityPost) -> Bool { current == post.id && player.isPlaying }

    /// The round button on a post: it plays, or pauses what plays.
    func playOrPause(_ post: CommunityPost) { current == post.id ? player.toggle() : play(post) }

    /// Its songs; a song is followed by a station that grows from it.
    func play(_ post: CommunityPost, isShuffled: Bool = false) {
        guard starting == nil else { return }
        starting = post.id
        Task {
            defer { starting = nil }
            let failed = "Couldn't play this. Try again."
            guard let whole = await whole(post, failed) else { return }
            let tracks = await songs(of: whole)
            guard let first = tracks.first else { return library.message = failed }
            guard let here = playable(tracks) else { return }
            listening.begin(at: Self.clock)
            count(whole, tracks)
            if isShuffled { player.shuffle(here, as: .post(whole)) } else {
                player.setShuffled(false)
                player.play(here, as: .post(whole))
            }
            guard whole.kind == .song else { return }
            if first.isLiked { saved.insert(post.id) }
            // Without one, the song plays by itself.
            _ = await stations.start([.song(first)], keepsPlaying: true)
        }
    }

    /// Play all: a taste of the first posts, in their order or in none. It plays as soon as the first of them is there.
    func playChart(_ chart: [CommunityPost], isShuffled: Bool) {
        guard let community, !isChartStarting, !chart.isEmpty else { return }
        isChartStarting = true
        Task {
            defer { isChartStarting = false }
            let first = Array(chart.prefix(CommunityChart.postsToPlay))
            var queue: Int?
            for one in isShuffled ? first.shuffled() : first {
                guard let post = try? await community.open(one.id) else { continue }
                let found = await songs(of: post, most: CommunityChart.songsOfEach)
                guard let here = playable(isShuffled ? found.shuffled() : found, isSaid: false) else { continue }
                if let queue {
                    // Something else plays by now.
                    guard player.queueNumber == queue else { break }
                    count(post, found)
                    player.addToQueue(here, as: .post(post))
                } else {
                    listening.begin(at: Self.clock)
                    count(post, found)
                    player.setShuffled(false)
                    player.play(here, as: .post(post))
                    queue = player.queueNumber
                    isChartStarting = false
                }
            }
            if queue == nil { library.message = "Couldn't play Community right now. Try again." }
        }
    }

    /// What can play now: Offline only what is on this phone.
    private func playable(_ tracks: [Track], isSaid: Bool = true) -> [Track]? {
        let here = streams.isOnline ? tracks : tracks.filter { $0.stream == nil }
        if here.isEmpty, isSaid { library.message = Listening.noneHere }
        return here.isEmpty ? nil : here
    }

    private func songs(of post: CommunityPost, most: Int = .max) async -> [Track] {
        guard let ids = try? await community?.songs(of: post, most: most) else { return [] }
        let found = library.songs(ids)
        return ids.compactMap { found[$0] }
    }

    /// A list has no songs in its posts.
    private func whole(_ post: CommunityPost, _ failed: String) async -> CommunityPost? {
        if !post.songs.isEmpty { return post }
        do { return try await open(post.id) } catch {
            let trouble = Self.trouble(error)
            library.message = trouble.isGone ? trouble.text : failed
            return nil
        }
    }

    /// Once for each post: a song goes to the listener's Liked Songs, a playlist becomes one of theirs.
    func save(_ post: CommunityPost) {
        guard !saved.contains(post.id) else { return }
        Task {
            if post.kind != .song {
                if await copy(post) != nil { library.message = "Saved to your library" }
                return
            }
            guard saving.insert(post.id).inserted else { return }
            defer { saving.remove(post.id) }
            let failed = "Couldn't save this. Try again."
            guard let whole = await whole(post, failed) else { return }
            guard let track = await songs(of: whole).first else { return library.message = failed }
            if !track.isLiked { library.toggleLike(track) }
            saved.insert(post.id)
            library.message = "Added to Liked Songs"
        }
    }

    /// The number of the listener's own playlist that it is now.
    func copy(_ post: CommunityPost) async -> Int64? {
        guard saving.insert(post.id).inserted else { return nil }
        defer { saving.remove(post.id) }
        let failed = "Couldn't save this. Try again."
        guard let whole = await whole(post, failed) else { return nil }
        guard let playlist = (try? await community?.copy(whole)) ?? nil else {
            library.message = failed
            return nil
        }
        saved.insert(post.id)
        await onChange()
        return playlist
    }

    // MARK: The listener's own

    func draft(_ offer: Offer) async throws -> CommunityDraft {
        guard let community else { throw CommunityTrouble.away }
        switch offer {
        case .pick: throw CommunityTrouble.noSongs
        case .song(let track): return try await community.draft(library.current(track))
        case .list(let what, let name, let isMix): return try await community.draft(what, as: name, isMix: isMix)
        }
    }
    /// How many posts are left; nil when that can't be told now.
    func room() async -> CommunityRoom? { try? await community?.room() }

    /// Nil when it is up.
    func post(_ draft: CommunityDraft, as name: String) async -> CommunityTrouble? {
        guard let community else { return .away }
        await community.turn(on: layout.hasCommunity)
        do { _ = try await community.post(draft, as: name) } catch { return Self.trouble(error) }
        library.message = "Posted to Community"
        Task { await readAgain() }
        return nil
    }

    func takeDown(_ post: CommunityPost) async -> Bool {
        do {
            guard let community else { throw CommunityTrouble.away }
            try await community.takeDown(post.id)
        } catch {
            library.message = Self.trouble(error).text
            return false
        }
        posts?.removeAll { $0.id == post.id }
        mine?.removeAll { $0.id == post.id }
        opened[post.id] = nil
        library.message = "Post taken down"
        Task { await readAgain() }
        return true
    }
    private func readAgain() async {
        await load()
        if mine != nil { await load(mine: true) }
    }

    // MARK: Listening

    static var clock: Double { ProcessInfo.processInfo.systemUptime }

    /// One's own needs none, nor does one that was heard.
    private func count(_ post: CommunityPost, _ tracks: [Track]) { if !post.isMine, !(self.post(post.id) ?? post).isHeard { listening.add(post.id, tracks.map(\.id)) } }

    /// Follows the player for as long as Stash runs.
    private func watch() {
        withObservationTracking { _ = (player.queue.current?.id, player.isPlaying, player.isBuffering) } onChange: { [weak self] in Task { @MainActor in self?.watch() } }
        turn()
    }

    private func turn() {
        let entry = player.queue.current, at = Self.clock
        if layout.isCommunityUnasked, player.isPlaying, let track = player.current, track.id != played?.id { played = track }
        for id in listening.turn(to: entry?.track.id, from: entry?.from, isSounding: player.isPlaying && !player.isBuffering, at: at) {
            change(id) { $0.heard() }
            Task { await community?.hear(id) }
        }
        if listening.progress != progress { progress = listening.progress }
        due?.cancel()
        due = listening.due.map { due in
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(max(0, due - at)))
                if !Task.isCancelled { self?.turn() }
            }
        }
    }
}
