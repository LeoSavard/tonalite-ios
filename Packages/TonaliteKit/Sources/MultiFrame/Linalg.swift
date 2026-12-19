// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The small dense linear algebra the merges' solvers need (tonality-editor, crates/merge/src/linalg.rs, the owner's
// Apache-2.0 work, translated): 3 × 3 rotations, a symmetric eigensolver, and Gaussian elimination. Nothing here is
// large enough to want a library. Plain Swift, tested on Linux.

import Foundation

public enum Linalg {
    public typealias V3 = [Double]
    /// Row-major: `m[row][column]`.
    public typealias M3 = [[Double]]

    public static let i3: M3 = [[1, 0, 0], [0, 1, 0], [0, 0, 1]]

    public static func mul(_ a: M3, _ b: M3) -> M3 {
        var out = [[Double]](repeating: [0, 0, 0], count: 3)
        for i in 0..<3 {
            for j in 0..<3 {
                var sum = 0.0
                for k in 0..<3 { sum += a[i][k] * b[k][j] }
                out[i][j] = sum
            }
        }
        return out
    }

    public static func mulv(_ m: M3, _ v: V3) -> V3 {
        var out = [0.0, 0.0, 0.0]
        for i in 0..<3 { out[i] = m[i][0] * v[0] + m[i][1] * v[1] + m[i][2] * v[2] }
        return out
    }

    public static func transpose(_ m: M3) -> M3 {
        (0..<3).map { i in (0..<3).map { j in m[j][i] } }
    }

    public static func dot(_ a: V3, _ b: V3) -> Double { a[0] * b[0] + a[1] * b[1] + a[2] * b[2] }

    public static func cross(_ a: V3, _ b: V3) -> V3 {
        [a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0]]
    }

    public static func norm(_ a: V3) -> Double { dot(a, a).squareRoot() }

    public static func normalize(_ a: V3) -> V3 {
        let n = norm(a)
        return n > 0 ? a.map { $0 / n } : a
    }

    /// The rotation by angle |w| about axis w (Rodrigues).
    public static func rodrigues(_ w: V3) -> M3 {
        let t = norm(w)
        if t < 1e-15 { return [[1, -w[2], w[1]], [w[2], 1, -w[0]], [-w[1], w[0], 1]] }
        let k = w.map { $0 / t }
        let (s, c) = (sin(t), cos(t))
        let kx: M3 = [[0, -k[2], k[1]], [k[2], 0, -k[0]], [-k[1], k[0], 0]]
        let kk = mul(kx, kx)
        var out = i3
        for i in 0..<3 {
            for j in 0..<3 { out[i][j] += s * kx[i][j] + (1 - c) * kk[i][j] }
        }
        return out
    }

    /// The rotation of a unit quaternion (w, x, y, z).
    public static func fromQuaternion(_ q: [Double]) -> M3 {
        let n = q.reduce(0) { $0 + $1 * $1 }.squareRoot()
        let (w, x, y, z) = (q[0] / n, q[1] / n, q[2] / n, q[3] / n)
        return [
            [1 - 2 * (y * y + z * z), 2 * (x * y - w * z), 2 * (x * z + w * y)],
            [2 * (x * y + w * z), 1 - 2 * (x * x + z * z), 2 * (y * z - w * x)],
            [2 * (x * z - w * y), 2 * (y * z + w * x), 1 - 2 * (x * x + y * y)],
        ]
    }

    /// The rotation `R` minimising Σ |R·wₖ − vₖ|², by Horn's closed form ("Closed-form solution of absolute
    /// orientation using unit quaternions", JOSA A 1987): the quaternion is the eigenvector of the largest
    /// eigenvalue of a symmetric 4 × 4 matrix built from the correlation Σ wₖ vₖᵀ.
    public static func absoluteOrientation(_ w: [V3], _ v: [V3]) -> M3 {
        var s = [[Double]](repeating: [0, 0, 0], count: 3)
        for (a, b) in zip(w, v) {
            for i in 0..<3 { for j in 0..<3 { s[i][j] += a[i] * b[j] } }
        }
        let (xx, xy, xz) = (s[0][0], s[0][1], s[0][2])
        let (yx, yy, yz) = (s[1][0], s[1][1], s[1][2])
        let (zx, zy, zz) = (s[2][0], s[2][1], s[2][2])
        let n: [[Double]] = [
            [xx + yy + zz, yz - zy, zx - xz, xy - yx],
            [yz - zy, xx - yy - zz, xy + yx, zx + xz],
            [zx - xz, xy + yx, -xx + yy - zz, yz + zy],
            [xy - yx, zx + xz, yz + zy, -xx - yy + zz],
        ]
        let (vals, vecs) = symmetricEigen(n)
        var k = 0
        for i in 1..<4 where vals[i] >= vals[k] { k = i }
        return fromQuaternion([vecs[0][k], vecs[1][k], vecs[2][k], vecs[3][k]])
    }

    /// Eigenvalues and eigenvectors (as columns) of a symmetric matrix, by cyclic Jacobi rotations.
    public static func symmetricEigen(_ matrix: [[Double]]) -> (values: [Double], vectors: [[Double]]) {
        var a = matrix
        let n = a.count
        var v = (0..<n).map { i in (0..<n).map { j in i == j ? 1.0 : 0.0 } }
        for _ in 0..<100 {
            var off = 0.0
            for i in 0..<n { for j in 0..<n where j != i { off += a[i][j] * a[i][j] } }
            if off < 1e-30 { break }
            for p in 0..<n {
                for q in (p + 1)..<n {
                    if abs(a[p][q]) < 1e-300 { continue }
                    let theta = (a[q][q] - a[p][p]) / (2 * a[p][q])
                    var t = (theta < 0 ? -1.0 : 1.0) / (abs(theta) + (theta * theta + 1).squareRoot())
                    if theta == 0 { t = 1 }
                    let c = 1 / (t * t + 1).squareRoot()
                    let s = t * c
                    for k in 0..<n {
                        let (akp, akq) = (a[k][p], a[k][q])
                        a[k][p] = c * akp - s * akq
                        a[k][q] = s * akp + c * akq
                    }
                    for k in 0..<n {
                        let (apk, aqk) = (a[p][k], a[q][k])
                        a[p][k] = c * apk - s * aqk
                        a[q][k] = s * apk + c * aqk
                    }
                    for r in 0..<n {
                        let (vkp, vkq) = (v[r][p], v[r][q])
                        v[r][p] = c * vkp - s * vkq
                        v[r][q] = s * vkp + c * vkq
                    }
                }
            }
        }
        return ((0..<n).map { a[$0][$0] }, v)
    }

    /// Solve `a · x = b` by Gaussian elimination with partial pivoting; nil when singular.
    public static func solve(_ matrix: [[Double]], _ rhs: [Double]) -> [Double]? {
        var (a, b) = (matrix, rhs)
        let n = b.count
        for c in 0..<n {
            var p = c
            for r in c..<n where abs(a[r][c]) >= abs(a[p][c]) { p = r }
            if abs(a[p][c]) < 1e-300 { return nil }
            a.swapAt(c, p)
            b.swapAt(c, p)
            for r in (c + 1)..<n {
                let f = a[r][c] / a[c][c]
                if f != 0 {
                    for k in c..<n { a[r][k] -= f * a[c][k] }
                    b[r] -= f * b[c]
                }
            }
        }
        var x = [Double](repeating: 0, count: n)
        for r in stride(from: n - 1, through: 0, by: -1) {
            var s = 0.0
            for k in (r + 1)..<n { s += a[r][k] * x[k] }
            x[r] = (b[r] - s) / a[r][r]
        }
        return x
    }
}
