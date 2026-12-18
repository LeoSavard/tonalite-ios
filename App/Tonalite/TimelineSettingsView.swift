// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A timeline's settings (the owner, 2026-12-15: "a configuration menu so that I can create videos in the open gate
// ratio, landscape and portrait 16:9, 1:1, or just a custom aspect ratio, and a specific colour space and encoding
// for both video and audio"): the frame's shape and size, its rate, how clips of another shape meet it, the colour
// the storyline is composed in, and how the export is written (Cut's `Project.Shape`, `Encoding`). The web editor
// has no such page yet: its projects carry a frame and a rate, and its export is HLG HEVC; these fields travel with
// the project and its reader ignores them.

import Cut
import SwiftUI

struct TimelineSettingsView: View {
    @Bindable var model: VideoModel
    @Environment(\.dismiss) private var dismiss
    @State private var shape: Project.Shape
    @State private var longEdge: String
    @State private var width: String
    @State private var height: String

    init(model: VideoModel) {
        self.model = model
        let p = model.project
        _shape = State(initialValue: p.shape)
        _longEdge = State(initialValue: String(p.longEdge))
        _width = State(initialValue: String(p.width))
        _height = State(initialValue: String(p.height))
    }

    private var project: Project { model.project }
    private var encoding: Binding<Encoding> {
        Binding(get: { model.project.encoding }, set: { new in model.update { $0.encoding = new } })
    }

    var body: some View {
        NavigationStack {
            Form {
                Group {
                    frame
                    picture
                    sound
                }
                .listRowBackground(Color.panel)
            }
            .scrollContentBackground(.hidden)
            .background(Color.ground)
            .navigationTitle("Timeline settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.accessibilityIdentifier("timeline.done")
                }
            }
        }
    }

    // MARK: The frame

    private static let longEdges = [(Project.cameraFrame.width, "Camera's (4216)"), (3840, "4K (3840)"), (2560, "2560"), (1920, "HD (1920)"), (1280, "1280")]

    private var frame: some View {
        Section {
            Picker("Shape", selection: $shape) {
                ForEach(Project.Shape.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .onChange(of: shape) { _, new in applyShape(new) }
            .accessibilityIdentifier("timeline.shape")
            if shape == .custom {
                LabeledContent("Width") {
                    TextField("Width", text: $width).keyboardType(.numberPad).multilineTextAlignment(.trailing)
                        .onSubmit(applyCustom).accessibilityIdentifier("timeline.width")
                }
                LabeledContent("Height") {
                    TextField("Height", text: $height).keyboardType(.numberPad).multilineTextAlignment(.trailing)
                        .onSubmit(applyCustom).accessibilityIdentifier("timeline.height")
                }
                Button("Apply the size") { applyCustom() }.accessibilityIdentifier("timeline.applySize")
            } else {
                Picker("Long edge", selection: Binding(get: { project.longEdge }, set: { setLongEdge($0) })) {
                    ForEach(Self.longEdges, id: \.0) { Text($0.1).tag($0.0) }
                    if !Self.longEdges.contains(where: { $0.0 == project.longEdge }) {
                        Text("\(project.longEdge)").tag(project.longEdge)
                    }
                }
                .accessibilityIdentifier("timeline.longEdge")
            }
            Picker("Frames a second", selection: Binding(get: { project.fpsNum }, set: { fps in model.update { $0.fpsNum = fps; $0.fpsDen = 1 } })) {
                ForEach(Project.frameRates, id: \.self) { Text("\($0)").tag($0) }
                if !Project.frameRates.contains(project.fpsNum) || project.fpsDen != 1 {
                    Text(project.fps.formatted()).tag(project.fpsNum)
                }
            }
            .accessibilityIdentifier("timeline.fps")
            Picker("Clips of another shape", selection: encoding.fill) {
                Text("Fit, black around").tag(false)
                Text("Fill, cropped").tag(true)
            }
            .accessibilityIdentifier("timeline.fill")
        } header: {
            Text("Frame")
        } footer: {
            Text("\(project.width) × \(project.height), \(project.ratioLabel), \(project.fps.formatted()) frames a second. Open gate is the camera's own frame, \(Project.cameraFrame.width) × \(Project.cameraFrame.height).")
        }
    }

    private func applyShape(_ new: Project.Shape) {
        guard new != .custom else {
            width = String(project.width)
            height = String(project.height)
            return
        }
        let edge = Int(longEdge) ?? project.longEdge
        setLongEdge((new == .openGate || new == .openGatePortrait) && !Self.longEdges.dropFirst().contains(where: { $0.0 == edge }) ? Project.cameraFrame.width : edge, shape: new)
    }

    private func setLongEdge(_ edge: Int, shape: Project.Shape? = nil) {
        let f = Project.frame(shape ?? self.shape, longEdge: edge, current: (project.width, project.height))
        longEdge = String(edge)
        model.update { $0.width = f.width; $0.height = f.height }
    }

    private func applyCustom() {
        guard let w = Int(width), let h = Int(height) else { return }
        let f = Project.frame(.custom, longEdge: 0, current: (min(max(w, 16), 8192), min(max(h, 16), 8192)))
        width = String(f.width)
        height = String(f.height)
        model.update { $0.width = f.width; $0.height = f.height }
    }

    // MARK: The picture

    private var picture: some View {
        Section {
            Picker("Colour", selection: encoding.colour) {
                ForEach(ColourSpace.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .accessibilityIdentifier("timeline.colour")
            Picker("Video", selection: encoding.video) {
                ForEach(VideoCodec.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .accessibilityIdentifier("timeline.videoCodec")
            if encoding.wrappedValue.video.hasBitRate {
                Picker("Bit rate", selection: encoding.videoMbps) {
                    Text("Automatic (\(Encoding.automaticMbps(width: project.width, height: project.height, fps: project.fps, codec: project.encoding.video)) Mb/s)").tag(0)
                    ForEach(Encoding.videoMbpsChoices, id: \.self) { Text("\($0) Mb/s").tag($0) }
                }
                .accessibilityIdentifier("timeline.videoMbps")
            }
            if encoding.wrappedValue.colour.isHDR {
                // The owner's A/B (2026-12-17): how SDR clips, pictures and titles sit in this HDR timeline.
                Picker("SDR clips (A/B)", selection: encoding.sdrAsOnSDR) {
                    Text("A: as converted").tag(false)
                    Text("B: as on an SDR screen").tag(true)
                }
                .accessibilityIdentifier("timeline.sdrAB")
            }
        } header: {
            Text("Picture")
        } footer: {
            if project.encoding.video.bits == 8 && project.encoding.colour.isHDR {
                Text("H.264 is 8-bit: with it, choose Rec. 709. The export will refuse until then.").foregroundStyle(.red)
            } else {
                Text("The storyline is composed and the export tagged in this colour; a grade renders for its headroom (1000 cd/m² in HLG and PQ). The camera's own takes are HLG. ProRes keeps its own rate." + (project.encoding.colour.isHDR ? " SDR clips (A/B) changes only what is SDR: an SDR video, a photo without an HDR gain map (a screenshot, another camera's JPEG) and titles. HDR clips and HDR photos look the same in both. A puts SDR white at reference white and its middle tones a little darker; B keeps its middle tones as an SDR screen shows them. Compare them on a title or a screenshot, and say which you keep." : ""))
            }
        }
    }

    // MARK: The sound

    private var sound: some View {
        Section {
            Picker("Audio", selection: encoding.audio) {
                ForEach(AudioCodec.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .accessibilityIdentifier("timeline.audioCodec")
            Picker("Sample rate", selection: encoding.sampleRate) {
                ForEach(Encoding.sampleRates, id: \.self) { Text("\(Double($0) / 1000, format: .number) kHz").tag($0) }
            }
            .accessibilityIdentifier("timeline.sampleRate")
            if encoding.wrappedValue.audio == .aac {
                Picker("Bit rate", selection: encoding.audioKbps) {
                    ForEach(Encoding.audioKbpsChoices, id: \.self) { Text("\($0) kb/s").tag($0) }
                }
                .accessibilityIdentifier("timeline.audioKbps")
            }
        } header: {
            Text("Sound")
        } footer: {
            Text("Stereo, each clip at its own level.")
        }
    }
}
