// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A timeline's history under random changes (History's `VersionTree<Project>`; docs/TESTING.md, "The engine"): each
// change is kept as the timeline's page keeps it (App/Tonalite/VideoLibrary.swift's `record`: what is set before the
// first piece goes into the original, the rest is committed from the head as a checkpoint of the session), and now and
// then an earlier version is opened, named, marked as exported, or the later ones deleted. The rules:
//   tree     the original first, each version after its parent, ids unique, the head one of them.
//   state    every version holds exactly the timeline it was given when it was made or last folded into, however
//            many versions were made, folded, squashed or deleted since; opening it gives that timeline back.
//   words    every version has a name of a few words; "Changed", History's word for a change it cannot name, only
//            where a version holds what its parent holds.
//   file     written and read again, the tree is equal to itself.

import Cut
import Foundation
import History
import Testing
import TimelineFuzz

enum HistoryFuzz {
    typealias Tree = VersionTree<Project>

    /// What happens to the history after a change is kept.
    enum After: Equatable {
        case nothing
        /// The version this share of the way down the list, opened.
        case open(Double)
        case name(Double, String)
        case exported
        case deleteAfter(Double)
        /// The app closed and opened again: another editing session.
        case newSession
    }

    struct Step {
        let op: TimelineOp
        /// How long after the change before it this one was kept.
        let seconds: Double
        /// A checkpoint, or a save the person asked for.
        let checkpoint: Bool
        let after: After

        var swift: String { "(\(op.swift), \(seconds) s later, \(checkpoint ? "a checkpoint" : "a save"), then \(after))" }
    }

    static func steps(seed: UInt64, count: Int, world: FuzzWorld = .standard) -> [Step] {
        var random = FuzzRandom(seed: seed)
        var other = FuzzRandom(seed: seed ^ 0x4849_5354_4F52_5921)
        var p = TimelineFuzzer.empty()
        return (0..<count).map { _ in
            let op = TimelineGenerator.op(&random, p, world: world)
            op.apply(to: &p, world: world)
            let after: After = switch other.int(0...39) {
            case 0, 1: .open(other.unit())
            case 2: .name(other.unit(), other.pick(["Rough cut", "  ", "Sent to Léo"]))
            case 3: .exported
            case 4: other.chance(0.3) ? .deleteAfter(other.unit()) : .nothing
            case 5: .newSession
            default: .nothing
            }
            // Mostly within a step's three minutes, sometimes past them.
            return Step(op: op, seconds: other.pick([0.5, 2, 2, 10, 60, 200, 4000]), checkpoint: !other.chance(0.1), after: after)
        }
    }

    /// The first rule `steps` break, and at which step (from 1).
    static func replay(_ steps: [Step], world: FuzzWorld = .standard) -> (step: Int, violation: Violation)? {
        var p = TimelineFuzzer.empty()
        var tree = Tree(original: p)
        var held: [String: Project] = [Tree.original: p]
        var now = Date(timeIntervalSince1970: 1_797_500_000)
        var session = 1
        for (n, step) in steps.enumerated() {
            func broke(_ rule: String, _ detail: String) -> (Int, Violation) { (n + 1, Violation(rule, detail)) }
            step.op.apply(to: &p, world: world)
            now += step.seconds
            if tree.head == Tree.original, tree.children(of: tree.head).isEmpty, p.items.isEmpty, p.sounds.isEmpty, p.overlays.isEmpty {
                tree.replaceOriginal(p)
                held[Tree.original] = p
            } else {
                let headBefore = tree.head
                switch tree.commit(p, base: tree.head, checkpoint: step.checkpoint, session: "s\(session)", now: now) {
                case .unchanged:
                    break
                case .amended:
                    if tree.head != headBefore { return broke("state", "a change folded into the head moved the head") }
                    held[tree.head] = p
                case .undone:
                    held[headBefore] = nil
                case .added:
                    if held[tree.head] != nil { return broke("tree", "a new version took the id of another") }
                    held[tree.head] = p
                }
                if tree.headNode.recipe != p { return broke("state", "the head does not hold the timeline just kept") }
            }
            switch step.after {
            case .nothing:
                break
            case .open(let share):
                let node = tree.nodes[min(Int(share * Double(tree.nodes.count)), tree.nodes.count - 1)]
                guard let opened = tree.checkout(node.id) else { return broke("state", "a version would not open") }
                if opened != held[node.id] { return broke("state", "opened, version \(node.id) is not the timeline it was given") }
                p = opened
            case .name(let share, let name):
                tree.setLabel(tree.nodes[min(Int(share * Double(tree.nodes.count)), tree.nodes.count - 1)].id, name)
            case .exported:
                tree.markExported()
            case .deleteAfter(let share):
                let node = tree.nodes[min(Int(share * Double(tree.nodes.count)), tree.nodes.count - 1)]
                let gone = tree.after(node.id).map(\.id)
                let deleted = tree.deleteAfter(node.id)
                if deleted.count != gone.count || gone.contains(where: { tree.node($0) != nil }) { return broke("tree", "later versions deleted, some stayed") }
                for id in gone { held[id] = nil }
                guard tree.head == node.id, let opened = tree.checkout(node.id) else { return broke("tree", "the version kept is not the head") }
                p = opened
            case .newSession:
                session += 1
            }
            // The head at each step; the whole tree (a few hundred versions at most) every twentieth, after versions
            // are deleted, and at the end, which is where a sequence being shrunk is judged.
            var whole = (n + 1) % 20 == 0 || n == steps.count - 1
            if case .deleteAfter = step.after { whole = true }
            if let v = check(tree, held: held, headOnly: !whole) { return (n + 1, v) }
            // Its file, halfway and at the end (a third of a second for three hundred versions).
            if n + 1 == steps.count / 2 || n == steps.count - 1 {
                guard let data = try? JSONEncoder().encode(tree), let back = try? JSONDecoder().decode(Tree.self, from: data) else {
                    return broke("file", "the history is not written or not read")
                }
                if back != tree { return broke("file", "the history read again is not the one written") }
            }
        }
        return nil
    }

    static func check(_ tree: Tree, held: [String: Project], headOnly: Bool = false) -> Violation? {
        guard let first = tree.nodes.first, first.id == Tree.original, first.parent == nil, first.kind == .original else {
            return Violation("tree", "the first version is not the original")
        }
        guard let head = tree.node(tree.head) else { return Violation("tree", "the head is no version") }
        var seen = Set<String>()
        for node in headOnly ? [head] : tree.nodes {
            if !headOnly {
                if let parent = node.parent {
                    guard seen.contains(parent) else { return Violation("tree", "version \(node.id) comes before its parent, or has none") }
                } else if node.id != Tree.original {
                    return Violation("tree", "version \(node.id) has no parent")
                }
                guard seen.insert(node.id).inserted else { return Violation("tree", "two versions share the id \(node.id)") }
            }
            guard let was = held[node.id] else { return Violation("state", "version \(node.id) was never made") }
            if node.recipe != was { return Violation("state", "version \(node.id) no longer holds the timeline it was given") }
            if let parent = node.parent.flatMap(tree.node) {
                let said = TimelineStep.summary(from: parent.recipe, to: node.recipe)
                if said.isEmpty { return Violation("words", "version \(node.id) has no name") }
                if said == "Changed", parent.recipe != node.recipe { return Violation("words", "version \(node.id) is only “Changed”") }
            }
        }
        return nil
    }

    /// A seed's run: nil, or the failure in words, with the fewest steps found that still break the rule.
    static func run(seed: UInt64, steps count: Int) -> String? {
        let all = steps(seed: seed, count: count)
        guard let found = replay(all) else { return nil }
        let shrunk = TimelineFuzzer.minimise(Array(all.prefix(found.step))) { replay($0)?.violation.rule == found.violation.rule }
        return (["history fuzz: seed \(seed) broke “\(found.violation.rule)” at step \(found.step) of \(count)", "  \(found.violation.detail)",
                 "the shortest sequence found that breaks it (\(shrunk.count) of \(found.step) steps):"]
            + shrunk.map { "  \($0.swift)" }
            + ["again: TONALITE_FUZZ_SEED=\(seed) TONALITE_FUZZ_STEPS=\(count) dev/test -only-testing:FuzzTests"]).joined(separator: "\n")
    }
}

@Test(arguments: Fuzz.seeds)
func aTimelinesHistoryGivesBackEveryVersionAsItWas(seed: UInt64) {
    if let failure = HistoryFuzz.run(seed: seed, steps: Fuzz.steps) { Issue.record(Comment(rawValue: failure)) }
}

/// Past its three hundred versions the tree squashes the oldest plain ones; what is left still holds what it held.
@Test func aLongHistoryIsSquashedWithoutLosingAVersionsState() {
    if let failure = HistoryFuzz.run(seed: 300, steps: 1200) { Issue.record(Comment(rawValue: failure)) }
}
