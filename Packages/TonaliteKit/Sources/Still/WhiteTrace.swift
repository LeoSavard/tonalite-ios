// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The white the camera chose by itself, as it moved over the last seconds: whether it has settled before a shot holds
// it, and what the shot's notes say of it (docs/PHOTO-MODE.md, "Low light"). Plain Swift, tested on Linux.

import Foundation

public struct WhiteTrace: Sendable {
    /// The gains of the camera's red, green and blue at a time (the host clock).
    public struct Reading: Sendable, Equatable {
        public var t: Double
        public var red: Double
        public var green: Double
        public var blue: Double

        public init(t: Double, red: Double, green: Double, blue: Double) { (self.t, self.red, self.green, self.blue) = (t, red, green, blue) }

        /// How far another white is from this one: the most red or blue, each against green, changed by (0.1: a tenth).
        public func apart(_ o: Reading) -> Double {
            guard green > 0, o.green > 0, red > 0, blue > 0, o.red > 0, o.blue > 0 else { return .infinity }
            func change(_ a: Double, _ b: Double) -> Double { max(a / b, b / a) - 1 }
            return max(change(red / green, o.red / o.green), change(blue / green, o.blue / o.green))
        }
    }

    /// How long what was read is kept, seconds.
    public static let keeps = 10.0
    /// Settled: moved by no more than this share over this long.
    public static let still = (share: 0.02, seconds: 0.4)

    public private(set) var readings: [Reading] = []

    public init() {}

    /// A reading, told when the white changes; the one in force before what is let go is kept.
    public mutating func add(_ r: Reading) {
        if let last = readings.last, r.t < last.t { return }
        readings.append(r)
        while readings.count > 2, readings[1].t < r.t - Self.keeps { readings.removeFirst() }
    }

    /// The most the white was from its last over the `seconds` before `now`; nil with none read, or none that far back.
    public func moved(over seconds: Double, before now: Double) -> Double? {
        guard let last = readings.last(where: { $0.t <= now }), let first = readings.first, first.t <= now - seconds else { return nil }
        // The one in force as the span began, and every one since.
        let from = readings.lastIndex { $0.t <= now - seconds } ?? 0
        return readings[from...].filter { $0.t <= now }.map { last.apart($0) }.max()
    }

    /// Whether it has stopped moving. Watched for less long than that: not known to have.
    public func settled(at now: Double) -> Bool { moved(over: Self.still.seconds, before: now).map { $0 <= Self.still.share } ?? false }

    /// For a shot's notes: the white as it is held, how it moved before, and how long it was waited for.
    /// `kelvin`: the colour temperature the camera gives those gains, where it does.
    public func said(at now: Double, waited: Double = 0, kelvin: Double? = nil) -> String? {
        guard let last = readings.last(where: { $0.t <= now }) else { return nil }
        var out = String(format: "white: red %.2f, green %.2f, blue %.2f", last.red, last.green, last.blue)
        if let kelvin, kelvin.isFinite { out += String(format: " (%.0f K)", kelvin) }
        let over = min(3, now - (readings.first?.t ?? now))
        if over >= 0.1, let m = moved(over: over, before: now), m.isFinite {
            out += String(format: ", moved by %.0f %% at most over the %.1f s before", 100 * m, over)
        } else {
            out += ", not watched before"
        }
        if waited >= 0.05 { out += String(format: "; waited for %.1f s", waited) + (settled(at: now) ? "" : " and not settled") }
        return out
    }
}
