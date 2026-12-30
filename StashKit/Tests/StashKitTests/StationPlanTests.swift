import XCTest
@testable import StashKit

/// Android's own checks of its StationPlan and ArtistKey.
final class StationPlanTests: XCTestCase {
    private func like(_ names: [String]) -> [StationPlan.Like] { names.enumerated().map { .init(name: $1, match: 1 - Double($0) * 0.02) } }

    // MF DOOM's real order at Last.fm: his own other names come first.
    private lazy var doom = StationPlan.Start(name: "MF DOOM", weight: 2, like: like([
        "Viktor Vaughn", "King Geedorah", "Madvillain", "DANGERDOOM", "Madlib", "JJ DOOM", "Ghostface Killah", "NehruvianDOOM", "Quasimoto", "Czarface", "Jneiro Jarel", "Aesop Rock",
        "MF Grimm", "Edan", "Del the Funky Homosapien", "Cannibal Ox", "Company Flow", "Lootpack", "Blu & Exile", "Roc Marciano",
    ] + (0..<80).map { "Further \($0)" }))
    private let family = ArtistFamily("MF DOOM", with: ["Viktor Vaughn", "King Geedorah", "Madvillain", "DANGERDOOM", "JJ DOOM", "NehruvianDOOM"])

    private func names(_ reach: RadioReach, seed: UInt64 = 1, widened: Int = 0, but out: String? = nil) -> [String] {
        StationPlan.rank([doom], reach: reach, seed: seed, widened: widened, isOut: { $0 == out }, isFamily: family.has).map(\.name)
    }

    func testAFamilyIsTakenOutBeforePlacesAreCounted() {
        let close = names(.close)
        XCTAssertTrue(["Viktor Vaughn", "Madvillain", "JJ DOOM"].allSatisfy { !close.contains($0) })
        XCTAssertTrue(close.contains("Madlib"))
        XCTAssertFalse(close.contains("Roc Marciano"))
        XCTAssertEqual(close.count, 12)
    }

    func testMixedStartsAfterTheClosestFew() {
        XCTAssertFalse(names(.mixed).contains("Madlib"))
        XCTAssertTrue(names(.mixed).contains("Czarface"))
        XCTAssertTrue(names(.mixed).contains("Roc Marciano"))
    }

    func testWhoIsLikeSeveralLeads() {
        let starts = [StationPlan.Start(name: "Slowdive", weight: 1, like: like(["Ride", "Lush", "Chapterhouse", "Pale Saints", "Galaxie 500", "Swervedriver"])),
                      .init(name: "Mazzy Star", weight: 1, like: like(["Hope Sandoval", "Cowboy Junkies", "Galaxie 500", "Low", "Opal", "Beach House"]))]
        for seed in 0..<20 {
            let first = StationPlan.rank(starts, reach: .close, seed: UInt64(seed)) { _ in false }.first
            XCTAssertEqual(first?.name, "Galaxie 500")
            XCTAssertEqual(first?.near, ["Slowdive", "Mazzy Star"])
        }
    }

    func testTheOrderIsAnotherOneEachDay() {
        XCTAssertEqual(names(.mixed, seed: 100), names(.mixed, seed: 100))
        XCTAssertNotEqual(names(.mixed, seed: 100), names(.mixed, seed: 101))
    }

    func testAShortListIsUsedWhole() {
        let few = StationPlan.Start(name: "bsd.u", weight: 1, like: like(["Kudasai", "Jinsang", "potsu", "Idealism", "eevee"]))
        for reach in RadioReach.allCases { XCTAssertEqual(StationPlan.rank([few], reach: reach, seed: 1) { _ in false }.count, 5) }
    }

    func testAnArtistCanBeTakenOutAndTheBandWidened() {
        XCTAssertFalse(names(.close, but: "madlib").contains("Madlib"))
        XCTAssertEqual(names(.close, widened: 15).count, 27)
    }

    func testWhoseTurnItIs() {
        XCTAssertEqual((0..<12).filter(StationPlan.isStartsTurn), [0, 6])
        XCTAssertEqual((12..<42).filter(StationPlan.isStartsTurn).count, 3)
    }

    func testPickGoesByWeight() {
        for n in 0..<50 { XCTAssertEqual(StationPlan.pick([0, 0, 1], Double(n) / 50), 2) }
        XCTAssertNil(StationPlan.pick([0, 0], 0.5))
        XCTAssertEqual(StationPlan.pick([1, 1], 0.6), 1)
    }

    func testTheNamesInACredit() {
        XCTAssertEqual(ArtistFamily.credits("MF DOOM feat. Ghostface Killah").dropFirst(), ["mfdoom", "ghostfacekillah"])
        XCTAssertEqual(ArtistFamily.credits("Bicep, Lauren Duffus & Soarr").dropFirst(), ["bicep", "laurenduffus", "soarr"])
        XCTAssertEqual(ArtistFamily.credits("Kool & The Gang"), ["koolandthegang"])
        XCTAssertTrue(ArtistFamily("Crosses").has("✝✝✝ (Crosses)"))
        XCTAssertFalse(ArtistFamily("Simon").has("Simon & Garfunkel"))
    }
}
