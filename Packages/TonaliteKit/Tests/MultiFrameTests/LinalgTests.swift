// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The tests of tonality-editor's crates/merge/src/linalg.rs, translated.

import Foundation
import Testing
@testable import MultiFrame

@Test func hornRecoversARotation() {
    let r = Linalg.rodrigues([0.3, -0.7, 0.2])
    let w = (0..<20).map { k in Linalg.normalize([sin(Double(k)), cos(Double(k) * 1.7), 1 + Double(k) * 0.1]) }
    let v = w.map { Linalg.mulv(r, $0) }
    let got = Linalg.absoluteOrientation(w, v)
    for i in 0..<3 {
        for j in 0..<3 { #expect(abs(got[i][j] - r[i][j]) < 1e-9, "\(got) against \(r)") }
    }
}

@Test func eigenAndSolve() {
    let a: [[Double]] = [[4, 1, 0.5], [1, 3, 0.2], [0.5, 0.2, 1]]
    let (vals, vecs) = Linalg.symmetricEigen(a)
    for k in 0..<3 {
        for i in 0..<3 {
            let av = (0..<3).reduce(0.0) { $0 + a[i][$1] * vecs[$1][k] }
            #expect(abs(av - vals[k] * vecs[i][k]) < 1e-10)
        }
    }
    let x = Linalg.solve(a, [1, 2, 3])!
    for i in 0..<3 {
        let ax = (0..<3).reduce(0.0) { $0 + a[i][$1] * x[$1] }
        #expect(abs(ax - [1.0, 2.0, 3.0][i]) < 1e-12)
    }
    #expect(Linalg.solve([[1, 2], [2, 4]], [1, 2]) == nil, "a singular matrix has no solution")
}

/// A rotation is its transpose's inverse, a quaternion's is the same as its axis and angle's.
@Test func rotationsAgree() {
    let r = Linalg.rodrigues([0, 0, Double.pi / 2])
    let q = Linalg.fromQuaternion([cos(Double.pi / 4), 0, 0, sin(Double.pi / 4)])
    let id = Linalg.mul(r, Linalg.transpose(r))
    for i in 0..<3 {
        for j in 0..<3 {
            #expect(abs(r[i][j] - q[i][j]) < 1e-12)
            #expect(abs(id[i][j] - Linalg.i3[i][j]) < 1e-12)
        }
    }
    #expect(abs(Linalg.dot(Linalg.cross([1, 0, 0], [0, 1, 0]), [0, 0, 1]) - 1) < 1e-15)
}
