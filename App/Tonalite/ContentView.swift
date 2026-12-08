// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The editor, laid out as Tonalité's editor is on a phone (tonality-editor, docs/STYLE.md, "The phone, upright"):
//
//   ┌──────────────────────────────┐
//   │ ▤  name · Saved      ↶  ↷  ⤓ ⋯│  top bar, 48
//   ├──────────────────────────────┤
//   │                           ◌  │  the photo on mid-grey; "the photo alone" at the right edge
//   │           PHOTO              │
//   ├──────────────────────────────┤
//   │ Colour                       │  the open group: its name, its tools as tabs,
//   │ [White balance]  Mixer       │  slider rows of 56, and a 40-point gutter on the thumb's side
//   │ Temperature          5200 K  │  that scrolls them
//   │ ━━━━━━━━━━━●━━━━━━━━━━━━━━  ┃ │
//   ├──────────────────────────────┤
//   │  ☀ Light   ◎ Colour          │  the tool strip, 60
//   └──────────────────────────────┘
//
// On its side: the photo, then a column with the bar and the sheet, then the strip as a column at the edge.

import PhotosUI
import Render
import SwiftUI

struct ContentView: View {
    @State private var model = EditorModel()
    @Environment(\.scenePhase) private var scenePhase
    @State private var selection: PhotosPickerItem?
    @State private var choosing = false
    @State private var tool = Tool.light
    @State private var toolsHidden = false
    /// The photo alone: nothing on it, and no sheet.
    @State private var clean = false
    /// The sheet's share of the screen's height, upright.
    @State private var sheetShare = 0.30
    @State private var confirmingRevert = false
    @Environment(\.displayScale) private var displayScale

    private var editing: Bool { model.phase == .showing || model.phase == .saving }

    var body: some View {
        GeometryReader { geometry in
            let landscape = geometry.size.width > geometry.size.height
            Group {
                if landscape {
                    HStack(spacing: 0) {
                        photo
                        if editing && !(toolsHidden || clean) {
                            VStack(spacing: 0) {
                                topBar
                                ToolSheet(model: model, tool: $tool, side: true, share: $sheetShare, screenHeight: geometry.size.height)
                            }
                            .frame(width: 272)
                            .background(Color.panel.ignoresSafeArea())
                        } else if !editing || toolsHidden || clean {
                            VStack(spacing: 0) { topBar; Spacer() }
                                .frame(width: 272)
                                .background(Color.panel.ignoresSafeArea())
                        }
                        if editing { strip(vertical: true) }
                    }
                } else {
                    VStack(spacing: 0) {
                        topBar
                        photo
                        if editing && !(toolsHidden || clean) {
                            ToolSheet(model: model, tool: $tool, side: false, share: $sheetShare, screenHeight: geometry.size.height)
                                .frame(height: geometry.size.height * sheetShare)
                        }
                        if editing { strip(vertical: false) }
                    }
                }
            }
            .background(Color.ground.ignoresSafeArea())
            .onChange(of: selection) { _, item in
                guard let item else { return }
                let longEdge = max(geometry.size.width, geometry.size.height) * displayScale
                model.open(item, longEdge: Int(longEdge.rounded(.up)))
            }
            #if DEBUG
            .task {
                let longEdge = max(geometry.size.width, geometry.size.height) * displayScale
                model.openForTesting(longEdge: Int(longEdge.rounded(.up)))
                if let name = ProcessInfo.processInfo.arguments.firstIndex(of: "-TonaliteTool")
                    .map({ ProcessInfo.processInfo.arguments[$0 + 1] }), let t = Tool(rawValue: name) {
                    tool = t
                }
            }
            #endif
        }
        .photosPicker(isPresented: $choosing, selection: $selection, matching: .images, photoLibrary: .shared())
        .alert("Tonalité", isPresented: Binding(
            get: { model.notice != nil }, set: { if !$0 { model.notice = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.notice ?? "")
        }
        .confirmationDialog("Revert to the original?", isPresented: $confirmingRevert, titleVisibility: .visible) {
            Button("Revert to original", role: .destructive) { model.revert() }
        } message: {
            Text("Removes every edit from this photo in your library, other apps' edits included.")
        }
        .onChange(of: scenePhase) { _, phase in
            // Leaving the screen saves what is in progress, as leaving the page does in Tonalité.
            if phase != .active { model.saveNow() }
        }
        .preferredColorScheme(.dark)
        .tint(Color.pick)
    }

    // MARK: Top bar

    private var topBar: some View {
        HStack(spacing: 4) {
            Button("Photos", systemImage: "photo.on.rectangle") { choosing = true }
                .controlButton(.quiet)
            VStack(alignment: .leading, spacing: 0) {
                Text(model.filename ?? "Tonalité")
                    .font(.subheadline)
                    .foregroundStyle(Color.fg)
                    .lineLimit(1).truncationMode(.middle)
                if editing { statusLine }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if editing {
                Button("Undo", systemImage: "arrow.uturn.backward") { model.undo() }
                    .controlButton(.quiet).disabled(!model.canUndo)
                Button("Redo", systemImage: "arrow.uturn.forward") { model.redo() }
                    .controlButton(.quiet).disabled(!model.canRedo)
                Button("Save to Photos", systemImage: "square.and.arrow.down") { model.save() }
                    .controlButton(.quiet).disabled(model.phase != .showing || !model.hasUnsavedChanges)
                Menu {
                    Toggle("Histogram", systemImage: "chart.bar.xaxis", isOn: Bindable(model).showHistogram)
                    Button("Reset adjustments", systemImage: "arrow.counterclockwise") { model.reset() }
                        .disabled(model.recipe.isDefault)
                    Button("Revert to original", systemImage: "arrow.uturn.backward.circle", role: .destructive) {
                        confirmingRevert = true
                    }
                    .disabled(!model.canRevert)
                } label: {
                    Label("More", systemImage: "ellipsis")
                }
                .controlButton(.quiet)
                .disabled(model.phase != .showing)
            }
        }
        .padding(.horizontal, 4)
        .frame(minHeight: Metrics.bar)
        .background(Color.panel.ignoresSafeArea(edges: .top))
    }

    /// Whether the edit is saved; unsaved, a tap saves it.
    private var statusLine: some View {
        let (text, kind) = model.status
        let detail = model.info.map { "\($0.isRAW ? "RAW" : "Photo") · \($0.pixelWidth) × \($0.pixelHeight)" }
        return HStack(spacing: 0) {
            if kind == .unsaved {
                // As in Tonalité: the edit saves itself a few seconds after the last change; a tap saves it now.
                Button(text) { model.saveNow() }
                    .buttonStyle(.plain)
                    .underline(pattern: .dot)
                    .foregroundStyle(Color.fg)
                    .accessibilityHint("Saved by itself a few seconds after the last change. Tap to save now.")
            } else {
                Text(text).foregroundStyle(kind == .saved ? Color.fg2 : Color.fg)
            }
            if let detail { Text(verbatim: " · \(detail)").foregroundStyle(Color.muted) }
        }
        .font(.caption)
        .lineLimit(1)
    }

    // MARK: Photo

    private var photo: some View {
        ZStack {
            Color.ground
            if let renderer = model.renderer, editing || model.phase == .loading {
                PhotoCanvas(renderer: renderer)
            }
            if editing && !clean { LoupeOverlay(model: model) }
            if editing { onPhoto }
            placeholder
            activity
        }
        .clipped()
    }

    /// On the photo: the histogram at its left edge; at its right, the photo alone and the way back from it.
    private var onPhoto: some View {
        @Bindable var model = model
        return HStack(alignment: .top) {
            if model.showHistogram && !clean {
                HistogramView(data: model.histogram, clipHigh: $model.clipHigh, clipLow: $model.clipLow)
            }
            Spacer()
            photoButtons
        }
        .padding(8)
    }

    private var photoButtons: some View {
        VStack {
            if clean {
                Button("Show the tools", systemImage: "eye") { clean = false }
                    .controlButton(.overPhoto)
                    .opacity(0.5)
            } else {
                Button("The photo alone", systemImage: "eye.slash") { clean = true }
                    .controlButton(.overPhoto)
                Button("Loupe", systemImage: model.loupeOn ? "magnifyingglass.circle.fill" : "magnifyingglass") {
                    model.loupeOn.toggle()
                }
                .controlButton(.overPhoto)
                .accessibilityAddTraits(model.loupeOn ? .isSelected : [])
                .accessibilityHint("Shows the detail at full resolution; tap the photo to move it")
            }
            Spacer()
        }
    }

    @ViewBuilder private var placeholder: some View {
        switch model.phase {
        case .empty:
            message(title: "No photo", text: "Choose a photo to edit. RAW and Apple ProRAW photos open with their full dynamic range.", tone: .fg2)
        case .failed(let text):
            message(title: "Can't open this photo", text: text, tone: .danger)
        default:
            EmptyView()
        }
    }

    private func message(title: String, text: String, tone: Color) -> some View {
        VStack(spacing: 12) {
            Text(title).font(.headline).foregroundStyle(Color.fg)
            Text(text).font(.subheadline).foregroundStyle(tone).multilineTextAlignment(.center)
            Button { choosing = true } label: {
                Label("Choose a photo", systemImage: "photo.on.rectangle").labelStyle(WordLabelStyle())
            }
            .controlButton(.panel)
        }
        .padding(32)
        .frame(maxWidth: 420)
    }

    /// What the photo is doing, as a chip at the middle of its bottom edge.
    @ViewBuilder private var activity: some View {
        let text: String? = switch model.phase {
        case .loading: "Opening the photo"
        case .saving: "Rendering at full size and saving"
        default: nil
        }
        if let text {
            HStack(spacing: 8) {
                ProgressView().controlSize(.mini).tint(Color.fg)
                Text(text).font(.caption).foregroundStyle(Color.fg)
            }
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(Color.ground.opacity(0.55), in: RoundedRectangle(cornerRadius: Metrics.controlRadius, style: .continuous))
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: Metrics.controlRadius, style: .continuous))
            .frame(maxHeight: .infinity, alignment: .bottom)
            .padding(.bottom, 12)
            .transition(.opacity)
        }
    }

    // MARK: Tool strip

    private func strip(vertical: Bool) -> some View {
        ToolStrip(tool: $tool, toolsHidden: $toolsHidden, clean: $clean, vertical: vertical)
    }
}

/// The open group: its name, its tools as tabs, and the open tool's sliders.
struct ToolSheet: View {
    let model: EditorModel
    @Binding var tool: Tool
    /// A column beside the photo (on its side), rather than a sheet under it.
    let side: Bool
    @Binding var share: Double
    let screenHeight: CGFloat

    @State private var armed = false
    @State private var dragStart: Double?
    private static let heights = [0.22, 0.30, 0.42]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !side { handle }
            VStack(alignment: .leading, spacing: 4) {
                Text(tool.group.label).font(.subheadline.weight(.medium)).foregroundStyle(Color.fg)
                if tool.group.tools.count > 1 { tabs }
            }
            .padding(.horizontal, 16)
            .padding(.top, side ? 8 : 0)
            .padding(.bottom, 8)
            ZStack(alignment: .trailing) {
                ScrollView(.vertical) {
                    ToolPanel(model: model, tool: tool)
                    .padding(.leading, 16)
                    .padding(.trailing, 40)
                    .padding(.bottom, 12)
                }
                .scrollIndicators(.hidden)
                .scrollBounceBehavior(.basedOnSize)
                // Each tool opens at its top, not where the last one was scrolled to.
                .id(tool)
                // The gutter: a swipe here scrolls the tools and never moves a slider.
                Capsule().fill(Color.line.opacity(0.7))
                    .frame(width: 2)
                    .padding(.vertical, 12)
                    .padding(.trailing, 19)
                    .allowsHitTesting(false)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Color.panel)
    }

    /// Tap steps the height small → medium → tall; press and hold, then drag, to set it.
    private var handle: some View {
        Capsule()
            .fill(armed ? Color.fg : Color.line)
            .frame(width: 40, height: 4)
            .frame(maxWidth: .infinity, minHeight: 24)
            .contentShape(Rectangle())
            .onTapGesture {
                let next = Self.heights.first { $0 > share + 0.01 } ?? Self.heights[0]
                withAnimation(.easeOut(duration: 0.2)) { share = next }
            }
            .gesture(
                LongPressGesture(minimumDuration: 0.25)
                    .sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .global))
                    .onChanged { value in
                        guard case .second(true, let drag) = value else { return }
                        armed = true
                        guard let drag else { return }
                        let start = dragStart ?? share
                        dragStart = start
                        share = min(max(start - drag.translation.height / max(screenHeight, 1), 0.18), 0.6)
                    }
                    .onEnded { _ in
                        armed = false
                        dragStart = nil
                    })
            .sensoryFeedback(.impact(weight: .light), trigger: armed)
            .accessibilityElement()
            .accessibilityLabel("Panel height")
            .accessibilityAddTraits(.isButton)
            .accessibilityHint("Tap to change it, or press and hold, then drag")
    }

    /// The group's tools, in a row that only scrolls if it can't fit (a large text size), and then starts at the left
    /// for each group.
    private var tabs: some View {
        ViewThatFits(in: .horizontal) {
            tabRow
            ScrollView(.horizontal) { tabRow }
                .scrollIndicators(.hidden)
                .scrollBounceBehavior(.basedOnSize)
                .id(tool.group)
        }
    }

    private var tabRow: some View {
        HStack(spacing: 4) {
            ForEach(tool.group.tools) { t in
                let on = t == tool
                Button(t.label) { tool = t }
                    .font(.subheadline)
                    .foregroundStyle(on ? Color.fg : Color.fg2)
                    .padding(.horizontal, 12)
                    .frame(height: Metrics.control)
                    .background {
                        RoundedRectangle(cornerRadius: Metrics.controlRadius, style: .continuous)
                            .fill(on ? Color.pickGround : Color.clear)
                            .strokeBorder(on ? Color.pick : Color.clear, lineWidth: 1)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
    }
}

/// The tool strip: one entry per group; tapping the open group's hides its sheet.
struct ToolStrip: View {
    @Binding var tool: Tool
    @Binding var toolsHidden: Bool
    @Binding var clean: Bool
    let vertical: Bool

    var body: some View {
        let current = toolsHidden || clean ? nil : tool.group
        let items = ForEach(ToolGroup.allCases) { g in
            let on = current == g
            Button {
                if on {
                    toolsHidden = true
                } else {
                    if tool.group != g { tool = g.tools[0] }
                    toolsHidden = false
                    clean = false
                }
            } label: {
                VStack(spacing: 4) {
                    Image(systemName: g.symbol)
                        .font(.system(size: 22))
                        .frame(width: 48, height: 32)
                        .background {
                            let shape = RoundedRectangle(cornerRadius: Metrics.controlRadius, style: .continuous)
                            if on { shape.fill(Color.pickGround).strokeBorder(Color.pick, lineWidth: 1) }
                        }
                    Text(g.label).font(.system(size: 13)).lineLimit(1)
                }
                .foregroundStyle(on ? Color.fg : Color.fg2)
                .frame(width: Metrics.stripItem, height: Metrics.strip)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(on ? .isSelected : [])
        }
        return Group {
            if vertical {
                ScrollView(.vertical) { VStack(spacing: 0) { items } }
                    .frame(width: Metrics.stripItem)
                    .background(Color.strip.ignoresSafeArea())
            } else {
                ScrollView(.horizontal) { HStack(spacing: 0) { items } }
                    .frame(height: Metrics.strip)
                    .background(Color.strip.ignoresSafeArea(edges: .bottom))
            }
        }
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize)
    }
}
