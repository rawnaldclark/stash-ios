@testable import StashKit
import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Listening together, with a made-up room and player, and a clock that goes on only when it is told to.
@MainActor
final class RoomSessionTests: XCTestCase {
    @MainActor private final class Time {
        private(set) var now = 1_000
        private var sleepers: [(at: Int, id: Int, wake: CheckedContinuation<Void, any Error>)] = []
        private var count = 0
        nonisolated var clock: RoomClock { RoomClock(now: { MainActor.assumeIsolated { self.now } }, wait: { try await self.sleep($0) }) }

        private func sleep(_ ms: Int) async throws {
            count += 1
            let id = count
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (wake: CheckedContinuation<Void, any Error>) in
                    if Task.isCancelled { wake.resume(throwing: CancellationError()) } else { sleepers.append((now + ms, id, wake)) }
                }
            } onCancel: { Task { @MainActor in self.cancel(id) } }
        }
        private func cancel(_ id: Int) {
            guard let n = sleepers.firstIndex(where: { $0.id == id }) else { return }
            sleepers.remove(at: n).wake.resume(throwing: CancellationError())
        }
        func pass(_ ms: Int) async {
            let end = now + ms
            await settle()
            while let next = sleepers.min(by: { ($0.at, $0.id) < ($1.at, $1.id) }), next.at <= end {
                sleepers.removeAll { $0.id == next.id }
                now = max(now, next.at)
                next.wake.resume()
                await settle()
            }
            now = end
        }
        func settle() async { for _ in 0..<40 { await Task.yield() } }
    }

    /// The room's end of the line. Its clock is a million ahead of the phone's.
    @MainActor private final class Server: RoomSocket {
        let time: Time
        var said: [[String: Any]] = [], urls: [URL] = [], isAway = false
        private var waiting: [String] = [], wake: CheckedContinuation<String, any Error>?
        init(_ time: Time) { self.time = time }

        func dial(_ url: URL) throws -> any RoomSocket {
            urls.append(url)
            if isAway { throw RoomLoss.lost }
            waiting = []
            return self
        }
        func send(_ text: String) {
            let word = try! JSONSerialization.jsonObject(with: Data(text.utf8)) as! [String: Any]
            if word["t"] as? String == "ping" { tell(["t": "pong", "c": word["c"]!, "r": time.now + 1_000_000]) } else { said.append(word) }
        }
        func next() async throws -> String {
            if !waiting.isEmpty { return waiting.removeFirst() }
            return try await withCheckedThrowingContinuation { wake = $0 }
        }
        func leave() { lose(.lost) }
        func lose(_ loss: RoomLoss) {
            wake?.resume(throwing: loss)
            wake = nil
        }
        func tell(_ news: [String: Any]) {
            let text = String(decoding: try! JSONSerialization.data(withJSONObject: news), as: UTF8.self)
            if let wake {
                self.wake = nil
                wake.resume(returning: text)
            } else { waiting.append(text) }
        }
        /// The kinds of what was said since the last look, without the states of the player.
        func words() -> [String] {
            defer { said = [] }
            return said.compactMap { $0["t"] as? String }.filter { $0 != "status" }
        }
        func last(_ kind: String) -> [String: Any]? { said.last { $0["t"] as? String == kind } }
    }

    @MainActor private final class Player: RoomPlayer {
        var mine: (current: Track?, next: [Track]) = (nil, [])
        var position = 0, duration: Int?, hasEnded = false, delay = 0
        var isPlaying = false, isMeantToPlay = false, speed = 1.0, song: String?, isHost: Bool?, log: [String] = []
        func enter(isHost: Bool) { self.isHost = isHost }
        func leave(restores: Bool) { (isHost, song, isPlaying) = (nil, nil, false); log.append(restores ? "restored" : "left") }
        func load(_ track: Track, at position: Int) { (song, self.position, isPlaying, hasEnded) = (track.title, position, false, false) }
        func seek(to position: Int) { self.position = position }
        func play() { isPlaying = true }
        func pause() { isPlaying = false }
        func setSpeed(_ speed: Double) { self.speed = speed }
        func mean(toPlay: Bool) { isMeantToPlay = toPlay }
    }
    @MainActor private final class Catalog: RoomCatalog {
        var missing: Set<String> = [], station: [String] = []
        func track(for song: SharedSong) async -> Track? { missing.contains(song.title) ? nil : Track(title: song.title, artist: song.artist, durationMs: song.durationMs ?? 0, fileName: "") }
        func song(for track: Track) async -> SharedSong? { track.artist == "Only here" ? nil : SharedSong(track) }
        func radio(after song: SharedSong) async -> [SharedSong] { station.map { SharedSong(title: $0, artist: "Radio")! } }
    }

    private let time = Time(), player = Player(), catalog = Catalog()
    private var server: Server!, session: RoomSession!
    private var needs = RoomSession.Needs()
    private var lines: [String] = [], deeds: [String] = [], opened: [[String: Any]] = [], refuses: (code: Int, word: String)?

    private func make() {
        let server = Server(time)
        let send: Send = { [unowned self] request in
            let fields = (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data())) as? [String: Any] ?? [:]
            let refuses = await MainActor.run { self.opened.append(fields); return self.refuses }
            let body: [String: Any] = refuses.map { ["error": $0.word] } ?? ["code": "ABC123", "hostKey": "secret"]
            return (try JSONSerialization.data(withJSONObject: body), HTTPURLResponse(url: request.url!, statusCode: refuses?.code ?? 200, httpVersion: nil, headerFields: nil)!)
        }
        needs.name = { "Rae" }
        session = RoomSession(player: player, catalog: catalog, site: RoomSite(send: send), clock: time.clock, dial: { try server.dial($0) }, needs: needs)
        session.onWords = { [unowned self] in lines.append($0) }
        session.onDeed = { [unowned self] in deeds.append("\($0.name ?? $0.member) \($0.kind)" + ($0.song.map { " \($0)" } ?? "")) }
        self.server = server
    }

    private func song(_ title: String, by: String? = nil, ms: Int = 200_000) -> [String: Any] {
        var fields: [String: Any] = ["t": title, "a": "Someone", "d": ms]
        fields["by"] = by
        return fields
    }
    private func state(host: String = "m1", _ title: String? = "Xtal", number: Int = 1, at position: Int = 0, since: Int = 0, plays: Bool = true, queue: [[String: Any]] = [], members: [String] = ["m1", "m2"], more: [String: Any] = [:]) -> [String: Any] {
        var fields: [String: Any] = ["host": host, "trackKey": number, "timeline": ["positionMs": position, "atRoomMs": since, "playing": plays], "queue": queue, "v": 4, "qv": 1, "guestsAdd": true]
        fields["members"] = members.map { ["id": $0, "name": $0 == "m1" ? "Rae" : $0 == "m2" ? "Maya" : "Sam", "joinedAt": 1, "status": "ok", "v": 4] as [String: Any] }
        if let title { fields["track"] = song(title) }
        return fields.merging(more) { $1 }
    }
    private func welcome(_ me: String, _ state: [String: Any]) async {
        await time.pass(1_100)
        server.tell(["t": "welcome", "memberId": me, "token": "tok", "state": state])
        await time.settle()
    }
    private func tell(_ news: [String: Any]) async {
        server.tell(news)
        await time.settle()
    }
    private var roomTime: Int { time.now + 1_000_000 }
    private var now: RoomNow { get throws { try XCTUnwrap(session.stage.now) } }

    // MARK: Following

    func testAGuestStartsWhereTheRoomIs() async throws {
        make()
        player.delay = 100
        session.join("ABC123")
        XCTAssertEqual(session.stage, .connecting(isHost: false, station: nil))
        let began = roomTime + 1_100 - 5_000
        await welcome("m2", state(at: 10_000, since: began))
        XCTAssertEqual(server.said.first?["name"] as? String, "Rae")
        XCTAssertEqual(player.isHost, false)
        XCTAssertEqual(player.song, "Xtal")
        XCTAssertFalse(player.isPlaying, "not before it is there")
        XCTAssertTrue(player.isMeantToPlay)
        player.duration = 203_000
        session.isReady()
        XCTAssertEqual(server.last("status")?["status"] as? String, "ready")
        XCTAssertEqual(try now.isOtherVersion, true)
        // On the next whole second that is at least one away, where the song is then.
        let at = (roomTime + 1_000 + 999) / 1000 * 1000
        XCTAssertEqual(player.position, 10_000 + at - began)
        await time.pass(at - roomTime - 101)
        XCTAssertFalse(player.isPlaying)
        XCTAssertFalse(player.isPlaying)
        // The sound takes a tenth of a second to come out.
        await time.pass(1)
        XCTAssertTrue(player.isPlaying)

        // A little behind: a little faster. Far off: there at once.
        player.position = 10_000 + roomTime + 1_000 - began - 100
        await time.pass(1_000)
        XCTAssertEqual(player.speed, 1.03)
        player.position += 1_000 + 5_000
        await time.pass(1_000)
        XCTAssertEqual(player.speed, 1)
        XCTAssertEqual(player.position, 10_000 + roomTime - began)

        await tell(["t": "timeline", "rev": 2, "trackKey": 1, "positionMs": 30_000, "atRoomMs": roomTime, "playing": false, "by": "m1"])
        XCTAssertFalse(player.isPlaying)
        XCTAssertEqual(player.position, 30_000)
        XCTAssertFalse(player.isMeantToPlay)
        XCTAssertEqual(deeds, ["Rae paused"])
        // The buttons are the host's, all but the guest's own pause.
        _ = server.words()
        session.next()
        session.seek(to: 5)
        session.set([Track(title: "Other", artist: "One", durationMs: 1, fileName: "")], at: 0)
        XCTAssertEqual(server.words(), [])
        XCTAssertEqual(lines, ["Only the host can change the song. Use Play next to add it."])
        session.leave()
        XCTAssertEqual(session.stage, .idle)
        XCTAssertEqual(player.log, ["restored"])
    }

    func testAGuestsOwnPause() async throws {
        make()
        session.join("ABC123")
        await welcome("m2", state(since: roomTime))
        session.isReady()
        await time.pass(3_000)
        XCTAssertTrue(player.isPlaying)
        session.pause()
        XCTAssertFalse(player.isPlaying)
        XCTAssertTrue(try now.isPausedHere)
        XCTAssertEqual(server.words(), ["hello"], "the room goes on")
        // The next song comes in, silent.
        await tell(["t": "prepare", "trackKey": 2, "track": song("Tha"), "by": "m1", "why": "skip"])
        XCTAssertEqual(deeds, ["Rae skipped"])
        session.isReady()
        await tell(["t": "timeline", "rev": 3, "trackKey": 2, "positionMs": 0, "atRoomMs": roomTime, "playing": true])
        await time.pass(5_000)
        XCTAssertEqual(player.song, "Tha")
        XCTAssertFalse(player.isPlaying)
        session.play()
        await time.pass(2_000)
        XCTAssertTrue(player.isPlaying)
        XCTAssertFalse(try now.isPausedHere)
    }

    func testASongThatThisPhoneHasNot() async throws {
        make()
        catalog.missing = ["Xtal"]
        session.join("ABC123")
        await welcome("m2", state())
        XCTAssertTrue(try now.isUnavailable)
        XCTAssertEqual(server.last("status")?["status"] as? String, "unavailable")
        XCTAssertFalse(player.isMeantToPlay)
        XCTAssertNil(server.last("load"), "the host moves the room")
    }

    func testWaitingForTheHostsPhone() async throws {
        make()
        session.join("ABC123")
        var members = state()["members"] as! [[String: Any]]
        members[0]["status"] = "buffering"
        await welcome("m2", state(plays: false, more: ["phase": ["kind": "preparing", "trackKey": 1], "members": members]))
        XCTAssertFalse(try now.waitsForHost)
        session.isReady()
        XCTAssertTrue(try now.waitsForHost)
        XCTAssertTrue(player.isMeantToPlay)
        await tell(["t": "timeline", "rev": 2, "trackKey": 1, "positionMs": 0, "atRoomMs": roomTime + 500, "playing": true])
        XCTAssertFalse(try now.waitsForHost)
        await time.pass(500)
        XCTAssertTrue(player.isPlaying)
    }

    // MARK: Leading

    /// The listener's own queue goes in, and plays on.
    private func hosts(_ next: [String] = ["Tha", "Ageispolis"], queue: [[String: Any]]? = nil) async {
        make()
        player.mine = (Track(title: "Xtal", artist: "Someone", durationMs: 200_000, fileName: ""), next.map { Track(title: $0, artist: $0 == "Mine" ? "Only here" : "Someone", durationMs: 200_000, fileName: "") })
        await session.host()
        player.position = 42_000
        await welcome("m1", state(nil, number: 0, plays: false, members: ["m1"]))
        await tell(["t": "prepare", "trackKey": 1, "track": song("Xtal"), "positionMs": 42_000, "by": "m1"])
        session.isReady()
        await tell(["t": "timeline", "rev": 2, "trackKey": 1, "positionMs": 42_000, "atRoomMs": roomTime + 800, "playing": true])
        await tell(["t": "queue", "queue": queue ?? next.filter { $0 != "Mine" }.map { song($0, by: "m1") }, "qv": 2])
    }

    func testAHostTakesTheirQueueAlong() async throws {
        await hosts(["Tha", "Mine", "Ageispolis"])
        XCTAssertEqual(opened.map { $0 as NSDictionary }, [["hostName": "Rae"]])
        XCTAssertEqual(server.urls.map(\.absoluteString), ["https://stashfm.app/v1/rooms/ABC123/ws"])
        XCTAssertEqual(server.said.first?["hostKey"] as? String, "secret")
        let load = try XCTUnwrap(server.last("load"))
        XCTAssertEqual(load["positionMs"] as? Int, 42_000, "where it is by then")
        XCTAssertEqual((load["queue"] as? [[String: Any]])?.map { $0["t"] as? String }, ["Tha", "Ageispolis"], "what only this phone has stays here")
        XCTAssertEqual(try now.link, "https://stashfm.app/l/ABC123")
        XCTAssertEqual(try now.isHost, true)
        await time.pass(1_000)
        XCTAssertTrue(player.isPlaying)
        _ = server.words()

        // Nothing goes on by itself: at the song's end the room is told.
        session.hasEnded()
        let next = try XCTUnwrap(server.last("load"))
        XCTAssertEqual((next["track"] as? [String: Any])?["t"] as? String, "Tha")
        XCTAssertEqual(next["why"] as? String, "end")
        XCTAssertEqual(next["qv"] as? Int, 2)
        XCTAssertEqual(server.words(), ["load"])
        session.pause()
        session.seek(to: 9_000)
        XCTAssertEqual(server.words(), ["pause", "seek"])
    }

    func testBack() async throws {
        await hosts()
        await time.pass(1_000)
        session.next()
        await tell(["t": "prepare", "trackKey": 2, "track": song("Tha", by: "m1"), "by": "m1", "why": "skip"])
        XCTAssertEqual(deeds, [], "one's own deeds are no news")
        _ = server.words()
        player.position = 5_000
        session.previous()
        XCTAssertEqual(server.last("seek")?["positionMs"] as? Int, 0)
        player.position = 1_000
        session.previous()
        let load = try XCTUnwrap(server.last("load"))
        XCTAssertEqual((load["track"] as? [String: Any])?["t"] as? String, "Xtal")
        XCTAssertEqual((load["queue"] as? [[String: Any]])?.map { $0["t"] as? String }, ["Tha", "Ageispolis"])
        XCTAssertEqual(load["why"] as? String, "back")
    }

    func testAHostWithoutTheSongSkipsIt() async throws {
        await hosts()
        catalog.missing = ["Tha", "Ageispolis", "Third"]
        _ = server.words()
        session.next()
        await tell(["t": "prepare", "trackKey": 2, "track": song("Tha", by: "m2"), "by": "m1", "why": "skip"])
        XCTAssertEqual((server.last("load")?["track"] as? [String: Any])?["t"] as? String, "Ageispolis")
        XCTAssertEqual(server.last("load")?["why"] as? String, "unavailable")
        await tell(["t": "prepare", "trackKey": 3, "track": song("Ageispolis"), "by": "m1", "why": "unavailable"])
        // Nothing is left: the room stops, and says why.
        XCTAssertEqual(server.words().last, "pause")
        XCTAssertEqual(lines, ["Session paused: you can't play Ageispolis"])
        XCTAssertTrue(deeds.contains("Rae cantPlay Ageispolis"))
        await tell(["t": "timeline", "rev": 5, "trackKey": 3, "positionMs": 0, "atRoomMs": roomTime, "playing": false, "by": "m1"])
        // Until something new comes.
        catalog.missing = []
        await tell(["t": "queue", "queue": [song("Third", by: "m2")], "qv": 6])
        XCTAssertEqual((server.last("load")?["track"] as? [String: Any])?["t"] as? String, "Third")
    }

    func testAHostWhoseSongDoesNotCome() async throws {
        await hosts()
        session.next()
        await tell(["t": "prepare", "trackKey": 2, "track": song("Tha"), "by": "m1", "why": "skip"])
        _ = server.words()
        await time.pass(19_900)
        XCTAssertEqual(server.words(), [])
        await time.pass(200)
        XCTAssertEqual(server.last("load")?["why"] as? String, "unavailable")
    }

    func testARadioAfterTheLastSong() async throws {
        await hosts([])
        catalog.station = ["One", "Two"]
        _ = server.words()
        session.hasEnded()
        await time.settle()
        XCTAssertEqual((server.last("load")?["track"] as? [String: Any])?["t"] as? String, "One")
        XCTAssertEqual(server.last("load")?["why"] as? String, "radio")
        // Without one the room stops at the end, and an add starts it again.
        await hosts([])
        catalog.station = []
        _ = server.words()
        session.hasEnded()
        await time.settle()
        XCTAssertEqual(server.words(), ["pause"])
        player.duration = 200_000
        await tell(["t": "timeline", "rev": 5, "trackKey": 1, "positionMs": 199_900, "atRoomMs": roomTime, "playing": false, "by": "m1"])
        await tell(["t": "added", "by": "m2", "count": 1, "track": song("Late")])
        await tell(["t": "queue", "queue": [song("Late", by: "m2")], "qv": 9])
        XCTAssertEqual((server.last("load")?["track"] as? [String: Any])?["t"] as? String, "Late")
        XCTAssertTrue(deeds.contains("m2 added Late"))
    }

    func testAConnectionThatDrops() async throws {
        await hosts()
        await time.pass(6_000)
        server.isAway = true
        server.lose(.lost)
        await time.settle()
        XCTAssertTrue(try now.isReconnecting)
        XCTAssertTrue(player.isPlaying, "it plays on")
        _ = server.words()
        session.next()
        XCTAssertEqual(server.words(), [])
        server.isAway = false
        await time.pass(4_000)
        XCTAssertFalse(try now.isReconnecting)
        XCTAssertEqual(server.urls.last?.query, "r=1")
        XCTAssertEqual(server.last("hello")?["resumeToken"] as? String, "tok")
        XCTAssertNil(server.last("hello")?["hostKey"], "that is only for the first time")
        await welcome("m1", state(at: 42_000, since: roomTime, queue: [song("Tha")]))
        XCTAssertEqual((server.last("load")?["track"] as? [String: Any])?["t"] as? String, "Tha", "what was asked for meanwhile goes now")
    }

    // MARK: Adding

    func testAWholeSelectionIsOneMessage() async throws {
        make()
        session.join("ABC123")
        await welcome("m2", state(since: roomTime))
        _ = server.words()
        for n in 0..<8 {
            session.add([Track(title: "Song \(n)", artist: "Someone", durationMs: 1, fileName: "")], isNext: true)
            await time.pass(10)
        }
        await time.pass(1_300)
        let add = try XCTUnwrap(server.last("add"))
        XCTAssertEqual(server.words(), ["add"])
        XCTAssertEqual((add["tracks"] as? [Any])?.count, 8)
        XCTAssertEqual(add["next"] as? Bool, true)
        XCTAssertEqual(lines, [], "not before the room has answered")
        await tell(["t": "added", "by": "m2", "next": true, "count": 8])
        XCTAssertEqual(lines, ["Playing next in the session"])
        // Where the host wants to be asked, they are suggestions.
        await tell(["t": "settings", "guestsAdd": false])
        session.add((0..<5).map { Track(title: "More \($0)", artist: "Someone", durationMs: 1, fileName: "") }, isNext: false)
        await time.pass(1_000)
        XCTAssertEqual((server.last("add")?["tracks"] as? [Any])?.count, 3)
        await tell(["t": "added", "by": "m2", "count": 0, "suggested": 3])
        XCTAssertEqual(lines.last, "Suggested to Rae")
        // One's own can be taken out again.
        await tell(["t": "queue", "queue": [song("A", by: "m1"), song("B", by: "m2")], "qv": 4])
        _ = server.words()
        session.remove(try now.queue[0], at: 0)
        XCTAssertEqual(server.words(), [])
        session.remove(try now.queue[1], at: 1)
        XCTAssertEqual(server.last("unqueue")?["at"] as? Int, 1)
        XCTAssertEqual(try now.queue.map(\.song.title), ["A"])
    }

    // MARK: Who is here

    func testComingAndGoing() async throws {
        make()
        session.join("ABC123")
        await welcome("m2", state(since: roomTime))
        session.isReady()
        let all = state(members: ["m1", "m2", "m3"])["members"]!, two = state()["members"]!
        await tell(["t": "members", "members": all])
        XCTAssertEqual(deeds, ["Sam joined"])
        await tell(["t": "members", "members": two])
        await time.pass(10_000)
        await tell(["t": "members", "members": all])
        await time.pass(20_000)
        XCTAssertEqual(deeds, ["Sam joined"], "a moment without a connection is no goodbye")
        await tell(["t": "members", "members": two])
        await time.pass(15_100)
        XCTAssertEqual(deeds, ["Sam joined", "Sam left"])
        XCTAssertEqual(try now.name(of: "m3"), "Sam")
        await tell(["t": "state", "state": state(host: "m2", since: roomTime)])
        XCTAssertEqual(deeds.last, "Maya hosts")
        XCTAssertEqual(player.isHost, true)
        // The host leaves: the one who was here longest goes on.
        _ = server.words()
        session.leave()
        XCTAssertEqual(server.last("makeHost")?["memberId"] as? String, "m1")
    }

    func testEndings() async {
        make()
        session.join("ABC123")
        await welcome("m2", state())
        await tell(["t": "ended", "reason": "host_ended"])
        XCTAssertEqual(lines, ["Session ended"])
        XCTAssertEqual(session.stage, .idle)
        XCTAssertFalse(session.isActive)
        session.join("OTHER1")
        await time.pass(100)
        server.lose(.closed(4404, ""))
        await time.settle()
        XCTAssertEqual(lines.last, "This session has ended")
        await hosts()
        _ = server.words()
        session.end()
        XCTAssertEqual(server.words(), ["end"])
        XCTAssertEqual(lines.last, "Session ended")
        refuses = (500, "")
        await session.host()
        XCTAssertEqual(lines.last, "Couldn't start a session. Check your connection and try again.")
        XCTAssertEqual(session.stage, .idle)
    }

    // MARK: Public sessions

    private func air(_ more: [String: Any] = [:]) -> [String: Any] { ["session": ["station": "st1", "listeners": 2, "cohosts": [], "presence": "booth"].merging(more) { $1 }] }

    func testAStationsListenerAsks() async throws {
        var told: [Int] = []
        needs.key = { "community key" }
        needs.listened = { station, ms in told.append(station == "st1" ? ms : -1) }
        make()
        await session.tuneIn("ABC123", station: "st1")
        await welcome("m2", state(since: roomTime, more: air()))
        XCTAssertEqual(server.said.first?["communityKey"] as? String, "community key")
        XCTAssertNil(server.said.first?["guestsAdd"])
        XCTAssertEqual(try now.role, .listener)
        XCTAssertEqual(try now.link, "https://stashfm.app/s/st1")
        _ = server.words()
        session.add((0..<5).map { Track(title: "Song \($0)", artist: "Someone", durationMs: 1, fileName: "") }, isNext: true)
        await time.pass(1_000)
        XCTAssertEqual(server.words(), ["request", "request", "request"])
        for word in ["waiting", "waiting", "waiting"] { await tell(["t": "requestAnswer", "state": word]) }
        XCTAssertEqual(lines, ["You have 3 requests waiting"])
        await tell(["t": "requests", "requests": [["id": "r1", "from": "m2", "track": song("Song 0")]]])
        session.takeBack(request: "r1")
        XCTAssertEqual(try now.requests, [])
        await tell(["t": "requestPassed", "track": song("Song 1"), "by": "m1"])
        XCTAssertEqual(lines.last, "Rae passed on Song 1")
        // A co-host's Skip goes to the host's phone.
        _ = server.words()
        session.next()
        XCTAssertEqual(server.words(), [])
        await tell(["t": "session"].merging(air(["cohosts": ["m2"]])["session"] as! [String: Any]) { $1 })
        XCTAssertEqual(try now.role, .cohost)
        session.next()
        XCTAssertEqual(server.words(), ["command"])
        session.keptSong()
        session.keptSong()
        XCTAssertEqual(server.words(), ["saved"], "once for each song")

        session.isReady()
        await time.pass(20_000)
        let sum = told.reduce(0, +)
        XCTAssertGreaterThan(sum, 5_000)
        session.leave()
        await time.settle()
        XCTAssertGreaterThan(told.reduce(0, +), sum, "the rest of it when they leave")
        XCTAssertFalse(told.contains(-1))
    }

    func testGoingLive() async throws {
        needs.key = { "community key" }
        needs.takesAll = { true }
        make()
        refuses = (403, "blocked")
        await session.goLive("st1", as: "DJ Rae")
        XCTAssertEqual(lines, ["You can't go live in Community"])
        refuses = nil
        player.mine = (Track(title: "Xtal", artist: "Someone", durationMs: 200_000, fileName: ""), [])
        await session.goLive("st1", as: " DJ Rae ")
        XCTAssertEqual(opened.last! as NSDictionary, ["public": true, "stationId": "st1", "hostName": "DJ Rae"])
        await welcome("m1", state(nil, number: 0, plays: false, members: ["m1"], more: air()))
        XCTAssertEqual(try now.role, .host)
        XCTAssertEqual(server.last("autoAccept")?["on"] as? Bool, true)
        session.isThere = false
        XCTAssertEqual(server.last("presence")?["state"] as? String, "away")
        session.isThere = false
        await session.goLive("st1", as: nil)
        XCTAssertEqual(lines.count, 1, "it is on the air already")
        // A co-host's Skip counts only for the song that it was pressed on.
        await tell(["t": "prepare", "trackKey": 1, "track": song("Xtal"), "by": "m1"])
        session.isReady()
        await tell(["t": "timeline", "rev": 2, "trackKey": 1, "positionMs": 0, "atRoomMs": roomTime, "playing": true])
        await tell(["t": "queue", "queue": [song("Tha")], "qv": 2])
        _ = server.words()
        await tell(["t": "command", "action": "skip", "from": "m2", "trackKey": 0])
        XCTAssertEqual(server.words(), [])
        await tell(["t": "command", "action": "skip", "from": "m2", "trackKey": 1])
        XCTAssertEqual(server.words(), ["load"])
        await tell(["t": "prepare", "trackKey": 2, "track": song("Tha"), "by": "m1", "why": "skip"])
        // After this song it is over.
        await tell(["t": "session"].merging(air(["lastSong": true])["session"] as! [String: Any]) { $1 })
        _ = server.words()
        session.hasEnded()
        XCTAssertEqual(server.words(), ["end"])
        XCTAssertEqual(session.stage, .idle)
    }

    func testAListenerFollowsToTheNewerSession() async throws {
        var asked = 0
        needs.key = { "community key" }
        needs.room = { _ in asked += 1; return (0..<3).contains(asked) ? "ABC123" : "NEW456" }
        make()
        await session.tuneIn("ABC123", station: "st1")
        await welcome("m2", state(since: roomTime, more: air()))
        await tell(["t": "ended", "reason": "max_age"])
        XCTAssertEqual(session.stage, .connecting(isHost: false, station: "st1"))
        XCTAssertEqual(player.log, [], "their own queue stays aside")
        await time.pass(6_100)
        XCTAssertEqual(server.urls.last?.path, "/v1/rooms/NEW456/ws")
        await welcome("m5", state(since: roomTime, more: air()))
        XCTAssertEqual(try now.code, "NEW456")
        // One that was only left: a single look.
        asked = -100
        await tell(["t": "ended", "reason": "host_left"])
        await time.settle()
        XCTAssertEqual(asked, -99)
        XCTAssertEqual(session.stage, .idle)
        XCTAssertEqual(lines, ["Rae's session ended"])
    }
}
