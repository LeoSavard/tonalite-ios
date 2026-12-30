// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// What a film's grade costs a frame, for the app's diary (a report of a problem carries it): a clip that plays roughly with a
// grade says by it whether the grade is what is slow, and with which of the photo's steps (EditPasses.swift). One line for a
// stretch of frames, never the clip's name.

import Develop
import Foundation

public final class GradeCost: @unchecked Sendable {
    /// Told each line.
    private let tell: @Sendable (String) -> Void
    private let queue = DispatchQueue(label: "grade.cost", qos: .utility)
    // On `queue`.
    private var ms: [Double] = []
    private var what = ""
    /// The frames in a line at most; playing at 24 a second, one each ten seconds.
    static let most = 240
    /// A stretch over once no frame has come for this long, in seconds.
    static let pause = 2.0

    public init(_ tell: @escaping @Sendable (String) -> Void) { self.tell = tell }

    /// A frame of `width` × `height` graded with `recipes`, in `seconds`.
    public func add(seconds: Double, width: Int, height: Int, recipes: [EditRecipe]) {
        let what = "\(width)×\(height), " + recipes.map { Self.steps($0).joined(separator: ", ") }.joined(separator: " + ")
        queue.async { [self] in
            if what != self.what { flush() }
            self.what = what
            ms.append(seconds * 1000)
            if ms.count >= Self.most { return flush() }
            let n = ms.count
            queue.asyncAfter(deadline: .now() + Self.pause) { [self] in if ms.count == n, self.what == what { flush() } }
        }
    }

    private func flush() {
        defer { ms = [] }
        // A frame redrawn while something is set says little.
        guard ms.count >= 12 else { return }
        tell(Self.line(ms, what))
    }

    static func line(_ ms: [Double], _ what: String) -> String {
        let sorted = ms.sorted()
        return String(format: "grade: %d frames, %.1f ms each, 95 of 100 under %.1f, the slowest %.1f; %@",
                      ms.count, ms.reduce(0, +) / Double(max(ms.count, 1)), sorted[min(sorted.count * 95 / 100, sorted.count - 1)], sorted.last ?? 0, what)
    }

    /// The steps a grade goes through beside the develop itself.
    static func steps(_ r: EditRecipe) -> [String] {
        var out = ["develop"]
        if !r.spots.isEmpty { out.append("\(r.spots.count) spots") }
        if let d = r.detail {
            if d.denoiseLuminance > 0 || d.denoiseChroma > 0 { out.append("noise") }
            if d.sharpenAmount > 0 { out.append("sharpening") }
        }
        if let d = r.defringe, !d.isZero { out.append("defringe") }
        if let p = r.presence, p.texture != 0 || p.clarity != 0 { out.append("texture or clarity") }
        if let p = r.presence, p.dehaze != 0 { out.append("dehaze") }
        if !r.masks.isEmpty { out.append("\(r.masks.count) masks") }
        if r.lut != nil { out.append("LUT") }
        if let g = r.geometry, !g.isIdentity { out.append("crop") }
        return out
    }
}
