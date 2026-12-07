// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A 3×3 matrix in double precision. Our own rather than `simd_double3x3`, so the colour science builds and tests on
// Linux (the CI machine) as well as on Apple platforms. Vectors are the standard library's `SIMD3<Double>`.

/// A row-major 3×3 matrix.
public struct Matrix3: Sendable, Hashable {
    public var rows: (SIMD3<Double>, SIMD3<Double>, SIMD3<Double>)

    public init(rows r0: SIMD3<Double>, _ r1: SIMD3<Double>, _ r2: SIMD3<Double>) {
        rows = (r0, r1, r2)
    }

    /// A matrix whose columns are `c0`, `c1`, `c2`.
    public init(columns c0: SIMD3<Double>, _ c1: SIMD3<Double>, _ c2: SIMD3<Double>) {
        self.init(rows: SIMD3(c0.x, c1.x, c2.x), SIMD3(c0.y, c1.y, c2.y), SIMD3(c0.z, c1.z, c2.z))
    }

    public init(diagonal d: SIMD3<Double>) {
        self.init(rows: SIMD3(d.x, 0, 0), SIMD3(0, d.y, 0), SIMD3(0, 0, d.z))
    }

    public static let identity = Matrix3(diagonal: SIMD3(1, 1, 1))

    public subscript(row: Int, column: Int) -> Double {
        switch row {
        case 0: rows.0[column]
        case 1: rows.1[column]
        default: rows.2[column]
        }
    }

    public var transposed: Matrix3 { Matrix3(columns: rows.0, rows.1, rows.2) }

    public var determinant: Double {
        let (a, b, c) = rows
        return a.x * (b.y * c.z - b.z * c.y) - a.y * (b.x * c.z - b.z * c.x) + a.z * (b.x * c.y - b.y * c.x)
    }

    /// The inverse, by the adjugate. Colour matrices are small and well conditioned; a singular one is a bug.
    public var inverse: Matrix3 {
        let (a, b, c) = rows
        let det = determinant
        precondition(det != 0, "singular matrix")
        // The rows of the inverse are the cross products of the columns' complements, divided by the determinant.
        return Matrix3(
            columns: cross(b, c) / det, cross(c, a) / det, cross(a, b) / det)
    }

    public static func * (m: Matrix3, v: SIMD3<Double>) -> SIMD3<Double> {
        SIMD3((m.rows.0 * v).sum(), (m.rows.1 * v).sum(), (m.rows.2 * v).sum())
    }

    public static func * (l: Matrix3, r: Matrix3) -> Matrix3 {
        let t = r.transposed.rows
        func row(_ v: SIMD3<Double>) -> SIMD3<Double> { SIMD3((v * t.0).sum(), (v * t.1).sum(), (v * t.2).sum()) }
        return Matrix3(rows: row(l.rows.0), row(l.rows.1), row(l.rows.2))
    }

    /// The largest absolute difference between two matrices' entries.
    public func maxDifference(to other: Matrix3) -> Double {
        let d0 = abs(rows.0 - other.rows.0), d1 = abs(rows.1 - other.rows.1), d2 = abs(rows.2 - other.rows.2)
        return max(d0.max(), d1.max(), d2.max())
    }

    public static func == (l: Matrix3, r: Matrix3) -> Bool {
        l.rows.0 == r.rows.0 && l.rows.1 == r.rows.1 && l.rows.2 == r.rows.2
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(rows.0)
        hasher.combine(rows.1)
        hasher.combine(rows.2)
    }
}

@inline(__always) func cross(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> SIMD3<Double> {
    SIMD3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x)
}

@inline(__always) func abs(_ v: SIMD3<Double>) -> SIMD3<Double> {
    SIMD3(Swift.abs(v.x), Swift.abs(v.y), Swift.abs(v.z))
}

extension SIMD3 where Scalar == Double {
    /// Euclidean distance to `other`.
    public func distance(to other: SIMD3<Double>) -> Double {
        let d = self - other
        return (d * d).sum().squareRoot()
    }
}
