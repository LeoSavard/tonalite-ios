// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité NLE, by LeoSavard on GitHub.
//
// OpenGateLab: a test app for the iPhone 17 Pro. It answers whether an app can take the camera's open-gate RAW
// frames and encode them into something smaller than ProRes RAW before they are stored (docs/research/OPEN-GATE.md).
// Everything it measures is written to a folder the user picks (an external SSD), to be analysed off the phone.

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
        // A develop the GPU refused in the background starts again when the app comes back (Develop.swift).
        .onChange(of: phase) { _, p in develop.scene(active: p == .active) }
    }
}

struct ContentView: View {
    @EnvironmentObject var lab: Lab
    @EnvironmentObject var settings: SettingsStore
    @EnvironmentObject var autopilot: Autopilot
    @EnvironmentObject var develop: DevelopQueue
    @State private var picking = false
    @State private var camera = false
    @State private var fps = 60
    @State private var seconds = 5

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                Text(lab.outputDescription).font(.footnote).foregroundStyle(.secondary)
                if !autopilot.progress.isEmpty {
                    Text("Autopilot: \(autopilot.progress)").font(.footnote.bold()).foregroundStyle(.orange)
                }
                Button("Choose output folder (the SSD)") { picking = true }
                    .buttonStyle(.bordered)
                Divider()
                Button("1. Survey the camera's formats") { lab.survey() }
                    .buttonStyle(.borderedProminent).disabled(lab.busy)
                HStack {
                    Button("2. RAW capture") { lab.rawCapture(fps: fps, seconds: seconds) }
                        .buttonStyle(.borderedProminent).disabled(lab.busy)
                    Picker("fps", selection: $fps) { Text("30").tag(30); Text("60").tag(60) }
                        .pickerStyle(.segmented).frame(width: 110)
                    Stepper("\(seconds) s", value: $seconds, in: 2...30).frame(width: 140)
                }
                Button("3. Encoder test (HEVC, then each codec)") { lab.encoderTest() }
                    .buttonStyle(.borderedProminent).disabled(lab.busy)
                HStack {
                    Button("4. Record open gate (developed, HLG)") { lab.record(settings.record) }
                        .buttonStyle(.borderedProminent).disabled(lab.busy)
                    NavigationLink("Settings") { SettingsView() }.disabled(lab.busy)
                }
                Button("5. Camera: preview, waveforms, record") { camera = true }
                    .buttonStyle(.borderedProminent).disabled(lab.busy)
                NavigationLink(develop.running ? "6. Develop: \(develop.line)" : "6. Develop the recorded mosaics") { DevelopView() }
                    .buttonStyle(.bordered).lineLimit(1).disabled(lab.busy && !develop.running)
                Text(settings.record.summary).font(.footnote).foregroundStyle(.secondary)
                HStack {
                    Text("Sweep:").font(.footnote)
                    ForEach(Sweep.allCases) { s in
                        Button(s.rawValue) { lab.sweep(s, from: settings.record) }
                            .buttonStyle(.bordered).font(.footnote).disabled(lab.busy)
                    }
                }
                Divider()
                    .fullScreenCover(item: $autopilot.camera) { script in
                        CameraView(script: script).id(script.id).environmentObject(lab).environmentObject(settings)
                    }
                ScrollViewReader { proxy in
                    ScrollView {
                        Text(lab.log).font(.system(.caption, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                        Color.clear.frame(height: 1).id("end")
                    }
                    .onChange(of: lab.log) { proxy.scrollTo("end") }
                }
            }
            .padding()
            .navigationTitle("OpenGateLab")
            .fullScreenCover(isPresented: $camera) {
                CameraView().environmentObject(lab).environmentObject(settings)
            }
            .fileImporter(isPresented: $picking, allowedContentTypes: [.folder]) { result in
                if case .success(let url) = result { lab.setOutput(url) }
            }
            .onAppear {
                if let p = Autopilot.launchPlan() { autopilot.start(plan: p.plan, id: p.id, lab: lab) }
            }
        }
    }
}
