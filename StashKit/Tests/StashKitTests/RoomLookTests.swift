@testable import StashKit
import XCTest

final class RoomLookTests: XCTestCase {
    /// A private session with these people, the first of them its host.
    private func now(_ people: [String], me: Int = 0, playing by: String? = nil, queue: [String?] = [], suggestions: [String] = [], guestsAdd: Bool = true, hostIsAway: Bool = false, isOutdated: Bool = false, air: [String: Any]? = nil) -> RoomNow {
        func json(_ fields: [String: Any]) -> JSON { JSON(try! JSONSerialization.data(withJSONObject: fields))! }
        func song(_ n: Int) -> SharedSong { SharedSong(title: "Song \(n)", artist: "Act")! }
        let members = people.enumerated().map { RoomMember(json(["id": "m\($0)", "name": $1, "joinedAt": 100 - $0 * ($0 == 2 ? 40 : 1), "status": $0 == 1 ? "buffering" : "ok"]))! }
        return RoomNow(code: "R2YHWS55", link: "https://stashfm.app/l/R2YHWS55", me: "m\(me)", isHost: me == 0, host: "m0", members: hostIsAway ? Array(members.dropFirst()) : members,
                       suggestions: suggestions.enumerated().map { RoomWish(json(["id": "w\($0)", "from": $1, "track": ["t": "Wish \($0)", "a": "Act"]]))! },
                       isReconnecting: false, isUnavailable: false, waitsForHost: false, isOtherVersion: me != 0, isPausedHere: false, song: RoomSong(song(0), by: by), number: 1,
                       queue: queue.enumerated().map { RoomSong(song($0 + 1), by: $1) }, queueNumber: 1, names: Dictionary(uniqueKeysWithValues: people.enumerated().map { ("m\($0)", $1) }),
                       knowsAdds: true, guestsAdd: guestsAdd, isLively: true, myGuestsAdd: true, isHostOutdated: isOutdated, air: air.flatMap { RoomAir(json($0)) }, role: nil, requests: [], isOnAir: false, crowd: nil, decks: nil, visits: [:])
    }

    func testAPersonsColourAndLetters() {
        XCTAssertEqual(["m1", "R4kq8ZpLw2", "member-7f3a9c"].map(RoomPerson.colour), [4, 1, 2])
        XCTAssertEqual(["Maya Lopez", "Pixel5", " ann  b c ", "", nil].map(RoomPerson.initials), ["ML", "P", "AB", "?", "?"])
    }

    func testWhoIsThere() {
        let alone = now(["Rae"])
        XCTAssertEqual([alone.title, alone.countWords, alone.crowdWords, alone.listeningWords], ["Your session", "just you", "Waiting for friends to join", "Waiting for friends to join"])
        let host = now(["Rae", "Maya", "Lee", "Jo", "Sam"], suggestions: ["m1"])
        XCTAssertEqual(host.everyone.map(\.id), ["m0", "m2", "m4", "m3", "m1"], "the host, then as they came")
        XCTAssertEqual([host.countWords, host.crowdWords, host.nextHost], ["5 here", "Lee, Sam, Jo and 1 more", "Lee"])
        XCTAssertEqual(host.listeningWords, "Listening with Maya, Lee +2, a suggestion is waiting")
        let guest = now(["Rae", "Maya", ""], me: 1)
        XCTAssertEqual([guest.title, guest.crowdWords, guest.listeningWords], ["Rae's session", "You, Someone", "Listening with Rae, Someone"])
        XCTAssertEqual(guest.members.map(\.trouble), [nil, "catching up", nil])
    }

    func testWhoseSong() {
        XCTAssertNil(now(["Rae", "Maya"]).pick)
        XCTAssertNil(now(["Rae", "Maya"], playing: "m0").pick)
        XCTAssertEqual(now(["Rae", "Maya"], playing: "m1").pick?.words, "Maya's pick")
        XCTAssertEqual(now(["Rae", "Maya"], me: 1, playing: "m1").pick?.words, "Your pick")
        XCTAssertEqual(now(["Rae"], playing: "m7").pick?.words, "A listener's pick")
    }

    func testAGuestsOwnSongs() {
        let adds = now(["Rae", "Maya"], me: 1, queue: [nil, "m1", "m0", "m1"], suggestions: ["m1", "m2"])
        XCTAssertEqual(adds.mine.map(\.place), [1, 3, nil])
        XCTAssertEqual(adds.mine.map(\.song.title), ["Song 2", "Song 4", "Wish 0"])
        XCTAssertEqual(Set(adds.mine.map(\.id)).count, 3)
        XCTAssertFalse(adds.isFull)
        XCTAssertTrue(now(["Rae", "Maya"], me: 1, queue: Array(repeating: "m1", count: 20)).isFull)
        XCTAssertTrue(now(["Rae", "Maya"], me: 1, suggestions: ["m1", "m1", "m1"], guestsAdd: false).isFull)
        XCTAssertEqual(adds.guestSongs, "Your songs go straight in.")
        XCTAssertEqual(now(["Rae", "Maya"], me: 1, guestsAdd: false).guestSongs, "Rae approves each song first.")
        XCTAssertEqual(now(["Rae", "Maya"], me: 1, isOutdated: true).guestSongs, "Rae's Stash needs an update to let you add songs.")
        XCTAssertNil(now(["Rae", "Maya"]).guestSongs)
    }

    func testAskingForASong() {
        let adds = now(["Rae", "Maya"], me: 1).ask, suggests = now(["Rae", "Maya"], me: 1, guestsAdd: false).ask
        XCTAssertEqual([adds.title, adds.verb, suggests.title, suggests.verb], ["Add a song", "Add", "Suggest a song", "Suggest"])
        XCTAssertEqual([adds.isDirect, suggests.isDirect], [true, false])
        XCTAssertEqual(suggests.line, "Rae approves each song first.")
        func line(isThere: Bool, takesAll: Bool) -> String? { now(["Rae", "Maya"], me: 1, air: ["station": "Station1", "listeners": 3, "presence": isThere ? "booth" : "away", "autoAccept": takesAll]).ask.line }
        XCTAssertEqual(line(isThere: true, takesAll: false), "Rae is in the booth and sees requests.")
        XCTAssertEqual(line(isThere: true, takesAll: true), "Rae is in the booth. Requests play automatically.")
        XCTAssertEqual(line(isThere: false, takesAll: false), "Rae is away. Requests wait.")
        XCTAssertEqual(line(isThere: false, takesAll: true), "Rae is away. Requests play automatically.")
        XCTAssertEqual(now(["", "Maya"], me: 1, air: ["station": "Station1"]).ask.title, "Request a song")
    }

    func testCohosts() {
        let room = now(["Rae", "Maya", "Lee", "Jo"], me: 1, air: ["station": "Station1", "listeners": 3, "cohosts": ["m3"]])
        XCTAssertEqual(room.everyone.map(\.id), ["m0", "m3", "m2", "m1"], "co-hosts stand beside the host")
        XCTAssertTrue(room.isCohost("m3"))
        XCTAssertFalse(room.isInHands("m2"), "a listener has nobody in hand")
        XCTAssertNil(room.toAnswerWords)
        XCTAssertEqual(now(["Rae", "Maya"], suggestions: ["m1", "m1"]).toAnswerWords, "2 songs suggested")
        XCTAssertNil(now(["Rae", "Maya"], me: 1, suggestions: ["m1"]).toAnswerWords)
    }

    func testNotices() {
        let guest = now(["Rae", "Maya"], me: 1)
        XCTAssertEqual(guest.notice(isPlaying: true), .otherVersion)
        XCTAssertEqual(now(["Rae", "Maya"]).notice(isPlaying: false), .hostPaused)
        XCTAssertNil(now(["Rae", "Maya"]).notice(isPlaying: true), "the host's own copy sets the time")
        XCTAssertEqual(now(["Rae", "Maya"], me: 1, hostIsAway: true).notice(isPlaying: true), .hostGone)
        XCTAssertEqual(guest.words(.waitsForHost), "Waiting for Rae…")
        XCTAssertEqual(guest.longWords(.unavailable), "This phone can't play Song 0 · Act. You'll hear the room again with the next song.")
        XCTAssertEqual(guest.isLive(isPlaying: false), true)
        XCTAssertNil(now(["Rae", "Maya"]).isLive(isPlaying: true))
        XCTAssertEqual([RoomNotice.hostPaused, .hostGone].map(\.isOffAir), [true, false])
    }

    func testFacesDoNotRiseOverEachOther() {
        let lanes = (0..<10).map(roomLane)
        XCTAssertTrue(lanes.allSatisfy { (0..<1).contains($0) })
        for pair in zip(lanes, lanes.dropFirst()) { XCTAssertGreaterThan(abs(pair.0 - pair.1), 0.25) }
    }
}
