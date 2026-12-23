// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Vectors from the reference harness (dev/reference, run by dev/reference-vectors): Tonalité's own Rust on fixed
// inputs, which the phone's Swift is held to by ΔE2000 (docs/TESTING.md, "Against the server's own code"). What the
// cases share: finding a case's files, reading one, and measuring how far two sets of colours are apart. A case's
// own test reads its file's own shape (CameraProfileReferenceTests). Plain Swift: these run on Linux too.

import ColorScience
@testable import Develop
import Foundation
import Testing

enum ReferenceVectors {
    /// What every vectors file carries, beside its case's own.
    struct Header: Decodable {
        let `case`: String
        let name: String
        let server: Server

        struct Server: Decodable {
            let repository: String
            /// The server's commit the vectors were made from.
            let commit: String
        }
    }

    /// The vectors files of `case`, by name: the ones kept in the repository (Fixtures/reference/`case`-*.json), then
    /// any in the directory TONALITE_REFERENCE_DIR names, for vectors that can't be kept here (a maker's profile read
    /// from the owner's own file). `dev/test` passes the variable on.
    static func files(case name: String) -> [URL] {
        var directories: [URL] = []
        if let kept = Bundle.module.resourceURL?.appendingPathComponent("Fixtures/reference", isDirectory: true) {
            directories.append(kept)
        }
        if let extra = ProcessInfo.processInfo.environment["TONALITE_REFERENCE_DIR"], !extra.isEmpty {
            directories.append(URL(fileURLWithPath: (extra as NSString).expandingTildeInPath, isDirectory: true))
        }
        return directories.flatMap { directory in
            ((try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [])
                .filter { $0.pathExtension == "json" && $0.lastPathComponent.hasPrefix(name + "-") }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
        }
    }

    static func read<T: Decodable>(_ type: T.Type, _ url: URL) throws -> T {
        try JSONDecoder().decode(type, from: Data(contentsOf: url))
    }

    /// A colour as the vectors write it: three numbers.
    static func colour(_ c: [Double]) -> RGB { RGB(c[0], c[1], c[2]) }

    /// How far one colour is from another in ΔE2000: both linear RGB in `space`, 1 its white.
    static func deltaE(_ got: RGB, _ want: RGB, in space: RGBColorSpace = .rec2020) -> Double {
        DeltaE.ciede2000(Lab(xyz: space.toXYZ * want), Lab(xyz: space.toXYZ * got))
    }

    /// How far `got` is from `want`, colour by colour, in ΔE2000: both linear RGB in `space`, 1 its white.
    struct Difference: CustomStringConvertible {
        var max = 0.0
        var mean = 0.0
        var p99 = 0.0
        /// The sample farthest apart.
        var worst = 0
        var count = 0

        init(_ got: [RGB], _ want: [RGB], in space: RGBColorSpace = .rec2020) {
            precondition(got.count == want.count)
            let toXYZ = space.toXYZ
            var all: [Double] = []
            all.reserveCapacity(got.count)
            for i in got.indices {
                let d = DeltaE.ciede2000(Lab(xyz: toXYZ * want[i]), Lab(xyz: toXYZ * got[i]))
                if d > max || i == 0 { (max, worst) = (d, i) }
                all.append(d)
            }
            count = all.count
            guard !all.isEmpty else { return }
            mean = all.reduce(0, +) / Double(all.count)
            all.sort()
            p99 = all[Swift.min(all.count - 1, Int((Double(all.count) * 0.99).rounded(.up)) - 1)]
        }

        var description: String {
            String(format: "ΔE2000 max %.6f, mean %.6f, p99 %.6f over %d (worst: sample %d)", max, mean, p99, count, worst)
        }
    }
}
