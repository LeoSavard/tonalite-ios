// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Settings, Test this phone (the owner, 2026-12-31: "Is it possible to run a stress test or a guided test on the phone directly
// instead of in a simulator?", then "sifting through those memories and including all the unanswered questions and tests in that
// test"; docs/PHONE-TEST.md): what is to be tried by hand, one thing after another, with what was asked about it, and the questions
// that only ask. The list is the app's own (Resources/phone-test.json) and any other JSON beside the answers in Files (On My
// iPhone, Tonalité, Tests). The camera tried by the app alone is PhoneTestRun.swift's; the page and what stands over the other
// screens, PhoneTestView.swift's. No web counterpart.

import Capture
import Foundation
import Library
import Observation

@MainActor
@Observable
final class PhoneTest {
    static let shared = PhoneTest()
    typealias Step = PhoneTestPlan.Step
    /// What the sheet says of a step: what to do, or what is asked about it.
    enum Page { case about, ask }

    private(set) var plan = PhoneTestPlan(steps: [])
    /// The plans in Files that could not be read.
    private(set) var unread: [String] = []
    private(set) var said = PhoneTestAnswers()
    /// The step being tried: its words stand over every screen until it is answered.
    private(set) var step: Step?
    /// The step the sheet is about, which page of it, and whether it is open.
    private(set) var shown: Step?
    private(set) var page = Page.about
    var sheetOpen = false
    /// What is done once the sheet has gone: a screen cannot open under it.
    @ObservationIgnored private var after: (@MainActor () -> Void)?
    /// The screens the test may stand over, the one in front last: the app's own, a camera's.
    private(set) var hosts: [String] = []
    /// What the app noted of the step being tried: the shots it took itself.
    @ObservationIgnored var seen: [String] = []

    /// In Files: On My iPhone, Tonalité, Tests.
    nonisolated static var folder: URL { Storage.documents.appendingPathComponent("Tests", isDirectory: true) }
    nonisolated private static var file: URL { folder.appendingPathComponent("answers.json") }

    nonisolated private static func plans() -> (plan: PhoneTestPlan, unread: [String]) {
        var others = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "json" && $0.lastPathComponent != file.lastPathComponent }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        #if DEBUG
        // The walk's own plan, which it cannot put in the app's Files (PhoneTestCrawl).
        if let given = UserDefaults.standard.string(forKey: "phoneTest.plan") { others.append(URL(fileURLWithPath: given)) }
        #endif
        return PhoneTestPlan.read([Bundle.main.url(forResource: "phone-test", withExtension: "json")].compactMap { $0 } + others)
    }

    /// For the report (Diagnostics.swift): off the main thread, from the files.
    nonisolated static func text() -> String { PhoneTestAnswers.read(file).text(plans().plan) }

    #if DEBUG
    /// The walk begins with nothing answered (`-phoneTest.fresh YES`): once each time the app starts.
    @ObservationIgnored private var fresh = true
    #endif

    /// The plans and the answers read anew, as the page opens; a run the app was stopped in leaves no photo of its own behind.
    func read() {
        (plan, unread) = Self.plans()
        said = PhoneTestAnswers.read(Self.file)
        #if DEBUG
        if fresh, UserDefaults.standard.bool(forKey: "phoneTest.fresh") { keep { $0 = PhoneTestAnswers() } }
        fresh = false
        #endif
        PhoneTestRun.shared.cleanUp()
    }

    func keep(_ change: (inout PhoneTestAnswers) -> Void) {
        change(&said)
        do { try said.write(Self.file) } catch { Diagnostics.note("test: the answers could not be kept: \(error.localizedDescription)") }
    }

    var tries: [Step] { plan.steps.filter { $0.kind == .try } }
    var questions: [Step] { plan.steps.filter { $0.kind == .question } }

    // MARK: The screens it stands over

    var front: String? { hosts.last }
    /// A camera's screen is open.
    var cameraIsOpen: Bool { hosts.contains("camera") }
    func came(_ host: String) { hosts.append(host) }
    func went(_ host: String) {
        if let at = hosts.lastIndex(of: host) { hosts.remove(at: at) }
        if host == "camera", step == nil, !PhoneTestRun.shared.active { PhoneTestRun.putBack() }
    }

    // MARK: One step

    func open(_ step: Step) {
        (shown, page, sheetOpen) = (step, step.kind == .question ? .ask : .about, true)
    }

    /// From what to do to doing it: the sheet goes, then the camera comes as the step needs it.
    func start() {
        guard let shown else { return }
        seen = []
        step = shown
        Diagnostics.note("test: \(shown.id) begins")
        after = {
            if let takes = shown.takes { return PhoneTestRun.shared.take(takes) }
            guard let open = shown.open else {
                HomeNavigation.shared.camera = false
                return
            }
            PhoneTestRun.set(open)
            HomeNavigation.shared.camera = true
        }
        sheetOpen = false
    }

    /// What was asked of the step being tried.
    func ask() {
        guard let step else { return }
        (shown, page, sheetOpen) = (step, .ask, true)
    }

    /// What is asked of the step the sheet is about, tried before or not at all.
    func answer() { page = .ask }

    /// What to do, said again.
    func tell() {
        guard let step = step ?? shown else { return }
        (shown, page, sheetOpen) = (step, .about, true)
    }

    /// The step being tried is left without an answer.
    func leave() {
        step = nil
        finish()
    }

    /// Kept; then `goOn` to the next one in the same sheet, or done.
    func save(_ chosen: [String: String], note: String, skipped: Bool = false, goOn: Bool) {
        guard let shown else { return }
        let words = note.trimmingCharacters(in: .whitespacesAndNewlines)
        keep { $0.answers[shown.id] = .init(at: Date(), build: SettingsView.build, chosen: chosen, note: words, skipped: skipped, seen: seen) }
        Diagnostics.note("test: \(shown.id) " + (skipped ? "passed over" : "answered"))
        step = nil
        seen = []
        if goOn, let next = said.next(after: shown.id, in: plan.steps) {
            (self.shown, page) = (next, next.kind == .question ? .ask : .about)
        } else {
            after = { [self] in finish() }
            sheetOpen = false
        }
    }

    /// The sheet has gone: what waited for it; or, closed by a swipe between two steps, the test is left.
    func sheetGone() {
        if let after {
            self.after = nil
            after()
        } else if step == nil { finish() }
    }

    /// The camera closed, and everything as the person had it.
    private func finish() {
        if cameraIsOpen { HomeNavigation.shared.camera = false } else { PhoneTestRun.putBack() }
    }
}
