import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import StashKit

final class ReportTests: XCTestCase {
    private var folder = URL(fileURLWithPath: NSTemporaryDirectory())

    override func setUp() { folder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("journal-\(UUID().uuidString)") }
    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    func testTheLogGoesOnAfterARestartAndSaysWhen() {
        let at = Date(timeIntervalSince1970: 1_798_000_000.25)
        let journal = Journal(now: { at })
        journal.note("app", "before there is a file")
        journal.open(in: folder)
        journal.note("sync", "started\nwith a second line")
        let again = Journal(now: { at })
        again.open(in: folder)
        again.note("app", "opened")
        XCTAssertEqual(again.text(), "12-23 04:26:40.250 sync: started with a second line\n12-23 04:26:40.250 app: opened\n")
    }

    func testTheLogStaysSmallAndKeepsTheNewest() {
        let journal = Journal(limit: 2_000)
        journal.open(in: folder)
        for n in 1...500 { journal.note("downloads", "line \(n)") }
        let text = journal.text()
        XCTAssertLessThan(text.utf8.count, 4_300)
        XCTAssertGreaterThan(text.utf8.count, 1_900)
        let lines = text.split(separator: "\n")
        XCTAssertTrue(lines.last!.hasSuffix("downloads: line 500"))
        // Without a gap from the oldest that is kept.
        XCTAssertTrue(lines.first!.hasSuffix("line \(501 - lines.count)"))
    }

    func testAnAnswerIsNotedWithoutWhatWasAskedOrSaid() async throws {
        let journal = Journal()
        journal.open(in: folder)
        var request = URLRequest(url: URL(string: "https://api-partner.spotify.com/pathfinder/v1/query?operationName=libraryV3&variables=%7B%22secret%22%3A1%7D")!)
        request.setValue("Bearer abc.def", forHTTPHeaderField: "Authorization")
        let send = journal.noting("Spotify") { r in (Data("private words".utf8), HTTPURLResponse(url: r.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!) }
        _ = try await send(request)
        let line = journal.text()
        XCTAssertTrue(line.contains("Spotify: GET api-partner.spotify.com/pathfinder/v1/query (libraryV3) 200, 13 bytes, "), line)
        for secret in ["abc.def", "private", "secret"] { XCTAssertFalse(line.contains(secret), line) }
    }

    func testAnAnswerThatDidNotComeIsNotedAndThrownOn() async {
        let journal = Journal()
        journal.open(in: folder)
        let send = journal.noting("YouTube") { _ in throw URLError(.timedOut) }
        do {
            _ = try await send(URLRequest(url: URL(string: "https://music.youtube.com/youtubei/v1/browse?key=k")!))
            XCTFail("It should have thrown")
        } catch { XCTAssertEqual((error as? URLError)?.code, .timedOut) }
        XCTAssertTrue(journal.text().contains("YouTube: GET music.youtube.com/youtubei/v1/browse failed after "), journal.text())
        XCTAssertTrue(journal.text().hasSuffix("URLError -1001\n"), journal.text())
    }

    func testAnAddressThatOpensSomethingIsNotWritten() async throws {
        let journal = Journal()
        journal.open(in: folder)
        let send = journal.noting("Tidal", unnamed: true) { r in (Data("{}".utf8), HTTPURLResponse(url: r.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!) }
        for address in ["https://tidal.example.com/v1/k3y-that-opens-it_0/search?q=glass", "https://files.example.com/s1gned/part/manifest.mpd?token=t"] {
            _ = try await send(URLRequest(url: URL(string: address)!))
        }
        let text = journal.text()
        XCTAssertTrue(text.contains("Tidal: GET search 200, 2 bytes, "), text)
        XCTAssertTrue(text.contains("Tidal: GET manifest.mpd 200, "), text)
        for secret in ["example.com", "k3y", "glass", "s1gned", "token"] { XCTAssertFalse(text.contains(secret), text) }
    }

    func testWhichSongsWordsWereLookedForIsNotWritten() async throws {
        let journal = Journal()
        journal.open(in: folder)
        let send = journal.noting("lyrics", showsPath: false) { r in (Data("{}".utf8), HTTPURLResponse(url: r.url!, statusCode: 404, httpVersion: nil, headerFields: nil)!) }
        _ = try await send(URLRequest(url: URL(string: "https://lyrics.example.com/USAAA0000002.ttml?track=Words")!))
        XCTAssertTrue(journal.text().contains("GET lyrics.example.com 404"), journal.text())
        XCTAssertFalse(journal.text().contains("USAAA"))
        XCTAssertFalse(journal.text().contains("Words"))
    }

    func testAnErrorOfTheSystemsDoesNotBringTheAddress() {
        let system = NSError(domain: "NSPOSIXErrorDomain", code: 54, userInfo: ["NSErrorFailingURLStringKey": "https://tidal.example.com/v1/k3y/search"])
        XCTAssertEqual(Journal.words(system), "NSPOSIXErrorDomain 54")
        XCTAssertEqual(Journal.words(URLError(.timedOut, userInfo: ["NSErrorFailingURLStringKey": "https://tidal.example.com/v1/k3y"])), "URLError -1001")
        XCTAssertEqual(Journal.words(ServiceProblem.refused(429)), "refused(429)")
    }

    func testACrashReadsCallByCall() throws {
        let stacks = Data(#"""
        {"callStackPerThread":true,"callStacks":[
          {"threadAttributed":false,"callStackRootFrames":[{"binaryName":"libsystem_kernel.dylib","binaryUUID":"00000000-0000-0000-0000-000000000001","offsetIntoBinaryTextSegment":4,"address":1}]},
          {"threadAttributed":true,"callStackRootFrames":[{"binaryName":"libswiftCore.dylib","binaryUUID":"00000000-0000-0000-0000-000000000002","offsetIntoBinaryTextSegment":1200,"address":7,
            "subFrames":[{"binaryName":"Stash","binaryUUID":"70B89F27-1634-3580-A695-57CDB41D7743","offsetIntoBinaryTextSegment":183288,"address":74565,
              "subFrames":[{"binaryName":"Stash","binaryUUID":"70B89F27-1634-3580-A695-57CDB41D7743","offsetIntoBinaryTextSegment":99,"address":74000}]}]}]}]}
        """#.utf8)
        XCTAssertEqual(Crash.calls(stacks), """
        libswiftCore.dylib +1200
        Stash +183288
        Stash +99
        Builds:
        libswiftCore.dylib 00000000-0000-0000-0000-000000000002
        Stash 70B89F27-1634-3580-A695-57CDB41D7743
        """)
        XCTAssertEqual(Crash.calls(stacks, limit: 1)?.hasPrefix("libswiftCore.dylib +1200\nBuilds:"), true)
        XCTAssertNil(Crash.calls(Data("{}".utf8)))
        XCTAssertNil(Crash.calls(Data(#"{"callStacks":[]}"#.utf8)))
    }

    func testNothingThatOpensAnAccountGetsThrough() {
        let cases = [
            ("Cookie: sp_dc=AQB-x_1; other=2", "sp_dc=[REDACTED]"),
            ("SAPISID=abc/def; __Secure-3PSID=g.a000", "SAPISID=[REDACTED]; __Secure-3PSID=[REDACTED]"),
            ("cookie: anything at all", "cookie: [REDACTED]"),
            ("Authorization: Bearer BQC.a-b_c", "Authorization: Bearer [REDACTED]"),
            ("authorization: SAPISIDHASH 170_abc", "Authorization: [REDACTED]"),
            (#"{"accessToken":"BQDx.y","clientId":"1"}"#, #"{"accessToken=[REDACTED],"clientId":"1"}"#),
            ("write to a.b+c@example.co.uk now", "write to [REDACTED_EMAIL] now"),
            ("https://tidal.example.com/v1/aB3dEfGh1jKlMn0pQr/search", "https://tidal.example.com/v1/[REDACTED]/search"),
            ("https://tidal.example.com/v1/aB3dEfGh1jKlMn0pQr.sT-4_v/search", "https://tidal.example.com/v1/[REDACTED]/search"),
            ("GET music.youtube.com/youtubei/v1/browse 200", "GET music.youtube.com/youtubei/v1/browse 200"),
            ("NSErrorFailingURLKey=https://lgf.audio.example.com/x/0.mp4?token=1~2&sig=3, code", "NSErrorFailingURLKey=https://lgf.audio.example.com/x/0.mp4?[REDACTED] code"),
        ]
        for (given, wanted) in cases {
            let got = Report.clean(given)
            XCTAssertTrue(got.contains(wanted), "\(given) → \(got)")
        }
        let harmless = "Stash 0.1.0 (1) · iOS 26.1 · iPhone17,3\n- Ines Okoro - Glass Hours [Not found on YouTube Music]\nTidal today: 212 / 300"
        XCTAssertEqual(Report.clean(harmless), harmless)
    }

    func testTheReportReadsPartByPart() {
        let text = Report.text([.init("Stash", "0.1.0"), .init("Crashes", ""), .init("Log", Report.tail("a\nb\nc\n", 2))])
        XCTAssertEqual(text, "== Stash ==\n0.1.0\n\n== Crashes ==\nnone\n\n== Log ==\nb\nc")
    }
}
