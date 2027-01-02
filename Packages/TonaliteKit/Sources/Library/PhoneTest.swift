// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// What is to be tried on the phone itself, and what was answered (the owner, 2026-12-31: "Is it possible to run a stress test or
// a guided test on the phone directly instead of in a simulator?"; docs/PHONE-TEST.md). A plan is a JSON file: the app's own,
// and any put beside the answers in Files, so that a question is asked without a new build. The answers and the runs are one file
// there, and a part of the report. No web counterpart.

import Foundation

/// What is to be tried or answered, in order.
public struct PhoneTestPlan: Codable, Equatable, Sendable {
    public var steps: [Step]

    public init(steps: [Step]) { self.steps = steps }

    public struct Step: Codable, Equatable, Identifiable, Sendable {
        /// `try`: done by hand, then answered. `question`: answered alone.
        public enum Kind: String, Codable, Sendable { case `try`, question }

        public var id: String
        public var kind: Kind
        public var title: String
        /// What to do, one thing a line; of a question, what it is about.
        public var lines: [String]
        public var asks: [Ask]
        /// What the app opens, set as the step needs it; nil, the person goes there.
        public var open: Open?
        /// The app takes the shots itself while the person holds the phone.
        public var takes: Takes?
        /// When it was first asked (`2026-12-29`).
        public var since: String?

        public init(id: String, kind: Kind, title: String, lines: [String], asks: [Ask], open: Open? = nil, takes: Takes? = nil, since: String? = nil) {
            (self.id, self.kind, self.title, self.lines) = (id, kind, title, lines)
            (self.asks, self.open, self.takes, self.since) = (asks, open, takes, since)
        }
    }

    /// One thing asked, and what may be answered: one of them.
    public struct Ask: Codable, Equatable, Identifiable, Sendable {
        public var id: String
        public var text: String
        public var choices: [String]

        public init(id: String, text: String, choices: [String]) { (self.id, self.text, self.choices) = (id, text, choices) }
    }

    /// A camera's screen, and for the photo camera what it is set to; what is nil stays as the person has it.
    public struct Open: Codable, Equatable, Sendable {
        public enum Screen: String, Codable, Sendable { case photo, video }
        public var screen: Screen
        /// The lens's name (`main`, `telephoto`, `ultraWide`, `front`).
        public var lens: String?
        /// `single`, `bracket`, `burst`, `low-light` or `panorama`.
        public var mode: String?
        public var depth: Bool?
        public var horizon: Bool?

        public init(screen: Screen, lens: String? = nil, mode: String? = nil, depth: Bool? = nil, horizon: Bool? = nil) {
            (self.screen, self.lens, self.mode, self.depth, self.horizon) = (screen, lens, mode, depth, horizon)
        }
    }

    /// `each` low light photos with each of `steady`, the ways iOS may steady the frames (`off`: none).
    public struct Takes: Codable, Equatable, Sendable {
        public var each: Int
        public var steady: [String]

        public init(each: Int, steady: [String]) { (self.each, self.steady) = (each, steady) }
    }

    /// The app's own plan and those put in Files, in that order; of two steps with one id the later stands, in the first's place.
    /// A file that cannot be read is left out and named.
    public static func read(_ files: [URL]) -> (plan: PhoneTestPlan, unread: [String]) {
        var steps: [Step] = [], unread: [String] = []
        for file in files {
            guard let data = try? Data(contentsOf: file), let plan = try? JSONDecoder().decode(PhoneTestPlan.self, from: data) else {
                unread.append(file.lastPathComponent)
                continue
            }
            for step in plan.steps {
                if let at = steps.firstIndex(where: { $0.id == step.id }) { steps[at] = step } else { steps.append(step) }
            }
        }
        return (PhoneTestPlan(steps: steps), unread)
    }
}

/// What was answered, and how the app's own runs went.
public struct PhoneTestAnswers: Codable, Equatable, Sendable {
    public struct Answer: Codable, Equatable, Sendable {
        public var at: Date
        public var build: String
        /// What was chosen, by the asked thing's id.
        public var chosen: [String: String]
        public var note: String
        /// Passed over, for now.
        public var skipped: Bool
        /// What the app noted itself: the shots it took.
        public var seen: [String]

        public init(at: Date, build: String, chosen: [String: String] = [:], note: String = "", skipped: Bool = false, seen: [String] = []) {
            (self.at, self.build, self.chosen, self.note, self.skipped, self.seen) = (at, build, chosen, note, skipped, seen)
        }
    }

    /// The camera, or the drive, tried by the app itself.
    public struct Run: Codable, Equatable, Sendable {
        /// `drive`; nil, the camera.
        public var subject: String?
        public var at: Date
        public var build: String
        public var checks: [Check] = []
        /// What was under way, kept before each thing is tried: what the app stopped in, if it did.
        public var doing: String?
        /// How it ended: "done", or why before.
        public var ended: String?
        /// The names of the shots it took, until they are deleted.
        public var shots: [String] = []

        public init(at: Date, build: String, subject: String? = nil) { (self.at, self.build, self.subject) = (at, build, subject) }

        /// The checks of one kind, as one: how many passed, their times, what went wrong.
        public var summary: [Summary] {
            var names: [String] = []
            for c in checks where !names.contains(c.name) { names.append(c.name) }
            return names.map { name in
                let mine = checks.filter { $0.name == name }
                return Summary(name: name, passed: mine.count(where: \.passed), of: mine.count, seconds: mine.filter(\.passed).compactMap(\.seconds).sorted(),
                               wrong: mine.filter { !$0.passed }.map { $0.what + ": " + $0.said },
                               found: mine.count == 1 && mine[0].passed && mine[0].seconds == nil && !mine[0].said.isEmpty ? mine[0].said : nil)
            }
        }
    }

    public struct Check: Codable, Equatable, Sendable {
        /// Its kind ("Changing lens"), and which one it was ("1× to 4×").
        public var name: String
        public var what: String
        public var passed: Bool
        public var seconds: Double?
        public var said: String

        public init(name: String, what: String, passed: Bool, seconds: Double? = nil, said: String = "") {
            (self.name, self.what, self.passed, self.seconds, self.said) = (name, what, passed, seconds, said)
        }
    }

    public struct Summary: Equatable, Sendable {
        public var name: String
        public var passed: Int
        public var of: Int
        public var seconds: [Double]
        public var wrong: [String]
        /// What the one check of its kind found, where that is not a time.
        public var found: String?

        /// "0.52 s, 0.71 at most"; nil where nothing was timed.
        public var times: String? {
            guard let most = seconds.last else { return nil }
            let middle = seconds[seconds.count / 2]
            return seconds.count == 1 ? String(format: "%.2f s", most) : String(format: "%.2f s, %.2f at most", middle, most)
        }
    }

    public var answers: [String: Answer] = [:]
    /// The latest last, five at most.
    public var runs: [Run] = []

    public init() {}

    // MARK: Where the person has got to

    /// Answered, not passed over.
    public func answered(_ id: String) -> Bool { answers[id].map { !$0.skipped } ?? false }

    /// The step to go to after `id` (from the start, nil): the next one neither answered nor passed over; then the first passed over,
    /// but for `id` itself.
    public func next(after id: String?, in steps: [PhoneTestPlan.Step]) -> PhoneTestPlan.Step? {
        let from = id.flatMap { i in steps.firstIndex { $0.id == i } }.map { $0 + 1 } ?? 0
        let order = Array(steps[from...]) + Array(steps[..<from])
        return order.first { answers[$0.id] == nil && $0.id != id } ?? order.first { answers[$0.id]?.skipped == true && $0.id != id }
    }

    public mutating func began(_ run: Run) { runs = Array((runs + [run]).suffix(5)) }

    // MARK: The file

    private static func coders() -> (JSONEncoder, JSONDecoder) {
        let (e, d) = (JSONEncoder(), JSONDecoder())
        (e.dateEncodingStrategy, d.dateDecodingStrategy) = (.iso8601, .iso8601)
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return (e, d)
    }

    /// Nothing answered yet where there is no file, or one that cannot be read.
    public static func read(_ file: URL) -> PhoneTestAnswers {
        (try? coders().1.decode(PhoneTestAnswers.self, from: Data(contentsOf: file))) ?? PhoneTestAnswers()
    }

    public func write(_ file: URL) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Self.coders().0.encode(self).write(to: file, options: .atomic)
    }

    // MARK: For the report

    /// All of it in words: the runs, then each step of `plan` that was answered, then how many were not.
    public func text(_ plan: PhoneTestPlan) -> String {
        guard !answers.isEmpty || !runs.isEmpty else { return "" }
        let day = ISO8601DateFormatter()
        var out = ""
        for run in runs {
            out += (run.subject == "drive" ? "The drive" : "The camera by itself") + ", \(day.string(from: run.at)), \(run.build): "
                + (run.ended ?? "never ended: the app stopped" + (run.doing.map { " in \"\($0)\"" } ?? "")) + "\n"
            for s in run.summary {
                out += "  \(s.passed == s.of ? "ok  " : "FAIL") \(s.name): \(s.passed) of \(s.of)" + ((s.times ?? s.found).map { ", " + $0 } ?? "") + "\n"
                for w in s.wrong { out += "       \(w)\n" }
            }
            for c in run.checks { out += "    \(c.passed ? "ok  " : "FAIL") \(c.name), \(c.what)" + (c.seconds.map { String(format: ", %.3f s", $0) } ?? "") + (c.said.isEmpty ? "" : ": " + c.said) + "\n" }
        }
        for step in plan.steps {
            guard let a = answers[step.id] else { continue }
            out += "\n\(step.title) (\(step.id), \(day.string(from: a.at)), \(a.build))" + (a.skipped ? ": passed over\n" : "\n")
            for ask in step.asks { if let c = a.chosen[ask.id] { out += "  \(ask.text) \(c)\n" } }
            for s in a.seen { out += "  \(s)\n" }
            if !a.note.isEmpty { out += "  Note: \(a.note)\n" }
        }
        let left = plan.steps.filter { answers[$0.id] == nil }
        if !left.isEmpty { out += "\nNot yet: " + left.map(\.id).joined(separator: ", ") + "\n" }
        return out
    }
}
