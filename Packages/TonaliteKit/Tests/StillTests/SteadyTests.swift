// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
//
// `Steady`'s functions are the ones they are named for, and the same on every machine: their values are kept, to the
// bit, in `contract/phone/steady.json`, which Tonalité's server holds its own `steady.rs` to. A machine whose
// arithmetic gave another bit anywhere fails here. Run with TONALITE_CONTRACT_WRITE=1 to write the file after a
// change that is meant (it moves what a merge decides: docs/PEER.md, and `Merge.method`).

import Foundation
import Testing
@testable import Still

private let contract = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("contract/phone/steady.json")

/// How many representable numbers apart, for two of one sign.
private func steps(_ a: Double, _ b: Double) -> UInt64 {
    a == b ? 0 : (Int64(bitPattern: a.bitPattern) &- Int64(bitPattern: b.bitPattern)).magnitude
}

@Test func thePiecesOfPiAndOfLnTwoAreTheOnesMeant() {
    // A compiler that read a decimal otherwise would move every result.
    for (v, bits) in [(Steady.pi, 0x400921FB54442D18 as UInt64), (Steady.halfPi, 0x3FF921FB54442D18),
                      (Steady.twoOverPi, 0x3FE45F306DC9C883), (Steady.halfPi1, 0x3FF921FB54400000),
                      (Steady.halfPi2, 0x3DD0B4611A600000), (Steady.halfPi3, 0x3BA3198A2E037073),
                      (Steady.ln2, 0x3FE62E42FEFA39EF), (Steady.ln2a, 0x3FE62E42FEE00000),
                      (Steady.ln2b, 0x3DEA39EF35793C76), (Steady.invLn2, 0x3FF71547652B82FE),
                      (Steady.sqrt2, 0x3FF6A09E667F3BCD)] {
        #expect(v.bitPattern == bits, "\(v)")
    }
    #expect(Steady.pi == Double.pi)
}

@Test func steadyFunctionsAreTheOnesTheyName() {
    // Within a few steps of this machine's library, over more than the merge's range.
    var far = [UInt64](repeating: 0, count: 9)
    for i in -4000...4000 {
        let x = Double(i) * 0.00390625 + 1e-3 / (Double(i) + 0.5)
        far[0] = max(far[0], steps(Steady.atan(x), atan(x)))
        far[1] = max(far[1], steps(Steady.exp(x), exp(x)))
        far[2] = max(far[2], steps(Steady.exp2(x), exp2(x)))
        far[3] = max(far[3], steps(Steady.atan2(x, 0.37 - x * x), atan2(x, 0.37 - x * x)))
        let u = max(-1, min(1, Double(i) / 4000))
        far[4] = max(far[4], steps(Steady.asin(u), asin(u)))
        far[5] = max(far[5], steps(Steady.acos(u), acos(u)))
        let p = Steady.exp(x * 4) + 1e-12
        far[6] = max(far[6], steps(Steady.log(p), log(p)))
        far[7] = max(far[7], steps(Steady.log2(p), log2(p)))
        far[8] = max(far[8], steps(Steady.tan(x * 0.09), tan(x * 0.09)))
        // The sine and cosine cross zero, where a step is as small as the number: there, near enough.
        #expect(abs(Steady.sin(x) - sin(x)) < 3e-16 && abs(Steady.cos(x) - cos(x)) < 3e-16, "\(x)")
    }
    #expect(far.allSatisfy { $0 <= 4 }, "\(far)")
    #expect(Steady.exp2(10.0) == 1024 && Steady.exp2(-3.0) == 0.125 && Steady.log2(4096.0) == 12)
    #expect(Steady.log(1.0) == 0 && Steady.exp(0.0) == 1)
    #expect(Steady.atan2(0, 0) == 0 && Steady.atan2(1, 0) == Steady.halfPi && Steady.atan2(0, -1) == Steady.pi)
    #expect(Steady.log(-1.0).isNaN && Steady.asin(1.5).isNaN && Steady.sin(Double.infinity).isNaN)
    #expect(Steady.log(0.0) == -.infinity && Steady.exp(800.0) == .infinity && Steady.exp(-800.0) == 0)
    #expect(abs(Steady.log(5e-324) - log(5e-324)) < 1e-12)
    #expect(Steady.exp2(Float(-2)) == 0.25 && Steady.log2(Float(8)) == 3 && abs(Steady.log(Float(2)) - 0.6931472) < 1e-7)
}

/// Each function's values at numbers made without it, as `steady.json` keeps them: the numbers' bits in hexadecimal,
/// what was asked, then the answer.
private func steadyValues() -> [(String, [[Double]])] {
    var of: [String: [[Double]]] = [:]
    func keep(_ name: String, _ x: Double, _ f: (Double) -> Double) { of[name, default: []].append([x, f(x)]) }
    var grown = 1e-6
    for i in 0..<44 {
        let n = Double(i - 20)
        let turn = n * 0.4375 + Double(i * i) * 1e-3
        keep("sin", turn, Steady.sin)
        keep("cos", turn, Steady.cos)
        keep("tan", turn * 0.31, Steady.tan)
        keep("atan", n * 0.3 + 0.01, Steady.atan)
        let u = max(-1, min(1, n / 20))
        keep("asin", u, Steady.asin)
        keep("acos", u, Steady.acos)
        keep("exp", n * 1.7 + 0.013, Steady.exp)
        keep("exp2", n * 0.75, Steady.exp2)
        keep("ln", grown, Steady.log)
        keep("log2", grown * 1.01, Steady.log2)
        grown *= 2.3
        let (y, x) = (n * 0.3, Double((i * 7) % 13 - 6) * 0.25)
        of["atan2", default: []].append([y, x, Steady.atan2(y, x)])
    }
    for x in [1e5, -12345.678, 3.141592653589793, 1.5707963267948966, 1e-9, 0] {
        keep("sin", x, Steady.sin)
        keep("cos", x, Steady.cos)
    }
    for x in [1e6, -1e-9, 1, -1, 0.41421356237309503, 2.414213562373095] { keep("atan", x, Steady.atan) }
    for x in [700, -740, 1e-10, -0.34657359027997264, 0.5] { keep("exp", x, Steady.exp) }
    for x in [1023.5, -1070, 0.5, -0.5, 1e-10] { keep("exp2", x, Steady.exp2) }
    for x in [1, 5e-324, 1e300, 1.4142135623730951, 1.4142135623730954, 0.7071067811865476, 2, 0.9999999999999999] {
        keep("ln", x, Steady.log)
        keep("log2", x, Steady.log2)
    }
    for (y, x) in [(1e-300, 1e300), (-1e300, 1e-300), (3.0, -3.0), (-0.5, -2.0), (2.0, 2.0)] {
        of["atan2", default: []].append([y, x, Steady.atan2(y, x)])
    }
    return of.sorted { $0.key < $1.key }
}

@Test func steadyFunctionsAreTheOnesInTheContract() throws {
    let hex = { (x: Double) in "\"" + String(repeating: "0", count: 16 - String(x.bitPattern, radix: 16).count)
        + String(x.bitPattern, radix: 16) + "\"" }
    let lines = steadyValues().map { name, rows in
        "  \"\(name)\": [" + rows.map { "[" + $0.map(hex).joined(separator: ",") + "]" }.joined(separator: ",") + "]"
    }
    let text = "{\n" + lines.joined(separator: ",\n") + "\n}\n"
    if ProcessInfo.processInfo.environment["TONALITE_CONTRACT_WRITE"] == "1" {
        try Data(text.utf8).write(to: contract)
        return
    }
    let kept = try String(contentsOf: contract, encoding: .utf8)
    if kept != text {
        // Say which function, and where, before failing on the whole.
        let (a, b) = (kept.split(separator: "\n"), text.split(separator: "\n"))
        for (was, now) in zip(a, b) where was != now {
            let (x, y) = (was.split(separator: "]"), now.split(separator: "]"))
            let at = (0..<min(x.count, y.count)).first { x[$0] != y[$0] } ?? 0
            Issue.record("\(now.prefix(12)) value \(at): this machine's \(y.count > at ? y[at] : "") is not the contract's \(x.count > at ? x[at] : "")")
        }
    }
    #expect(kept == text, """
        Steady's functions gave other values than contract/phone/steady.json: on another machine, its arithmetic is \
        not IEEE's; after a change that is meant, run this test with TONALITE_CONTRACT_WRITE=1, commit the file and \
        say so in docs/PEER.md
        """)
}
