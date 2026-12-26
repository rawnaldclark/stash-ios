import Foundation

/// The sum that Last.fm wants its questions signed with, and that a FLAC file carries of its own sound (the phone's CryptoKit isn't on Linux, where this is tested).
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

    static func hex(_ data: Data) -> String { hash([UInt8](data)).map { String(format: "%02x", $0) }.joined() }
}
