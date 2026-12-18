// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The timeline's model under every change a person can make, at random (docs/TESTING.md, "The engine"; the owner,
// 2026-12-17: "The goal is to break it before a user does"). A seed gives a sequence of changes (TimelineFuzz's
// generator); after each one the timeline must keep every rule written at the top of
// Sources/TimelineFuzz/TimelineInvariants.swift, and History must have words for the change. A failure prints its
// seed and the fewest changes found that still break the rule.
//
// - Every run: `Fuzz.seeds`, `Fuzz.steps` changes each from an empty timeline, and `Fuzz.crowdedSeeds` from one whose
//   lanes are all taken (`TimelineGenerator.crowded`); a few seconds.
// - A soak: TONALITE_FUZZ_STEPS=<changes a seed> and TONALITE_FUZZ_SEED=<the first seed> (the clock's where none is
//   given, printed), TONALITE_FUZZ_RUNS=<how many seeds, 1>, TONALITE_FUZZ_START=<empty or crowded; both where none
//   is given>. TONALITE_FUZZ_TRACE=1 prints each change before it is made, to find the one a crash died on. Through
//   `dev/test`, which hands them to the tests.

import Cut
import Foundation
import History
import Testing
import TimelineFuzz

enum Fuzz {
    static let environment = ProcessInfo.processInfo.environment
    /// The seeds of every run, and how many changes each makes.
    static let seeds: [UInt64] = Array(1...24)
    static let steps = 250
    /// The seeds of every run that begin from a crowded timeline.
    static let crowdedSeeds: [UInt64] = Array(101...112)

    static var askedSeed: UInt64? { environment["TONALITE_FUZZ_SEED"].flatMap { UInt64($0) } }
    static var askedSteps: Int? { environment["TONALITE_FUZZ_STEPS"].flatMap { Int($0) } }
    static var askedRuns: Int { max(environment["TONALITE_FUZZ_RUNS"].flatMap { Int($0) } ?? 1, 1) }
    static var trace: Bool { environment["TONALITE_FUZZ_TRACE"] == "1" }
    /// A soak was asked for.
    static var soak: Bool { askedSeed != nil || askedSteps != nil }
    /// The soak's seeds: from the one asked, or the clock's.
    static var soakSeeds: [UInt64] {
        let first = askedSeed ?? UInt64(Date().timeIntervalSince1970)
        return (0..<UInt64(askedRuns)).map { first &+ $0 }
    }
    static var soakSteps: Int { askedSteps ?? 2000 }
    /// What the soak's runs begin from: an empty timeline, a crowded one, or (none asked) each in turn.
    static var soakStarts: [Bool] {
        switch environment["TONALITE_FUZZ_START"] {
        case "empty": [false]
        case "crowded": [true]
        default: [false, true]
        }
    }

    /// What History calls a change (History's `TimelineStep`), which must say what the change was: the words each
    /// kind of change is known by. A change that left the timeline as it was has none.
    static let words: TimelineFuzzer.Extra = { op, before, after in
        guard before != after else { return [] }
        let said = TimelineStep.summary(from: before, to: after)
        if said.isEmpty { return [Violation("words", "History has no words for \(op.swift)")] }
        if said == "Changed" { return [Violation("words", "History calls \(op.swift) only “Changed”")] }
        let expected: [String] = switch op {
        case .addClip, .addPicture: ["added"]
        case .split: ["cut in two"]
        case .trim: ["trimmed"]
        case .move: ["moved"]
        case .remove, .removeChosen: ["removed"]
        case .speed: [" at "]
        case .fades, .soundFades, .overlayFades: ["Fades"]
        case .toggleSound: ["sound"]
        // Both edges asked for at once (the page's brackets move one at a time) can come to a move: the start put
        // where asked and the end, asked for before it, a frame after.
        case .trimSound(_, let start, let end): start != nil && end != nil ? ["Sound trimmed", "Sound moved"] : ["Sound trimmed"]
        case .moveSound: ["Sound moved"]
        case .removeSound: ["Sound removed"]
        case .itemToLane, .laneToStoryline: ["Clip", "Overlay"]
        case .addOverlay, .addTitle: ["Overlay added"]
        case .moveOverlay, .moveChosen, .compactLanes: ["moved"]
        case .trimOverlay(_, let start, let end): start != nil && end != nil ? ["Overlay trimmed", "Overlay moved"] : ["Overlay trimmed"]
        case .removeOverlay: ["Overlay removed"]
        case .overlaySpeed: ["Overlay at "]
        case .opacity: ["opacity"]
        case .title: ["Title changed"]
        case .transform(.item, _): ["placed", "cropped", "reset in the frame"]
        case .transform(.overlay, _): ["Overlay placed"]
        case .shape, .size: ["Frame "]
        case .rate: ["Frame rate"]
        case .encoding: ["Export settings"]
        case .rename: ["Renamed"]
        }
        let all: Bool = switch op {
        case .itemToLane, .laneToStoryline: true
        default: false
        }
        let named = all ? expected.allSatisfy(said.contains) : expected.contains(where: said.contains)
        return named ? [] : [Violation("words", "History calls \(op.swift) “\(said)”")]
    }

    /// One seed's run, its failure recorded with what it takes to find it again.
    @discardableResult
    static func run(_ seed: UInt64, steps: Int, crowded: Bool = false) -> Project? {
        switch TimelineFuzzer.run(seed: seed, steps: steps, start: crowded ? TimelineGenerator.crowded() : [], trace: trace, extra: words) {
        case .success(let p):
            return p
        case .failure(let failure):
            Issue.record(Comment(rawValue: failure.description))
            return nil
        }
    }
}

@Test(arguments: Fuzz.seeds)
func aTimelineKeepsItsRulesWhateverIsDoneToIt(seed: UInt64) {
    Fuzz.run(seed, steps: Fuzz.steps)
}

/// From a timeline whose lanes are all taken, over the storyline and under it: what a run from nothing seldom reaches.
@Test(arguments: Fuzz.crowdedSeeds)
func aCrowdedTimelineKeepsItsRulesWhateverIsDoneToIt(seed: UInt64) {
    Fuzz.run(seed, steps: Fuzz.steps, crowded: true)
}

/// The crowded start is what it says: every lane of both sides taken at one moment, and nothing broken in making it.
@Test func theCrowdedTimelineFillsEveryLane() {
    let ops = TimelineGenerator.crowded()
    #expect(TimelineFuzzer.replay(ops, extra: Fuzz.words) == nil)
    let p = TimelineFuzzer.build(ops)
    let at = 0.75
    let lanes = Set(p.overlays.filter { $0.atS <= at && at < $0.endS }.map(\.lane))
    #expect(lanes == Set(Project.lanes), "the lanes taken at \(at) s: \(lanes.sorted())")
    #expect(p.freeLane(from: 0, 0.5, 1) == nil && p.freeLane(from: -1, 0.5, 1) == nil)
    #expect(!p.sounds.isEmpty && p.items.contains { $0.kind == .picture })
}

/// The soak, when asked for: longer runs from other seeds, the history and the server's form with them.
@Test(.enabled(if: Fuzz.soak))
func aTimelineKeepsItsRulesThroughASoak() throws {
    for seed in Fuzz.soakSeeds {
        for crowded in Fuzz.soakStarts {
            print("timeline fuzz: soak, seed \(seed), \(Fuzz.soakSteps) changes from \(crowded ? "a crowded" : "an empty") timeline")
            guard let p = Fuzz.run(seed, steps: Fuzz.soakSteps, crowded: crowded) else { return }
            for v in ServerFuzz.roundTrip(p) { Issue.record(Comment(rawValue: "seed \(seed), \(Fuzz.soakSteps) changes: \(v)")) }
        }
        if let failure = HistoryFuzz.run(seed: seed, steps: Fuzz.soakSteps) { Issue.record(Comment(rawValue: failure)) }
    }
}

/// The shrinker itself: a sequence that breaks a rule is cut down to the changes that matter.
@Test func aFailingSequenceIsShrunkToTheChangesThatMatter() {
    // A made-up rule, broken once the storyline holds a clip cut in two and a title lies over it.
    let rule: TimelineFuzzer.Extra = { _, _, after in
        let halves = zip(after.items, after.items.dropFirst()).contains { $0.key == $1.key && $0.outS == $1.inS }
        return halves && after.overlays.contains { $0.kind == .title } ? [Violation("made up", "a cut clip under a title")] : []
    }
    var random = FuzzRandom(seed: 7)
    var p = TimelineFuzzer.empty()
    var ops: [TimelineOp] = []
    for _ in 0..<400 {
        let op = TimelineGenerator.op(&random, p, world: .standard)
        ops.append(op)
        op.apply(to: &p, world: .standard)
    }
    guard let found = TimelineFuzzer.replay(ops, extra: rule) else {
        Issue.record("400 changes never cut a clip under a title: the generator has changed, choose another seed")
        return
    }
    let shrunk = TimelineFuzzer.minimise(Array(ops.prefix(found.step))) { TimelineFuzzer.replay($0, extra: rule)?.violation.rule == "made up" }
    #expect(shrunk.count <= 4, "shrunk to \(shrunk.count) changes: \(shrunk.map(\.swift))")
    #expect(TimelineFuzzer.replay(shrunk, extra: rule)?.violation.rule == "made up")
    // As Swift, to paste into a test.
    #expect(TimelineOp.trim(item: 0, inS: 1.5, outS: nil).swift == ".trim(item: 0, inS: Optional(1.5), outS: nil)")
}

/// One seed, one sequence: a failure is found again from its seed.
@Test func aSeedGivesTheSameChangesEveryTime() {
    func changes(_ seed: UInt64) -> [TimelineOp] {
        var random = FuzzRandom(seed: seed)
        var p = TimelineFuzzer.empty()
        return (0..<120).map { _ in
            let op = TimelineGenerator.op(&random, p, world: .standard)
            op.apply(to: &p, world: .standard)
            return op
        }
    }
    #expect(changes(42) == changes(42))
    #expect(changes(42) != changes(43))
    // SplitMix64's published sequence for seed 0.
    var random = FuzzRandom(seed: 0)
    #expect(random.next() == 0xE220_A839_7B1D_CDAF && random.next() == 0x6E78_9E6A_A1B9_65F4)
}
