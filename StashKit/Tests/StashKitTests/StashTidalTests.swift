import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import StashKit

/// Stash's servers, answering as the test says: by what is asked for. Several answers for one thing are given in turn; the last stays.
private actor FakeStash {
    struct Answer {
        var status = 200
        var body: String
        var headers: [String: String] = [:]
    }
    private var answers: [String: [Answer]] = [:]
    private(set) var asked: [URLRequest] = []

    func set(_ key: String, _ list: Answer...) { answers[key] = list }
    func remove(_ key: String) { answers[key] = nil }
    func count(_ key: String) -> Int { asked.filter { Self.key($0) == key }.count }
    func last(_ key: String) -> URLRequest? { asked.last { Self.key($0) == key } }

    static func key(_ r: URLRequest) -> String {
        let path = r.url!.path
        if path.contains("/stream/") { return "stream" }
        return ["config.json.sig", "config.json", "search", "quota"].first { path.hasSuffix($0) } ?? r.url!.host! + path
    }

    func answer(_ r: URLRequest) throws -> (Data, HTTPURLResponse) {
        asked.append(r)
        let key = Self.key(r)
        guard var list = answers[key], !list.isEmpty else { throw URLError(.cannotConnectToHost) }
        let a = list.count > 1 ? list.removeFirst() : list[0]
        answers[key] = list
        return (Data(a.body.utf8), HTTPURLResponse(url: r.url!, statusCode: a.status, httpVersion: nil, headerFields: a.headers)!)
    }
}

private final class Clock: @unchecked Sendable {
    private let lock = NSLock()
    private var at = Date(timeIntervalSince1970: 1_700_000_000)
    var now: Date { lock.withLock { at } }
    func pass(_ seconds: Double) { lock.withLock { at += seconds } }
}

private final class Kept: @unchecked Sendable {
    private let lock = NSLock()
    private var bytes: Data?
    var data: Data? { lock.withLock { bytes } }
    func keep(_ data: Data?) { lock.withLock { bytes = data } }
}

/// A public key in the form it is published in: 65 bytes behind the usual start.
private let key = "MFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAEAAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8gISIjJCUmJygpKissLS4vMDEyMzQ1Njc4OTo7PD0+Pw=="
/// Linux has no ECDSA: a signature here is right when it says "good", and the point must be the key's.
private let verify: StashConfig.Verify = { _, signature, point in signature == Data("good".utf8) && point == Data([4] + (0..<64).map { UInt8($0) }) }
private let good = FakeStash.Answer(body: "Z29vZA==\n"), bad = FakeStash.Answer(body: "YmFkIQ==")

private func config(_ updated: Int = 100, token: String = "tok", key: String? = "relay-key") -> String {
    """
    {"updated_at": \(updated), \(key.map { #""relay_key": "\#($0)","# } ?? "") "tidal_relay_url": "https://tidal.example/", "tidal_relay_token": "\(token)", "something_new": [1],
     "default_addons": [{"manifest": "https://other.example/x/manifest.json", "first_party": true}, {"manifest": "https://off.example/manifest.json", "first_party": true, "enabled": false},
                        {"manifest": "https://third.example/manifest.json"}, {"manifest": "http://plain.example/manifest.json", "first_party": true}, {"manifest": 5, "first_party": true}]}
    """
}

final class StashConfigTests: XCTestCase {
    func testAConfigSaysWhereStashsTidalMayBe() throws {
        let read = try XCTUnwrap(StashConfig(Data(config().utf8)))
        XCTAssertEqual(read.updatedAt, 100)
        XCTAssertEqual(read.relayKey, "relay-key")
        // Only first-party sources that are on, with an address that may be asked.
        XCTAssertEqual(read.firstParty.map(\.absoluteString), ["https://other.example/x/manifest.json"])
        XCTAssertEqual(read.tidalLinks.map(\.absoluteString), ["https://other.example/x/manifest.json", "https://tidal.example/v1/tok/manifest.json"])
        // Without the key to sign with, Stash's Tidal is off.
        XCTAssertEqual(try XCTUnwrap(StashConfig(Data(config(key: nil).utf8))).tidalLinks, [])
        XCTAssertNil(StashConfig(Data("[1]".utf8)))
        XCTAssertNil(StashConfig(Data("not json".utf8)))
        XCTAssertEqual(StashConfig(Data("{}".utf8))?.tidalLinks, [])
        // A server with a query, or one that isn't https, is no server.
        XCTAssertNil(StashConfig(Data(#"{"tidal_relay_url": "https://tidal.example/?x=1"}"#.utf8))?.tidalServer)
        XCTAssertNil(StashConfig(Data(#"{"tidal_relay_url": "http://tidal.example"}"#.utf8))?.tidalServer)
        XCTAssertNil(StashConfig(Data(#"{"tidal_relay_url": "https://user@tidal.example"}"#.utf8))?.tidalServer)
        XCTAssertEqual(StashConfig(Data(#"{"tidal_relay_url": "http://127.0.0.1:8787/"}"#.utf8))?.tidalServer?.absoluteString, "http://127.0.0.1:8787")
    }

    func testAConfigIsTakenOnlyWhenItIsSignedAndNotOlder() async throws {
        let stash = FakeStash(), url = URL(string: "https://stash.example/c/config.json")!
        func fetch(floor: Int = 0, key: String = key) async throws -> StashConfig {
            try await StashConfig.fetch(from: url, key: key, floor: floor, agent: "Stash/1 (iPhone)", send: { try await stash.answer($0) }, verify: verify).1
        }
        await stash.set("config.json", .init(body: config()))
        await stash.set("config.json.sig", good)
        let read = try await fetch()
        XCTAssertEqual(read.tidalToken, "tok")
        let asked = await stash.asked
        XCTAssertEqual(asked.map { $0.url!.absoluteString }, ["https://stash.example/c/config.json", "https://stash.example/c/config.json.sig"])
        XCTAssertEqual(asked.map { $0.value(forHTTPHeaderField: "User-Agent") }, ["Stash/1 (iPhone)", "Stash/1 (iPhone)"])
        // The one read before, or a newer one; never an older copy served again.
        _ = try await fetch(floor: 100)
        await assertThrows(StashConfig.Problem.old) { _ = try await fetch(floor: 101) }
        await assertThrows(StashConfig.Problem.notSigned) { _ = try await fetch(key: "bm90IGEga2V5") }
        await stash.set("config.json.sig", bad)
        await assertThrows(StashConfig.Problem.notSigned) { _ = try await fetch() }
        await stash.set("config.json.sig", .init(status: 404, body: ""))
        await assertThrows(StashConfig.Problem.refused(404)) { _ = try await fetch() }
        await stash.set("config.json.sig", good)
        await stash.set("config.json", .init(body: String(repeating: " ", count: 64 * 1024 + 1)))
        await assertThrows(StashConfig.Problem.tooLarge) { _ = try await fetch() }
    }

    func testTheSignatureOnRequestsIsTheOneStashsServersCheck() {
        func hex(_ b: [UInt8]) -> String { b.map { String(format: "%02x", $0) }.joined() }
        XCTAssertEqual(hex(SHA256.hash([])), "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        XCTAssertEqual(hex(SHA256.hash(Array("abc".utf8))), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        XCTAssertEqual(hex(SHA256.hash(Array("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq".utf8))), "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1")
        XCTAssertEqual(hex(SHA256.hmac(key: Array("Jefe".utf8), Array("what do ya want for nothing?".utf8))), "5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843")
        XCTAssertEqual(hex(SHA256.hmac(key: [UInt8](repeating: 0xAA, count: 131), Array("Test Using Larger Than Block-Size Key - Hash Key First".utf8))),
                       "60e431591ee0b67f0d8a26aacbf5b77f8e0bc6213728c5140546040f0ee37f54")
    }
}

private func assertThrows<E: Error & Equatable>(_ wanted: E, file: StaticString = #filePath, line: UInt = #line, _ work: () async throws -> Void) async {
    do {
        try await work()
        XCTFail("nothing was thrown", file: file, line: line)
    } catch { XCTAssertEqual(error as? E, wanted, "\(error)", file: file, line: line) }
}

final class StashTidalTests: XCTestCase {
    private let stash = FakeStash(), clock = Clock(), kept = Kept(), keptPass = Kept()
    private let install = "11111111-2222-4333-8444-555555555555"
    private let tidalManifest = FakeStash.Answer(body: #"{"stash":1,"id":"tidal","name":"Tidal","resources":["search","resolve","stream","download","quota"]}"#)
    private let flac = FakeStash.Answer(body: """
        {"url":"https://tidal.example/v1/tok/dash/5.mpd?exp=1700000900","manifest":"dash","tier":"hires","codec":"flac","container":"fmp4","bitDepth":24,"sampleRate":96000,
         "quota":{"used":5,"limit":300,"resetsAt":1700050000,"label":"Tidal plays"}}
        """)

    private func tidal(install: (@Sendable () -> String)? = nil) -> StashTidal {
        StashTidal(config: URL(string: "https://stash.example/c/config.json")!, key: key, install: install ?? { [install = self.install] in install }, agent: "Stash/0.1.0 (iPhone)",
                   tools: .init(send: { [stash] in try await stash.answer($0) }, verify: verify, now: { [clock] in clock.now }, kept: { [kept] in kept.data }, keep: { [kept] in kept.keep($0) },
                                keptPass: { [keptPass] in keptPass.data }, keepPass: { [keptPass] in keptPass.keep($0) }))
    }

    /// A config, another first-party source that isn't Tidal, and Tidal's own.
    private func serve(_ text: String = config()) async {
        await stash.set("config.json", .init(body: text))
        await stash.set("config.json.sig", good)
        await stash.set("other.example/x/manifest.json", .init(body: #"{"stash":1,"id":"other","resources":["search","stream"]}"#))
        await stash.set("tidal.example/v1/tok/manifest.json", tidalManifest)
    }

    private func query(_ r: URLRequest?) -> [String: String] {
        Dictionary(uniqueKeysWithValues: (URLComponents(url: r!.url!, resolvingAgainstBaseURL: true)?.queryItems ?? []).map { ($0.name, $0.value ?? "") })
    }

    // MARK: The quick check

    private let register = "tidal.example/register"

    func testThePassFromTheCheckTakesTheTokensPlace() async throws {
        await serve()
        await stash.set(register, .init(body: "<html>"), .init(body: #"{"pass":"abc-1.De_2","install":"x"}"#))
        await stash.set("tidal.example/v1/abc-1.De_2/manifest.json", tidalManifest)
        await stash.set("stream", flac)
        let tidal = tidal()
        let page = await tidal.checkPage()
        XCTAssertEqual(page?.absoluteString, "https://tidal.example/register")
        // Nothing changes until it is passed.
        _ = try await tidal.sound(of: "td:5", DownloadChoice())
        var last = await stash.last("stream")
        XCTAssertEqual(last?.url?.path, "/v1/tok/stream/td:5")

        try await tidal.register(solved: "0.solved")
        let sent = await stash.last(register), body = try XCTUnwrap(sent?.httpBody.flatMap { JSON($0) })
        XCTAssertEqual(sent?.httpMethod, "POST")
        XCTAssertEqual(body, JSON(Data(#"{"app":"ios","proof":{"kind":"turnstile","token":"0.solved"}}"#.utf8)))
        _ = try await tidal.sound(of: "td:5", DownloadChoice())
        last = await stash.last("stream")
        XCTAssertEqual(last?.url?.path, "/v1/abc-1.De_2/stream/td:5")
        XCTAssertNotNil(last?.value(forHTTPHeaderField: "X-Stash-Auth"), "signed as before")
        let again = await tidal.checkPage()
        XCTAssertNil(again, "asked only once")

        // The next run has it too.
        let next = self.tidal()
        _ = try await next.sound(of: "td:6", DownloadChoice())
        last = await stash.last("stream")
        XCTAssertEqual(last?.url?.path, "/v1/abc-1.De_2/stream/td:6")
    }

    func testAPassThatIsRefusedIsLetGoAndTheCheckOfferedAgain() async throws {
        await serve()
        keptPass.keep(try JSONEncoder().encode(StashPass(origin: "https://tidal.example", pass: "a.b")))
        await stash.set("tidal.example/v1/a.b/manifest.json", tidalManifest)
        await stash.set("stream", .init(status: 401, body: #"{"error":{"code":"unauthorized"}}"#), flac)
        await stash.set(register, .init(body: "<html>"))
        let one = tidal()
        let none = await one.checkPage()
        XCTAssertNil(none, "it has a pass")
        _ = try await one.sound(of: "td:5", DownloadChoice())
        let last = await stash.last("stream")
        XCTAssertEqual(last?.url?.path, "/v1/tok/stream/td:5")
        XCTAssertNil(keptPass.data)
        let page = await one.checkPage()
        XCTAssertNotNil(page)

        // The source may say so to its manifest already.
        keptPass.keep(try JSONEncoder().encode(StashPass(origin: "https://tidal.example", pass: "a.b")))
        await stash.set("tidal.example/v1/a.b/manifest.json", .init(status: 401, body: "{}"))
        _ = try await tidal().sound(of: "td:5", DownloadChoice())
        XCTAssertNil(keptPass.data)
        // A pass goes to the source that gave it alone.
        let elsewhere = try JSONEncoder().encode(StashPass(origin: "https://other.example", pass: "a.b"))
        keptPass.keep(elsewhere)
        _ = try await tidal().sound(of: "td:5", DownloadChoice())
        let asked = await stash.last("stream")
        XCTAssertEqual(asked?.url?.path, "/v1/tok/stream/td:5")
    }

    func testNoCheckIsOfferedUntilTheSourceGivesOne() async throws {
        await serve()
        await stash.set(register, .init(status: 503, body: ""), .init(body: "<html>"))
        let tidal = tidal()
        for _ in 0..<2 {
            let page = await tidal.checkPage()
            XCTAssertNil(page)
        }
        let asked = await stash.count(register)
        XCTAssertEqual(asked, 1)
        await assertThrows(StashPass.Problem.notAvailable) { try await tidal.register(solved: "x") }
        clock.pass(1800)
        let page = await tidal.checkPage()
        XCTAssertNotNil(page)
    }

    func testWhyTheCheckGaveNoPass() async throws {
        await serve()
        await stash.set(register, .init(body: "<html>"))
        let tidal = tidal()
        _ = await tidal.checkPage()
        let refusals: [(FakeStash.Answer, StashPass.Problem)] = [
            (.init(status: 403, body: #"{"error":{"code":"proof_refused","reason":"turnstile"}}"#), .refused), (.init(status: 403, body: "<html>"), .unreachable),
            (.init(status: 404, body: ""), .cantAdd), (.init(status: 429, body: "{}"), .tooManyToday), (.init(status: 503, body: ""), .cantAdd),
            (.init(status: 503, body: "", headers: ["Retry-After": "30"]), .busy), (.init(status: 500, body: ""), .unreachable), (.init(body: #"{"pass":"a/b.c"}"#), .unreadable),
        ]
        for (answer, why) in refusals {
            await stash.set(register, answer)
            await assertThrows(why) { try await tidal.register(solved: "x") }
        }
        await stash.remove(register)
        await assertThrows(StashPass.Problem.unreachable) { try await tidal.register(solved: "x") }
        XCTAssertNil(keptPass.data)
    }

    func testOnlyTheChecksOwnPageHandsItBack() throws {
        let page = try XCTUnwrap(URL(string: "https://tidal.example/register"))
        func solved(_ url: String) -> String? { URL(string: url).flatMap { StashPass.solved(in: $0, from: page) } }
        XCTAssertEqual(solved("https://tidal.example/register/done#turnstile=0.AbC_d-e.f"), "0.AbC_d-e.f")
        XCTAssertEqual(solved("https://TIDAL.example:443/register/done#turnstile=a%2Bb%3D"), "a+b=")
        for url in ["https://evil.example/register/done#turnstile=abc", "http://tidal.example/register/done#turnstile=abc", "https://tidal.example:8443/register/done#turnstile=abc",
                    "https://tidal.example/register#turnstile=abc", "https://tidal.example/register/done", "https://tidal.example/register/done#turnstile=",
                    "https://tidal.example/register/done#x=abc", "https://tidal.example/register/done#turnstile=a%20b", "https://tidal.example/register/done#turnstile=" + String(repeating: "a", count: 2049)] {
            XCTAssertNil(solved(url), url)
        }
        for pass in ["a.b", "A-z_0.9"] { XCTAssertTrue(StashPass.isPass(pass)) }
        for pass in ["", "a", "a.", ".b", "a.b.c", "a/b.c", "é.b", String(repeating: "a", count: 399) + ".b"] { XCTAssertFalse(StashPass.isPass(pass), pass) }
    }

    /// Before the first unlock after a restart of the phone its own id can't be read. It is counted under that one as soon as it can be.
    func testAnInstallIdThatIsReadLaterIsUsedFromThenOn() async throws {
        await serve()
        await stash.set("quota", .init(body: #"{"used":5,"limit":300,"resetsAt":1700050000}"#))
        let read = Kept()
        let tidal = tidal(install: { read.data.map { String(decoding: $0, as: UTF8.self) } ?? "a-spare-one" })
        for id in ["a-spare-one", install] {
            if id == install { read.keep(Data(id.utf8)) }
            try await tidal.askAllowance()
            let asked = await stash.last("quota")
            XCTAssertEqual(asked?.value(forHTTPHeaderField: "X-Stash-Install"), id)
        }
    }

    func testASongsSoundIsAskedForSignedAndCounted() async throws {
        await serve()
        await stash.set("stream", flac)
        let tidal = tidal()
        let sound = try await tidal.sound(of: "td:5", DownloadChoice())
        XCTAssertEqual(sound, TidalSound(url: URL(string: "https://tidal.example/v1/tok/dash/5.mpd?exp=1700000900")!, inPieces: true, codec: "flac", bitDepth: 24, sampleRate: 96_000))
        XCTAssertTrue(sound.isLossless)
        XCTAssertNil(sound.loudness, "it says nothing of that here")
        let told = flac.body.replacingOccurrences(of: #""bitDepth":24"#, with: #""bitDepth":24,"replayGain":-7.25,"peakAmplitude":1.0"#)
        await stash.set("stream", FakeStash.Answer(body: told))
        let measured = try await tidal.sound(of: "td:5", DownloadChoice())
        XCTAssertEqual(measured.loudness, Loudness(lufs: -10.75, peak: 0))
        let lastStream = await stash.last("stream")
        let asked = try XCTUnwrap(lastStream)
        XCTAssertEqual(asked.url?.path, "/v1/tok/stream/td:5")
        XCTAssertEqual(query(asked), ["tier": "hires", "minTier": "high", "manifest": "none,dash"])
        XCTAssertEqual(asked.value(forHTTPHeaderField: "User-Agent"), "Stash/0.1.0 (iPhone)")
        XCTAssertEqual(asked.value(forHTTPHeaderField: "X-Stash-Install"), install)
        XCTAssertEqual(asked.value(forHTTPHeaderField: "X-Stash-Ts"), "1700000000")
        // Worked out apart from this code, as Stash's servers work it out.
        XCTAssertEqual(asked.value(forHTTPHeaderField: "X-Stash-Auth"), "35d04f1a695193bb937df3100c54a8e16811db71c55e428acee580b0d78b11a1")
        let allowance = await tidal.allowance
        XCTAssertEqual(allowance, Allowance(used: 5, limit: 300, resetsAt: Date(timeIntervalSince1970: 1_700_050_000)))
        // The config was kept as it came, for the next run.
        XCTAssertEqual(kept.data, Data(config().utf8))

        // What the listener chose is what is asked for.
        _ = try await tidal.sound(of: "td:5", DownloadChoice(hiRes: false, aacWhenNoFlac: false))
        let cd = await stash.last("stream")
        XCTAssertEqual(query(cd), ["tier": "lossless", "minTier": "lossless", "manifest": "none,dash"])
        await stash.set("stream", .init(body: #"{"url":"https://cdn.example/a.m4a","manifest":"none","tier":"high","codec":"aac","container":"mp4"}"#))
        let aac = try await tidal.sound(of: "td:5", DownloadChoice(quality: .aac))
        let lossy = await stash.last("stream")
        XCTAssertEqual(query(lossy), ["tier": "high", "minTier": "high", "manifest": "none"])
        XCTAssertEqual([aac.inPieces, aac.isLossless], [false, false])
        await assertThrows(TidalProblem.off) { _ = try await tidal.sound(of: "td:5", DownloadChoice(quality: .youtube)) }
        // The config and the manifests were read once for all of it.
        let (configs, manifests) = (await stash.count("config.json"), await stash.count("tidal.example/v1/tok/manifest.json"))
        XCTAssertEqual([configs, manifests], [1, 1])
    }

    func testAClockThatIsOffIsSetByTheServersAndSignedOnceMore() async throws {
        await serve()
        await stash.set("stream", .init(status: 401, body: #"{"error":"unauthorized"}"#, headers: ["X-Stash-Server-Time": "1700000100"]), flac)
        let tidal = tidal()
        _ = try await tidal.sound(of: "td:5", DownloadChoice())
        let lastStream = await stash.last("stream")
        let again = try XCTUnwrap(lastStream)
        XCTAssertEqual(again.value(forHTTPHeaderField: "X-Stash-Ts"), "1700000100")
        XCTAssertEqual(again.value(forHTTPHeaderField: "X-Stash-Auth"), "62a2739d0acdb880568b7adf775e830f9fc5d3755d6359ed7d4ae887bbdb5f6e")
        let streams = await stash.count("stream")
        XCTAssertEqual(streams, 2)
        // A server that keeps refusing isn't asked for ever.
        await stash.set("stream", .init(status: 401, body: #"{"error":"unauthorized"}"#, headers: ["X-Stash-Server-Time": "1700000100"]))
        await assertThrows(ServiceProblem.refused(401)) { _ = try await tidal.sound(of: "td:5", DownloadChoice()) }
    }

    func testARefusedTokenMeansANewerConfigAskedForAtMostEveryTenMinutes() async throws {
        await serve()
        let refusal = FakeStash.Answer(status: 401, body: #"{"error":{"code":"unauthorized","message":"Missing or wrong token"}}"#)
        await stash.set("stream", refusal, flac)
        let tidal = tidal()
        // The token has changed since the config was read.
        await stash.set("search", .init(body: #"{"tracks":[]}"#))
        _ = try await tidal.find(RemoteTrack(id: "", title: "Song", artists: ["Ann"]))
        await stash.set("config.json", .init(body: config(200, token: "tok2")))
        await stash.set("tidal.example/v1/tok2/manifest.json", tidalManifest)
        _ = try await tidal.sound(of: "td:5", DownloadChoice())
        let last = await stash.last("stream")
        XCTAssertEqual(last?.url?.path, "/v1/tok2/stream/td:5")
        XCTAssertEqual(kept.data, Data(config(200, token: "tok2").utf8))
        // Refused again straight away: not asked for the config again so soon.
        await stash.set("stream", refusal)
        let before = await stash.count("config.json")
        await assertThrows(ServiceProblem.refused(401)) { _ = try await tidal.sound(of: "td:5", DownloadChoice()) }
        let after = await stash.count("config.json")
        XCTAssertEqual(before, after)
    }

    func testWhatTheSourceRefusesIsToldApart() async throws {
        await serve()
        let tidal = tidal()
        func refuse(_ status: Int, _ code: String, more: String = "", headers: [String: String] = [:]) async {
            await stash.set("stream", .init(status: status, body: #"{"error":{"code":"\#(code)","message":"x"\#(more)}}"#, headers: headers))
        }
        for code in ["quality_unavailable", "not_found", "region_unavailable"] {
            await refuse(code == "region_unavailable" ? 451 : 404, code)
            await assertThrows(TidalProblem.miss) { _ = try await tidal.sound(of: "td:5", DownloadChoice()) }
        }
        await refuse(429, "rate_limited", more: #","retryAfter":42"#)
        await assertThrows(TidalProblem.busy(seconds: 42)) { _ = try await tidal.sound(of: "td:5", DownloadChoice()) }
        await refuse(503, "unavailable", headers: ["Retry-After": "30"])
        await assertThrows(TidalProblem.busy(seconds: 30)) { _ = try await tidal.sound(of: "td:5", DownloadChoice()) }
        // However long it says, Stash asks again.
        await refuse(503, "unavailable", headers: ["Retry-After": "7200"])
        await assertThrows(TidalProblem.busy(seconds: 900)) { _ = try await tidal.sound(of: "td:5", DownloadChoice()) }
        await refuse(429, "rate_limited", more: #","retryAfter":7200"#)
        await assertThrows(TidalProblem.busy(seconds: 3600)) { _ = try await tidal.sound(of: "td:5", DownloadChoice()) }
        await refuse(502, "unavailable", more: #","retryAfter":15"#)
        await assertThrows(TidalProblem.refused) { _ = try await tidal.sound(of: "td:5", DownloadChoice()) }
        await refuse(400, "bad_request")
        await assertThrows(ServiceProblem.refused(400)) { _ = try await tidal.sound(of: "td:5", DownloadChoice()) }
        await stash.set("stream", .init(body: #"{"url":"ftp://x/y","codec":"flac"}"#))
        await assertThrows(ServiceProblem.unreadable) { _ = try await tidal.sound(of: "td:5", DownloadChoice()) }
    }

    func testASpentAllowanceIsNotAskedAgainUntilItsDayEnds() async throws {
        await serve()
        let tidal = tidal(), until = Date(timeIntervalSince1970: 1_700_006_400)
        await stash.set("stream", .init(status: 429, body: #"{"error":{"code":"quota_exceeded","message":"x","retryAfter":6400,"quota":{"used":300,"limit":300,"resetsAt":1700006400}}}"#))
        await assertThrows(TidalProblem.spent(until: until)) { _ = try await tidal.sound(of: "td:5", DownloadChoice()) }
        await assertThrows(TidalProblem.spent(until: until)) { _ = try await tidal.sound(of: "td:6", DownloadChoice()) }
        let asked = await stash.count("stream")
        XCTAssertEqual(asked, 1)
        // The next day: nothing used, and asked again.
        clock.pass(6401)
        let allowance = await tidal.allowance
        XCTAssertEqual(allowance, Allowance(used: 0, limit: 300, resetsAt: Date(timeIntervalSince1970: 1_700_092_800)))
        await stash.set("stream", flac)
        _ = try await tidal.sound(of: "td:6", DownloadChoice())
        // Asking only how much is used is signed as that.
        await stash.set("quota", .init(body: #"{"used":7,"limit":null,"resetsAt":1700092800,"label":"Tidal plays"}"#))
        let told = try await tidal.askAllowance()
        XCTAssertEqual(told, Allowance(used: 7, limit: nil, resetsAt: Date(timeIntervalSince1970: 1_700_092_800)))
        XCTAssertEqual(told?.isSpent(at: clock.now), false)
        let quota = await stash.last("quota")
        XCTAssertEqual(quota?.url?.path, "/v1/tok/quota")
        XCTAssertEqual(quota?.value(forHTTPHeaderField: "X-Stash-Ts"), "1700006401")
    }

    /// On a phone whose clock is ahead, the day is over before the server's is.
    func testAnAllowanceWhoseDayIsOverByThePhonesClockIsAskedAboutOnceAMinute() async throws {
        await serve()
        let tidal = tidal(), inAMinute = Date(timeIntervalSince1970: 1_700_000_060)
        await stash.set("stream", .init(status: 429, body: #"{"error":{"code":"quota_exceeded","message":"x","retryAfter":600,"quota":{"used":300,"limit":300,"resetsAt":1699999700}}}"#))
        for _ in 0..<3 { await assertThrows(TidalProblem.spent(until: inAMinute)) { _ = try await tidal.sound(of: "td:5", DownloadChoice()) } }
        var asked = await stash.count("stream")
        XCTAssertEqual(asked, 1)
        clock.pass(60)
        await stash.set("stream", flac)
        _ = try await tidal.sound(of: "td:5", DownloadChoice())
        asked = await stash.count("stream")
        XCTAssertEqual(asked, 2)
    }

    func testTheSongIsFoundAsTheSamePerformanceLosslessFirst() async throws {
        await serve()
        let tidal = tidal()
        let rows = """
            {"tracks":[{"id":"td:1","title":"Song","artist":"Ann","album":"Record","durationMs":200000,"explicit":false,"maxTier":"high"},
             {"id":"td:2","title":"Song","artist":"Ann","durationMs":200500,"maxTier":"lossless","artwork":[{"url":"https://img.example/2.jpg","width":1280,"height":1280}]},
             {"id":"td:3","title":"Song (Live)","artist":"Ann","durationMs":200000,"maxTier":"hires"},{"id":"td:4","title":"Song","artist":"Someone Else","maxTier":"hires"},{"title":"No id"}]}
            """
        await stash.set("search", .init(body: rows))
        let wanted = RemoteTrack(id: "s", title: "Song", artists: ["Ann"], durationMs: 200_000)
        let found = try await tidal.find(wanted)
        XCTAssertEqual(found?.id, "td:2")
        XCTAssertEqual(found?.song.artURL, "https://img.example/2.jpg")
        XCTAssertEqual(found?.isLossless, true)
        let asked = await stash.last("search")
        XCTAssertEqual(query(asked), ["q": "Ann Song", "limit": "200"])
        XCTAssertEqual(asked?.url?.path, "/v1/tok/search")
        // A search isn't counted, so it isn't signed.
        XCTAssertNil(asked?.value(forHTTPHeaderField: "X-Stash-Auth"))
        // Only in AAC: that one, as the listener may take it.
        await stash.set("search", .init(body: #"{"tracks":[{"id":"td:1","title":"Song","artist":"Ann","durationMs":200000,"maxTier":"high"}]}"#))
        let lossy = try await tidal.find(wanted)
        XCTAssertEqual([lossy?.id, lossy?.best], ["td:1", "high"])

        // Tidal often leaves a release's label out of the title: asked once more without it.
        await stash.set("search", .init(body: #"{"tracks":[]}"#), .init(body: rows))
        let before = await stash.count("search")
        let plain = try await tidal.find(RemoteTrack(id: "s", title: "Song (2011 Remaster)", artists: ["Ann"], durationMs: 200_000))
        XCTAssertEqual(plain?.id, "td:2")
        let (after, last) = (await stash.count("search"), await stash.last("search"))
        XCTAssertEqual(after - before, 2)
        XCTAssertEqual(query(last)["q"], "Ann song")
        await stash.set("search", .init(body: #"{"tracks":[]}"#))
        let none = try await tidal.find(wanted)
        XCTAssertNil(none)
    }

    func testWithoutItsConfigStashsTidalIsOffAndAKeptOneStillWorks() async throws {
        // A config that switches it off.
        await serve(config(key: nil))
        await assertThrows(TidalProblem.off) { _ = try await self.tidal().sound(of: "td:5", DownloadChoice()) }
        // Stash's servers can't be reached, but the config was read on an earlier run.
        await stash.remove("config.json")
        kept.keep(Data(config().utf8))
        await stash.set("stream", flac)
        let tidal = tidal(), before = await stash.count("config.json")
        _ = try await tidal.sound(of: "td:5", DownloadChoice())
        _ = try await tidal.sound(of: "td:5", DownloadChoice())
        let tries = await stash.count("config.json")
        XCTAssertEqual(tries - before, 1, "not asked again with every song")
        // Nothing kept and nothing reached: the failure is the network's, which passes.
        kept.keep(nil)
        await assertThrows(URLError(.cannotConnectToHost)) { _ = try await self.tidal().sound(of: "td:5", DownloadChoice()) }
        // The source itself not reached is not "off" either.
        await serve()
        await stash.remove("tidal.example/v1/tok/manifest.json")
        await assertThrows(URLError(.cannotConnectToHost)) { _ = try await self.tidal().sound(of: "td:5", DownloadChoice()) }
        // Nor is one in trouble, or a config that Stash's servers can't give just now.
        await stash.set("tidal.example/v1/tok/manifest.json", .init(status: 520, body: ""))
        await assertThrows(ServiceProblem.refused(520)) { _ = try await self.tidal().sound(of: "td:5", DownloadChoice()) }
        kept.keep(nil)
        await stash.set("config.json", .init(status: 500, body: ""))
        await assertThrows(ServiceProblem.refused(500)) { _ = try await self.tidal().sound(of: "td:5", DownloadChoice()) }
        await serve()
        await stash.set("tidal.example/v1/tok/manifest.json", .init(body: #"{"id":"tidal","resources":["search"]}"#))
        await assertThrows(TidalProblem.off) { _ = try await self.tidal().sound(of: "td:5", DownloadChoice()) }
    }
}
