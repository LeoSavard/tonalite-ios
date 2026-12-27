// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A timeline's versions in the photo's history tree (History.swift's `VersionTree`; the owner, 2026-12-16: reuse the
// photo editor's history for the video editor): what changed between two states of a timeline, by which a run of trims
// of one clip is one step, and a version's name in a few words ("Clip 2 trimmed", "Clip added", "Clips moved"). The
// web's timeline page keeps its versions on the server (tonality-editor crates/api/src/video/versions.rs) and names
// them by what they hold; these words are the phone's.

import Cut
import Foundation

extension Project: HistoryDocument {
    /// A timeline's original: nothing in it.
    public static var blank: Project { Project(id: "", name: "") }

    /// The settings that differ: the name, the frame, the rate, the export's settings, the storyline's order, each
    /// clip's cut (by its place), its sound apart or not, and the sounds apart.
    public static func changed(from a: Project, to b: Project) -> Set<String> {
        var out = Set<String>()
        if a.name != b.name { out.insert("name") }
        if a.width != b.width || a.height != b.height { out.insert("frame") }
        if a.fpsNum != b.fpsNum || a.fpsDen != b.fpsDen { out.insert("rate") }
        if a.encoding != b.encoding { out.insert("encoding") }
        if a.items.map(\.key) != b.items.map(\.key) || TimelineStep.reordered(a.items.map(\.id), b.items.map(\.id)) {
            out.insert("storyline")
        } else {
            for (i, (x, y)) in zip(a.items, b.items).enumerated() {
                if x.inS != y.inS || x.outS != y.outS { out.insert("cut.\(i)") }
                if x.soundApart != y.soundApart { out.insert("apart.\(i)") }
                if x.grade != y.grade || x.from != y.from { out.insert("item.\(i)") }
                if x.transform != y.transform { out.insert("transform.\(i)") }
                if x.speed != y.speed { out.insert("speed.\(i)") }
                if x.fadeIn != y.fadeIn || x.fadeOut != y.fadeOut { out.insert("fade.\(i)") }
                if x.level != y.level { out.insert("level.\(i)") }
            }
        }
        if a.sounds.count != b.sounds.count || a.sounds.map(\.key) != b.sounds.map(\.key) {
            out.insert("sounds")
        } else {
            for (j, (x, y)) in zip(a.sounds, b.sounds).enumerated() {
                if x.atS != y.atS && x.duration == y.duration { out.insert("soundAt.\(j)") }
                if x.inS != y.inS || x.outS != y.outS { out.insert("soundCut.\(j)") }
                if x.fadeIn != y.fadeIn || x.fadeOut != y.fadeOut { out.insert("soundFade.\(j)") }
                if x.level != y.level { out.insert("soundLevel.\(j)") }
            }
        }
        if a.overlays.map(\.id) != b.overlays.map(\.id) {
            out.insert("overlays")
        } else {
            for (k, (x, y)) in zip(a.overlays, b.overlays).enumerated() {
                if x.atS != y.atS && x.duration == y.duration || x.lane != y.lane { out.insert("overlayAt.\(k)") }
                if x.inS != y.inS || x.outS != y.outS { out.insert("overlayCut.\(k)") }
                if x.transform != y.transform { out.insert("overlayPlace.\(k)") }
                if x.opacity != y.opacity { out.insert("overlayOpacity.\(k)") }
                if x.title != y.title { out.insert("overlayTitle.\(k)") }
                if x.fadeIn != y.fadeIn || x.fadeOut != y.fadeOut { out.insert("overlayFade.\(k)") }
                if x.speed != y.speed { out.insert("overlaySpeed.\(k)") }
                if x.level != y.level { out.insert("overlayLevel.\(k)") }
                if x.grade != y.grade { out.insert("overlayGrade.\(k)") }
            }
        }
        return out
    }
}

public enum TimelineStep {
    /// The same pieces in another order (by their ids: two uses of one film are told apart by them).
    static func reordered(_ a: [String], _ b: [String]) -> Bool {
        a.count == b.count && a != b && Set(a) == Set(b)
    }

    /// What changed from `a` to `b`, as a version's name: the first two things, in the words the page uses.
    public static func summary(from a: Project, to b: Project) -> String {
        var parts: [String] = []
        var cut = false
        let (n, m) = (a.items.count, b.items.count)
        let (keysA, keysB) = (a.items.map(\.key), b.items.map(\.key))
        let (idsA, idsB) = (a.items.map(\.id), b.items.map(\.id))
        if keysA != keysB || n != m || reordered(idsA, idsB) {
            if m == n + 1, let i = cutInTwo(a, b) {
                // And what the person chose for the cut's two edges (the owner, 2026-12-18), in the bubble's words.
                let fades = [nil, ", fade left", ", fade right", ", fade left and right"][(fadesLeft(b, i) ? 1 : 0) + (fadesRight(b, i) ? 2 : 0)]
                parts.append("Clip \(i + 1) cut in two" + (fades ?? ""))
                cut = true
            } else if m > n {
                parts.append(m - n == 1 ? "Clip added" : "\(m - n) clips added")
            } else if m < n {
                parts.append(n - m == 1 ? "Clip removed" : "\(n - m) clips removed")
            } else if keysA.sorted() == keysB.sorted() {
                parts.append("Clips moved")
            } else {
                // As many as before, of other films: some taken out and others put in, in one step.
                var left = keysA
                for key in keysB { if let i = left.firstIndex(of: key) { left.remove(at: i) } }
                parts.append(left.count == 1 ? "Clip replaced" : "Clips replaced")
            }
        } else {
            let trimmed = zip(a.items, b.items).enumerated().filter { $1.0.inS != $1.1.inS || $1.0.outS != $1.1.outS }.map(\.offset)
            if trimmed.count == 1 { parts.append("Clip \(trimmed[0] + 1) trimmed") } else if trimmed.count > 1 { parts.append("Clips trimmed") }
            for (i, (x, y)) in zip(a.items, b.items).enumerated() where x.speed != y.speed {
                parts.append("Clip \(i + 1) at " + Project.speedLabel(y.speed))
            }
            if zip(a.items, b.items).contains(where: { $0.fadeIn != $1.fadeIn || $0.fadeOut != $1.fadeOut })
                || zip(a.sounds, b.sounds).contains(where: { $0.fadeIn != $1.fadeIn || $0.fadeOut != $1.fadeOut })
                || zip(a.overlays, b.overlays).contains(where: { $0.fadeIn != $1.fadeIn || $0.fadeOut != $1.fadeOut }) {
                parts.append("Fades")
            }
            // A piece's own level (S-27), in the web's word.
            if zip(a.items, b.items).contains(where: { $0.level != $1.level }) || zip(a.sounds, b.sounds).contains(where: { $0.level != $1.level })
                || zip(a.overlays, b.overlays).contains(where: { $0.level != $1.level }) {
                parts.append("Level")
            }
            let framed = zip(a.items, b.items).enumerated().filter { $1.0.transform != $1.1.transform }.map(\.offset)
            if framed.count == 1 {
                let (x, y) = (a.items[framed[0]].transform ?? .init(), b.items[framed[0]].transform ?? .init())
                let what = y.isIdentity ? "reset in the frame" : x.crop != y.crop && x.scale == y.scale && x.x == y.x && x.y == y.y && x.rotation == y.rotation ? "cropped" : "placed"
                parts.append("Clip \(framed[0] + 1) \(what)")
            } else if framed.count > 1 {
                parts.append("Clips placed")
            }
            for (i, (x, y)) in zip(a.items, b.items).enumerated() where x.soundApart != y.soundApart {
                parts.append(y.soundApart ? "Clip \(i + 1)'s sound separated" : "Clip \(i + 1)'s sound brought back")
            }
            let graded = zip(a.items, b.items).enumerated().filter { $1.0.grade != $1.1.grade || $1.0.gradeFrom != $1.1.gradeFrom }.map(\.offset)
            if graded.count == 1 { parts.append("Clip \(graded[0] + 1) graded") } else if graded.count > 1 { parts.append("Clips graded") }
        }
        if a.sounds.count > b.sounds.count, !parts.contains(where: { $0.contains("sound") }) {
            parts.append(a.sounds.count - b.sounds.count == 1 ? "Sound removed" : "\(a.sounds.count - b.sounds.count) sounds removed")
        } else if a.sounds.count < b.sounds.count, cut {
            // The cut clip's sound apart, cut with it: the cut says it.
        } else if a.sounds.count < b.sounds.count, !parts.contains(where: { $0.contains("sound") }) {
            parts.append(b.sounds.count - a.sounds.count == 1 ? "Sound added" : "\(b.sounds.count - a.sounds.count) sounds added")
        } else if a.sounds.count == b.sounds.count {
            let pairs = zip(a.sounds, b.sounds)
            if pairs.contains(where: { $0.atS != $1.atS && $0.duration == $1.duration }) { parts.append("Sound moved") }
            if pairs.contains(where: { $0.inS != $1.inS || $0.outS != $1.outS }) { parts.append("Sound trimmed") }
        }
        let (no, mo) = (a.overlays.count, b.overlays.count)
        if mo > no {
            parts.append(mo - no == 1 ? "Overlay added" : "\(mo - no) overlays added")
        } else if mo < no {
            parts.append(no - mo == 1 ? "Overlay removed" : "\(no - mo) overlays removed")
        } else if a.overlays.map(\.id) == b.overlays.map(\.id) {
            let pairs = zip(a.overlays, b.overlays)
            if pairs.contains(where: { ($0.atS != $1.atS && $0.duration == $1.duration) || $0.lane != $1.lane }) { parts.append("Overlay moved") }
            if pairs.contains(where: { $0.inS != $1.inS || $0.outS != $1.outS }) { parts.append("Overlay trimmed") }
            if pairs.contains(where: { $0.transform != $1.transform }) { parts.append("Overlay placed") }
            if pairs.contains(where: { $0.opacity != $1.opacity }) { parts.append("Overlay’s opacity") }
            if pairs.contains(where: { $0.title != $1.title }) { parts.append("Title changed") }
            if pairs.contains(where: { $0.grade != $1.grade }) { parts.append("Overlay graded") }
            if let y = pairs.first(where: { $0.speed != $1.speed })?.1 {
                parts.append("Overlay at " + Project.speedLabel(y.speed))
            }
        } else {
            // As many as before, but not the same ones: some removed and others added, in one step.
            let gone = Set(a.overlays.map(\.id)).subtracting(b.overlays.map(\.id)).count
            if gone > 0 { parts.append(gone == 1 ? "Overlay replaced" : "Overlays replaced") }
        }
        if a.name != b.name { parts.append("Renamed “\(b.name)”") }
        if a.width != b.width || a.height != b.height { parts.append("Frame \(b.width) × \(b.height)") }
        if a.fpsNum != b.fpsNum || a.fpsDen != b.fpsDen { parts.append("Frame rate \(b.fps.formatted())") }
        if a.encoding != b.encoding { parts.append("Export settings") }
        // Nothing of the above, yet not the same pieces: one taken out and the same film or sound put back in its place.
        if parts.isEmpty, idsA != idsB { parts.append("Clip replaced") }
        if parts.isEmpty, a.sounds.map(\.id) != b.sounds.map(\.id) { parts.append("Sound replaced") }
        return parts.isEmpty ? "Changed" : parts.prefix(2).joined(separator: " · ")
    }

    /// The piece left of the cut after clip `i` of `b` fades out into it: its picture, or its sound apart cut with it.
    private static func fadesLeft(_ b: Project, _ i: Int) -> Bool {
        let (first, second) = (b.items[i], b.items[i + 1])
        return first.fadeOut > 0 || b.sounds.contains { s in
            s.owner == first.id && s.fadeOut > 0 && b.sounds.contains { $0.owner == second.id && $0.inS == s.outS }
        }
    }

    /// The piece right of that cut fades in from it.
    private static func fadesRight(_ b: Project, _ i: Int) -> Bool {
        let (first, second) = (b.items[i], b.items[i + 1])
        return second.fadeIn > 0 || b.sounds.contains { s in
            s.owner == second.id && s.fadeIn > 0 && b.sounds.contains { $0.owner == first.id && $0.outS == s.inS }
        }
    }

    /// The clip of `a` that `b` has in two, back to back, if one is.
    private static func cutInTwo(_ a: Project, _ b: Project) -> Int? {
        var i = 0
        while i < a.items.count, a.items[i] == b.items[i] { i += 1 }
        guard i < a.items.count, b.items.indices.contains(i + 1) else { return nil }
        let (first, second, whole) = (b.items[i], b.items[i + 1], a.items[i])
        guard first.key == whole.key, second.key == whole.key, first.kind == whole.kind, second.kind == whole.kind else { return nil }
        // A picture's halves each show from 0, for their share of its length.
        if whole.kind != .video { return abs(first.duration + second.duration - whole.duration) < 1e-6 ? i : nil }
        return first.inS == whole.inS && second.outS == whole.outS && abs(first.outS - second.inS) < 1e-6 ? i : nil
    }
}
