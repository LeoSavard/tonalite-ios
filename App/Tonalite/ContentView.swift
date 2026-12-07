// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The one screen: choose a photo, see it in full dynamic range, edit it, save the edit to Photos.

import PhotosUI
import SwiftUI

struct ContentView: View {
    @State private var model = EditorModel()
    @State private var selection: PhotosPickerItem?
    @State private var tool = Tool.exposure
    @State private var confirmingRevert = false
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        GeometryReader { geometry in
            NavigationStack {
                ZStack {
                    Color.black.ignoresSafeArea()
                    if let renderer = model.renderer {
                        PhotoCanvas(renderer: renderer).ignoresSafeArea()
                    }
                    overlay
                }
                .safeAreaInset(edge: .bottom) {
                    if model.phase == .showing { controls }
                }
                .toolbar { toolbar }
                .toolbarBackgroundVisibility(.hidden, for: .navigationBar)
                #if DEBUG
                .task {
                    let longEdge = max(geometry.size.width, geometry.size.height) * displayScale
                    model.openForTesting(longEdge: Int(longEdge.rounded(.up)))
                }
                #endif
                .onChange(of: selection) { _, item in
                    guard let item else { return }
                    let longEdge = max(geometry.size.width, geometry.size.height) * displayScale
                    model.open(item, longEdge: Int(longEdge.rounded(.up)))
                }
                .alert("Tonalité", isPresented: Binding(
                    get: { model.notice != nil }, set: { if !$0 { model.notice = nil } }
                )) {
                    Button("OK", role: .cancel) {}
                } message: {
                    Text(model.notice ?? "")
                }
                .confirmationDialog(
                    "Revert to Original?", isPresented: $confirmingRevert, titleVisibility: .visible
                ) {
                    Button("Revert to Original", role: .destructive) { model.revert() }
                } message: {
                    Text("Removes every edit from this photo in your library, including other apps' edits.")
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) { picker }
        if model.phase == .showing || model.phase == .saving {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("Reset Adjustments", systemImage: "arrow.counterclockwise") { model.reset() }
                        .disabled(model.recipe.isDefault)
                    Button("Revert to Original", systemImage: "arrow.uturn.backward", role: .destructive) {
                        confirmingRevert = true
                    }
                    .disabled(!model.canRevert)
                } label: {
                    Label("More", systemImage: "ellipsis")
                }
                .disabled(model.phase != .showing)
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button("Save", systemImage: "checkmark") { model.save() }
                    .buttonStyle(.glassProminent)
                    .disabled(model.phase != .showing || !model.hasUnsavedChanges)
            }
        }
    }

    @ViewBuilder private var overlay: some View {
        switch model.phase {
        case .empty:
            ContentUnavailableView {
                Label("No Photo", systemImage: "photo")
            } description: {
                Text("Choose a photo to edit. RAW and Apple ProRAW photos open with their full dynamic range.")
            } actions: {
                picker.buttonStyle(.borderedProminent)
            }
        case .loading:
            ProgressView().controlSize(.large)
        case .saving:
            ProgressView("Saving").controlSize(.large)
                .padding(24)
                .glassEffect(in: .rect(cornerRadius: 20))
        case .failed(let message):
            ContentUnavailableView("Can't Open This Photo", systemImage: "exclamationmark.triangle",
                                   description: Text(message))
        case .showing:
            if let info = model.info {
                VStack {
                    Text(verbatim: "\(info.isRAW ? "RAW" : "Photo") · \(info.pixelWidth) × \(info.pixelHeight)")
                        .font(.caption.monospacedDigit())
                        .padding(.horizontal, 10).padding(.vertical, 4)
                        .glassEffect()
                    Spacer()
                }
                .padding(.top, 8)
            }
        }
    }

    private var picker: some View {
        PhotosPicker(selection: $selection, matching: .images, photoLibrary: .shared()) {
            Label("Choose Photo", systemImage: "photo.badge.plus")
        }
    }

    /// The chosen tool's slider, over a row of tool chips.
    private var controls: some View {
        VStack(spacing: 12) {
            slider
            ScrollView(.horizontal) {
                GlassEffectContainer {
                    HStack(spacing: 8) {
                        ForEach(Tool.allCases) { t in
                            Button {
                                tool = t
                            } label: {
                                Label(t.title, systemImage: t.symbol)
                                    .labelStyle(.titleAndIcon)
                                    .font(.footnote.weight(t == tool ? .semibold : .regular))
                                    .padding(.horizontal, 12).padding(.vertical, 8)
                                    .overlay(alignment: .topTrailing) {
                                        if !t.isDefault(model.recipe) {
                                            Circle().fill(.tint).frame(width: 5, height: 5).offset(x: -4, y: 4)
                                        }
                                    }
                            }
                            .buttonStyle(.plain)
                            .glassEffect(t == tool ? .regular.tint(.accentColor.opacity(0.35)).interactive()
                                                   : .regular.interactive())
                            .accessibilityAddTraits(t == tool ? .isSelected : [])
                        }
                    }
                    .padding(.horizontal)
                }
            }
            .scrollIndicators(.hidden)
        }
        .padding(.bottom, 8)
    }

    private var slider: some View {
        let value = Binding(
            get: { tool.value(model.recipe, asShot: model.asShot) },
            set: { tool.set($0, in: &model.recipe, asShot: model.asShot) })
        return HStack(spacing: 12) {
            Slider(value: value, in: tool.range)
                .accessibilityLabel(Text(tool.title))
                .accessibilityValue(tool.label(value.wrappedValue))
            Text(tool.label(value.wrappedValue))
                .font(.caption.monospacedDigit())
                .frame(width: 64, alignment: .trailing)
            Button("Reset \(Text(tool.title))", systemImage: "arrow.counterclockwise") {
                tool.reset(&model.recipe)
            }
            .labelStyle(.iconOnly)
            .disabled(tool.isDefault(model.recipe))
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .glassEffect(in: .capsule)
        .padding(.horizontal)
    }
}
