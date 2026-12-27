// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Develop, asked for: what the film is made as, where it is asked (the owner, 2026-12-26: "It should be easier to change
// the settings for developing a take, they are buried in the video mode or the takes page and it's not obvious that the
// process takes two steps"). As Export is for a photo (ExportSheet.swift): a sheet with its choices, remembered, and its one
// action in the bar. It opens from Develop on a take's tile, on a take's page, and for every take at once; the settings are
// the same as Settings → Camera's (`DevelopOptions`, below). No web counterpart: the web's develop is the server's.

import Capture
import RawIngest
import Server
import SwiftUI
import Video

struct DevelopSheet: View {
    let takes: [TakesModel.Take]
    @State private var model = TakesModel.shared
    @ObservedObject private var store = CameraSettings.store
    @Bindable private var settings = AppSettings.shared
    @State private var onServer = false
    @State private var lengths: [String: Double] = [:]
    @Environment(\.dismiss) private var dismiss

    /// Your server has them all, and develops.
    private var serverCan: Bool { takes.allSatisfy(model.serverCanDevelop) }
    /// Some have no mosaic here any more: only the server can.
    private var onlyServer: Bool { takes.contains { !$0.toDevelop } }

    var body: some View {
        NavigationStack {
            Form {
                Group {
                    Section { steps }
                    // Where, only if there is a choice.
                    if serverCan, !onlyServer {
                        Section("Where") {
                            ChoiceRow(name: "Where", all: [false, true], chosen: onServer, label: { $0 ? "On your server" : "On this iPhone" },
                                      id: { $0 ? "develop.where.server" : "develop.where.phone" }) { onServer = $0 }
                        }
                    }
                    if onServer {
                        Section {
                            DevelopSizes(tests: false)
                        } header: { Text("The film") } footer: {
                            Text("Your server makes it in its own format, and sends it back.").font(.footnote).foregroundStyle(Color.fg2)
                        }
                    } else {
                        Section {
                            DevelopOptions()
                        } header: { Text("The film") } footer: { footer }
                    }
                }
                .listRowBackground(Color.panel)
            }
            .scrollContentBackground(.hidden)
            .background(Color.ground)
            .navigationTitle("Develop")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() }.tint(Color.fg) }
                ToolbarItem(placement: .confirmationAction) {
                    Button { start() } label: {
                        Text(takes.count == 1 ? "Develop" : "Develop \(takes.count)").fontWeight(.semibold).foregroundStyle(Color.ground)
                    }
                    .buttonStyle(.glassProminent)
                    .tint(Color.fg)
                    .identified("develop.start")
                }
            }
        }
        .preferredColorScheme(.dark)
        .onAppear { onServer = onlyServer || (serverCan && settings.developWhere == .server) }
        .task { for t in takes { lengths[t.id] = await TakePictures.shared.length(t) } }
    }

    /// The two steps, the first done: what was recorded, and what this makes of it.
    private var steps: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                if let take = takes.first {
                    TakePicture(take: take).frame(width: 112)
                        .clipShape(RoundedRectangle(cornerRadius: Metrics.photoRadius, style: .continuous))
                }
                VStack(alignment: .leading, spacing: 8) {
                    step("checkmark.circle.fill", "Recorded", takes.count == 1 ? takes.first.map { VideoItem.take($0).name.title } ?? "" : "\(takes.count) takes", done: true)
                    step("2.circle", "Develop", "Into \(takes.count == 1 ? "a film" : "films") to watch, grade and cut", done: false)
                }
            }
            Hint("Recording keeps what the sensor saw; developing makes the film.",
                 more: "So a take can be developed again, at another size or in another format, for as long as its recording is kept.", font: .footnote)
        }
        .padding(.vertical, 4)
    }

    private func step(_ symbol: String, _ title: String, _ text: String, done: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol).foregroundStyle(done ? Color.fg2 : Color.fg)
            VStack(alignment: .leading, spacing: 0) {
                Text(title).font(.subheadline.weight(.medium)).foregroundStyle(done ? Color.fg2 : Color.fg)
                Text(text).font(.caption).foregroundStyle(Color.fg2)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(done ? "Done" : "Next"): \(title), \(text)")
    }

    /// How large the film will be, where the format says; and what goes on without the app.
    private var footer: some View {
        VStack(alignment: .leading, spacing: 4) {
            let seconds = takes.compactMap { lengths[$0.id] }.reduce(0, +)
            if store.record.movie.codec.isHEVC, seconds > 0 {
                let bytes = Int64(seconds * Double(store.record.movie.bitsPerSecond) / 8)
                Text("About \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)), for \(VideoModel.time(seconds)).")
            }
            Text("It goes on with the phone locked while iOS allows, else when you come back.")
        }
        .font(.footnote).foregroundStyle(Color.fg2)
    }

    private func start() {
        if onServer {
            for t in takes { Task { await model.developOnServer(t) } }
        } else {
            model.develop(takes)
        }
        // Remembered, where there was a choice.
        if serverCan, !onlyServer { settings.developWhere = onServer ? .server : .phone }
        dismiss()
    }
}

/// The film's size: a chip each, the two a person wants; those for a test of the sensor only where one is chosen.
struct DevelopSizes: View {
    @ObservedObject private var store = CameraSettings.store
    /// Whether those for a test may show: not to your server, which makes neither.
    var tests = true

    var body: some View {
        let size = store.record.develop.size, usual = size == .full || size == .half
        VStack(alignment: .leading, spacing: 8) {
            Text("Size").foregroundStyle(Color.fg)
            ChoiceRow(name: "Size", all: [.full, .half] + (tests && !usual ? [size] : []), chosen: tests || usual ? size : .full,
                      label: Self.label, id: { "develop.size.\($0.rawValue)" }) { store.record.develop.size = $0 }
        }
        .padding(.vertical, 4)
    }

    static func label(_ s: DevelopSize) -> String {
        switch s {
        case .full: "Full, 4216 × 3016"
        case .half: "Half, 2112 × 1512"
        case .grey: "Grey"
        case .combined: "Combined"
        }
    }
}

/// What a take is developed into: Settings → Camera's and the sheet's. The film first; what few change, folded.
struct DevelopOptions: View {
    @ObservedObject private var store = CameraSettings.store
    @State private var more = false

    var body: some View {
        DevelopSizes()
        Picker("Format", selection: $store.record.movie.codec) {
            ForEach(Codec.allCases, id: \.self) { Text($0.label).tag($0) }
        }
        .identified("develop.format")
        if store.record.movie.codec.isHEVC {
            Picker("Mean rate", selection: $store.record.movie.bitsPerSecond) {
                ForEach([10, 15, 25, 35, 50, 75, 100, 150, 200, 300, 400], id: \.self) { Text("\($0) Mbit/s").tag($0 * 1_000_000) }
            }
            .identified("develop.rate")
        }
        VStack(alignment: .leading, spacing: 4) {
            Toggle("Delete the recording once developed", isOn: $store.record.deleteMosaicAfterDevelop)
                .identified("develop.delete")
            if store.record.deleteMosaicAfterDevelop {
                Text("The take can’t be developed again, or sent to your server.").font(.footnote).foregroundStyle(Color.warning)
            }
        }
        DisclosureGroup("More", isExpanded: $more) {
            Picker("Size, for tests", selection: $store.record.develop.size) {
                Text("full, 4216 × 3016").tag(DevelopSize.full); Text("half, 2112 × 1512").tag(DevelopSize.half)
                Text("grey, 4224 × 3024").tag(DevelopSize.grey); Text("combined, 4224 × 3024").tag(DevelopSize.combined)
            }
            if store.record.develop.size == .half {
                Toggle("Reconstruct highlights", isOn: $store.record.develop.highlights)
            }
            if store.record.develop.size == .grey || store.record.develop.size == .combined {
                Toggle("Corrected locally", isOn: $store.record.develop.local)
            }
            if store.record.develop.size == .half || store.record.develop.size == .combined {
                Toggle("Red and blue centred", isOn: $store.record.develop.aligned)
            }
            Picker("Frames at once", selection: $store.record.develop.framesInFlight) {
                ForEach([1, 2, 3, 4], id: \.self) { Text("\($0)").tag($0) }
            }
            explanation
        }
        .tint(Color.fg2)
        .identified("develop.more")
    }

    private static let framesAtOnce = "Frames at once: fewer when the phone is hot; the movie is the same."

    @ViewBuilder private var explanation: some View {
        Group {
            switch store.record.develop.size {
            case .full:
                Text(Self.framesAtOnce)
            case .half:
                Hint("Half: one pixel for each 2 × 2 of the sensor; several times less work.",
                     more: "Reconstruct highlights works as at full size; off, a clipped highlight is white. " + Self.framesAtOnce)
            case .grey:
                Hint("Grey: each point of the sensor a grey pixel; its pattern shows in colours.", more: Self.framesAtOnce)
            case .combined:
                Hint("Combined: the grey picture, given the half size’s colour.", more: Self.framesAtOnce)
            }
        }
        .font(.footnote).foregroundStyle(Color.fg2)
    }
}

/// What Develop was pressed for: the sheet's `item`.
struct ToDevelop: Identifiable {
    let takes: [TakesModel.Take]
    var id: String { takes.map(\.id).joined(separator: "|") }
}

extension View {
    func developSheet(_ asked: Binding<ToDevelop?>) -> some View {
        sheet(item: asked) { DevelopSheet(takes: $0.takes) }
    }
}
