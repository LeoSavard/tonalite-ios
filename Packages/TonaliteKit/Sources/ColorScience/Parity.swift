// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// How far two renderings of the same develop may differ and still be the same picture, and how the difference is
// measured: the server's `tonality_color::parity` (crates/color/src/parity.rs), held to it by PipelineContractTests
// (`parity`). The phone's harness is this definition: `Lab.swift` and `DeltaE.swift` in double precision on linear
// Rec. 2020 taken to XYZ under D65, nothing clamped, and the 99th percentile at `p99Index` of the sorted
// differences (`PictureDifference` in the ingest tests, `Evidence.swift`).

public enum Parity {
    /// The mean ΔE2000 over a rendered frame, at most: the bound the server's parity harness holds the browser to,
    /// and the phone's develop against the server's renderings (docs/PARITY.md). An evidence case may be tighter.
    public static let meanLimit = 0.5
    /// The 99th percentile of ΔE2000 over a rendered frame, at most.
    public static let p99Limit = 2.0

    /// The L*a*b* both sides measure in: linear Rec. 2020, unclamped, to XYZ, relative to D65 (`Lab(xyz:)`).
    public static let lab = "rec2020-d65-unclamped"
    /// The 99th percentile's index in the sorted differences: `ceil(0.99 n) − 1` (`p99Index(_:)`).
    public static let p99IndexRule = "ceil"

    /// The index of the 99th percentile in `n` sorted values, `ceil(0.99 n) − 1`, held inside 0..<n.
    public static func p99Index(_ n: Int) -> Int {
        min(max(Int((Double(n) * 0.99).rounded(.up)), 1), max(n, 1)) - 1
    }
}
