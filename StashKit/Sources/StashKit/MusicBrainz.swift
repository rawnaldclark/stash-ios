import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// MusicBrainz, which knows when a song first came out, and who makes music under another name. It takes one question a second from a phone, without a key.
public actor MusicBrainz {
    private let send: Send
    private let rest: @Sendable (Double) async throws -> Void
    private let now: @Sendable () -> Date
    private var next = Date.distantPast

    public init(send: @escaping Send, now: @escaping @Sendable () -> Date = { Date() },
                rest: @escaping @Sendable (Double) async throws -> Void = { try await Task.sleep(nanoseconds: UInt64($0 * 1e9)) }) {
        self.send = send; self.now = now; self.rest = rest
    }

    /// A recording MusicBrainz lists.
    struct Recording: Equatable, Sendable {
        var title: String
        var artists: [String]
        var year: Int?
        /// How sure MusicBrainz is that it is what was asked for, to 100.
        var score: Int
    }

    struct Answer: Sendable {
        var found: [Recording]
        /// How many there are in all; an answer holds a hundred at most.
        var count: Int
        var isCut: Bool { count > found.count }
    }

    /// Nil when it didn't answer, which isn't the same as nothing found: it is often busy, and is asked again a few times, further apart.
    func search(_ query: String, _ limit: Int) async throws -> Answer? {
        guard let json = try await ask("recording", ["query": query, "limit": "\(limit)"]) else { return nil }
        let found = json["recordings"].items.compactMap { r -> Recording? in
            guard let title = r["title"]?.text else { return nil }
            return Recording(title: title, artists: r["artist-credit"].items.compactMap { $0["name"]?.text }, year: r["first-release-date"]?.text.flatMap { Int($0.prefix(4)) },
                             score: r["score"]?.amount.map { Int($0) } ?? 0)
        }
        return Answer(found: found, count: json["count"]?.amount.map { Int($0) } ?? found.count)
    }

    /// The other names of an artist, their bands, and what else the people in those make. Empty when MusicBrainz doesn't know them, nil when it didn't answer.
    func family(of artist: String) async throws -> [String]? {
        guard let found = try await ask("artist", ["query": "artist:" + Self.quoted(artist), "limit": "5"]) else { return nil }
        let key = SongWords.name(artist), all = found["artists"].items
        func score(_ row: JSON) -> Double { row["score"]?.amount ?? 0 }
        // The one of just this name, or else a person or group it is very sure of.
        let exact = all.first { score($0) >= 90 && SongWords.name($0["name"]?.text ?? "") == key }
        guard let id = (exact ?? all.first.flatMap { score($0) >= 95 && ["Person", "Group"].contains($0["type"]?.text ?? "") ? $0 : nil })?["id"]?.text else { return [] }

        func related(_ answer: JSON) -> [(id: String, name: String, isPerson: Bool)] {
            answer["relations"].items.compactMap { r in
                // Not who plays along or who covers them: those are other people.
                guard ["member of band", "is person", "collaboration", "subgroup", "artist rename"].contains(r["type"]?.text ?? ""),
                      let other = r["artist"], let id = other["id"]?.text, let name = other["name"]?.text else { return nil }
                return (id, name, other["type"]?.text == "Person")
            }
        }
        guard let own = try await ask("artist/\(id)", ["inc": "artist-rels"]) else { return nil }
        let near = related(own)
        var names = [own["name"]?.text].compactMap { $0 } + near.map(\.name)
        for person in near.filter(\.isPerson).map(\.id).unique({ $0 }).prefix(12) where person != id {
            // One member missing isn't a failure.
            if let answer = try await ask("artist/\(person)", ["inc": "artist-rels"]) { names += related(answer).map(\.name) }
        }
        return names.unique { $0 }
    }

    private func ask(_ what: String, _ fields: [String: String]) async throws -> JSON? {
        var url = URLComponents(string: "https://musicbrainz.org/ws/2/" + what)!
        url.percentEncodedQuery = LastFm.form(fields.merging(["fmt": "json"]) { a, _ in a })
        var request = URLRequest(url: url.url!, timeoutInterval: 15)
        request.setValue("Stash/1.0 ( https://github.com/rawnaldclark/Stash )", forHTTPHeaderField: "User-Agent")
        for attempt in 0..<3 {
            if attempt > 0 { try await rest(Double(4 * attempt)) }
            // The turn is booked before the wait, so two questions never go together.
            let at = max(now(), next)
            next = at.addingTimeInterval(1)
            let wait = at.timeIntervalSince(now())
            if wait > 0 { try await rest(wait) }
            guard let (data, response) = try? await send(request) else { try Task.checkCancellation(); continue }
            if response.statusCode == 200, let json = JSON(data) { return json }
        }
        return nil
    }

    /// Words between quotes in a question.
    static func quoted(_ text: String) -> String {
        "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }
}
