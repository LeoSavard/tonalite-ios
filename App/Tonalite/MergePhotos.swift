// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Photos taken before, merged (docs/PANORAMA.md, "From photos taken before", "HDR merge and focus stacks"): photos
// chosen in Photos or in Files, any camera's, merged into one linear DNG (PhotoMerge) in a folder of its own under
// Shots, then opened in the editor. Four kinds: a panorama (photos turned about one place, placed by what they show),
// HDR (one view at several exposures), a focus stack (one view focused at several distances) and a paper print from
// close-ups of it (docs/PRINT.md). The web editor has no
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
    case panorama, hdr, focusStack, print
    var id: Self { self }

    var title: String {
        switch self {
        case .panorama: "Panorama"
        case .hdr: "HDR"
        case .focusStack: "Focus stack"
        case .print: "Printed photo"
        }
    }

    /// What to do next, in a few words.
    var explanation: String {
        switch self {
        case .panorama:
            "Choose photos that overlap, taken from one place."
        case .hdr:
            "Choose photos of one view at different exposures."
        case .focusStack:
            "Choose photos of one view, focused at different distances."
        case .print:
            "Choose overlapping close-ups of one photo on paper, or take them here."
        }
    }

    /// What is done with them, for who asks: how they are joined, what decides the order, where it goes.
    var details: String {
        switch self {
        case .panorama: "They are placed by what they show and their light is matched, in the order they were taken where every photo says when, otherwise as chosen. The merge is one DNG in Shots, and opens here to edit."
        case .hdr: "On a tripod or held steady. The others are lined up to the photo of the middle exposure; each place comes from the photos that measured it best, and what moved from fewer. The merge is one DNG in Shots that keeps the light of all, and opens here to edit."
        case .print: "Photos of parts of a print, taken from close, each overlapping the next by a third or more; one of the whole print may be among them. Where the camera stood for each and how the print curls are found from what the photos share; each place comes from the photos that agree on it, so the paper's sparkle in one photo is left out. The merge is one DNG in Shots of the print seen square and flat, and opens here to edit."
        case .focusStack: "The others are lined up to the middle one, in the order they were taken where every photo says when, otherwise as chosen; each place comes from the photo sharpest there. The merge is one DNG in Shots, cropped to what every photo saw, and opens here to edit."
        }
    }

    /// The merge in a sentence: "the panorama".
    var name: String {
        switch self {
        case .panorama: "panorama"
        case .hdr: "HDR photo"
        case .focusStack: "focus stack"
        case .print: "printed photo"
        }
    }

    /// The folder's name under Shots, before its date.
    var folder: String {
        switch self {
        case .panorama: "merge"
        case .hdr: "hdr"
        case .focusStack: "stack"
        case .print: "print"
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
    /// A print's photos: each one's own veil of light thrown back by the paper taken off (PrintMerge.Options.glare).
    var removeGlare = true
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
        let removeGlare = removeGlare
        let progress = Self.progress(self)
        Task {
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let out = try await Task.detached(priority: .userInitiated) {
                    let out: Merge.Outcome = switch kind {
                    case .panorama:
                        try PhotoMerge.merge(sources, to: url, projection: projection, ignoreRotation: ignoreRotation, smoothTones: smoothTones,
                                             cutSeams: cutSeams, progress: progress)
                    case .hdr: try PhotoMerge.hdr(sources, to: url, progress: progress)
                    case .focusStack: try PhotoMerge.focusStack(sources, to: url, progress: progress)
                    case .print: try PhotoMerge.paperPrint(sources, to: url, glare: removeGlare, progress: progress)
                    }
                    // Its small picture for the library, made with it.
                    _ = ShotPreviews.shared.image(for: out.url)
                    return out
                }.value
                // Said without the photos' names, the merge's own among them: it is made of theirs.
                Takes.shared.say("\(kind.title) of \(sources.count) photos: \(folder.lastPathComponent); "
                                 + Diagnostics.unnamed(out.notes.joined(separator: "; "), photos: sources.map(\.name)))
                merging = nil
                done(out.url, out.leftOut)
            } catch {
                try? FileManager.default.removeItem(at: folder)
                Takes.shared.say("\(kind.title) of \(sources.count) photos failed: \(Diagnostics.why(error))")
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
    /// Home's menu: the kind and the photos chosen there (MergeTool.swift).
    var start: MergeChosen?
    @State private var model = MergePhotosModel()
    @State private var choosing = false
    @State private var picked: [PhotosPickerItem] = []
    @State private var browsing = false
    @Environment(\.dismiss) private var dismiss
    /// The merge on its own low-energy screen with the screen kept on (WorkingScreen.swift; the owner, 2026-12-19).
    @State private var working = false
    /// A panorama's options, folded.
    @State private var optionsOpen = false
    /// Merged without some of its photos: said before it opens.
    @State private var partial: (url: URL, leftOut: [String])?
    /// The print's own camera, over this sheet.
    @State private var takingPrint = false
    /// `start` taken in: once, not again as a cover over the sheet goes.
    @State private var started = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ChoiceRow(name: "What to make", all: MergeKind.allCases, chosen: model.kind, label: \.title, id: { "merge.kind." + $0.rawValue }, across: 2) {
                        model.kind = $0
                    }
                    .disabled(model.merging != nil)
                    Hint(model.kind.explanation, more: model.kind.details)
                        .id(model.kind)
                    HStack(spacing: 8) {
                        // White while choosing is what comes next; then Merge is.
                        WideButton("From Photos", systemImage: "photo.on.rectangle", quiet: enough) { choosing = true }
                            .identified("merge.photos")
                        WideButton("From Files", systemImage: "folder", quiet: enough) { browsing = true }
                            .identified("merge.files")
                    }
                    .disabled(model.merging != nil)
                    if model.kind == .print {
                        // With the app's own camera, guided over the print (PrintCamera.swift).
                        WideButton("Take the photos", systemImage: "camera", quiet: !model.sources.isEmpty) { takingPrint = true }
                            .identified("merge.print.take")
                            .disabled(model.merging != nil)
                    }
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
                if model.kind == .print {
                    Section {
                        option("Remove glare", "Takes off the light the paper threw back in each photo.", $model.removeGlare, id: "merge.removeGlare")
                    }
                    .disabled(model.merging != nil)
                }
                Section {
                    if let what = model.merging {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(what).font(.subheadline).foregroundStyle(Color.fg)
                            ProgressView(value: model.share)
                        }
                        .accessibilityElement(children: .combine)
                        .identified("merge.progress")
                    } else {
                        WideButton("Merge", systemImage: "rectangle.split.3x1", quiet: !enough) {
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
                        .disabled(!enough || model.fetching > 0)
                        .identified("merge.go")
                    }
                    if let problem = model.problem {
                        Text(problem).font(.footnote).foregroundStyle(Color.fg2)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Color.ground)
            .navigationTitle("Merge photos")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }.disabled(model.merging != nil)
                        .tint(Color.fg)
                }
            }
            .fullScreenCover(isPresented: $working) {
                WorkingScreen(title: "Merging \(model.sources.count) photos", step: model.merging, fraction: model.share,
                              failed: model.merging == nil ? model.problem : nil,
                              note: "The screen stays on until this ends; keep Tonalité open.") {
                    WorkingButton("Back") { working = false }
                        .identified("working.back")
                }
            }
            .fullScreenCover(isPresented: $takingPrint) {
                PrintCameraView(glare: model.removeGlare) { url in
                    takingPrint = false
                    // The cover gone first, then the sheet, then the editor.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                        dismiss()
                        open(url)
                    }
                }
            }
            .alert(partial?.leftOut.count == 1 ? "1 photo left out" : "\(partial?.leftOut.count ?? 0) photos left out",
                   isPresented: Binding(get: { partial != nil }, set: { if !$0 { partial = nil } }), presenting: partial) { merged in
                Button("Open the \(model.kind.name)") {
                    dismiss()
                    open(merged.url)
                }
                .identified("merge.open")
            } message: { merged in
                Text("Nothing in \(Self.named(merged.leftOut)) was found in the other photos, so the \(model.kind.name) was made without \(merged.leftOut.count == 1 ? "it" : "them").")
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
        .onAppear {
            guard let start, !started else { return }
            started = true
            model.kind = start.kind
            if !start.items.isEmpty { model.add(start.items) }
            if !start.files.isEmpty { model.add(start.files) }
        }
        .onDisappear { model.discard() }
    }

    /// The photos by name, the first three of many.
    private static func named(_ photos: [String]) -> String {
        (photos.count > 4 ? photos.prefix(3) + ["\(photos.count - 3) others"] : photos).formatted()
    }

    /// A panorama's own choices.
    private var panoramaOptions: some View {
        Section {
            // Folded behind one row, which says what is lit, as the camera's panorama has its own (docs/UX-REVIEW.md). A button and
            // not a DisclosureGroup, which a tap on its words did not open (the walk, 2026-12-25).
            Button { withAnimation { optionsOpen.toggle() } } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Options").foregroundStyle(Color.fg)
                        if !optionsOpen { Text(lit).font(.footnote).foregroundStyle(Color.fg2) }
                    }
                    Spacer()
                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Color.fg2)
                        .rotationEffect(.degrees(optionsOpen ? 90 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Options, " + lit)
            .accessibilityValue(optionsOpen ? "Open" : "Folded")
            .identified("merge.options")
            if optionsOpen {
                Picker("Projection", selection: $model.projection) {
                    Text("Automatic").tag(Projection?.none)
                    ForEach(Projection.allCases, id: \.self) { Text($0.title).tag(Projection?.some($0)) }
                }
                .identified("merge.projection")
                option("Ignore each photo's rotation", "For photos taken straight up or down.", $model.ignoreRotation, id: "merge.ignoreRotation")
                option("Smooth tones", "Evens out the light where the photos meet.", $model.smoothTones, id: "merge.smoothTones")
                option("Cut around moving things", "Nobody who walked by shows twice.", $model.cutSeams, id: "merge.cutSeams")
            }
        }
        .disabled(model.merging != nil)
    }

    /// Photos enough to merge.
    private var enough: Bool { model.sources.count >= 2 }

    /// What the options are now, for the row that folds them.
    private var lit: String {
        ([model.projection?.title ?? "Automatic"] + [model.ignoreRotation ? "rotation ignored" : nil, model.smoothTones ? "smooth tones" : nil,
                                                    model.cutSeams ? "cut around moving things" : nil].compactMap { $0 }).joined(separator: ", ")
    }

    private func option(_ title: String, _ what: String, _ on: Binding<Bool>, id: String) -> some View {
        Toggle(isOn: on) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(what).font(.footnote).foregroundStyle(Color.fg2)
            }
        }
        .identified(id)
    }
}
