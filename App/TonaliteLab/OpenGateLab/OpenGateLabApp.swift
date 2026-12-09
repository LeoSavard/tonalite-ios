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
    var body: some Scene {
        WindowGroup { ContentView().environmentObject(lab) }
    }
}

struct ContentView: View {
    @EnvironmentObject var lab: Lab
    @State private var picking = false
    @State private var fps = 60
    @State private var seconds = 5
    @State private var recordSeconds = 10
    @State private var megabits = 150

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                Text(lab.outputDescription).font(.footnote).foregroundStyle(.secondary)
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
                Button("3. HEVC encoder test") { lab.encoderTest() }
                    .buttonStyle(.borderedProminent).disabled(lab.busy)
                Button("4. Record open gate (developed, HLG HEVC)") { lab.record(fps: fps, seconds: recordSeconds, megabits: megabits) }
                    .buttonStyle(.borderedProminent).disabled(lab.busy)
                HStack {
                    Picker("length", selection: $recordSeconds) {
                        ForEach([10, 30, 60, 180], id: \.self) { Text("\($0) s").tag($0) }
                    }
                    .pickerStyle(.segmented)
                    Picker("Mbit/s", selection: $megabits) {
                        ForEach([100, 150, 200], id: \.self) { Text("\($0)").tag($0) }
                    }
                    .pickerStyle(.segmented).frame(width: 150)
                }
                Text("Test 4 uses the fps chosen for test 2.").font(.footnote).foregroundStyle(.secondary)
                Divider()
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
            .fileImporter(isPresented: $picking, allowedContentTypes: [.folder]) { result in
                if case .success(let url) = result { lab.setOutput(url) }
            }
        }
    }
}
