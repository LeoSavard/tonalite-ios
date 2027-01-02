// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Test this phone, on the screen (PhoneTest.swift, PhoneTestRun.swift; docs/PHONE-TEST.md): the page in Settings with the camera's
// own run, what is to be tried and what is asked; the sheet of one step, what to do and then what was seen; and, over whichever
// screen the step is tried on, its title with Done, which a finger moves out of the way. No web counterpart.

import Library
import SwiftUI

// MARK: The page

struct PhoneTestView: View {
    @State private var test = PhoneTest.shared
    @State private var run = PhoneTestRun.shared
    @State private var long = false
    @State private var plugged = Storage.shared.driveFolder != nil

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                camera
                drive
                if !test.tries.isEmpty { list("To try", "Each says what to do, then asks what you saw.", test.tries) }
                if !test.questions.isEmpty { list("Questions", "Nothing to try: only your answer.", test.questions) }
                if !test.unread.isEmpty { Text("Could not be read: \(test.unread.joined(separator: ", "))").font(.caption).foregroundStyle(Color.warning) }
                VStack(alignment: .leading, spacing: 8) {
                    heading("Send the answers")
                    Text("They are in the report, whenever you make one. They stay here too.").font(.subheadline).foregroundStyle(Color.fg2)
                    ReportButton()
                }
            }
            .padding(16)
        }
        .background(Color.ground)
        .navigationTitle("Test this phone")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { test.read() }
    }

    private func heading(_ title: String) -> some View {
        Text(title).font(.subheadline.weight(.medium)).foregroundStyle(Color.fg).accessibilityAddTraits(.isHeader)
    }

    private var camera: some View {
        VStack(alignment: .leading, spacing: 8) {
            heading("The camera, by itself")
            Text("Put the phone down where it sees something. Its photos are deleted after.").font(.subheadline).foregroundStyle(Color.fg2)
            ChoiceRow(name: "How long", all: [false, true], chosen: long, label: { $0 ? "About 10 minutes" : "About 3 minutes" }, id: { $0 ? "test.long" : "test.short" }) { long = $0 }
            WideButton("Start", systemImage: "play.fill") { run.begin(rounds: long ? 24 : 2) }
                .disabled(run.active || test.step != nil)
                .identified("test.start")
            if let last = test.said.runs.last(where: { $0.subject == nil }), !run.active { RunSummary(run: last) }
        }
    }

    /// The external drive, which only a hand can pull out (PhoneTestDrive.swift).
    private var drive: some View {
        VStack(alignment: .leading, spacing: 8) {
            heading("The drive, with you")
            let there = plugged
            Text(there ? "You pull it out and back in, three times. Your photos stay untouched."
                 : "Choose a folder on a drive in Settings, Library, and plug it in.").font(.subheadline).foregroundStyle(Color.fg2)
                .fixedSize(horizontal: false, vertical: true)
            WideButton("Start", systemImage: "play.fill") { run.beginDrive() }
                .disabled(run.active || test.step != nil || !there || MergeQueue.shared.isBusy)
                .identified("test.drive.start")
            if there, MergeQueue.shared.isBusy { Text("Photos are being merged: once they are.").font(.footnote).foregroundStyle(Color.fg2) }
            if let last = test.said.runs.last(where: { $0.subject == "drive" }), !run.active { RunSummary(run: last) }
        }
        // Plugged in, or out, while the page is open.
        .task {
            while !Task.isCancelled {
                if !run.active { _ = await Storage.shared.changed() }
                plugged = Storage.shared.driveFolder != nil
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private func list(_ title: String, _ hint: String, _ steps: [PhoneTest.Step]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                heading(title)
                Spacer()
                Text("\(steps.count { test.said.answered($0.id) }) of \(steps.count)").font(.subheadline.monospacedDigit()).foregroundStyle(Color.fg2)
            }
            Text(hint).font(.subheadline).foregroundStyle(Color.fg2)
            VStack(spacing: 6) {
                ForEach(steps) { step in
                    Button { test.open(step) } label: { row(step) }
                        .buttonStyle(.plain)
                        .identified("test.step.\(step.id)")
                }
            }
        }
    }

    private func row(_ step: PhoneTest.Step) -> some View {
        let answer = test.said.answers[step.id], answered = test.said.answered(step.id)
        return HStack(spacing: 12) {
            Image(systemName: answered ? "checkmark.circle.fill" : answer == nil ? "circle" : "arrow.uturn.forward.circle")
                .foregroundStyle(answered ? Color.fg : Color.muted)
                .accessibilityHidden(true)
            Text(step.title).font(.subheadline).foregroundStyle(Color.fg).multilineTextAlignment(.leading)
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.footnote).foregroundStyle(Color.fg2).accessibilityHidden(true)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .background(Color.raised, in: RoundedRectangle(cornerRadius: Metrics.controlRadius, style: .continuous))
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityValue(answered ? "Answered" : answer == nil ? "Not yet" : "Passed over")
    }
}

/// How a run of the app's own went: a line for each kind of thing, its times, and what went wrong.
private struct RunSummary: View {
    let run: PhoneTestAnswers.Run

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(run.at.formatted(date: .abbreviated, time: .shortened) + " · " + (run.ended ?? "the app stopped in “\(run.doing ?? "it")”"))
                .font(.footnote).foregroundStyle(run.ended == "done" ? Color.fg2 : Color.warning)
                .identified(run.subject == "drive" ? "test.drive.ended" : "test.ended")
            ForEach(run.summary, id: \.name) { s in
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: s.wrong.isEmpty ? "checkmark" : "xmark").font(.footnote.weight(.semibold))
                            .foregroundStyle(s.wrong.isEmpty ? Color.fg2 : Color.danger).frame(width: 16).accessibilityHidden(true)
                        Text(s.name).foregroundStyle(Color.fg)
                        Spacer(minLength: 8)
                        Text([s.of > 1 || !s.wrong.isEmpty ? "\(s.passed) of \(s.of)" : nil, s.times ?? s.found].compactMap { $0 }.joined(separator: " · "))
                            .monospacedDigit().foregroundStyle(Color.fg2).lineLimit(1).minimumScaleFactor(0.75).layoutPriority(1)
                    }
                    ForEach(s.wrong, id: \.self) { Text($0).font(.caption).foregroundStyle(Color.danger).padding(.leading, 24) }
                }
                .accessibilityElement(children: .combine)
            }
        }
        .font(.subheadline)
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.panel, in: RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous))
    }
}

// MARK: One step

/// What to do, then what was seen; the next step in the same sheet.
private struct PhoneTestSheet: View {
    @State private var test = PhoneTest.shared
    @State private var chosen: [String: String] = [:]
    @State private var note = ""
    @FocusState private var writing: Bool
    /// Half the screen for what to do, all of it where several things are asked: the way to keep them was under its foot.
    @State private var height = PresentationDetent.medium

    var body: some View {
        ScrollView {
            if let step = test.shown {
                VStack(alignment: .leading, spacing: 16) {
                    Text(step.title).font(.title3.weight(.semibold)).foregroundStyle(Color.fg).accessibilityAddTraits(.isHeader)
                        .identified("test.title")
                    if test.page == .about { about(step) } else { asked(step) }
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
                .onChange(of: step.id, initial: true) { fill(step) }
                .onChange(of: test.page == .ask && step.asks.count > 1, initial: true) { _, tall in height = tall ? .large : .medium }
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Color.panel)
        .presentationDetents([.medium, .large], selection: $height)
        .presentationDragIndicator(.visible)
        .preferredColorScheme(.dark)
    }

    /// What was answered before, to be changed.
    private func fill(_ step: PhoneTest.Step) {
        let before = test.said.answers[step.id]
        (chosen, note) = (before?.chosen ?? [:], before?.note ?? "")
    }

    private func lines(_ step: PhoneTest.Step) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(step.lines.enumerated()), id: \.offset) { k, line in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    if step.kind == .try, step.lines.count > 1 { Text("\(k + 1)").monospacedDigit().foregroundStyle(Color.fg2) }
                    Text(line).foregroundStyle(Color.fg).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .font(.subheadline)
    }

    @ViewBuilder private func about(_ step: PhoneTest.Step) -> some View {
        lines(step)
        // Already being tried: back to it.
        let under = test.step?.id == step.id
        WideButton(under ? "Back to it" : step.open != nil || step.takes != nil ? "Open the camera" : "Try it", systemImage: step.open != nil || step.takes != nil ? "camera" : "hand.tap") {
            if under { test.sheetOpen = false } else { test.start() }
        }
        .identified("test.go")
        HStack(spacing: 8) {
            if !under {
                Button { test.save([:], note: "", skipped: true, goOn: true) } label: { Text("Not now").padding(.horizontal, 12) }
                    .controlButton().identified("test.skip")
            }
            Button { test.answer() } label: { Text("Answer").padding(.horizontal, 12) }
                .controlButton().identified("test.answer")
        }
    }

    @ViewBuilder private func asked(_ step: PhoneTest.Step) -> some View {
        if step.kind == .question { lines(step) }
        ForEach(step.asks) { ask in
            VStack(alignment: .leading, spacing: 8) {
                Text(ask.text).font(.subheadline.weight(.medium)).foregroundStyle(Color.fg).fixedSize(horizontal: false, vertical: true)
                // Side by side where the words are few, else one under the other.
                ChoiceRow(name: ask.text, all: ask.choices, chosen: chosen[ask.id] ?? "", label: { $0 }, id: { "test.\(ask.id).\($0)" },
                          across: ask.choices.allSatisfy { $0.count <= 30 / ask.choices.count } ? nil : 1) { chosen[ask.id] = $0 }
            }
        }
        TextField("Anything else", text: $note, axis: .vertical)
            .lineLimit(2...6)
            .focused($writing)
            .font(.subheadline).foregroundStyle(Color.fg)
            .padding(12)
            .background(Color.raised, in: RoundedRectangle(cornerRadius: Metrics.controlRadius, style: .continuous))
            .identified("test.note")
        let next = test.said.next(after: step.id, in: test.plan.steps) != nil
        WideButton(next ? "Save, and the next one" : "Save", systemImage: "checkmark") {
            writing = false
            test.save(chosen, note: note, goOn: true)
        }
        .disabled(chosen.isEmpty && note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        .identified("test.save")
        HStack(spacing: 8) {
            if next {
                Button { test.save(chosen, note: note, goOn: false) } label: { Text("Save, enough for now").padding(.horizontal, 12) }
                    .controlButton()
                    .disabled(chosen.isEmpty && note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .identified("test.enough")
            }
            if step.kind == .question {
                Button { test.save([:], note: "", skipped: true, goOn: true) } label: { Text("Not now").padding(.horizontal, 12) }
                    .controlButton().identified("test.skip")
            } else {
                Button { test.tell() } label: { Text("What to do").padding(.horizontal, 12) }
                    .controlButton().identified("test.tell")
            }
        }
    }
}

// MARK: Over the other screens

/// The step being tried, over the screen in front: its title, which says again what to do, and Done, which asks what was seen. A
/// finger moves it. Over the camera's own run: how far it is, Stop, and no touch let through.
private struct PhoneTestHost: ViewModifier {
    let id: String
    @State private var test = PhoneTest.shared
    @State private var run = PhoneTestRun.shared
    /// Where it was moved to, as shares of the screen.
    @State private var place: CGPoint?

    func body(content: Content) -> some View {
        content
            .overlay {
                if test.front == id {
                    if run.active { running } else if let step = test.step { trying(step) }
                }
            }
            .sheet(isPresented: Binding(get: { test.front == id && test.sheetOpen }, set: { if !$0 { test.sheetOpen = false } }), onDismiss: { test.sheetGone() }) { PhoneTestSheet() }
            .onAppear { test.came(id) }
            .onDisappear { test.went(id) }
    }

    private func trying(_ step: PhoneTest.Step) -> some View {
        GeometryReader { g in
            // Under a camera's top rows, or over a page's foot, out of the way of what is pressed most.
            let at = place ?? CGPoint(x: 0.5, y: id == "app" ? 0.8 : 0.3)
            HStack(spacing: 4) {
                Button { test.tell() } label: {
                    Text(step.title).lineLimit(1).truncationMode(.tail).padding(.horizontal, 12).frame(minHeight: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("Says again what to do")
                .identified("test.trying")
                Button { test.ask() } label: { Text("Done").padding(.horizontal, 12) }
                    .controlButton(.primary)
                    .identified("test.done")
                Button("Leave this step", systemImage: "xmark") { test.leave() }
                    .controlButton(.quiet)
                    .identified("test.leave")
            }
            .font(.subheadline).foregroundStyle(Color.fg)
            .padding(4)
            .background(Color.panel.opacity(0.92), in: RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous))
            .frame(maxWidth: min(g.size.width - 24, 380))
            .position(x: at.x * g.size.width, y: at.y * g.size.height)
            .highPriorityGesture(DragGesture(minimumDistance: 8, coordinateSpace: .named("phoneTest")).onChanged { d in
                place = CGPoint(x: min(max(d.location.x / max(g.size.width, 1), 0.3), 0.7), y: min(max(d.location.y / max(g.size.height, 1), 0.08), 0.94))
            })
        }
        .coordinateSpace(.named("phoneTest"))
    }

    private var running: some View {
        ZStack(alignment: .bottom) {
            Color.black.opacity(0.01).contentShape(Rectangle()).onTapGesture {}.ignoresSafeArea().accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(run.ofTheDrive ? "Testing the drive" : "Testing the camera").font(.subheadline.weight(.medium))
                    Spacer()
                    Text("\(run.done) of \(run.of)").monospacedDigit().foregroundStyle(Color.fg2)
                }
                if let prompt = run.prompt {
                    Text(prompt).font(.title3.weight(.semibold)).fixedSize(horizontal: false, vertical: true).identified("test.prompt")
                }
                Text(run.doing).foregroundStyle(Color.fg2).lineLimit(1).identified("test.doing")
                ProgressView(value: Double(run.done), total: Double(max(run.of, 1))).tint(Color.fg)
                HStack {
                    Text(run.wrong == 0 ? "Nothing wrong so far" : "\(run.wrong) wrong so far").foregroundStyle(run.wrong == 0 ? Color.fg2 : Color.danger)
                    Spacer()
                    Button { run.stop() } label: { Text("Stop").padding(.horizontal, 16) }
                        .controlButton()
                        .identified("test.stop")
                }
            }
            .font(.subheadline).foregroundStyle(Color.fg)
            .padding(16)
            .background(Color.panel, in: RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous))
            .padding(12)
        }
    }
}

extension View {
    /// The phone's own test may stand over this screen, under this name (PhoneTest's `hosts`).
    func phoneTestHost(_ id: String) -> some View { modifier(PhoneTestHost(id: id)) }
}
