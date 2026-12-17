// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A fuzz run (docs/TESTING.md, "The engine"): a seed's changes made one after another to an empty timeline, the rules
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
    /// The changes up to and including that one, and the fewest of them found that still break the rule.
    public let ops: [TimelineOp]
    public let shrunk: [TimelineOp]

    public var description: String {
        var lines = ["timeline fuzz: seed \(seed) broke “\(violation.rule)” at step \(step) of \(steps)", "  \(violation.detail)",
                     "the shortest sequence found that breaks it (\(shrunk.count) of \(ops.count) changes):"]
        lines += shrunk.map { "  \($0.swift)," }
        lines.append("again: TONALITE_FUZZ_SEED=\(seed) TONALITE_FUZZ_STEPS=\(steps) dev/test -only-testing:FuzzTests")
        return lines.joined(separator: "\n")
    }
}

public enum TimelineFuzzer {
    /// More to check after a change: the change, the timeline before it and after.
    public typealias Extra = @Sendable (TimelineOp, Project, Project) -> [Violation]

    /// The timeline a run begins from: as it is made, with nothing in it.
    public static func empty() -> Project { Project(id: "pfuzz", name: "Fuzz") }

    /// `steps` changes from `seed`, each checked: the timeline at the end, or the first rule broken with its changes
    /// shrunk. `trace` prints each change before it is made, for a run that dies rather than breaks a rule.
    public static func run(seed: UInt64, steps: Int, world: FuzzWorld = .standard, trace: Bool = false,
                           extra: Extra? = nil) -> Result<Project, FuzzFailure> {
        var random = FuzzRandom(seed: seed)
        var p = empty()
        var ops: [TimelineOp] = []
        for step in 1...max(steps, 1) {
            let op = TimelineGenerator.op(&random, p, world: world)
            if trace { print("fuzz \(seed) step \(step): \(op.swift)") }
            ops.append(op)
            let before = p
            op.apply(to: &p, world: world)
            if let violation = broken(op, before, p, world: world, roundTrip: true, extra: extra).first {
                let shrunk = shrink(ops, rule: violation.rule, world: world, extra: extra)
                return .failure(FuzzFailure(seed: seed, steps: steps, step: step, violation: violation, ops: ops, shrunk: shrunk))
            }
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
