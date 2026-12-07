// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The evidence format and checker, on every platform.

import Evidence
import Foundation
import Testing

@Suite("Evidence")
struct EvidenceTests {
    @Test("SplitMix64 gives the published sequence for seed 0")
    func splitMix() {
        var rng = SplitMix64(seed: 0)
        // The reference implementation's first outputs for seed 0.
        #expect(rng.next() == 0xE220_A839_7B1D_CDAF)
        #expect(rng.next() == 0x6E78_9E6A_A1B9_65F4)
        #expect(rng.next() == 0x06C4_5D18_8009_454F)
    }

    @Test("Case names are unique")
    func uniqueNames() {
        #expect(Set(EvidenceCatalog.all.map(\.name)).count == EvidenceCatalog.all.count)
    }

    @Test("Files round-trip, including special values")
    func fileRoundTrip() throws {
        let values: [Float] = [0, -0, 1, -1.5, .pi, .greatestFiniteMagnitude, .leastNonzeroMagnitude, 65504]
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("evidence-\(UUID()).f32")
        defer { try? FileManager.default.removeItem(at: url) }
        try EvidenceFile.write(values, to: url)
        #expect(try Data(contentsOf: url).count == values.count * 4)
        #expect(try EvidenceFile.read(url).map(\.bitPattern) == values.map(\.bitPattern))
    }

    @Test("The reference itself passes, rounded to Float32", arguments: EvidenceCatalog.all.map(\.name))
    func referencePasses(name: String) throws {
        let c = try #require(EvidenceCatalog.named(name))
        let output = c.expected().flatMap { [Float($0.x), Float($0.y), Float($0.z)] }
        let result = EvidenceCheck.compare(c, output: output)
        #expect(result.passed, "\(result)")
    }

    @Test("A wrong output fails", arguments: EvidenceCatalog.all.map(\.name))
    func wrongFails(name: String) throws {
        let c = try #require(EvidenceCatalog.named(name))
        // The input itself, unconverted: what a kernel that did nothing would return.
        #expect(!EvidenceCheck.compare(c, output: c.inputs()).passed)
        // One value corrupted, as a bad bit in memory might: caught by p99 only if enough values are wrong, so a
        // single NaN must fail outright.
        var corrupt = c.expected().flatMap { [Float($0.x), Float($0.y), Float($0.z)] }
        corrupt[5] = .nan
        #expect(!EvidenceCheck.compare(c, output: corrupt).passed)
        // Truncated output fails.
        #expect(!EvidenceCheck.compare(c, output: Array(corrupt.prefix(30))).passed)
    }
}
