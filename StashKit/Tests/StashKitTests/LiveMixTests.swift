import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import StashKit

/// Makes a mix from one decade with the real Last.fm and MusicBrainz. Only runs when it is given the values (`live` in the workflow). Its log is public: it prints which
/// service answered, how and how fast, and never an address, a value or an answer.
final class LiveMixTests: XCTestCase {
    private final class Log: @unchecked Sendable {
        private let lock = NSLock(), start = Date()
        private var lines: [String: [String: Int]] = [:]
        func say(_ text: String) { print(String(format: "LIVE %6.1fs ", Date().timeIntervalSince(start)) + text) }
        func count(_ service: String, _ outcome: String) { lock.withLock { lines[service, default: [:]][outcome, default: 0] += 1 } }
        var sum: String { lock.withLock { lines.sorted { $0.key < $1.key }.map { s in s.key + ": " + s.value.sorted { $0.key < $1.key }.map { "\($0.key) x\($0.value)" }.joined(separator: ", ") }.joined(separator: "; ") } }
    }

    func testAMixFromOneDecade() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let keys = LastFmKeys(key: env["LIVE_KEY"] ?? "", secret: "", server: env["LIVE_SERVER"] ?? "", version: "0") else { throw XCTSkip("Only with the real values") }
        let log = Log(), path = NSTemporaryDirectory() + UUID().uuidString + ".db"
        let send: Send = { request in
            let service = request.url?.host == "musicbrainz.org" ? "MusicBrainz" : "Last.fm", began = Date()
            do {
                let (data, response) = try await URLSession.shared.data(for: request)
                let code = (response as! HTTPURLResponse).statusCode
                log.count(service, "\(code)")
                if service == "MusicBrainz" { log.say("MusicBrainz \(code), \(data.count) bytes, \(Int(Date().timeIntervalSince(began) * 1000)) ms, count \(JSON(data)?["count"]?.amount ?? -1)") }
                return (data, response as! HTTPURLResponse)
            } catch {
                log.count(service, "no answer")
                log.say("\(service) no answer: \(Journal.words(error))")
                throw error
            }
        }
        var draft = MixDraft()
        draft.say("shoegaze from the 90s")
        let maker = try MixMaker(path: path, keys: keys, send: send, isOnline: { true })
        let id = try await maker.make(draft.form), form = draft.form
        log.say("genres \(form.genres), years \(form.years.map { "\($0)" } ?? "none"), new \(form.new)")
        let work = Task { await maker.refresh(id) }
        var last = 0
        for _ in 0..<(Int(env["LIVE_SECONDS"] ?? "") ?? 420) {
            try await Task.sleep(nanoseconds: 1_000_000_000)
            guard let mix = try await maker.mixes().first(where: { $0.id == id }) else { break }
            if mix.songs.count != last { last = mix.songs.count; log.say("the mix has \(last) songs, \(mix.state)") }
            if mix.refreshedAt != nil { log.say("made, with \(mix.songs.count) songs"); break }
        }
        work.cancel()
        log.say(log.sum)
        XCTAssertGreaterThan(last, 0)
    }
}
