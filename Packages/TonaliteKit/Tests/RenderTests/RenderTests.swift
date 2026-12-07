// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Mac-only: the Metal kernels against their references. With TONALITE_EVIDENCE_DIR set (dev/mac-evidence), each
// case's raw output is written there, for the signed evidence that other machines check (docs/CI.md).

#if canImport(Metal)
import ColorScience
import Evidence
import Foundation
import Render
import Testing

@Suite("Metal kernels")
struct RenderTests {
    /// Where to write evidence, if this run is producing it.
    static let evidenceDirectory: URL? = ProcessInfo.processInfo.environment["TONALITE_EVIDENCE_DIR"]
        .map { URL(fileURLWithPath: $0, isDirectory: true) }

    /// Runs one evidence case's kernel, checks it here, and records the output for the checker.
    func run(_ evidenceCase: EvidenceCase, _ kernel: ([Float]) throws -> [Float]) throws {
        let output = try kernel(evidenceCase.inputs())
        let result = EvidenceCheck.compare(evidenceCase, output: output)
        #expect(result.passed, "\(result)")
        if let dir = Self.evidenceDirectory {
            try EvidenceFile.write(output, to: EvidenceFile.url(for: evidenceCase, in: dir))
        }
    }

    @Test("The colour matrix kernel matches Matrix3 (Rec. 2020 to Display P3)")
    func colorMatrix() throws {
        let gpu = try GPU()
        if let dir = Self.evidenceDirectory {
            try gpu.name.write(to: dir.appendingPathComponent("gpu.txt"), atomically: true, encoding: .utf8)
        }
        let kernel = try ColorMatrixKernel(gpu: gpu)
        let matrix = RGBColorSpace.rec2020.conversion(to: .displayP3)
        try run(EvidenceCatalog.rec2020ToDisplayP3) { try kernel.apply(matrix, to: $0) }
    }
}
#endif
