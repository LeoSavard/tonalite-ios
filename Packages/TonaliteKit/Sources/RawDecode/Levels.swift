// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Where a sensor channel saturates, and the one clip level the ingest compares every normalised sample against.
// Translated from Tonalité's server (tonality-editor, crates/color/src/levels.rs: `TopOfRange`, `clip_threshold`,
// `ingest_clip`; crates/engine/src/ingest.rs: `clip_level`), single precision as there, so that a photo gets the same
// level on the phone as on the server.

import Foundation

/// The top of one channel's range, counted into bins between half of the declared maximum and the maximum itself. A
/// real saturation level is a spike (every pixel that reached it lies in one bin); a stuck pixel never forms one.
public struct TopOfRange: Sendable {
    public static let bins = 256
    /// Saturation is never looked for below this fraction of the declared maximum.
    public static let floor: Float = 0.5
    static let share: Float = 0.0005
    static let relief: Float = 8.0
    /// Where a channel is taken to saturate when its histogram shows no spike: a fraction of the declared maximum.
    static let declared: Float = 0.995

    var counts = [UInt32](repeating: 0, count: TopOfRange.bins)
    var counted: UInt64 = 0
    let declared: Float
    let black: Float

    public init(declared: Float, black: Float) { (self.declared, self.black) = (declared, black) }

    @inline(__always) public mutating func add(_ sample: Float) {
        let span = declared - black
        if span <= 0 { return }
        let t = (sample - black) / span
        if t.isNaN || t < Self.floor { return }
        let at = (t - Self.floor) / (1 - Self.floor) * Float(Self.bins)
        // Rust's float to integer cast saturates.
        let bin = at >= Float(Self.bins - 1) ? Self.bins - 1 : Int(at)
        counts[bin] += 1
        counted += 1
    }

    public mutating func merge(_ other: TopOfRange) {
        for i in 0..<Self.bins { counts[i] += other.counts[i] }
        counted += other.counted
    }

    /// Where this channel saturates, as a fraction of the declared maximum above black.
    public var threshold: Float {
        let declaredLevel = Self.declared
        if counted == 0 { return declaredLevel }
        let floorCount = max(Float(counted) * Self.share, 2.0)
        guard let top = (0..<Self.bins).reversed().first(where: { Float(counts[$0]) >= floorCount }) else { return declaredLevel }
        let from = max(top - 8, 0)
        let n = max(top - from, 1)
        var sum: Float = 0
        for i in from..<top { sum += Float(counts[i]) }
        let below = sum / Float(n)
        if top == 0 || Float(counts[top]) <= below * Self.relief { return declaredLevel }
        let t = Self.floor + (Float(top) / Float(Self.bins)) * (1 - Self.floor)
        return min(max(t, Self.floor), declaredLevel)
    }
}

public enum Levels {
    /// A spike below this is a channel saturating short of the declared maximum.
    static let shortOfDeclared: Float = 0.99
    /// The clip level is this share of the brightest sample seen (or of a channel's own ceiling when it saturates
    /// short of declared), never above `clipCap`.
    static let clipOfObserved: Float = 0.98
    static let clipCap: Float = 0.985

    /// The clip level from the brightest sample anywhere (a fraction of declared above black) and each colour's
    /// threshold: 98 % of where the frame saturates, lowered to a channel that saturates short of the others.
    public static func ingestClip(whiteObserved: Float, thresholds: [Float]) -> Float {
        var clip: Float = whiteObserved > 0.5 ? min(whiteObserved * clipOfObserved, clipCap) : clipCap
        for t in thresholds where t < shortOfDeclared { clip = min(clip, clipOfObserved * t) }
        return clip
    }

    /// `IngestParams::clip` for a mosaic (the server's `clip_level`): from the whole mosaic, before any crop.
    public static func clipLevel(_ m: RawMosaic) -> Float {
        var tops = (0..<4).map { TopOfRange(declared: m.white, black: m.black[$0]) }
        // Most samples lie below the histogram's floor: an integer test a little under it skips them first.
        var skip = UInt16.max
        for c in 0..<4 {
            let level = m.black[c] + TopOfRange.floor * (m.white - m.black[c])
            let whole: UInt16 = level.isNaN || level <= 0 ? 0 : (level >= 65535 ? 65535 : UInt16(level))
            skip = min(skip, whole)
        }
        skip = skip > 0 ? skip - 1 : 0
        var maximum: UInt16 = 0
        m.data.withUnsafeBufferPointer { data in
            m.pattern.withUnsafeBufferPointer { pattern in
                for y in 0..<m.height {
                    let row = y * m.width, colours = (y % m.period) * 6
                    for x in 0..<m.width {
                        let v = data[row + x]
                        if v > maximum { maximum = v }
                        if v > skip { tops[Int(pattern[colours + x % m.period])].add(Float(v)) }
                    }
                }
            }
        }
        let blk = m.black.min() ?? 0
        let observed = min((Float(maximum) - blk) / (m.white - blk), 1)
        return ingestClip(whiteObserved: observed, thresholds: tops.map(\.threshold))
    }
}
