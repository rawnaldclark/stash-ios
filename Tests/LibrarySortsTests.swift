import AVFoundation
import StashKit
import XCTest
@testable import Stash

/// What the Library's sorts and filters read of the files themselves.
@MainActor
final class LibrarySortsTests: XCTestCase {
    private var folder: URL!

    override func setUp() async throws { folder = .temporaryDirectory.appending(path: UUID().uuidString) }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    func testSizesAndSampleRatesOfTheFiles() async throws {
        let library = Library(folder: folder)
        await library.add(try ["tagged.flac", "tagged.m4a", "tagged.mp3", "Someone - Untagged.wav"].map { try XCTUnwrap(Bundle(for: Self.self).url(forResource: $0, withExtension: nil), $0) })
        XCTAssertEqual(library.tracks.count, 4)
        let files = library.musicFiles, sizes = await files.sizes()
        XCTAssertEqual(sizes.count, 4)
        for track in library.tracks { XCTAssertEqual(sizes[track.fileName], try FileManager.default.attributesOfItem(atPath: files.music(track.fileName).path(percentEncoded: false))[.size] as? Int, track.title) }

        let lossless = library.tracks.filter(\.isLossless).map(\.fileName)
        XCTAssertEqual(lossless.count, 3)
        let rates = await files.rates(of: lossless + ["gone.flac"], known: [:])
        XCTAssertEqual(rates.count, 3, "a file that can't be read has none")
        for name in lossless { XCTAssertEqual(rates[name], Int(try AVAudioFile(forReading: files.music(name)).fileFormat.sampleRate), name) }
        // What is known isn't read again.
        let again = await files.rates(of: lossless, known: rates.mapValues { $0 + 1 })
        XCTAssertEqual(again, rates.mapValues { $0 + 1 })

        var facts = SongFacts()
        facts.sizes = sizes
        facts.rates = rates
        XCTAssertEqual(library.tracks.sorted(by: .fileSize, facts).map { sizes[$0.fileName] ?? 0 }, sizes.values.sorted(by: >))
        XCTAssertEqual(library.tracks.only(.flac, facts).count, 3)
        XCTAssertFalse(library.tracks.rates(facts).contains(SongFilter.unknownRate))
    }

    func testEverySortAndFilterIsInABackup() {
        for list in LibraryList.allCases { XCTAssertTrue(Backups.settings.contains(list.key), list.key) }
        XCTAssertTrue(Set(["library.filter", "library.flacRate"]).isSubset(of: Backups.settings))
    }
}
