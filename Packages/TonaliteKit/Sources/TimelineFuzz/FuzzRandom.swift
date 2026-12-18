// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The fuzz tests' dice (docs/TESTING.md): one seed gives one sequence, on a Mac and on Linux alike, so a failure is
// found again from its seed. SplitMix64 (Steele, Lea and Flood 2014, NOTICE), and the few draws the generator needs,
// made from its bits here rather than by the standard library, whose way of turning bits into a number in a range may
// change between versions. Plain Swift, tested on Linux.

import Foundation

public struct FuzzRandom: RandomNumberGenerator, Sendable {
    private var state: UInt64

    public init(seed: UInt64) { state = seed }

    public mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    /// From 0 up to, not including, 1.
    public mutating func unit() -> Double { Double(next() >> 11) * 0x1p-53 }

    /// A whole number of `range`.
    public mutating func int(_ range: ClosedRange<Int>) -> Int {
        let span = UInt64(range.upperBound - range.lowerBound) + 1
        return range.lowerBound + Int(next() % span)
    }

    public mutating func double(_ range: ClosedRange<Double>) -> Double {
        range.lowerBound + unit() * (range.upperBound - range.lowerBound)
    }

    /// True `share` of the time.
    public mutating func chance(_ share: Double) -> Bool { unit() < share }

    /// One of `choices` (which must not be empty).
    public mutating func pick<T>(_ choices: [T]) -> T { choices[int(0...(choices.count - 1))] }

    /// One of `choices` by its weight.
    public mutating func weighted<T>(_ choices: [(Int, T)]) -> T {
        let total = choices.reduce(0) { $0 + $1.0 }
        var n = int(0...(total - 1))
        for (weight, value) in choices {
            if n < weight { return value }
            n -= weight
        }
        return choices[choices.count - 1].1
    }

    /// Some of `0..<count`, each with one chance in two, in order.
    public mutating func some(of count: Int) -> [Int] { (0..<max(count, 0)).filter { _ in chance(0.5) } }
}
