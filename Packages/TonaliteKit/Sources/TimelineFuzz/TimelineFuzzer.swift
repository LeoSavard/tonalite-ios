// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A fuzz run (docs/TESTING.md, "The engine"): a seed's changes made one after another to an empty timeline (or to one
// already crowded: `start`, the changes that make it, `TimelineGenerator.crowded`), the rules
// (TimelineInvariants.swift) checked after each; at the first one broken, the run stops and its changes are shrunk to
// the fewest that still break that rule, by taking them out in halves, quarters, and so on down to one at a time
// (Zeller and Hildebrandt's delta debugging, "Simplifying and Isolating Failure-Inducing Input", IEEE TSE 28(2),
// 2002). A failure says its seed, the rule, the step, and the shrunk changes as Swift to paste into a test. Plain
// Swift, tested on Linux.

import Cut
import Foundation

public struct FuzzFailure: Error, Sendable, CustomStringConvertible {
    public let seed: UInt64
    public let steps: Int
    /// The change at which the rule broke, counted from 1.
    public let step: Int
    public let violation: Violation
    /// The changes up to and including that one (those the run began with first), and the fewest of them found that
    /// still break the rule.
    public let ops: [TimelineOp]
    public let shrunk: [TimelineOp]
    /// What the run began from, as `TONALITE_FUZZ_START` names it: `empty`, or `crowded`.
    public var start = "empty"
    /// The tests that run it again (`dev/test -only-testing:`).
    public var tests = "FuzzTests"

    public init(seed: UInt64, steps: Int, step: Int, violation: Violation, ops: [TimelineOp], shrunk: [TimelineOp],
                start: String = "empty", tests: String = "FuzzTests") {
        (self.seed, self.steps, self.step, self.violation) = (seed, steps, step, violation)
        (self.ops, self.shrunk, self.start, self.tests) = (ops, shrunk, start, tests)
    }

    public var description: String {
        var lines = ["timeline fuzz: seed \(seed)\(start == "empty" ? "" : ", from a \(start) timeline,") broke “\(violation.rule)” at step \(step) of \(steps)",
                     "  \(violation.detail)",
                     "the shortest sequence found that breaks it (\(shrunk.count) of \(ops.count) changes):"]
        lines += shrunk.map { "  \($0.swift)," }
        lines.append("again: TONALITE_FUZZ_SEED=\(seed) TONALITE_FUZZ_STEPS=\(steps) TONALITE_FUZZ_START=\(start) dev/test -only-testing:\(tests)")
        return lines.joined(separator: "\n")
    }
}

public enum TimelineFuzzer {
    /// More to check after a change: the change, the timeline before it and after.
    public typealias Extra = @Sendable (TimelineOp, Project, Project) -> [Violation]

    /// The timeline a run begins from: as it is made, with nothing in it.
    public static func empty() -> Project { Project(id: "pfuzz", name: "Fuzz") }

    /// `steps` changes from `seed`, each checked: the timeline at the end, or the first rule broken with its changes
    /// shrunk. `start`: changes made first, checked as the others are, for a run that begins from a timeline already
    /// full (`TimelineGenerator.crowded`); step 0 is theirs. `trace` prints each change before it is made, for a run
    /// that dies rather than breaks a rule.
    public static func run(seed: UInt64, steps: Int, world: FuzzWorld = .standard, start: [TimelineOp] = [],
                           trace: Bool = false, extra: Extra? = nil) -> Result<Project, FuzzFailure> {
        var random = FuzzRandom(seed: seed)
        var p = empty()
        var ops: [TimelineOp] = []
        let named = start.isEmpty ? "empty" : "crowded"
        func made(_ op: TimelineOp, step: Int) -> FuzzFailure? {
            if trace { print("fuzz \(seed) step \(step): \(op.swift)") }
            ops.append(op)
            let before = p
            op.apply(to: &p, world: world)
            guard let violation = broken(op, before, p, world: world, roundTrip: true, extra: extra).first else { return nil }
            let shrunk = shrink(ops, rule: violation.rule, world: world, extra: extra)
            return FuzzFailure(seed: seed, steps: steps, step: step, violation: violation, ops: ops, shrunk: shrunk, start: named)
        }
        for op in start {
            if let failure = made(op, step: 0) { return .failure(failure) }
        }
        for step in 1...max(steps, 1) {
            if let failure = made(TimelineGenerator.op(&random, p, world: world), step: step) { return .failure(failure) }
        }
        return .success(p)
    }

    /// The timeline `ops` make of an empty one, with nothing checked.
    public static func build(_ ops: [TimelineOp], world: FuzzWorld = .standard) -> Project {
        var p = empty()
        for op in ops { op.apply(to: &p, world: world) }
        return p
    }

    /// The first rule `ops` break, made one after another from an empty timeline, and at which change (from 1).
    public static func replay(_ ops: [TimelineOp], world: FuzzWorld = .standard, extra: Extra? = nil) -> (step: Int, violation: Violation)? {
        var p = empty()
        for (n, op) in ops.enumerated() {
            let before = p
            op.apply(to: &p, world: world)
            if let v = broken(op, before, p, world: world, roundTrip: true, extra: extra).first { return (n + 1, v) }
        }
        return nil
    }

    static func broken(_ op: TimelineOp, _ before: Project, _ after: Project, world: FuzzWorld, roundTrip: Bool,
                       extra: Extra?) -> [Violation] {
        TimelineInvariants.check(after, world: world, roundTrip: roundTrip)
            + TimelineInvariants.check(step: op, from: before, to: after, world: world)
            + (extra?(op, before, after) ?? [])
    }

    /// Whether `ops` break `rule` at any change.
    static func breaks(_ ops: [TimelineOp], rule: String, world: FuzzWorld, extra: Extra?) -> Bool {
        var p = empty()
        for op in ops {
            let before = p
            op.apply(to: &p, world: world)
            if broken(op, before, p, world: world, roundTrip: rule == "round trip", extra: extra).contains(where: { $0.rule == rule }) { return true }
        }
        return false
    }

    /// The fewest of `ops` found that still break `rule`, looked for no longer than `seconds`.
    public static func shrink(_ ops: [TimelineOp], rule: String, world: FuzzWorld = .standard, extra: Extra? = nil,
                              seconds: Double = 20) -> [TimelineOp] {
        minimise(ops, seconds: seconds) { breaks($0, rule: rule, world: world, extra: extra) }
    }

    /// As `minimise(_:seconds:fails:)`, for a check that waits (a composition made of the timeline, on a Mac).
    public static func minimise<T>(_ steps: [T], seconds: Double = 20, fails: ([T]) async -> Bool) async -> [T] {
        let deadline = Date().addingTimeInterval(seconds)
        var kept = steps
        var chunk = max(kept.count / 2, 1)
        while Date() < deadline {
            var removed = false
            var start = 0
            while start < kept.count, Date() < deadline {
                var without = kept
                without.removeSubrange(start..<min(start + chunk, kept.count))
                if !without.isEmpty, await fails(without) {
                    kept = without
                    removed = true
                } else {
                    start += chunk
                }
            }
            if chunk == 1 && !removed { break }
            chunk = max(chunk / 2, 1)
        }
        return kept
    }

    /// The fewest of `steps` found for which `fails` still holds: taken out in halves, then quarters, down to one at a
    /// time, until none can go or `seconds` have passed.
    public static func minimise<T>(_ steps: [T], seconds: Double = 20, fails: ([T]) -> Bool) -> [T] {
        let deadline = Date().addingTimeInterval(seconds)
        var kept = steps
        var chunk = max(kept.count / 2, 1)
        while Date() < deadline {
            var removed = false
            var start = 0
            while start < kept.count, Date() < deadline {
                var without = kept
                without.removeSubrange(start..<min(start + chunk, kept.count))
                if !without.isEmpty, fails(without) {
                    kept = without
                    removed = true
                } else {
                    start += chunk
                }
            }
            if chunk == 1 && !removed { break }
            chunk = max(chunk / 2, 1)
        }
        return kept
    }
}
