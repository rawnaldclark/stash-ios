import Foundation
import Observation
import StashKit

/// Sends what is played, and what is hearted, to the listener's own Last.fm and ListenBrainz accounts, as the screens see it. `Scrobbler` does the sending.
@MainActor @Observable
final class Scrobbling {
    enum LastFmState: Equatable {
        case signedOut
        /// The listener is to let Stash in on Last.fm's own page.
        case approving(token: String)
        case connected(String)
        case failed(String)
    }
    enum ListenBrainzState: Equatable { case signedOut, checking, connected, failed(String) }

    /// What it works with: the library's file, and the network.
    struct Tools {
        var keys: LastFmKeys?
        var send: Send
        /// The library's file.
        var path: String
    }

    private(set) var lastFm = LastFmState.signedOut
    private(set) var listenBrainz = ListenBrainzState.signedOut
    /// How many plays wait to be sent.
    private(set) var waitingForLastFm = 0
    private(set) var waitingForListenBrainz = 0
    private(set) var weekly = Weekly.unread
    /// "Send now" is under way.
    private(set) var isSendingToLastFm = false
    private(set) var isSendingToListenBrainz = false
    /// What became of the last "Send now".
    private(set) var said: String?
    private(set) var loves = Scrobbler.Loves()

    /// Only the first artist of a song is named to Last.fm.
    var firstArtistOnly: Bool { didSet { defaults.set(firstArtistOnly, forKey: "lastFmFirstArtist") } }
    /// Songs hearted in Stash are loved on Last.fm too, from now on.
    var lovesToo: Bool {
        didSet {
            guard lovesToo != oldValue else { return }
            defaults.set(lovesToo, forKey: "lastFmLoves")
            if !lovesToo { Task { await scrobbler?.forgetLoves(); await count() } }
        }
    }
    /// ListenBrainz shows what plays now.
    var showsNow: Bool { didSet { defaults.set(showsNow, forKey: "listenBrainzNow") } }

    /// Last.fm needs Stash's key and secret, which a build can be without.
    let hasLastFm: Bool
    /// The listener's name on Last.fm.
    var user: String? { session?.name }
    /// The listener's sign-in there while they are connected, for the recaps of their page.
    var lastFmAccount: LastFm.Session? { if case .connected = lastFm { session } else { nil } }
    /// Told when the account has gone.
    @ObservationIgnored var onLastFmGone: () -> Void = {}

    @ObservationIgnored private let tools: Tools
    @ObservationIgnored private let api: LastFm?
    @ObservationIgnored private let store: SignInStore
    @ObservationIgnored private let isFresh: Bool
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private var scrobbler: Scrobbler?
    @ObservationIgnored private var session: LastFm.Session?
    @ObservationIgnored private var account: ListenBrainz.Account?
    @ObservationIgnored private var unread = Set(["lastFm", "listenBrainz"])

    init(_ tools: Tools, store: SignInStore = Keychain(), isFresh: Bool, defaults: UserDefaults = .standard, now: @escaping () -> Date = { Date() }) {
        self.tools = tools; self.store = store; self.isFresh = isFresh; self.defaults = defaults; self.now = now
        let keys = tools.keys.flatMap { $0.canConnect ? $0 : nil }
        hasLastFm = keys != nil
        api = keys.map { LastFm($0, path: nil, send: tools.send) }
        firstArtistOnly = defaults.bool(forKey: "lastFmFirstArtist")
        lovesToo = defaults.bool(forKey: "lastFmLoves")
        showsNow = defaults.object(forKey: "listenBrainzNow") as? Bool ?? true
        open()
    }

    /// Reads the choices again: see `StashApp.readSettings`.
    func read() {
        firstArtistOnly = defaults.bool(forKey: "lastFmFirstArtist")
        lovesToo = defaults.bool(forKey: "lastFmLoves")
        showsNow = defaults.object(forKey: "listenBrainzNow") as? Bool ?? true
    }

    static func built(_ library: Library) -> Scrobbling {
        Scrobbling(Tools(keys: .built(), send: Journal.shared.noting("scrobbling", unnamed: true, Downloads.plain), path: library.folder.appending(path: "library.db").path(percentEncoded: false)),
                   isFresh: library.isNew)
    }

    /// Opens the library and reads the sign-ins when that didn't work before: see `StashApp.openAgain`.
    func open() {
        if scrobbler == nil { scrobbler = try? Scrobbler(path: tools.path, lastFm: api, listenBrainz: ListenBrainz(send: tools.send)) }
        for name in unread {
            do {
                // The Keychain outlives a deleted app: a fresh install starts signed out.
                if isFresh { try store.remove(name) }
                let data = try store.read(name)
                unread.remove(name)
                if name == "lastFm" {
                    session = data.flatMap { try? JSONDecoder().decode(LastFm.Session.self, from: $0) }
                    if let session, hasLastFm { lastFm = .connected(session.name) }
                } else {
                    account = data.flatMap { try? JSONDecoder().decode(ListenBrainz.Account.self, from: $0) }
                    if account != nil { listenBrainz = .connected }
                }
            } catch {}
        }
    }

    // MARK: What is played

    /// A song begins to sound.
    func started(_ track: Track, seconds: Double) {
        let session = hasLastFm ? session : nil, account = showsNow ? account : nil
        guard session != nil || account != nil else { return }
        let length = seconds > 0 ? Int(seconds * 1000) : track.durationMs
        Task { await scrobbler?.started(track, durationMs: length, lastFm: session, firstArtistOnly: firstArtistOnly, listenBrainz: account) }
    }

    /// Sends everything that waits: after each play, and whenever Stash comes on the screen.
    func send() async {
        async let one: Void = sendToLastFm(byHand: false), two: Void = sendToListenBrainz(byHand: false), three: Void = sendLoves(byHand: false)
        _ = await (one, two, three)
        await count()
    }

    /// Stash is on the screen again, maybe from Last.fm's page.
    func comeBack() async {
        if case .approving = lastFm { _ = await finish(isAsked: false) }
        await send()
    }

    private func sendToLastFm(byHand: Bool) async {
        guard hasLastFm, let session, let scrobbler else { return }
        let end = await scrobbler.toLastFm(session, firstArtistOnly: firstArtistOnly, byHand: byHand)
        if end == .signedOut { turnedAway(session) }
        guard byHand else { return }
        switch end {
        case .sent(0): said = "No new scrobbles to send."
        case .sent(let n) where n > 0, .held(let n) where n > 0: said = "Sent \(n) \(n == 1 ? "scrobble" : "scrobbles") to Last.fm."
        case .held: said = "Couldn't reach Last.fm. Your plays stay queued and will be sent later."
        case .signedOut: said = nil
        default: break
        }
    }

    private func sendToListenBrainz(byHand: Bool) async {
        guard let account, let scrobbler else { return }
        _ = await scrobbler.toListenBrainz(account)
    }

    private func sendLoves(byHand: Bool) async {
        guard hasLastFm, lovesToo, let session, let scrobbler else { return }
        if await scrobbler.sendLoves(session, firstArtistOnly: firstArtistOnly, byHand: byHand) == .signedOut { turnedAway(session) }
    }

    /// "Send now", for Last.fm.
    func sendNow() async {
        guard !isSendingToLastFm else { return }
        isSendingToLastFm = true
        await sendToLastFm(byHand: true)
        await count()
        isSendingToLastFm = false
    }

    func sendToListenBrainzNow() async {
        guard !isSendingToListenBrainz else { return }
        isSendingToListenBrainz = true
        await sendToListenBrainz(byHand: true)
        await count()
        isSendingToListenBrainz = false
    }

    func count() async {
        guard let scrobbler else { return }
        let waiting = await scrobbler.waiting(since: account?.since)
        (waitingForLastFm, waitingForListenBrainz) = waiting
        loves = await scrobbler.loves()
    }

    // MARK: Hearts

    func hearted(_ track: Track, _ isLiked: Bool) {
        guard hasLastFm, lovesToo else { return }
        Task {
            await scrobbler?.want(isLiked, track)
            await count()
            await sendLoves(byHand: false)
            await count()
        }
    }

    /// "Tap to retry".
    func tryLovesAgain() async {
        await sendLoves(byHand: true)
        await count()
    }

    // MARK: Last.fm

    /// Starts connecting. Returns Last.fm's page on which the listener lets Stash in.
    func connectLastFm() async -> URL? {
        guard let api else { return nil }
        do {
            let token = try await api.token()
            lastFm = .approving(token: token)
            return api.approval(of: token)
        } catch {
            Journal.shared.note("accounts", "Last.fm didn't start to connect: \(Journal.words(error))")
            lastFm = .failed("Couldn't reach Last.fm. Check your connection and try again.")
            return nil
        }
    }

    /// "Finish". Returns what to tell the listener when they haven't approved yet. Not [isAsked]: only looks whether they have.
    func finish(isAsked: Bool = true) async -> String? {
        guard let api, case .approving(let token) = lastFm else { return nil }
        do {
            let found = try await api.session(for: token)
            guard lastFm == .approving(token: token) else { return nil }
            guard let data = try? JSONEncoder().encode(found), (try? store.save(data, as: "lastFm")) != nil else {
                lastFm = .failed("The sign-in couldn't be saved on this phone. Try again.")
                return nil
            }
            (session, lastFm, said) = (found, .connected(found.name), nil)
            Journal.shared.note("accounts", "Last.fm connected")
            await count()
            Task { await send() }
        } catch LastFmProblem.said(14) { return isAsked ? "Last.fm says you haven't approved Stash yet." : nil } catch LastFmProblem.said(15) {
            lastFm = .failed("That took too long for Last.fm. Connect again.")
        } catch { if isAsked { return "Couldn't reach Last.fm. Check your connection and try again." } }
        return nil
    }

    func cancelLastFm() { lastFm = .signedOut }

    func disconnectLastFm() {
        guard (try? store.remove("lastFm")) != nil else { return }
        (session, lastFm, said) = (nil, .signedOut, nil)
        onLastFmGone()
        Journal.shared.note("accounts", "Last.fm disconnected")
    }

    /// Last.fm no longer takes this sign-in: the listener has taken it back there. What waits goes out once they connect again.
    private func turnedAway(_ old: LastFm.Session) {
        guard session == old, (try? store.remove("lastFm")) != nil else { return }
        (session, lastFm) = (nil, .failed("Last.fm no longer accepts Stash's sign-in. Connect again to send your plays."))
        onLastFmGone()
        Journal.shared.note("accounts", "Last.fm: the sign-in no longer works")
    }

    // MARK: ListenBrainz

    /// What ListenBrainz's card shows of the playlists that ListenBrainz makes for this listener.
    enum Weekly: Equatable { case unread, reading, unavailable, some([WeeklyPlaylist]) }
    var listenBrainzToken: String? { account?.token }

    func readWeekly() async {
        guard let account, weekly != .reading else { return }
        weekly = .reading
        let found = await ListenBrainz(send: tools.send).weekly(account.token)
        // Another account, or none, by now.
        guard account == self.account else { return weekly = .unread }
        weekly = Task.isCancelled ? .unread : found.map { .some($0) } ?? .unavailable
    }

    func connectListenBrainz(_ token: String) async {
        let token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty, listenBrainz != .checking else { return }
        listenBrainz = .checking
        do {
            guard try await ListenBrainz(send: tools.send).isValid(token) else {
                return listenBrainz = .failed("That token didn't work. Copy it again from listenbrainz.org/profile.")
            }
            let new = ListenBrainz.Account(token: token, since: now())
            guard let data = try? JSONEncoder().encode(new), (try? store.save(data, as: "listenBrainz")) != nil else {
                return listenBrainz = .failed("The sign-in couldn't be saved on this phone. Try again.")
            }
            (account, listenBrainz) = (new, .connected)
            Journal.shared.note("accounts", "ListenBrainz connected")
            await count()
        } catch { listenBrainz = .failed("Couldn't reach ListenBrainz. Check your connection and try again.") }
    }

    /// The dialog for the token was closed: the next time it opens as new.
    func cancelListenBrainz() { if case .failed = listenBrainz { listenBrainz = .signedOut } }

    func disconnectListenBrainz() {
        guard (try? store.remove("listenBrainz")) != nil else { return }
        (account, listenBrainz, waitingForListenBrainz, weekly) = (nil, .signedOut, 0, .unread)
        Journal.shared.note("accounts", "ListenBrainz disconnected")
    }
}
