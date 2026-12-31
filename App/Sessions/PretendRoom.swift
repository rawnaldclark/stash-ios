#if DEBUG
import Foundation
import StashKit

/// A made-up session for the screenshots, with songs of this phone. `-session host`: the listener's own, with three friends in it. `guest`: Rae's, `empty`: one of Rae's before its first song,
/// `alone`: their own before anybody came, `start`: the sheet that starts one, `join`: the page for somebody else's, `public`: a station's, heard for long enough to vote, `decks`: with its decks open,
/// `air`: the listener's own station, `golive`: the sheet before the first, `recap`: what one was. `-ask` opens what the room opens.
@MainActor
final class PretendRoom: RoomSocket {
    private static var how: String? { UserDefaults.standard.string(forKey: "session") }
    private let songs: [[String: Any]]
    private var waiting: [String] = [], wake: CheckedContinuation<String, any Error>?, number = 1, position = 0
    private let started = ProcessInfo.processInfo.systemUptime
    private var time: Int { 1_000_000 + Int((ProcessInfo.processInfo.systemUptime - started) * 1000) }

    private init(_ library: Library) {
        songs = library.tracks.map { ["t": $0.title, "a": $0.artist, "al": $0.album, "d": $0.durationMs] }
    }

    /// No screenshot may open a room in the real place.
    static func sessions(_ library: Library, _ player: Player, _ stations: Stations, _ community: CommunityModel) -> Sessions? {
        guard how != nil || UserDefaults.standard.string(forKey: "tab") != nil || NSClassFromString("XCTestCase") != nil else { return nil }
        return Sessions(library: library, player: player, stations: stations, community: community, send: { request in
            let song = await library.tracks.first
            let fields: [String: Any] = request.httpMethod == "POST" ? ["code": "R2YHWS55", "hostKey": "x"] : ["hostName": "Rae", "memberCount": 3, "full": false, "track": ["t": song?.title ?? "Low Tide", "a": song?.artist ?? "Ines Okoro"]]
            return (try JSONSerialization.data(withJSONObject: fields), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }, dial: { _ in PretendRoom(library) })
    }

    static func show(_ sessions: Sessions, _ onAir: OnAir) async {
        guard let how else { return }
        switch how {
        case "start": return sessions.offerStart()
        case "join": return sessions.joining = Sessions.Invite(code: "R2YHWS55")
        case "host", "alone":
            sessions.name = "Sam"
            await sessions.session.host()
        case "public", "decks": _ = await sessions.tuneIn("R2YHWS54", station: "Station2")
        case "air":
            sessions.name = "Sam"
            _ = await sessions.goLive("Station9", as: "Sam")
        case "golive":
            sessions.name = "Sam"
            return sessions.sheet = .goLive
        case "recap": return onAir.recap = recap
        default: _ = await sessions.join("R2YHWS55")
        }
        try? await Task.sleep(for: .seconds(1.5))
        guard let ask = UserDefaults.standard.string(forKey: "ask") else { return }
        if ask == "up" { sessions.isUp = true } else if ask == "leave" { sessions.leave() } else if ask == "end" { sessions.end() } else { sessions.sheet = SessionSheet(rawValue: ask) }
    }

    /// Read as the app would read one that it kept.
    private static var recap: SessionRecap? {
        let song = ["title": "Low Tide", "artist": "Ines Okoro", "reactions": 6, "keeps": 2] as [String: Any], other = ["title": "Paper Moon", "artist": "The Lanterns", "reactions": 2, "keeps": 0] as [String: Any]
        var fields: [String: Any] = ["id": "R2YHWS54-1", "station": "Station2", "stationName": "Kitchen Radio", "host": "Maya", "wasHost": false, "seconds": 3_960, "songs": 17, "people": 21, "peak": 14, "regulars": 4, "newRegulars": 1]
        fields["requests"] = 3
        fields["startedAt"] = Date().timeIntervalSinceReferenceDate - 4_100
        fields["endedAt"] = Date().timeIntervalSinceReferenceDate - 60
        fields["nextOn"] = Date().timeIntervalSinceReferenceDate + 86_400
        fields["picks"] = [song, other]
        fields["favorites"] = [song]
        fields["kept"] = [other]
        return (try? JSONSerialization.data(withJSONObject: fields)).flatMap { try? JSONDecoder().decode(SessionRecap.self, from: $0) }
    }

    private var isHost: Bool { !["guest", "empty", "public", "decks"].contains(Self.how) }
    private var isPublic: Bool { ["public", "decks", "air"].contains(Self.how) }
    private func song(_ n: Int, by: String? = nil) -> [String: Any] {
        guard !songs.isEmpty else { return ["t": "Low Tide", "a": "Ines Okoro"] }
        return songs[n % songs.count].merging(by.map { ["by": $0] } ?? [:]) { $1 }
    }

    func send(_ text: String) {
        guard let word = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any], let kind = word["t"] as? String else { return }
        switch kind {
        case "hello":
            let friends = [("m2", "Maya", "ok"), ("m3", "Lee Park", "buffering"), ("m4", "Jo", "ok")], me = ["id": "m1", "name": "Sam", "status": "ok", "joinedAt": 1, "v": 4] as [String: Any]
            var members = Self.how == "alone" ? [] : friends.enumerated().map { ["id": $1.0, "name": $1.1, "status": $1.2, "joinedAt": $0 + 2, "v": 4] as [String: Any] }
            if !isHost { members[0]["name"] = "Rae" }
            var state: [String: Any] = ["host": isHost ? "m1" : "m2", "v": 4, "qv": 1, "guestsAdd": isHost, "trackKey": 0, "members": [me] + members]
            if isHost, Self.how != "alone" { state["suggestions"] = [["id": "s1", "from": "m2", "track": song(3)], ["id": "s2", "from": "m4", "track": song(0)]] as [[String: Any]] }
            if isPublic {
                state["session"] = ["station": isHost ? "Station9" : "Station2", "listeners": 14, "cohosts": ["m3"], "autoAccept": false, "presence": "booth"] as [String: Any]
                state["guestsAdd"] = nil
                state["suggestions"] = nil
                if Self.how != "public" { state["decks"] = ["open": true, "djs": [["id": "m3", "ready": true], ["id": "m4", "ready": false]], "line": [], "now": isHost ? "m1" : "m2", "next": "m3"] as [String: Any] }
            }
            tell(["t": "welcome", "memberId": "m1", "token": "x", "state": state])
            if isPublic, isHost { tell(["t": "requests", "requests": [["id": "s1", "from": "m2", "track": song(3)], ["id": "s2", "from": "m4", "track": song(0)]] as [[String: Any]]]) }
            if Self.how == "guest" || isPublic, !isHost {
                position = Int(Double(songs.dropFirst().first?["d"] as? Int ?? 0) * 0.4)
                tell(["t": "prepare", "trackKey": 1, "track": song(1, by: "m3"), "positionMs": position, "by": "m2"])
                tell(["t": "queue", "queue": [song(2), song(3, by: "m1"), song(0, by: "m4")], "qv": 2])
            }
            guard Self.how == "host" || Self.how == "guest" || isPublic else { return }
            Task {
                try? await Task.sleep(for: .seconds(2))
                tell(["t": "said", "from": "m4", "phrase": "tune"])
                tell(["t": "added", "by": "m3", "count": 1, "track": song(2)])
                for face in ["k:bear", "k:love", "k:sparkle"] {
                    try? await Task.sleep(for: .milliseconds(400))
                    tell(["t": "reaction", "from": face == "k:love" ? "m3" : "m2", "emoji": face])
                }
            }
        case "ping": tell(["t": "pong", "c": word["c"] ?? 0, "r": time])
        case "load":
            number += 1
            position = word["positionMs"] as? Int ?? 0
            tell(["t": "prepare", "trackKey": number, "track": word["track"] ?? song(1), "positionMs": position, "by": "m1"])
            var queue = word["queue"] as? [[String: Any]] ?? []
            if queue.count > 1, Self.how == "host" { queue[1]["by"] = "m2" }
            tell(["t": "queue", "queue": queue, "qv": number])
        case "status" where word["status"] as? String == "ready": tell(["t": "timeline", "rev": number * 2, "trackKey": number, "positionMs": position, "atRoomMs": time + 200, "playing": true])
        case "react": tell(["t": "reaction", "from": "m1", "emoji": word["emoji"] ?? ""])
        case "say": tell(["t": "said", "from": "m1", "phrase": word["phrase"] ?? ""])
        default: break
        }
    }
    private func tell(_ news: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: news) else { return }
        let text = String(decoding: data, as: UTF8.self)
        guard let wake else { return waiting.append(text) }
        self.wake = nil
        wake.resume(returning: text)
    }
    func next() async throws -> String {
        if !waiting.isEmpty { return waiting.removeFirst() }
        return try await withCheckedThrowingContinuation { wake = $0 }
    }
    func leave() {
        wake?.resume(throwing: RoomLoss.lost)
        wake = nil
    }
}
#endif
