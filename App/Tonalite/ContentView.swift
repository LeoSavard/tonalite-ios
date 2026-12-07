// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The one screen for now: choose a photo, see it in full dynamic range, adjust the viewing exposure.

import PhotosUI
import SwiftUI

struct ContentView: View {
    @State private var model = EditorModel()
    @State private var selection: PhotosPickerItem?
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
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) { picker }
                    if model.phase == .showing {
                        ToolbarItem(placement: .bottomBar) { exposure }
                    }
                }
                .toolbarBackgroundVisibility(.hidden, for: .navigationBar)
                .onChange(of: selection) { _, item in
                    guard let item else { return }
                    let longEdge = max(geometry.size.width, geometry.size.height) * displayScale
                    model.open(item, longEdge: Int(longEdge.rounded(.up)))
                }
            }
        }
        .preferredColorScheme(.dark)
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

    private var exposure: some View {
        HStack {
            Image(systemName: "plusminus.circle")
            Slider(value: $model.stops, in: -4...4)
                .frame(minWidth: 180)
            Text(model.stops, format: .number.precision(.fractionLength(1)).sign(strategy: .always()))
                .font(.caption.monospacedDigit())
                .frame(width: 36, alignment: .trailing)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Viewing exposure")
    }
}
