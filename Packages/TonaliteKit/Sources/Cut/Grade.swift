// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A film's grade, and whose it is (the owner, 2026-12-26: "the grade should be applied to a whole clip and rather than
// save the frame that's been edited, just save the settings that made the grade and apply them to the clip and any later
// frame that's used for grading. […] A clip that's graded in the library is separate from a clip within a timeline. A clip
// that has a grade in the timeline, or several grades if it's been cut and graded after, should save its grading in the
// timeline itself"). A grade is a recipe of the photo editor and nothing else: `ClipEdit.grade` for a clip in the library,
// `Project.Item.grade` and `Project.Overlay.grade` for a piece of a timeline, each half of a cut its own. A piece put on a
// timeline starts with a copy of its clip's. One without a grade is drawn with its clip's (one added by another device,
// or before 2026-12-26; the server reads it the same way, tonality-editor crates/video `Item::edit`), so before a clip's
// grade changes the pieces that lean on it are given the one they show (`keepGrades`). Plain Swift, tested on Linux.

import Develop
import Foundation

public enum Grade {
    /// `recipe` as a film's grade: a film's frame has no ProRAW tone map, so that switch says nothing and stays at its
    /// default (the server's edits before process 13 read it off).
    public static func of(_ recipe: EditRecipe) -> EditRecipe {
        var r = recipe
        r.cameraToneMap = EditRecipe().cameraToneMap
        return r
    }

    /// Whether a grade leaves the film as it came.
    public static func isNone(_ grade: EditRecipe?) -> Bool { grade.map { of($0).isDefault } ?? true }

    /// What a piece is drawn with: its own grade, else its clip's; nil where that leaves it as it came.
    public static func drawn(piece: EditRecipe?, clip: EditRecipe?) -> EditRecipe? {
        guard let grade = piece ?? clip, !isNone(grade) else { return nil }
        return of(grade)
    }

    /// The size of a film's picture of `size` (upright, turned as its clip is) once its grade has cropped, straightened and turned
    /// it: what a timeline lays, and fits into its frame, in place of the clip's own; the timeline's Transform is on top (the owner,
    /// 2026-12-29). As on the server (tonality-editor docs/VIDEO.md, "Placing a picture").
    public static func size(of size: (width: Double, height: Double), geometry: Geometry?) -> (width: Double, height: Double) {
        guard let geometry, !geometry.isIdentity, size.width >= 1, size.height >= 1 else { return size }
        let out = geometry.outputSize(SIMD2(Int(size.width.rounded()), Int(size.height.rounded())))
        return (Double(out.x), Double(out.y))
    }

    /// The same, of a film drawn with `grade` (`drawn`); nil is as it came.
    public static func size(of size: (width: Double, height: Double), grade: EditRecipe?) -> (width: Double, height: Double) {
        Self.size(of: size, geometry: grade?.geometry)
    }

    /// Two grades that draw the same. Their numbers may differ by a hair: one that went to your server in its units and came
    /// back reads 19.999999999999996 for 20, which is no change to tell the person of.
    public static func same(_ a: EditRecipe?, _ b: EditRecipe?) -> Bool {
        guard !isNone(a), !isNone(b), let a, let b else { return isNone(a) && isNone(b) }
        var (x, y) = (of(a), of(b))
        // Processes 2 and 3 differ by their Clarity alone (`EditRecipe.currentProcess`), and without any are one.
        if x.process >= 2, y.process >= 2, (x.presence?.clarity ?? 0) == 0, (y.presence?.clarity ?? 0) == 0 { x.process = y.process }
        if x == y { return true }
        guard let p = try? JSONSerialization.jsonObject(with: x.encoded()), let q = try? JSONSerialization.jsonObject(with: y.encoded()) else { return false }
        return near(p, q)
    }

    private static func near(_ a: Any, _ b: Any) -> Bool {
        switch (a, b) {
        case let (a, b) as ([String: Any], [String: Any]):
            return a.count == b.count && a.allSatisfy { k, v in b[k].map { near(v, $0) } ?? false }
        case let (a, b) as ([Any], [Any]):
            return a.count == b.count && zip(a, b).allSatisfy { near($0, $1) }
        case let (a, b) as (String, String):
            return a == b
        case let (a, b) as (NSNumber, NSNumber):
            let (x, y) = (a.doubleValue, b.doubleValue)
            return abs(x - y) <= 1e-9 * max(1, abs(x), abs(y))
        default:
            return a is NSNull && b is NSNull
        }
    }
}

extension Project {
    /// The clip of the piece `id` (a storyline clip's or a lane video's); nil for a picture, a title or no piece.
    public func film(of id: String) -> String? {
        items.first { $0.id == id && $0.kind == .video }?.key ?? overlays.first { $0.id == id && $0.kind == .video }?.key
    }

    /// The piece `id`'s own grade: nil where it has none of its own.
    public func grade(of id: String) -> EditRecipe? {
        items.first { $0.id == id }?.grade ?? overlays.first { $0.id == id }?.grade
    }

    /// Gives the piece `id` the grade `grade`: nil is no grade of its own, an empty recipe the clip as it came.
    public mutating func setGrade(_ grade: EditRecipe?, of id: String) {
        guard film(of: id) != nil else { return }
        let grade = grade.map(Grade.of)
        if let i = items.firstIndex(where: { $0.id == id }) { items[i].grade = grade }
        if let k = overlays.firstIndex(where: { $0.id == id }) { overlays[k].grade = grade }
    }

    /// The pieces of the clip `key` that have no grade of their own given the one they show, `clip`, the clip's until
    /// now: what the clip's becomes changes nothing here. Whether there was any.
    @discardableResult
    public mutating func keepGrades(of key: String, as clip: EditRecipe?) -> Bool {
        let shown = Grade.isNone(clip) ? EditRecipe() : Grade.of(clip!)
        var any = false
        for i in items.indices where items[i].kind == .video && items[i].key == key && items[i].grade == nil {
            items[i].grade = shown
            any = true
        }
        for k in overlays.indices where overlays[k].kind == .video && overlays[k].key == key && overlays[k].grade == nil {
            overlays[k].grade = shown
            any = true
        }
        return any
    }

    /// Where the piece `id` is at `time` on the timeline, in seconds of its clip: the frame under the playhead, or the
    /// piece's nearest one where the playhead is beside it.
    public func filmTime(of id: String, at time: Double) -> Double? {
        let at: (start: Double, inS: Double, outS: Double, speed: Double)
        if let i = items.firstIndex(where: { $0.id == id && $0.kind == .video }) {
            at = (starts[i], items[i].inS, items[i].outS, items[i].speed)
        } else if let o = overlays.first(where: { $0.id == id && $0.kind == .video }) {
            at = (o.atS, o.inS, o.outS, o.speed)
        } else { return nil }
        // A frame before its out point, which is the next piece's first frame.
        let last = max(at.inS, at.outS - frame * at.speed)
        return min(max(at.inS + (time - at.start) * at.speed, at.inS), last)
    }
}
