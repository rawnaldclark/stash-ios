import Foundation
import Observation
import StashKit

/// Public sessions, as the screens see them: who is on the air, stations and following them, and tuning in (Android's SessionsViewModel, StationViewModel and SessionRoomViewModel). They are part of Community, and nothing is asked while that is off.
@MainActor @Observable
final class OnAir {
    /// Everyone on the air, best first; nil until that has been read.
    private(set) var live: [Station]?
    /// The stations the listener follows.
    private(set) var followed: [Station] = []
    /// Those that go on the air by themselves within a day.
    private(set) var soon: [Station] = []
    private(set) var mine: Station?
    /// Those whose page was opened, and the one of the session this phone is in.
    private(set) var opened: [String: Station] = [:]
    private(set) var hasFailed = false
    /// The server's switch, once it said something.
    private(set) var isOn: Bool?
    /// The station that this phone is going into.
    private(set) var tuning: String?
    /// The first time ever: who will see the listener's name is said before.
    var naming: Station?
    /// What the listener is asked before their first session: `SessionSheet.goLive`.
    private(set) var form = Form(host: "")
    struct Form: Equatable { var station: Station?; var host: String }
    /// Their station is on its way to the air.
    private(set) var isGoing = false
    /// Something of their station is being changed.
    private(set) var isSaving = false
    private(set) var hasMineFailed = false
    /// Their own station was asked for: [mine] says that there is none.
    private(set) var knowsMine = false
    /// The station of the session just left, while it's asked how it was.
    var parting: Leaving?
    struct Leaving: Identifiable, Equatable { let id: String, name: String }
    /// A session that just ended around this phone, or one that is looked at again.
    var recap: SessionRecap?
    /// Those of the last week, the newest first.
    private(set) var recaps: [SessionRecap] = []
    private(set) var now = Date()

    @ObservationIgnored private let community: CommunityModel
    @ObservationIgnored private let sessions: Sessions
    @ObservationIgnored private let library: Library
    @ObservationIgnored private let layout: HomeLayout
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var loadedAt = Date.distantPast
    /// Community's page was opened: from then on everything is read, before that only what Home shows.
    @ObservationIgnored private var isAll = false
    @ObservationIgnored private var following: Set<String> = []
    @ObservationIgnored private var voting: Set<String> = []
    /// When this phone went into the session it is in, and the one that was asked about last.
    @ObservationIgnored private var entered = Date.distantPast
    @ObservationIgnored private var asked: String?
    @ObservationIgnored private var tally: SessionTally?
    /// The listener goes by themselves: a recap isn't pushed at them.
    @ObservationIgnored private var isLeaving = false
    @ObservationIgnored private var followersBefore: Task<Int?, Never>?

    static let onHome = 10, onPage = 50, patience = 120.0

    init(community: CommunityModel, sessions: Sessions, library: Library, layout: HomeLayout, defaults: UserDefaults = .standard) {
        (self.community, self.sessions, self.library, self.layout, self.defaults) = (community, sessions, library, layout, defaults)
        recaps = SessionRecap.current(defaults.data(forKey: Self.stored).flatMap { try? JSONDecoder().decode([SessionRecap].self, from: $0) } ?? [])
        community.onOff = { [weak self] in self?.forget() }
        sessions.onRoom = { [weak self] in self?.went(into: $0) }
        sessions.onNow = { [weak self] in self?.counts($0) }
        sessions.onKept = { [weak self] in self?.tally?.keep() }
        sessions.onLeave = { [weak self] in self?.left($0) }
        sessions.onListened = { [weak self] station in self?.change(station) { $0.heard() } }
    }

    private func forget() { (live, followed, soon, mine, opened, hasFailed, loadedAt, parting, knowsMine, hasMineFailed) = (nil, [], [], nil, [:], false, .distantPast, nil, false, false) }
    private func change(_ id: String, _ work: (Station) -> Station) {
        func changed(_ all: [Station]) -> [Station] { all.map { $0.id == id ? work($0) : $0 } }
        live = live.map(changed)
        followed = changed(followed)
        soon = changed(soon)
        if let station = mine, station.id == id { mine = work(station) }
        if let station = opened[id] { opened[id] = work(station) }
    }

    // MARK: Reading

    /// A screen shows: read again, but for what is only seconds old.
    func look(all: Bool = false) async {
        now = Date()
        let hasAll = isAll || !all
        isAll = isAll || all
        if hasAll, (0..<30).contains(now.timeIntervalSince(loadedAt)) { return }
        await load()
    }

    func load(isAsked: Bool = false) async {
        // On its own: a page that goes shouldn't leave it half done.
        await Task {
            guard let kit = community.kit, layout.hasCommunity, isOn != false else { return }
            await kit.turn(on: true)
            let asked = Date(), all = isAll
            do {
                // It also says whether there are any sessions.
                let found = try await kit.live(most: all ? Self.onPage : Self.onHome)
                guard layout.hasCommunity else { return }
                (live, isOn, hasFailed, loadedAt, now) = (found, true, false, asked, Date())
                // Each of these stays as it was when it can't be read.
                if let found = try? await kit.followed() { followed = found }
                guard all else { return }
                await loadMine()
                if let found = try? await kit.upcoming() { soon = found }
                // Turned off meanwhile.
                if !layout.hasCommunity { forget() }
            } catch {
                if await kit.hasSessions == false { return switchedOff() }
                hasFailed = live == nil
                if isAsked, live != nil { library.message = Self.trouble(error).stationText }
            }
        }.value
    }
    private func switchedOff() {
        forget()
        isOn = false
    }
    private static func trouble(_ error: any Error) -> CommunityTrouble { error as? CommunityTrouble ?? .away }

    /// A station for its page.
    func open(_ id: String) async throws {
        guard let kit = community.kit else { throw CommunityTrouble.away }
        await kit.turn(on: layout.hasCommunity)
        opened[id] = try await kit.station(id)
        now = Date()
    }

    /// Those in Front row. On Home nothing shows until it is known that there are sessions.
    var front: [Station] { layout.hasCommunity ? live ?? [] : [] }

    // MARK: Tuning in

    func tuneIn(_ station: Station) {
        guard let live = station.live, tuning == nil, naming == nil else { return }
        if let now = sessions.now {
            if now.code == live.room { return sessions.wantsPlayer = true }
            // A host who goes would end it for everyone who listens.
            if !now.isPrivate, now.isHost { return library.message = "End your session first" }
        }
        if live.isFull { return }
        if !defaults.bool(forKey: Self.named) { naming = station } else { go(station.id, live.room) }
    }
    static let named = "tuneInNameSeen"
    /// The listener knows who sees their name.
    func tuneIn(_ station: Station, as name: String) {
        naming = nil
        sessions.name = name
        defaults.set(true, forKey: Self.named)
        if let live = station.live { go(station.id, live.room) }
    }
    private func go(_ id: String, _ room: String) {
        tuning = id
        Task {
            let isIn = await sessions.tuneIn(room, station: id)
            tuning = nil
            if isIn { sessions.wantsPlayer = true } else { await load() }
        }
    }

    // MARK: The station of the session this phone is in

    var here: Station? { sessions.now?.air.flatMap { opened[$0.station] } }

    private func went(into room: RoomNow?) {
        guard let station = room?.air?.station else { return }
        entered = Date()
        lastStation = nil
        Task {
            try? await open(station)
            if let read = opened[station] { lastStation = (station, read.name) }
        }
    }
    /// What its recap calls it.
    @ObservationIgnored private var lastStation: (id: String, name: String)?
    /// Whoever listened long enough to vote is asked once.
    private func left(_ room: RoomNow) {
        isLeaving = true
        guard !room.isHost, let station = here, !station.isMine, Date().timeIntervalSince(entered) >= Self.patience, asked != room.code else { return }
        asked = room.code
        parting = Leaving(id: station.id, name: station.name)
    }

    // MARK: What a session was

    private static let stored = "sessionRecaps"

    private func counts(_ room: RoomNow?) {
        let now = Date()
        if let room, tally?.isOf(room) == true { return tally!.take(room, at: now) }
        finish(at: now)
        isLeaving = false
        guard let room, let new = SessionTally(room, at: now) else { return }
        tally = new
        // How many follow the listener's station before and after.
        followersBefore = room.isHost ? Task { [community] in try? await community.kit?.myStation()?.followers } : nil
    }
    private func finish(at now: Date) {
        guard var done = tally else { return }
        tally = nil
        let before = followersBefore, hasLeft = isLeaving, name = lastStation?.name
        followersBefore = nil
        guard var recap = done.finish(at: now, hasEnded: !hasLeft, name: name) else { return }
        keep(recap)
        Task {
            if recap.wasHost {
                if let was = await before?.value, let after = try? await community.kit?.myStation()?.followers { recap.newFollowers = max(0, after - was) }
            } else if let next = try? await community.kit?.station(recap.station).next?.start, next > recap.endedAt { recap.nextOn = next }
            keep(recap)
            if self.recap?.id == recap.id { self.recap = recap }
        }
        guard !hasLeft else { return }
        Task {
            // Whatever the room had open goes first.
            try? await Task.sleep(for: .milliseconds(700))
            if sessions.now == nil { self.recap = recap }
        }
    }
    private func keep(_ recap: SessionRecap) {
        recaps = recap.added(to: recaps)
        defaults.set(try? JSONEncoder().encode(recaps), forKey: Self.stored)
    }

    // MARK: Following and voting

    func follow(_ station: Station) {
        guard let kit = community.kit, !station.isMine, following.insert(station.id).inserted else { return }
        let on = !station.isFollowed
        change(station.id) { $0.followed(on) }
        Task {
            do {
                let answer = try await kit.follow(station.id, on)
                change(station.id) { $0.followed(answer.isFollowed, answer.followers) }
                following.remove(station.id)
                // It stands in another part of the list now.
                await load()
            } catch {
                following.remove(station.id)
                change(station.id) { $0.followed(station.isFollowed, station.followers) }
                library.message = Self.trouble(error).stationText
            }
        }
    }

    /// Shows at once, and is taken back when it doesn't go through.
    func vote(_ station: Station, _ tapped: Int) {
        guard let kit = community.kit, !station.isMine, !voting.contains(station.id) else { return }
        let wanted = station.next(tapped)
        if wanted != 0, !station.isHeard { return library.message = CommunityTrouble.listenFirst.stationText }
        voting.insert(station.id)
        change(station.id) { $0.voted(wanted) }
        Task {
            defer { voting.remove(station.id) }
            do {
                let count = try await kit.vote(station: station.id, wanted)
                change(station.id) { $0.counted(up: count.up, down: count.down, mine: count.mine) }
            } catch {
                let trouble = Self.trouble(error)
                change(station.id) { $0.counted(up: station.up, down: station.down, mine: station.myVote).heard(trouble == .listenFirst ? false : $0.isHeard) }
                library.message = trouble.stationText
            }
        }
    }

    // MARK: The listener's own station

    /// It is on the air now, from this phone.
    var isMineOn: Bool { sessions.now.map { !$0.isPrivate && $0.isHost } ?? false }
    /// Going live can be offered: Community is on, and the server has sessions.
    var isPossible: Bool { layout.hasCommunity && isOn == true }

    func loadMine() async {
        guard let kit = community.kit, layout.hasCommunity else { return }
        await kit.turn(on: true)
        do {
            // An answer also says that there are sessions.
            (mine, knowsMine, hasMineFailed, isOn) = (try await kit.myStation(), true, false, true)
            if !layout.hasCommunity { forget() }
        } catch { hasMineFailed = !knowsMine }
    }

    /// On the air: at once for whoever has a station, else after a sheet that names it.
    func goLive() {
        if isMineOn { return sessions.wantsPlayer = true }
        if let now = sessions.now { return library.message = now.isPrivate ? "End your private session first" : "Leave this session first" }
        guard let kit = community.kit, !isGoing else { return }
        isGoing = true
        Task {
            defer { isGoing = false }
            do {
                mine = try await kit.myStation()
                knowsMine = true
                if let mine { await go(mine) } else {
                    form = Form(host: sessions.name)
                    sessions.says(nil)
                    sessions.sheet = .goLive
                }
            } catch { library.message = Self.trouble(error).stationText }
        }
    }
    /// From the sheet, which stays until it is on the air.
    func goLive(name: String, host: String, vibe: String) {
        let edit = StationEdit(name: name.trimmingCharacters(in: .whitespacesAndNewlines), host: host.trimmingCharacters(in: .whitespacesAndNewlines), vibe: vibe.trimmingCharacters(in: .whitespacesAndNewlines))
        guard let kit = community.kit, !isGoing, edit.name?.isEmpty == false else { return }
        (isGoing, form.host) = (true, host)
        sessions.says(nil)
        if let host = edit.host, !host.isEmpty { sessions.name = host }
        Task {
            defer { isGoing = false }
            do {
                let station: Station
                // It was made, and only didn't get on the air.
                if let had = form.station {
                    let isSame = edit.name == had.name && edit.host == had.host ?? "" && edit.vibe == had.vibe ?? ""
                    station = isSame ? had : try await kit.change(station: had.id, edit)
                } else { station = try await kit.makeStation(edit) }
                (mine, knowsMine, form.station) = (station, true, station)
                await go(station)
            } catch { sessions.says(Self.trouble(error).stationText) }
        }
    }
    /// By itself: the player doesn't come up for it. True once it is on the air.
    func goesLive(_ station: Station) async -> Bool {
        guard !isGoing, sessions.stage == .idle else { return false }
        isGoing = true
        defer { isGoing = false }
        guard await sessions.goLive(station.id, as: station.host) else { return false }
        loadedAt = .distantPast
        return true
    }
    private func go(_ station: Station) async {
        guard await sessions.goLive(station.id, as: station.host) else { return }
        sessions.wantsPlayer = true
        loadedAt = .distantPast
    }

    /// Its hours go with a schedule, also when there are none yet.
    func change(_ mode: AutoLiveMode) {
        guard let mine, mine.mode != mode else { return }
        change(StationEdit(goesLive: mode.rawValue, schedule: mode == .schedule ? mine.schedule ?? StationSchedule(zone: TimeZone.current.identifier, windows: []) : nil))
    }
    func change(_ edit: StationEdit) {
        guard let kit = community.kit, let station = mine, !isSaving else { return }
        isSaving = true
        Task {
            defer { isSaving = false }
            do {
                let changed = try await kit.change(station: station.id, edit)
                mine = changed
                change(station.id) { old in changed.id == old.id ? changed : old }
            } catch { library.message = Self.trouble(error).stationText }
        }
    }
    /// True once it is gone. A session of it that runs ends by the server's word.
    func deleteMine() async -> Bool {
        guard let kit = community.kit, let station = mine, !isSaving else { return false }
        isSaving = true
        defer { isSaving = false }
        do {
            try await kit.delete(station: station.id)
            mine = nil
            live = live?.filter { $0.id != station.id }
            return true
        } catch {
            library.message = Self.trouble(error).stationText
            return false
        }
    }
}
