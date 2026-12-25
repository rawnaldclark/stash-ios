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

/// The sum a FLAC file carries of its own sound.
enum MD5 {
    static func hash(_ message: [UInt8]) -> [UInt8] {
        let turns: [UInt32] = [7, 12, 17, 22, 5, 9, 14, 20, 4, 11, 16, 23, 6, 10, 15, 21]
        let sines = (0..<64).map { UInt32(abs(sin(Double($0 + 1))) * 4_294_967_296) }
        var state: [UInt32] = [0x6745_2301, 0xEFCD_AB89, 0x98BA_DCFE, 0x1032_5476]
        var padded = message + [0x80]
        padded += [UInt8](repeating: 0, count: (120 - padded.count % 64) % 64)
        padded += (0..<8).map { UInt8(truncatingIfNeeded: (message.count * 8) >> ($0 * 8)) }
        padded.withUnsafeBufferPointer { p in
            for block in stride(from: 0, to: p.count, by: 64) {
                var (a, b, c, d) = (state[0], state[1], state[2], state[3])
                for i in 0..<64 {
                    let (f, g): (UInt32, Int) = switch i / 16 {
                    case 0: (b & c | ~b & d, i)
                    case 1: (d & b | ~d & c, (5 * i + 1) % 16)
                    case 2: (b ^ c ^ d, (3 * i + 5) % 16)
                    default: (c ^ (b | ~d), 7 * i % 16)
                    }
                    let at = block + g * 4, word = UInt32(p[at]) | UInt32(p[at + 1]) << 8 | UInt32(p[at + 2]) << 16 | UInt32(p[at + 3]) << 24
                    let sum = a &+ f &+ sines[i] &+ word, turn = turns[i / 16 * 4 + i % 4]
                    (a, d, c, b) = (d, c, b, b &+ (sum << turn | sum >> (32 - turn)))
                }
                state = [state[0] &+ a, state[1] &+ b, state[2] &+ c, state[3] &+ d]
            }
        }
        return state.flatMap { word in (0..<4).map { UInt8(truncatingIfNeeded: word >> ($0 * 8)) } }
    }
}
