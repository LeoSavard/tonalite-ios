// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The timeline's level meter, in numbers (tonality-editor web/src/lib/modules/video/cut/meter.ts; the owner,
// 2026-12-21): a channel's level is its peak in dB below full scale (dBFS), each bar holding its highest peak a moment
// before letting it fall, and a sample at full scale lighting the clip mark until it is tapped. The web reads the peaks
// from the sound its page mixes; the phone's player gives none to read (AVFoundation mixes inside it), so the phone
// adds them up from what it knows: each piece heard at the playhead, its clip's peaks there (the waveform the timeline
// draws, left and right) times the gain it is heard at (its clip's level with its own, `SoundLevel.heard`, through its
// fades). Where two pieces play at once the sum of their peaks is the most their mix can reach. Plain Swift, tested
// on Linux.

import Foundation

public enum Meter {
    /// The meter's floor, dBFS: anything quieter reads as silence.
    public static let floor = -60.0
    /// A peak this close to full scale, or over it, has clipped (the export would distort there), dBFS.
    public static let clip = -0.1
    /// Above this, a bar is drawn in the warning colour, dBFS.
    public static let hot = -6.0
    /// How long a peak is held before it falls, seconds, and how fast it falls then, dB a second.
    public static let hold = 1.5
    public static let fall = 20.0
    /// The marks along the scale, dBFS.
    public static let ticks = [0.0, -6, -12, -24, -48]

    /// A share of full scale in dBFS; silence is −∞.
    public static func db(_ amplitude: Double) -> Double {
        let a = abs(amplitude)
        return a > 0 ? 20 * log10(a) : -.infinity
    }

    /// How far up its bar a level reaches, 0 (the floor or under) to 1 (full scale or over).
    public static func share(_ db: Double) -> Double {
        guard db > floor else { return 0 }
        return min(1, (db - floor) / -floor)
    }

    /// A level in words, as the meter shows it: whole dB, a true minus sign, silence as −∞.
    public static func words(_ db: Double) -> String {
        guard db > floor else { return "−∞" }
        let r = Int(db.rounded())
        return r < 0 ? "−\(-r)" : r == 0 ? "0" : "+\(r)"
    }

    /// One channel's bar: its level now, the peak it holds, and whether it has clipped since the mark was cleared.
    public struct Channel: Equatable, Sendable {
        /// The level now, dBFS: the last peak, or falling from the one before at twice the held peak's speed.
        public private(set) var level = -Double.infinity
        /// The highest peak lately, held `Meter.hold` and then falling at `Meter.fall`.
        public private(set) var held = -Double.infinity
        public var clipped = false
        private var top = -Double.infinity
        private var heldAt = 0.0
        private var last: Double?

        public init() {}

        /// The stretch last heard peaked at `peak` (a share of full scale), at `now` seconds.
        public mutating func take(_ peak: Double, now: Double) {
            let db = Meter.db(peak)
            let since = last.map { max(0, now - $0) } ?? 0
            last = now
            let fallen = level - Meter.fall * 2 * since
            level = db >= fallen ? db : fallen > Meter.floor ? fallen : -.infinity
            let fell = top - Meter.fall * max(0, now - heldAt - Meter.hold)
            if db >= fell {
                top = db
                heldAt = now
            }
            held = db >= fell ? db : fell > Meter.floor ? fell : -.infinity
            if db >= Meter.clip { clipped = true }
        }

        /// Nothing heard: the bar comes down; the held peak and the clip mark stay to be read.
        public mutating func stop() {
            level = -.infinity
            last = nil
        }

        /// Cleared: the bar and its peak at the floor, the clip mark off.
        public mutating func clear() {
            self = Channel()
        }
    }

    /// A clip's peaks, left and right, `rate` a second (0…1 each).
    public struct Peaks: Sendable {
        public var left: [Float]
        public var right: [Float]
        public init(left: [Float], right: [Float]) { (self.left, self.right) = (left, right) }

        /// The loudest of each side from second `from` to second `to` of the clip.
        func most(_ from: Double, _ to: Double, rate: Double) -> (Double, Double) {
            let a = max(0, Int((min(from, to) * rate).rounded(.down)))
            let b = min(left.count - 1, Int((max(from, to) * rate).rounded(.down)))
            guard a <= b, b >= 0 else { return (0, 0) }
            var (l, r) = (Float(0), Float(0))
            for i in a...b {
                l = max(l, left[i])
                if i < right.count { r = max(r, right[i]) }
            }
            return (Double(l), Double(r))
        }
    }

    /// The timeline's sound from second `from` to second `to` (the stretch since the meter last read), left and
    /// right, as a share of full scale: each piece heard there, its clip's peaks (`peaks`, `rate` a second; a clip
    /// with none yet is not counted) times the gain it is heard at, through its fades, added up.
    public static func peak(_ p: Project, from: Double, to: Double, edits: [String: ClipEdit],
                            peaks: (String) -> Peaks?, rate: Double) -> (left: Double, right: Double) {
        var (l, r) = (0.0, 0.0)
        let (a, b) = (min(from, to), max(from, to))
        func add(key: String, at start: Double, length: Double, inS: Double, speed: Double, fadeIn: Double, fadeOut: Double,
                 level: SoundLevel) {
            let (s, e) = (max(a, start), min(b, start + length))
            guard s <= e, b >= start, a < start + length, let pk = peaks(key) else { return }
            let gain = Double((edits[key] ?? ClipEdit()).volume(with: level))
            guard gain > 0 else { return }
            let fade = max(Project.faded(at: s - start, length: length, fadeIn: fadeIn, fadeOut: fadeOut),
                           Project.faded(at: e - start, length: length, fadeIn: fadeIn, fadeOut: fadeOut))
            let (pl, pr) = pk.most(inS + (s - start) * speed, inS + (e - start) * speed, rate: rate)
            l += pl * gain * fade
            r += pr * gain * fade
        }
        for (it, start) in zip(p.items, p.starts) where it.kind == .video && !it.soundApart {
            add(key: it.key, at: start, length: it.duration, inS: it.inS, speed: it.speed, fadeIn: it.fadeIn, fadeOut: it.fadeOut,
                level: it.level)
        }
        for s in p.sounds {
            add(key: s.key, at: s.atS, length: s.duration, inS: s.inS, speed: s.speed, fadeIn: s.fadeIn, fadeOut: s.fadeOut,
                level: s.level)
        }
        for o in p.overlays where o.kind == .video && !o.soundApart {
            add(key: o.key, at: o.atS, length: o.duration, inS: o.inS, speed: o.speed, fadeIn: o.fadeIn, fadeOut: o.fadeOut,
                level: o.level)
        }
        return (l, r)
    }
}
