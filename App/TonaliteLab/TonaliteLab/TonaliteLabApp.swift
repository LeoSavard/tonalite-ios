// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Tonalité Lab, the test app (docs/LAB.md), which began as Tonalité NLE's OpenGateLab.
//
// The test app. It was OpenGateLab, chosen on 2026-12-12 to become Tonalité NLE's iPhone app (docs/APP.md); since the
// two iPhone apps became one (docs/ONE-APP.md), Tonalité for iPhone is that app and this one stays the lab. It records the camera's open-gate RAW frames in a form smaller than ProRes RAW (the sensor's mosaic, packed and
// encoded as HEVC; Capture), develops them on the phone afterwards (tonality-editor's docs/research/OPEN-GATE.md), and pairs with the
// owner's server (Server). The main screen keeps to what is used: the camera, the takes, the server and Settings,
// with where the takes go, the space and the phone's state. The lab (plans that run by themselves, the single tests,
// their results and the log) is shown when Settings → Lab says so; a plan started from a Mac runs either way. Takes go
// to a folder the user picks (an external SSD) or, without one, to the phone.

import Capture
import SwiftUI
import UniformTypeIdentifiers

/// Whether the main screen shows the lab (Settings → Lab).
enum LabSwitch {
    static let key = "lab.shown"
}

@main
struct TonaliteLabApp: App {
    @StateObject private var lab = Lab()
    @StateObject private var settings = SettingsStore()
    @StateObject private var autopilot = Autopilot()
    @StateObject private var develop = DevelopQueue.shared
    @Environment(\.scenePhase) private var phase
    var body: some Scene {
        WindowGroup {
            // Always dark, on the style guide's neutral greys, with its one blue for what is chosen (Capture's Style.swift).
            ContentView().environmentObject(lab).environmentObject(settings).environmentObject(autopilot).environmentObject(develop)
                .preferredColorScheme(.dark)
                .tint(Color.pick)
        }
        .onChange(of: phase) { _, p in
            // A develop stopped in the background, or by the app being closed, goes on from its checkpoint when the
            // app comes back or is opened again (Capture's Develop.swift); an SSD may have been plugged in or out
            // meanwhile.
            develop.scene(active: p == .active)
            if p == .active {
                lab.refreshOutput()
                if !lab.busy { develop.resume(in: lab.outputFolder) }
            }
        }
    }
}

struct ContentView: View {
    @EnvironmentObject var lab: Lab
    @EnvironmentObject var settings: SettingsStore
    @EnvironmentObject var autopilot: Autopilot
    @EnvironmentObject var develop: DevelopQueue
    @State private var picking = false
    @State private var camera = false
    @State private var problem: String?
    @AppStorage(LabSwitch.key) private var labShown = false

    var body: some View {
        NavigationStack {
            List {
                Group {
                Section {
                    TimelineView(.periodic(from: .now, by: 5)) { _ in status }
                    Menu("Where the takes go…") {
                        Button("Choose a folder (the SSD)…") { picking = true }
                        Button("This iPhone") { lab.useThisPhone() }
                    }
                    .disabled(lab.busy)
                }
                if autopilot.running || autopilot.prompt != nil { planSection }
                if !autopilot.running, let r = autopilot.interrupted {
                    Section {
                        Text("\(r.name) stopped at step \(r.step) of \(r.steps) (\(r.label)) when the app closed.")
                            .font(.footnote)
                        Button("Go on from step \(r.step)") { autopilot.goOn(lab: lab) }
                        Button("Discard", role: .destructive) { autopilot.discardInterrupted() }
                    } header: {
                        Text("Interrupted plan")
                    } footer: {
                        Text(autopilot.queue.isEmpty ? "" : "The \(autopilot.queue.count) plan(s) queued behind it follow.")
                    }
                }
                if labShown, !autopilot.running, let o = autopilot.outcome {
                    Section("Last plan") {
                        Text(o).font(.footnote)
                        Button("Dismiss") { autopilot.outcome = nil }
                    }
                }
                if labShown || autopilot.running, !autopilot.queue.isEmpty { QueueSection(problem: $problem) }
                if develop.running || !develop.paused.isEmpty {
                    Section("Developing") {
                        Text(develop.line).font(.footnote.monospacedDigit())
                        if develop.running { ProgressView(value: develop.fraction) }
                    }
                }
                Section {
                    // The one strong action on the screen.
                    Button { camera = true } label: {
                        Label("Camera", systemImage: "camera").font(.headline).frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .controlButton(.primary)
                    .disabled(lab.busy)
                    .listRowInsets(EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12))
                    NavigationLink {
                        DevelopView(folder: lab.outputFolder, format: settings.record.movie, develop: settings.record.develop,
                                    deleteMosaic: settings.record.deleteMosaicAfterDevelop, blocked: lab.busy)
                            .neutralList()
                    } label: {
                        Label(develop.takes.isEmpty ? "Takes" : "Takes (\(develop.takes.count) to develop)", systemImage: "film.stack")
                    }
                    NavigationLink { ServerView().neutralList() } label: { Label("Your server", systemImage: "server.rack") }
                    NavigationLink { SettingsView() } label: { Label("Settings", systemImage: "gearshape") }
                        .disabled(lab.busy)
                } footer: {
                    Text(settings.record.summary)
                }
                if labShown {
                    Section {
                        NavigationLink { TestsView() } label: { Label("Tests", systemImage: "checklist") }
                        NavigationLink { ResultsView() } label: { Label("Results", systemImage: "doc.text.magnifyingglass") }
                        Text(lastLines).font(.system(.caption, design: .monospaced)).foregroundStyle(Color.muted)
                        NavigationLink("The whole log") { LogView() }
                    } header: {
                        Text("Lab")
                    }
                }
                }
                .listRowBackground(Color.panel)
            }
            .neutralList()
            .navigationTitle("Tonalité Lab")
            .cannotStartAlert($problem)
            .fullScreenCover(isPresented: $camera, onDismiss: { develop.refresh(in: lab.outputFolder) }) {
                CameraView(lab: lab, settingsSheet: { AnyView(SettingsView(inCamera: true)) }).environmentObject(settings)
            }
            .fileImporter(isPresented: $picking, allowedContentTypes: [.folder]) { result in
                if case .success(let url) = result { lab.setOutput(url) }
            }
            .onAppear {
                develop.refresh(in: lab.outputFolder)
                autopilot.restore(lab: lab)
                if let p = Autopilot.launchPlan() { autopilot.start(plan: p.plan, id: p.id, lab: lab) }
            }
        }
        // The autopilot's camera screens, from wherever the user is in the app.
        .fullScreenCover(item: $autopilot.camera) { script in
            CameraView(lab: lab, script: script, settingsSheet: { AnyView(SettingsView(inCamera: true)) })
                .id(script.id).environmentObject(settings)
        }
    }

    /// Where the takes go and the room left there, heat, battery.
    private var status: some View {
        let free = Telemetry.freeDisk(lab.outputFolder)
        let s = settings.record
        let rate = Double(s.capture == .mosaic ? s.mosaicBitsPerSecond : s.movie.bitsPerSecond) / 8
        let minutes = max(0, Double(free - Recorder.reserveBytes)) / rate / 60
        let battery = UIDevice.current.batteryLevel, state = UIDevice.current.batteryState
        return VStack(alignment: .leading, spacing: 4) {
            Text(lab.outputDescription).font(.footnote)
            if free >= 0 {
                Text(String(format: "%.0f GB free · about %@ of recording", Double(free) / 1e9,
                            minutes < 120 ? String(format: "%.0f min", minutes) : String(format: "%.1f h", minutes / 60)))
                    .font(.footnote.bold())
            }
            Text("Phone \(Phone.thermal) · battery \(battery < 0 ? "?" : "\(Int(battery * 100)) %")"
                 + (state == .charging || state == .full ? ", charging" : ""))
                .font(.footnote).foregroundStyle(.secondary)
        }
        .onAppear { UIDevice.current.isBatteryMonitoringEnabled = true }
    }

    private var planSection: some View {
        Section("Plan") {
            Text(autopilot.progress).font(.footnote.bold()).foregroundStyle(Color.pick)
            if let p = autopilot.prompt {
                Text(p.text).font(.callout)
                if p.waits { Button("Continue") { autopilot.continuePrompt() }.chip(.primary) }
            }
            if autopilot.running {
                Button(autopilot.queue.isEmpty ? "Stop the plan" : "Stop the plan and the queue", role: .destructive) { autopilot.stop() }
            }
        }
    }

    private var lastLines: String {
        lab.log.split(separator: "\n", omittingEmptySubsequences: true).suffix(6).joined(separator: "\n")
    }
}

/// The whole log, as it grows.
struct LogView: View {
    @EnvironmentObject var lab: Lab
    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                Text(lab.log).font(.system(.caption, design: .monospaced))
                    .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled).padding(.horizontal)
                Color.clear.frame(height: 1).id("end")
            }
            .onAppear { proxy.scrollTo("end") }
            .onChange(of: lab.log) { proxy.scrollTo("end") }
        }
        .background(Color.ground)
        .navigationTitle("Log")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// The plans, to run anywhere or at the desk, and the single tests.
struct TestsView: View {
    @EnvironmentObject var lab: Lab
    @EnvironmentObject var settings: SettingsStore
    @EnvironmentObject var autopilot: Autopilot
    @Environment(\.dismiss) private var dismiss
    @State private var plans: [PlanInfo] = []
    @State private var importing = false
    @State private var message: String?
    @State private var problem: String?

    var body: some View {
        List {
            Group {
            if autopilot.running {
                Section("Running") {
                    Text(autopilot.progress).font(.footnote)
                    Button(autopilot.queue.isEmpty ? "Stop the plan" : "Stop the plan and the queue", role: .destructive) { autopilot.stop() }
                }
            } else if let o = autopilot.outcome {
                Section("Last plan") { Text(o).font(.footnote) }
            }
            if !autopilot.queue.isEmpty { QueueSection(problem: $problem) { dismiss() } }
            Section {
                ForEach(plans.filter(\.anywhere)) { plan in row(plan) }
            } header: {
                Text("Anywhere")
            } footer: {
                Text("No Mac, charger or SSD needed: the takes go where the main screen says, the phone in hand or set down. "
                     + "A plan checks the space it needs before it starts.")
            }
            Section("At the desk (on the charger, with the SSD)") {
                ForEach(plans.filter { !$0.anywhere }) { plan in row(plan) }
            }
            Section {
                Button("Import a plan…") { importing = true }
                if let message { Text(message).font(.footnote) }
            } footer: {
                Text("A plan is a JSON file (App/TonaliteLab/TonaliteLab/Plans in the repository, and Autopilot.swift, say what it holds), "
                     + "imported from Files. Swipe an imported plan to delete it.")
            }
            Section {
                Button("Survey the camera's formats") { lab.survey() }
                Button("LiDAR depth alone, 5 seconds") { lab.depthPass() }
                Button("RAW frames, 5 s (dumps)") { lab.rawCapture(fps: 30, seconds: 5) }
                Button("Encoder test") { lab.encoderTest() }
                Button("Test 4: one take with the settings") { lab.record(settings.record) }
                ForEach(Sweep.allCases) { s in Button("Sweep: \(s.rawValue)") { lab.sweep(s, from: settings.record) } }
            } header: {
                Text("Single tests")
            } footer: {
                Text("The first tests of the research, each in a run folder of its own; the log says how they go.")
            }
            .disabled(lab.busy)
            }
            .listRowBackground(Color.panel)
        }
        .neutralList()
        .navigationTitle("Tests")
        .cannotStartAlert($problem)
        // A tap felt for each plan added, wherever the list is scrolled.
        .sensoryFeedback(.increase, trigger: autopilot.queue.count)
        .onAppear { plans = Autopilot.plans() }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
            switch result {
            case .success(let url):
                do {
                    message = "Imported \(try Autopilot.importPlan(url))."
                    plans = Autopilot.plans()
                } catch { message = "\(error)" }
            case .failure(let error): message = "\(error)"
            }
        }
    }

    private func row(_ plan: PlanInfo) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(plan.name).font(.headline)
                if !plan.builtIn { Text("imported").font(.caption).foregroundStyle(.secondary) }
                Spacer()
                Button("Add") { autopilot.enqueue(plan) }
                    .chip()
                    .disabled((try? plan.estimate.get()) == nil)
                if !autopilot.running {
                    Button("Run") {
                        // Checked first: if it cannot start, the user is told why here.
                        if let p = autopilot.startChecked(plan.url, lab: lab) { problem = "\(plan.name): \(p)" } else { dismiss() }
                    }
                    .chip(.primary)
                    .disabled(lab.busy || (try? plan.estimate.get()) == nil)
                }
            }
            let places = autopilot.queue.indices.filter { autopilot.queue[$0].url == plan.url }.map { "\($0 + 1)" }
            if !places.isEmpty {
                Text("In the queue: " + places.map { "#" + $0 }.joined(separator: ", ")).font(.footnote.bold()).foregroundStyle(Color.pick)
            }
            switch plan.estimate {
            case .success(let e): Text(e.text).font(.footnote.bold())
            case .failure(let error): Text(String(describing: error)).font(.footnote).foregroundStyle(Color.danger)
            }
            Text(plan.comment).font(.footnote).foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
        .swipeActions {
            if !plan.builtIn {
                Button("Delete", role: .destructive) {
                    Autopilot.delete(plan)
                    plans = Autopilot.plans()
                }
            }
        }
    }
}

/// The plans queued, in order, each removable by a swipe; Start the queue (checked first) when none runs, and Clear.
struct QueueSection: View {
    @EnvironmentObject var lab: Lab
    @EnvironmentObject var autopilot: Autopilot
    /// Why the queue could not start, for the screen's alert.
    @Binding var problem: String?
    var onStart: () -> Void = {}

    var body: some View {
        Section {
            ForEach(Array(autopilot.queue.enumerated()), id: \.offset) { i, plan in
                HStack {
                    Text("\(i + 1). \(plan.name)")
                    Spacer()
                    if case .success(let e) = plan.estimate { Text(e.text).font(.caption).foregroundStyle(.secondary) }
                }
            }
            .onDelete { autopilot.removeFromQueue(at: $0) }
            if !autopilot.running {
                Button("Start the queue") {
                    if let p = autopilot.startQueue(lab: lab) { problem = p } else { onStart() }
                }
                .chip(.primary)
                .disabled(lab.busy)
            }
            Button("Clear the queue", role: .destructive) { autopilot.clearQueue() }
        } header: {
            Text(autopilot.running ? "Then, in this order" : "Queue")
        } footer: {
            Text("About \(autopilot.queueEstimate.replacingOccurrences(of: "about ", with: "")) in all. Swipe a plan to take it out. "
                 + "Each checks the phone before it starts (a plan that cannot start pauses the queue); Stop ends them all.")
        }
    }
}

extension View {
    /// An alert saying why a plan or the queue cannot start, while `problem` is set.
    func cannotStartAlert(_ problem: Binding<String?>) -> some View {
        alert("It cannot start yet", isPresented: Binding(get: { problem.wrappedValue != nil }, set: { if !$0 { problem.wrappedValue = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(problem.wrappedValue ?? "")
        }
    }
}
