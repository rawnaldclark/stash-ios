import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// MusicBrainz, which knows when a song first came out. It takes one question a second from a phone, without a key.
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
        var url = URLComponents(string: "https://musicbrainz.org/ws/2/recording")!
        url.percentEncodedQuery = LastFm.form(["query": query, "limit": "\(limit)", "fmt": "json"])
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
            guard response.statusCode == 200, let json = JSON(data) else { continue }
            let found = json["recordings"].items.compactMap { r -> Recording? in
                guard let title = r["title"]?.text else { return nil }
                return Recording(title: title, artists: r["artist-credit"].items.compactMap { $0["name"]?.text }, year: r["first-release-date"]?.text.flatMap { Int($0.prefix(4)) },
                                 score: r["score"]?.amount.map { Int($0) } ?? 0)
            }
            return Answer(found: found, count: json["count"]?.amount.map { Int($0) } ?? found.count)
        }
        return nil
    }

    /// Words between quotes in a question.
    static func quoted(_ text: String) -> String {
        "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }
}
