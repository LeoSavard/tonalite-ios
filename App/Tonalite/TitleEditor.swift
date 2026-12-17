// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A title's words and look (Cut/Title.swift; the owner, 2026-12-16: "Ready-made styles first, then plain text too"):
// its text, its style (a ready-made one or plain text; choosing one keeps the words), its size, colour, box, weight
// and alignment. Where it sits is the Transform tool's, on the picture. Opened by Edit clip with a title chosen. The
// web has no titles yet.

import Cut
import SwiftUI

struct TitleEditor: View {
    let model: VideoModel
    let index: Int
    @State private var title: Project.Title
    @Environment(\.dismiss) private var dismiss

    init(model: VideoModel, index: Int) {
        self.model = model
        self.index = index
        _title = State(initialValue: model.project.overlays[safe: index]?.title ?? Project.Title.preset(.plain).title)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Words") {
                    TextField("Title", text: $title.text, axis: .vertical)
                        .lineLimit(1...5)
                        .accessibilityIdentifier("title.text")
                }
                Section {
                    Picker("Style", selection: Binding(get: { title.style }, set: { restyle($0) })) {
                        ForEach(Project.Title.Style.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    .accessibilityIdentifier("title.style")
                    LabeledContent("Size") {
                        Slider(value: $title.size, in: 0.02...0.25)
                            .accessibilityValue("\(Int((title.size * 100).rounded())) % of the frame's height")
                            .accessibilityIdentifier("title.size")
                    }
                    ColorPicker("Colour", selection: Binding(get: { colour }, set: { setColour($0) }), supportsOpacity: false)
                        .accessibilityIdentifier("title.colour")
                    Toggle("Box behind", isOn: $title.box).accessibilityIdentifier("title.box")
                    Toggle("Bold", isOn: $title.bold).accessibilityIdentifier("title.bold")
                    Picker("Alignment", selection: $title.align) {
                        Text("Left").tag(Project.Title.Align.leading)
                        Text("Centre").tag(Project.Title.Align.centre)
                        Text("Right").tag(Project.Title.Align.trailing)
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("title.align")
                } header: {
                    Text("Look")
                } footer: {
                    Text("Move, scale and turn it on the picture with the Transform tool.")
                }
            }
            .navigationTitle("Title")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.accessibilityIdentifier("title.done")
                }
            }
        }
        // Each change kept a moment after the last, the picture shown again.
        .task(id: title) {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            model.setTitle(title, overlay: index)
        }
        .onDisappear { model.setTitle(title, overlay: index) }
    }

    /// Another style: its size, box, weight and alignment, the words kept (a preset's own words replace only its
    /// placeholder), and its place where the title wasn't moved.
    private func restyle(_ style: Project.Title.Style) {
        // Not moved since its style placed it: the new style's place too (a lower third at the lower left).
        let target = VideoModel.Selection.overlay(index)
        if model.transform(of: target) == Project.Title.preset(title.style).place {
            model.setTransform(Project.Title.preset(style).place, for: target)
        }
        let preset = Project.Title.preset(style).title
        let placeholder = Project.Title.Style.allCases.contains { Project.Title.preset($0).title.text == title.text }
        var t = preset
        if !placeholder { t.text = title.text }
        t.colour = title.colour
        title = t
    }

    private var colour: Color {
        let (r, g, b) = title.rgb
        return Color(red: r, green: g, blue: b)
    }

    private func setColour(_ c: Color) {
        let resolved = c.resolve(in: EnvironmentValues())
        func hex(_ v: Float) -> String { String(format: "%02x", Int((min(max(v, 0), 1) * 255).rounded())) }
        title.colour = "#" + hex(resolved.red) + hex(resolved.green) + hex(resolved.blue)
    }
}

/// A title being edited, for a sheet.
struct TitleRef: Identifiable {
    let index: Int
    var id: Int { index }
}
