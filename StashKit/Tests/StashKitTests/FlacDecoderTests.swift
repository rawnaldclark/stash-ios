import XCTest
@testable import StashKit

final class FlacDecoderTests: XCTestCase {
    /// A file's facts, its decoder and where its sound begins.
    private func open(_ file: [UInt8]) throws -> (FlacDecoder, Int) {
        let (blocks, sound) = try XCTUnwrap(Flac.blocks(file))
        return (FlacDecoder(facts: try XCTUnwrap(FlacFacts(blocks[0].body))), sound)
    }

    /// Unpacks a whole file, and packs its samples together as they were before: their MD5 is in the file.
    private func check(_ file: [UInt8], _ name: String) throws {
        let (decoder, sound) = try open(file), facts = decoder.facts
        var at = sound, count = 0, plain: [UInt8] = []
        while at < file.count {
            let (frame, end) = try decoder.frame(file, at: at)
            XCTAssertEqual(frame.first, count, name)
            for n in 0..<frame.count {
                for channel in frame.channels { for byte in 0..<(facts.bitDepth + 7) / 8 { plain.append(UInt8(truncatingIfNeeded: channel[n] >> Int32(byte * 8))) } }
            }
            count += frame.count
            at = end
        }
        XCTAssertEqual(count, facts.samples, name)
        XCTAssertEqual(MD5.hash(plain), facts.md5, name)
    }

    func testEveryKindOfFrameComesOutAsItWas() throws {
        let folder = try XCTUnwrap(Bundle.module.resourceURL).appendingPathComponent("Fixtures/flac")
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).filter { $0.pathExtension == "flac" }
        XCTAssertEqual(files.count, 8)
        for file in files { try check([UInt8](Data(contentsOf: file)), file.lastPathComponent) }
    }
}
