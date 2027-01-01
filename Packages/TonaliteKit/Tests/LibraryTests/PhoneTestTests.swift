// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The phone's own test (Library's PhoneTest): its plans, what was answered, and what the report says of both.

import Foundation
import Library
import Testing

@Suite struct PhoneTestTests {
    typealias Step = PhoneTestPlan.Step
    private func step(_ id: String, _ title: String? = nil) -> Step {
        Step(id: id, kind: .try, title: title ?? id, lines: ["Do it."], asks: [.init(id: "ok", text: "Was it right?", choices: ["Yes", "No"])])
    }
    private func folder() throws -> URL {
        let f = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: f, withIntermediateDirectories: true)
        return f
    }

    /// The app's own plan, as it ships.
    private static let own = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("App/Tonalite/Resources/phone-test.json")

    @Test func theAppsOwnPlanIsSound() throws {
        let (plan, unread) = PhoneTestPlan.read([Self.own])
        #expect(unread.isEmpty && plan.steps.count > 10)
        #expect(Set(plan.steps.map(\.id)).count == plan.steps.count)
        for s in plan.steps {
            #expect(!s.asks.isEmpty && !s.lines.isEmpty, "\(s.id) says or asks nothing")
            #expect(Set(s.asks.map(\.id)).count == s.asks.count, "\(s.id) asks two things under one id")
            for a in s.asks { #expect(a.choices.count >= 2 && Set(a.choices).count == a.choices.count, "\(s.id)'s \(a.id) has no choice") }
            // A line on the screen is read at a glance: fifteen words at most.
            for l in s.lines + s.asks.map(\.text) { #expect(l.split(separator: " ").count <= 15, "\(s.id): \(l)") }
            if let o = s.open {
                #expect(o.lens.map { ["main", "telephoto", "ultraWide", "front"].contains($0) } ?? true, "\(s.id)'s lens")
                #expect(o.mode.map { ["single", "bracket", "burst", "low-light", "panorama"].contains($0) } ?? true, "\(s.id)'s mode")
            }
        }
    }

    @Test func aPlanInFilesAddsToTheAppsAndStandsOverIt() throws {
        let f = try folder(), a = f.appendingPathComponent("a.json"), b = f.appendingPathComponent("b.json"), bad = f.appendingPathComponent("bad.json")
        try JSONEncoder().encode(PhoneTestPlan(steps: [step("one"), step("two")])).write(to: a)
        try JSONEncoder().encode(PhoneTestPlan(steps: [step("three"), step("one", "One, again")])).write(to: b)
        try Data("{\"steps\": 3}".utf8).write(to: bad)
        let (plan, unread) = PhoneTestPlan.read([a, bad, b])
        #expect(plan.steps.map(\.id) == ["one", "two", "three"] && plan.steps[0].title == "One, again")
        #expect(unread == ["bad.json"])
    }

    @Test func theNextStepIsTheFirstNotAnsweredThenOnePassedOver() {
        let steps = ["a", "b", "c", "d"].map { step($0) }
        var said = PhoneTestAnswers()
        #expect(said.next(after: nil, in: steps)?.id == "a")
        said.answers["a"] = .init(at: .now, build: "", skipped: true)
        said.answers["b"] = .init(at: .now, build: "")
        #expect(said.next(after: "a", in: steps)?.id == "c")
        // Started at the last: round to those before it.
        said.answers["d"] = .init(at: .now, build: "")
        #expect(said.next(after: "d", in: steps)?.id == "c")
        said.answers["c"] = .init(at: .now, build: "")
        #expect(said.next(after: "c", in: steps)?.id == "a")
        // The one just passed over is not asked again at once.
        #expect(said.next(after: "a", in: steps) == nil)
        #expect(said.answered("b") && !said.answered("a") && !said.answered("none"))
    }

    @Test func whatWasAnsweredIsKeptAndSaidInTheReport() throws {
        let file = try folder().appendingPathComponent("Tests/answers.json")
        #expect(PhoneTestAnswers.read(file) == PhoneTestAnswers() && PhoneTestAnswers().text(.init(steps: [step("a")])).isEmpty)
        let at = Date(timeIntervalSince1970: 1_798_750_000)
        var said = PhoneTestAnswers()
        said.answers["a"] = .init(at: at, build: "Version 1", chosen: ["ok": "No"], note: "It stuttered.", seen: ["shot low-light-1"])
        var run = PhoneTestAnswers.Run(at: at, build: "Version 1")
        run.checks = [.init(name: "Changing lens", what: "1× to 4×", passed: true, seconds: 0.5), .init(name: "Changing lens", what: "4× to 1×", passed: true, seconds: 0.7),
                      .init(name: "Changing lens", what: "1× to front", passed: false, said: "no picture in 6 s")]
        run.checks.append(.init(name: "Memory", what: "after", passed: true, said: "71 MB before, 109 after"))
        run.doing = "Burst"
        said.began(run)
        try said.write(file)
        #expect(PhoneTestAnswers.read(file) == said)
        let text = said.text(.init(steps: [step("a", "Low light"), step("b")]))
        for part in ["never ended: the app stopped in \"Burst\"", "FAIL Changing lens: 2 of 3, 0.70 s, 0.70 at most", "1× to front: no picture in 6 s", "ok   Memory: 1 of 1, 71 MB before, 109 after",
                     "Low light (a, ", "Was it right? No", "Note: It stuttered.", "shot low-light-1", "Not yet: b"] {
            #expect(text.contains(part), "the report lacks \(part):\n\(text)")
        }
    }

    @Test func fiveRunsAreKept() {
        var said = PhoneTestAnswers()
        for k in 0..<8 { said.began(.init(at: Date(timeIntervalSince1970: Double(k)), build: "\(k)")) }
        #expect(said.runs.map(\.build) == ["3", "4", "5", "6", "7"])
    }
}
