// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A film's key equal to the server's (tonality-editor crates/video/src/media.rs `key`), at the sizes where its rule
// changes: empty, small, exactly 4 MiB, a byte past it (a one-byte tail), under 8 MiB (head and tail would overlap;
// the tail starts at 4 MiB), and past 8 MiB. The expected keys are the server's rule written in Python (hashlib), on
// the same bytes. And the whole file's SHA-1, as Immich checks it.

import Foundation
@testable import Server
import Testing

@Suite("A film's key")
struct ClipKeyTests {
    /// Bytes `(i × 31 + 7) mod 256`.
    private func file(_ n: Int) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("clipkey-\(n)-\(UUID().uuidString)")
        let bytes = (0..<n).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) }
        try Data(bytes).write(to: url)
        return url
    }

    @Test("Equal to the server's at the sizes where its rule changes", arguments: [
        (0, "05fe405753166f125559e7c9ac558654f107c7e9", "da39a3ee5e6b4b0d3255bfef95601890afd80709"),
        (100, "06d73ab2f8e47da4bd3111fef3f6d01f9685bc29", "24cc0e3734497f698400621736077d9eb76da6a9"),
        (4 << 20, "df50b8a5e5634e0b14967cd263c64f2dadbc20a8", "d1d179ef58fec02ef645a4e972855f92c9460bcc"),
        ((4 << 20) + 1, "306f7ab183442793b8a81ec92ea895fc05a1c621", "05a0494b03d51a5a0cb3a83d9c441bcfbc305ffa"),
        (6 << 20, "2b8cdfc1480610ead2c177a88ce994df8c197686", "6e04a9d7559b01d863f83fdbd787811b22aa501c"),
        (9 << 20, "4c23e68531fdf21dc35b4397f7ff2378374b8d73", "f765d9980e9abc24520ae30ea06ab442fba85e57"),
    ])
    func matchesTheServer(size: Int, key: String, sha1: String) throws {
        let url = try file(size)
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(try ClipKey.of(file: url) == key)
        #expect(try SHA1Hasher.hex(file: url) == sha1)
        #expect(ClipKey.isKey(key) && !ClipKey.isKey(key.uppercased()) && !ClipKey.isKey("abc"))
    }

    @Test("The plain SHA-1 agrees with FIPS 180-4's examples, wherever it runs")
    func plainSHA1() {
        func hex(_ s: String) -> String {
            var p = PlainSHA1()
            p.update(Data(s.utf8))
            return p.finish().map { String(format: "%02x", $0) }.joined()
        }
        #expect(hex("abc") == "a9993e364706816aba3e25717850c26c9cd0d89d")
        #expect(hex("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq") == "84983e441c3bd26ebaae4aa1f95129e5e54670f1")
        #expect(hex("") == "da39a3ee5e6b4b0d3255bfef95601890afd80709")
        // Fed in pieces that cross blocks.
        var p = PlainSHA1()
        for _ in 0..<1000 { p.update(Data(repeating: 0x61, count: 1000)) }
        #expect(p.finish().map { String(format: "%02x", $0) }.joined() == "34aa973cd4c4daa4f61eeb2bdbad27316534016f")
    }
}
