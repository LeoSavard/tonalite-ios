// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Photos taken before, merged (docs/PANORAMA.md, "From photos taken before", "HDR merge and focus stacks"): photos
// chosen in Photos or in Files, any camera's, merged into one linear DNG (PhotoMerge) in a folder of its own under
// Shots, then opened in the editor. Three kinds: a panorama (photos turned about one place, placed by what they show),
// HDR (one view at several exposures) and a focus stack (one view focused at several distances). The web editor has no
// merge yet (the server's are developer tools, tonality-editor `crates/merge`): this is the phone's, as its camera is.

import Library
import PhotoMerge
import PhotosUI
import Still
import Stitch
import SwiftUI
import UniformTypeIdentifiers

/// What the photos make.
enum MergeKind: String, CaseIterable, Identifiable {
    case panorama, hdr, focusStack
    var id: Self { self }

    var title: String {
        switch self {
        case .panorama: "Panorama"
        case .hdr: "HDR"
        case .focusStack: "Focus stack"
        }
    }

    /// What to choose, and what is done with it.
    var explanation: String {
        switch self {
        case .panorama:
            "Choose two or more photos that overlap, taken from one place while turning the camera. They are placed by what they show, their light matched, and merged into one DNG in Shots; then it opens here to edit."
        case .hdr:
            "Choose two or more photos of one view at different exposures, on a tripod or held steady. They are lined up, each place taken from the photos that measured it best, what moved between them taken from fewer, and merged into one DNG in Shots that keeps the light of all; then it opens here to edit."
        case .focusStack:
            "Choose two or more photos of one view focused at different distances. They are lined up, each place taken from the photo sharpest there, and merged into one DNG in Shots, cropped to what every photo saw; then it opens here to edit."
        }
    }

    /// What decides the order, and which photo the others are lined up to.
    var order: String {
        switch self {
        case .panorama: "Merged in the order they were taken, where every photo says when; otherwise as chosen."
        case .hdr: "The others are lined up to the photo of the middle exposure."
        case .focusStack: "In the order they were taken, where every photo says when, otherwise as chosen; the others are lined up to the middle one."
        }
    }

    /// The folder's name under Shots, before its date.
    var folder: String {
        switch self {
        case .panorama: "merge"
        case .hdr: "hdr"
        case .focusStack: "stack"
        }
    }
}

@MainActor @Observable
final class MergePhotosModel {
    var kind = MergeKind.panorama
    /// The photos chosen, copied into `work`, in the order they will be merged.
    private(set) var sources: [PhotoMerge.Source] = []
    /// What is being done ("Reading the photos", "Placing", …) while a merge runs.
    private(set) var merging: String?
    private(set) var share = 0.0
    /// Photos still being fetched from the library or Files.
    private(set) var fetching = 0
    var problem: String?
    /// Each photo as its sensor read it, whatever way the phone said it was held (PhotoMerge.merge).
    var ignoreRotation = false
    /// The tone smoothing pass (Photometric.smoothed).
    var smoothTones = true
    /// Each place from one photo, the seams cut where the photos agree (Stitch's Seams): no ghosts of what moved.
    var cutSeams = true
    /// What a panorama is drawn on; nil, what its view takes by itself.
    var projection: Projection?
    /// Where the chosen photos are copied while they are merged: gone when the sheet closes.
    private let work = FileManager.default.temporaryDirectory.appendingPathComponent("merge-\(UUID().uuidString)", isDirectory: true)

    init() { try? FileManager.default.createDirectory(at: work, withIntermediateDirectories: true) }

    func discard() { try? FileManager.default.removeItem(at: work) }

    func remove(_ source: PhotoMerge.Source) {
        sources.removeAll { $0 == source }
        try? FileManager.default.removeItem(at: source.url)
    }

    /// Photos chosen in the library: their originals (a RAW where there is one).
    func add(_ items: [PhotosPickerItem]) {
        let ids = items.compactMap(\.itemIdentifier)
        if ids.count < items.count { problem = "Some of those photos aren't in your library." }
        guard !ids.isEmpty else { return }
        fetching += ids.count
        Task {
            let status = await PhotoLibrary.requestAccess()
            guard status == .authorized || status == .limited else {
                problem = PhotoLibraryError.notAuthorized.description
                fetching -= ids.count
                return
            }
            var added: [PhotoMerge.Source] = []
            for id in ids {
                do {
                    let original = try await PhotoLibrary.original(localIdentifier: id)
                    let kept = work.appendingPathComponent(UUID().uuidString).appendingPathExtension(original.url.pathExtension)
                    try FileManager.default.moveItem(at: original.url, to: kept)
                    added.append(PhotoMerge.Source(url: kept, name: original.filename))
                } catch {
                    problem = "A photo couldn't be read: \(error)"
                }
                fetching -= 1
            }
            await take(added)
        }
    }

    /// Photos chosen in Files: copied, since Files lends them only for a moment.
    func add(_ urls: [URL]) {
        var added: [PhotoMerge.Source] = []
        for url in urls {
            let lent = url.startAccessingSecurityScopedResource()
            defer { if lent { url.stopAccessingSecurityScopedResource() } }
            let kept = work.appendingPathComponent(UUID().uuidString).appendingPathExtension(url.pathExtension)
            do {
                try FileManager.default.copyItem(at: url, to: kept)
                added.append(PhotoMerge.Source(url: kept, name: url.lastPathComponent))
            } catch {
                problem = "\(url.lastPathComponent) couldn't be read: \(error.localizedDescription)"
            }
        }
        Task { await take(added) }
    }

    /// Adds photos, then orders them all by when they were taken (where every one says).
    private func take(_ added: [PhotoMerge.Source]) async {
        let all = sources + added
        sources = await Task.detached(priority: .userInitiated) { PhotoMerge.ordered(all) }.value
    }

    /// Merges the photos into Shots/<kind>-…/merged_<first>-<last>.dng (`Shot.mergedName`); `done` gets the DNG,
    /// and the names of the photos that share nothing with the others and are not in it.
    func merge(done: @escaping (URL, [String]) -> Void) {
        guard sources.count >= 2, merging == nil else { return }
        merging = "Reading the photos"
        share = 0
        problem = nil
        let kind = kind
        let folder = PhotoModel.newFolder(Date(), kind: kind.folder)
        let sources = sources
        let url = folder.appendingPathComponent(Shot.mergedName(of: sources.map(\.name)))
        let (projection, ignoreRotation, smoothTones, cutSeams) = (self.projection, self.ignoreRotation, self.smoothTones, self.cutSeams)
        let progress = Self.progress(self)
        Task {
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let out = try await Task.detached(priority: .userInitiated) {
                    switch kind {
                    case .panorama:
                        try PhotoMerge.merge(sources, to: url, projection: projection, ignoreRotation: ignoreRotation, smoothTones: smoothTones,
                                             cutSeams: cutSeams, progress: progress)
                    case .hdr: try PhotoMerge.hdr(sources, to: url, progress: progress)
                    case .focusStack: try PhotoMerge.focusStack(sources, to: url, progress: progress)
                    }
                }.value
                Takes.shared.say("\(kind.title) of photos: \(folder.lastPathComponent)/\(out.url.lastPathComponent); "
                                 + out.notes.joined(separator: "; "))
                merging = nil
                done(out.url, out.leftOut)
            } catch {
                try? FileManager.default.removeItem(at: folder)
                problem = "The merge failed: " + (error as NSError).localizedDescription
                merging = nil
            }
        }
    }

    nonisolated private static func progress(_ model: MergePhotosModel) -> @Sendable (String, Double) -> Void {
        { [weak model] what, share in
            Task { @MainActor in
                guard let model, model.merging != nil else { return }
                (model.merging, model.share) = (what, share)
            }
        }
    }
}

struct MergePhotosView: View {
    /// The merged DNG, to open in the editor.
    let open: (URL) -> Void
    @State private var model = MergePhotosModel()
    @State private var choosing = false
    @State private var picked: [PhotosPickerItem] = []
    @State private var browsing = false
    @Environment(\.dismiss) private var dismiss
    /// The merge on its own low-energy screen with the screen kept on (WorkingScreen.swift; the owner, 2026-12-19).
    @State private var working = false
    /// A panorama merged without some of its photos: said before it opens.
    @State private var partial: (url: URL, leftOut: [String])?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("What to make", selection: $model.kind) {
                        ForEach(MergeKind.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("merge.kind")
                    .disabled(model.merging != nil)
                    Text(model.kind.explanation)
                        .font(.subheadline).foregroundStyle(Color.fg2)
                    HStack(spacing: 8) {
                        button("From Photos", systemImage: "photo.on.rectangle") { choosing = true }
                            .accessibilityIdentifier("merge.photos")
                        button("From Files", systemImage: "folder") { browsing = true }
                            .accessibilityIdentifier("merge.files")
                    }
                    .disabled(model.merging != nil)
                }
                .listRowBackground(Color.clear)
                if !model.sources.isEmpty || model.fetching > 0 {
                    Section(model.sources.count == 1 ? "1 photo" : "\(model.sources.count) photos") {
                        ForEach(model.sources, id: \.url) { source in
                            HStack {
                                Text(source.name).font(.subheadline).foregroundStyle(Color.fg)
                                    .lineLimit(1).truncationMode(.middle)
                                Spacer()
                                Button("Remove \(source.name)", systemImage: "minus.circle") { model.remove(source) }
                                    .labelStyle(.iconOnly).foregroundStyle(Color.fg2)
                                    .disabled(model.merging != nil)
                            }
                        }
                        if model.fetching > 0 {
                            HStack { ProgressView(); Text("Fetching \(model.fetching)").foregroundStyle(Color.fg2) }
                        }
                    }
                }
                if model.kind == .panorama { panoramaOptions }
                Section {
                    if let what = model.merging {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(what).font(.subheadline).foregroundStyle(Color.fg)
                            ProgressView(value: model.share)
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("merge.progress")
                    } else {
                        Button("Merge") {
                            working = true
                            model.merge { url, leftOut in
                                working = false
                                // The cover gone first, then the sheet, then the editor.
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                                    guard leftOut.isEmpty else { return partial = (url, leftOut) }
                                    dismiss()
                                    open(url)
                                }
                            }
                        }
                        .disabled(model.sources.count < 2 || model.fetching > 0)
                        .accessibilityIdentifier("merge.go")
                    }
                    if let problem = model.problem {
                        Text(problem).font(.footnote).foregroundStyle(Color.fg2)
                    }
                } footer: {
                    Text(model.kind.order)
                }
            }
            .scrollContentBackground(.hidden)
            .background(Color.ground)
            .navigationTitle("Merge photos")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }.disabled(model.merging != nil)
                }
            }
            .fullScreenCover(isPresented: $working) {
                WorkingScreen(title: "Merging \(model.sources.count) photos", step: model.merging, fraction: model.share,
                              failed: model.merging == nil ? model.problem : nil,
                              note: "The screen stays on until this ends; keep Tonalité open.") {
                    WorkingButton("Back") { working = false }
                        .accessibilityIdentifier("working.back")
                }
            }
            .alert(partial?.leftOut.count == 1 ? "1 photo left out" : "\(partial?.leftOut.count ?? 0) photos left out",
                   isPresented: Binding(get: { partial != nil }, set: { if !$0 { partial = nil } }), presenting: partial) { merged in
                Button("Open the panorama") {
                    dismiss()
                    open(merged.url)
                }
                .accessibilityIdentifier("merge.open")
            } message: { merged in
                Text("Nothing in \(Self.named(merged.leftOut)) was found in the other photos, so the panorama was made without \(merged.leftOut.count == 1 ? "it" : "them").")
            }
            .photosPicker(isPresented: $choosing, selection: $picked, matching: .images, photoLibrary: .shared())
            .onChange(of: picked) { _, items in
                guard !items.isEmpty else { return }
                picked = []
                model.add(items)
            }
            .fileImporter(isPresented: $browsing, allowedContentTypes: [.rawImage, .image], allowsMultipleSelection: true) { result in
                if case .success(let urls) = result { model.add(urls) }
            }
        }
        .interactiveDismissDisabled(model.merging != nil)
        .onDisappear { model.discard() }
    }

    /// The photos by name, the first three of many.
    private static func named(_ photos: [String]) -> String {
        (photos.count > 4 ? photos.prefix(3) + ["\(photos.count - 3) others"] : photos).formatted()
    }

    /// A panorama's own choices.
    private var panoramaOptions: some View {
        Section {
            Picker("Projection", selection: $model.projection) {
                Text("Automatic").tag(Projection?.none)
                ForEach(Projection.allCases, id: \.self) { Text($0.title).tag(Projection?.some($0)) }
            }
            .accessibilityIdentifier("merge.projection")
            Toggle("Ignore each photo's rotation", isOn: $model.ignoreRotation)
                .accessibilityIdentifier("merge.ignoreRotation")
            Toggle("Smooth tones", isOn: $model.smoothTones)
                .accessibilityIdentifier("merge.smoothTones")
            Toggle("Cut around moving things", isOn: $model.cutSeams)
                .accessibilityIdentifier("merge.cutSeams")
        } footer: {
            Text("A flat picture keeps straight lines straight and cuts off what is far to the sides; a cylinder or a sphere holds more and bows the lines. Automatic is flat unless that would cut off a third or more. Ignore rotation when the phone pointed up or down: it can't tell which way it is held there, and may say it turned between photos when it didn't. Smooth tones evens out the light where the photos meet, past what one brightness for each can. Cut around moving things takes each place from one photo, the seams where the photos agree, so that branches or people that moved don't show twice.")
        }
        .disabled(model.merging != nil)
    }

    private func button(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.subheadline.weight(.medium))
                .frame(maxWidth: .infinity, minHeight: 44)
                .foregroundStyle(Color.ground)
                .background(Color.fg, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}
