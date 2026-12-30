import XCTest
@testable import StashKit

/// The equalizer comes to the same numbers as in Stash's other apps: equalizer.json is taken from the values they share.
final class EqualizerTests: XCTestCase {
    private struct Shared: Decodable {
        struct Solve: Decodable { let name: String, targets, gains: [Double] }
        struct Shelf: Decodable { let kind: String, hz, q, db: Double, rates: [String: [Double]] }
        struct Peak: Decodable { let hz, q, db, rate: Double, c: [Double] }
        struct Compare: Decodable { let name: String, bands: [Double], bass, treble, compare_db: Double }
        struct Shown: Decodable { let about: String, bands: [Double], chosen, shown: String? }
        let solve: [Solve], shelves: [Shelf], peaks: [Peak], compare: [Compare], looks, saved: [Equalizer.Look], shown: [Shown]
    }
    private var shared: Shared!

    override func setUpWithError() throws {
        shared = try JSONDecoder().decode(Shared.self, from: Data(contentsOf: XCTUnwrap(Bundle.module.url(forResource: "equalizer", withExtension: "json", subdirectory: "Fixtures"))))
    }

    private func same(_ a: [Double], _ b: [Double], _ what: String, line: UInt = #line) {
        XCTAssertEqual(a.count, b.count, what, line: line)
        for (x, y) in zip(a, b) { XCTAssertEqual(x, y, accuracy: 1e-9 * max(1, abs(y)), what, line: line) }
    }

    func testEachSliderIsWhatIsHeardAtItsCentre() {
        for one in shared.solve {
            let gains = Equalizer.solve(one.targets)
            same(gains, one.gains, one.name)
            guard gains.allSatisfy({ abs($0) < 18 }), one.name.hasPrefix("look-") else { continue }
            let filters = Equalizer.filters(gains, 0, 0)
            for (hz, wanted) in zip(Equalizer.centres, one.targets) { XCTAssertEqual(Equalizer.response(filters, at: hz), wanted, accuracy: 0.1, "\(one.name) at \(hz)") }
        }
        XCTAssertEqual(shared.solve.count, 24)
    }

    func testTheFiltersAreTheSameAtEveryRate() {
        for one in shared.peaks { same(Equalizer.Filter(kind: .peak, hz: one.hz, q: one.q, db: one.db).coefficients(one.rate), one.c, "\(one.hz) Hz at \(one.rate)") }
        for one in shared.shelves {
            let shelf = Equalizer.Filter(kind: one.kind == "low-shelf" ? .lowShelf : .highShelf, hz: one.hz, q: one.q, db: one.db)
            for (rate, wanted) in one.rates { same(shelf.coefficients(Double(rate)!), wanted, "\(one.kind) \(one.db) at \(rate)") }
        }
        // The bands are an octave wide.
        XCTAssertEqual(Equalizer().filters[0].octaves(48_000), 1, accuracy: 0.001)
        XCTAssertEqual(Equalizer().filters[9].octaves(48_000), 0.413, accuracy: 0.001)
    }

    func testTheSongIsComparedAtTheSameLoudness() {
        for one in shared.compare {
            var eq = Equalizer()
            eq.on = true
            for (i, db) in one.bands.enumerated() { eq.setBand(i, db) }
            eq.setBass(one.bass)
            eq.setTreble(one.treble)
            XCTAssertEqual(eq.compareLevel, one.compare_db, accuracy: 1e-9, one.name)
        }
        var off = Equalizer()
        off.pick("bass")
        XCTAssertEqual(off.compareLevel, 0)
        XCTAssertTrue(off.isFlat, "it is off")
    }

    func testTheLooksAreTheOnesOfTheOtherApps() {
        XCTAssertEqual(Equalizer.builtIn, shared.looks)
        for one in shared.shown { XCTAssertEqual(Equalizer.shown(one.bands, chosen: one.chosen, shared.saved), one.shown, one.about) }
    }

    func testWhatTheListenerDoesWithIt() {
        var eq = Equalizer()
        XCTAssertFalse(eq.on)
        eq.on = true
        eq.pick("warm")
        eq.setBass(9)
        XCTAssertEqual([eq.bass, eq.bands[0]], [6, 2])
        eq.setBand(0, 2.4)
        XCTAssertEqual(eq.bands[0], 2.5)
        XCTAssertNil(eq.look)
        XCTAssertFalse(eq.save(as: "  "))
        XCTAssertTrue(eq.save(as: " Late night, and a name that goes on ", id: "a"))
        XCTAssertEqual(eq.savedLook, .init(id: "a", name: "Late night, and a name t", bands: eq.bands))
        eq.pick("flat")
        XCTAssertNil(eq.savedLook)
        XCTAssertEqual(eq.bass, 6, "a look leaves Bass and Treble alone")
        eq.pick("a")
        eq.rename("a", "Mine")
        XCTAssertEqual(eq.savedLook?.name, "Mine")
        eq.delete("a")
        XCTAssertNil(eq.look)
        XCTAssertEqual(eq.bands[0], 2.5, "what is heard stays")
        eq.reset()
        XCTAssertEqual([eq.bass, eq.treble] + eq.bands, [Double](repeating: 0, count: 12))
        XCTAssertEqual(eq.look, "flat")
        XCTAssertTrue(eq.on && eq.isFlat)
        for n in 0..<12 { XCTAssertTrue(eq.save(as: "\(n)")) }
        XCTAssertFalse(eq.canSave || eq.save(as: "one too many"))
        XCTAssertEqual([0, 2, 2.5, -0.5, 2.4, 0.04].map(Equalizer.words), ["0", "+2", "+2.5", "−0.5", "+2.4", "0"])
    }

    /// A broken record can never switch it on, nor play louder than its sliders go.
    func testWhatWasKeptIsReadWithinTheRules() throws {
        func read(_ json: String) throws -> Equalizer { try JSONDecoder().decode(Equalizer.self, from: Data(json.utf8)) }
        XCTAssertEqual(try read("{}"), Equalizer())
        let odd = try read(#"{"on":true,"bands":[99,-99,0.3],"bass":7,"treble":"x","look":"gone","looks":[{"id":"","name":"x","bands":[]},{"id":"a","name":"A","bands":[1]},{"id":"a","name":"B","bands":[]}]}"#)
        XCTAssertEqual(odd.bands, [12, -12, 0.5, 0, 0, 0, 0, 0, 0, 0])
        XCTAssertEqual([odd.bass, odd.treble], [6, 0])
        XCTAssertNil(odd.look)
        XCTAssertEqual(odd.looks, [.init(id: "a", name: "A", bands: [1, 0, 0, 0, 0, 0, 0, 0, 0, 0])])
        var mine = Equalizer()
        mine.on = true
        mine.pick("vocal")
        mine.save(as: "Mine")
        mine.setTreble(-2)
        XCTAssertEqual(try JSONDecoder().decode(Equalizer.self, from: JSONEncoder().encode(mine)), mine)
    }
}
