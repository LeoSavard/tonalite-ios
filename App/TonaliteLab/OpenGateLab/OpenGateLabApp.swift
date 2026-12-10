// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité NLE, by LeoSavard on GitHub.
//
// OpenGateLab: a test app for the iPhone 17 Pro. It records the camera's open-gate RAW frames in a form smaller than
// ProRes RAW (the sensor's mosaic, packed and encoded as HEVC) and develops them on the phone afterwards
// (docs/research/OPEN-GATE.md). The main screen keeps to what is used: the camera, Develop, Tests (plans that run by
// themselves, anywhere), Results and Settings, with where the takes go, the space and the phone's state. Takes go to a
// folder the user picks (an external SSD) or, without one, to the phone.

import SwiftUI
import UniformTypeIdentifiers

@main
struct OpenGateLabApp: App {
    @StateObject private var lab = Lab()
    @StateObject private var settings = SettingsStore()
    @StateObject private var autopilot = Autopilot()
    @StateObject private var develop = DevelopQueue.shared
    @Environment(\.scenePhase) private var phase
    var body: some Scene {
        WindowGroup {
            ContentView().environmentObject(lab).environmentObject(settings).environmentObject(autopilot).environmentObject(develop)
        }
        .onChange(of: phase) { _, p in
            // A develop the GPU refused in the background starts again when the app comes back (Develop.swift); an SSD
            // may have been plugged in or out meanwhile.
            develop.scene(active: p == .active)
            if p == .active { lab.refreshOutput() }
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

    var body: some View {
        NavigationStack {
            List {
                Section {
                    TimelineView(.periodic(from: .now, by: 5)) { _ in status }
                    Menu("Where the takes go…") {
                        Button("Choose a folder (the SSD)…") { picking = true }
                        Button("This iPhone") { lab.useThisPhone() }
                    }
                    .disabled(lab.busy)
                }
                if autopilot.running || autopilot.prompt != nil { planSection }
                if develop.running || !develop.paused.isEmpty {
                    Section("Developing") {
                        Text(develop.line).font(.footnote.monospacedDigit())
                        if develop.running { ProgressView(value: develop.fraction) }
                    }
                }
                Section {
                    Button { camera = true } label: { Label("Camera", systemImage: "camera") }
                        .disabled(lab.busy)
                    NavigationLink { DevelopView() } label: {
                        Label(develop.takes.isEmpty ? "Develop" : "Develop (\(develop.takes.count) waiting)", systemImage: "wand.and.stars")
                    }
                    NavigationLink { TestsView() } label: { Label("Tests", systemImage: "checklist") }
                    NavigationLink { ResultsView() } label: { Label("Results", systemImage: "doc.text.magnifyingglass") }
                    NavigationLink { SettingsView() } label: { Label("Settings", systemImage: "gearshape") }
                        .disabled(lab.busy)
                } footer: {
                    Text(settings.record.summary)
                }
                Section {
                    Text(lastLines).font(.system(.caption2, design: .monospaced)).foregroundStyle(.secondary)
                    NavigationLink("The whole log") { LogView() }
                }
            }
            .navigationTitle("OpenGateLab")
            .fullScreenCover(isPresented: $camera, onDismiss: { develop.refresh(lab: lab) }) {
                CameraView().environmentObject(lab).environmentObject(settings)
            }
            .fileImporter(isPresented: $picking, allowedContentTypes: [.folder]) { result in
                if case .success(let url) = result { lab.setOutput(url) }
            }
            .onAppear {
                develop.refresh(lab: lab)
                if let p = Autopilot.launchPlan() { autopilot.start(plan: p.plan, id: p.id, lab: lab) }
            }
        }
        // The autopilot's camera screens, from wherever the user is in the app.
        .fullScreenCover(item: $autopilot.camera) { script in
            CameraView(script: script).id(script.id).environmentObject(lab).environmentObject(settings)
        }
    }

    /// Where the takes go and the room left there, heat, battery.
    private var status: some View {
        let free = Telemetry.freeDisk(lab.outputFolder)
        let s = settings.record
        let rate = Double(s.capture == .mosaic ? s.mosaicBitsPerSecond : s.movie.bitsPerSecond) / 8
        let minutes = max(0, Double(free - Record.reserveBytes)) / rate / 60
        let battery = UIDevice.current.batteryLevel, state = UIDevice.current.batteryState
        return VStack(alignment: .leading, spacing: 4) {
            Text(lab.outputDescription).font(.footnote)
            if free >= 0 {
                Text(String(format: "%.0f GB free · about %@ of recording", Double(free) / 1e9,
                            minutes < 120 ? String(format: "%.0f min", minutes) : String(format: "%.1f h", minutes / 60)))
                    .font(.footnote.bold())
            }
            Text("Phone \(Telemetry.thermal()) · battery \(battery < 0 ? "?" : "\(Int(battery * 100)) %")"
                 + (state == .charging || state == .full ? ", charging" : ""))
                .font(.footnote).foregroundStyle(.secondary)
        }
        .onAppear { UIDevice.current.isBatteryMonitoringEnabled = true }
    }

    private var planSection: some View {
        Section("Plan") {
            Text(autopilot.progress).font(.footnote.bold()).foregroundStyle(.orange)
            if let p = autopilot.prompt {
                Text(p.text).font(.callout)
                if p.waits { Button("Continue") { autopilot.continuePrompt() }.buttonStyle(.borderedProminent) }
            }
            if autopilot.running { Button("Stop the plan", role: .destructive) { autopilot.stop() } }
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

    var body: some View {
        List {
            if autopilot.running {
                Section("Running") {
                    Text(autopilot.progress).font(.footnote)
                    Button("Stop the plan", role: .destructive) { autopilot.stop() }
                }
            }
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
                Text("A plan is a JSON file (OpenGateLab/Plans in the repository, and Autopilot.swift, say what it holds), "
                     + "imported from Files.")
            }
            Section {
                Button("Survey the camera's formats") { lab.survey() }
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
        .navigationTitle("Tests")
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
                Button("Run") {
                    autopilot.start(plan: plan.url, lab: lab)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .disabled(lab.busy || autopilot.running || (try? plan.estimate.get()) == nil)
            }
            switch plan.estimate {
            case .success(let e): Text(e.text).font(.footnote.bold())
            case .failure(let error): Text("\(error)").font(.footnote).foregroundStyle(.red)
            }
            Text(plan.comment).font(.footnote).foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }
}
