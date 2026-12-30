// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A clip's own edit, made in the clip editor apart from any storyline and applied wherever the clip is used (the
// owner, 2026-12-13: "a way to go into a video and edit it separately from the timeline, audio levels,
// stabilisation, colour grading, etc. and the changes must be applied in the timeline"): its sound's level and its
// steadying, and its grade (a recipe of the photo editor), which a timeline's piece starts from and then has its own
// (the owner, 2026-12-26; Grade.swift). Kept together, one JSON file for
// the phone's clips, keyed as the storyline keys them. The web editor has none yet. Plain Swift, tested on Linux.

import Develop
import Foundation

public struct ClipEdit: Codable, Equatable, Sendable {
    /// The clip's grade in the library, made in the photo editor on whichever frame (Grade.swift); none is the clip as it
    /// came. A timeline's piece has its own.
    public var grade: EditRecipe?
    /// Where the grade was made: the phone's own history of it (the app's GradeDesk), or your server (`server:`,
    /// `server-grade:`); before 2026-12-26 the edit of the still it was made on. None where the clip is not graded.
    public var gradeFrom: String?
    /// The sound's level against the recording, in decibels.
    public var volumeDB: Double = 0
    public var muted = false
    /// The steadying measured on the clip; none is the clip as it was shot.
    public var steady: Steadying?
    /// The clip framed on its people (Framing.swift); none is the whole picture.
    public var framing: Framing?

    public init() {}

    /// The sound's level as a factor.
    public var volume: Float { muted ? 0 : Float(pow(10, volumeDB / 20)) }

    /// Nothing changed from the clip as it came.
    public var isEmpty: Bool { self == ClipEdit() }

    /// The range the level slider offers.
    public static let volumeRange = -40.0...12.0

    enum CodingKeys: String, CodingKey { case grade, gradeFrom = "grade_from", volumeDB = "volume_db", muted, steady, framing }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        grade = try c.decodeIfPresent(EditRecipe.self, forKey: .grade)
        gradeFrom = try c.decodeIfPresent(String.self, forKey: .gradeFrom)
        volumeDB = try c.decodeIfPresent(Double.self, forKey: .volumeDB) ?? 0
        muted = try c.decodeIfPresent(Bool.self, forKey: .muted) ?? false
        steady = try c.decodeIfPresent(Steadying.self, forKey: .steady)
        framing = try c.decodeIfPresent(Framing.self, forKey: .framing)
    }
}

/// A clip steadied: each frame shifted against the shaking the camera did, along a smoothed path of where it looked,
/// and enlarged a little so that the shift never shows the frame's edge. Shifts are shares of the frame's width and
/// height in the clip's stored picture (before its rotation), x to the right and y down. A steadying by the phone's
/// motion (MotionSteadying.swift) turns each frame instead, by a homography per analysed frame.
public struct Steadying: Codable, Equatable, Sendable {
    /// The analysed frames' times, seconds into the clip, rising.
    public var times: [Double]
    public var dx: [Float]
    public var dy: [Float]
    /// The enlargement, at least 1.
    public var zoom: Float
    /// By the phone's motion: each analysed frame's homography, nine numbers row-major, from a pixel of the steadied
    /// picture to the frame's (y down), in the pixels of a film of `size` (width, height). None for a steadying by
    /// shifts measured on the picture.
    public var homographies: [Float]?
    public var size: [Int]?

    /// How the shaking was measured.
    public var byMotion: Bool { homographies != nil }

    /// The most a frame is shifted, a share of its side each way: the frame enlarged by up to a fifth.
    public static let margin: Float = 0.1

    public init(times: [Double], dx: [Float], dy: [Float], zoom: Float) {
        (self.times, self.dx, self.dy, self.zoom) = (times, dx, dy, zoom)
    }

    /// From what the picture moved between each analysed frame and the one before (the first frame's motion none),
    /// shares of the frame, x right, y down: the path of the picture is their sum; the steady path, that path
    /// smoothed over `seconds` (a Gaussian's sigma); each frame shifted from its path to the steady one, at most
    /// `margin`, and the frame enlarged by just what the largest shift needs.
    public static func from(times: [Double], motion: [(Double, Double)], seconds: Double = 0.6) -> Steadying {
        let n = min(times.count, motion.count)
        guard n > 1 else { return Steadying(times: Array(times.prefix(n)), dx: Array(repeating: 0, count: n), dy: Array(repeating: 0, count: n), zoom: 1) }
        var px = [Double](repeating: 0, count: n), py = [Double](repeating: 0, count: n)
        for k in 1..<n { px[k] = px[k - 1] + motion[k].0; py[k] = py[k - 1] + motion[k].1 }
        let rate = Double(n - 1) / max(times[n - 1] - times[0], 1e-6)
        let sx = smooth(px, sigma: seconds * rate), sy = smooth(py, sigma: seconds * rate)
        let m = Double(margin)
        let dx = (0..<n).map { Float(min(max(sx[$0] - px[$0], -m), m)) }
        let dy = (0..<n).map { Float(min(max(sy[$0] - py[$0], -m), m)) }
        let most = max(dx.map(abs).max() ?? 0, dy.map(abs).max() ?? 0)
        return Steadying(times: Array(times.prefix(n)), dx: dx, dy: dy, zoom: 1 + 2 * most)
    }

    /// A Gaussian of `sigma` samples, narrowed near either end to stay even about each sample (a steady pan keeps its
    /// course to the ends, the first and last frames left where they are).
    static func smooth(_ v: [Double], sigma: Double) -> [Double] {
        guard sigma > 0.5 else { return v }
        let reach = Int((3 * sigma).rounded(.up))
        let weights = (0...reach).map { exp(-Double($0 * $0) / (2 * sigma * sigma)) }
        return v.indices.map { i in
            var sum = 0.0, total = 0.0
            let r = min(reach, i, v.count - 1 - i)
            for k in (i - r)...(i + r) {
                let w = weights[abs(k - i)]
                sum += w * v[k]; total += w
            }
            return sum / total
        }
    }

    /// The shift at `time` seconds into the clip: the nearest analysed frames', between them in proportion.
    public func shift(at time: Double) -> (Float, Float) {
        guard let last = times.indices.last else { return (0, 0) }
        if time <= times[0] { return (dx[0], dy[0]) }
        if time >= times[last] { return (dx[last], dy[last]) }
        // The first analysed frame after `time`.
        var lo = 0, hi = last
        while hi - lo > 1 {
            let mid = (lo + hi) / 2
            if times[mid] <= time { lo = mid } else { hi = mid }
        }
        let f = Float((time - times[lo]) / max(times[hi] - times[lo], 1e-9))
        return (dx[lo] + (dx[hi] - dx[lo]) * f, dy[lo] + (dy[hi] - dy[lo]) * f)
    }
}

/// The phone's clip edits, one JSON file (Documents/Clips/edits.json), keyed by the clips' keys.
public struct ClipEditStore: Sendable {
    public let url: URL

    public init(folder: URL) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        url = folder.appendingPathComponent("edits.json")
    }

    public func load() -> [String: ClipEdit] {
        (try? JSONDecoder().decode([String: ClipEdit].self, from: Data(contentsOf: url))) ?? [:]
    }

    /// Saved atomically; a clip as it came is left out.
    public func save(_ edits: [String: ClipEdit]) throws {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        try e.encode(edits.filter { !$0.value.isEmpty }).write(to: url, options: .atomic)
    }
}
