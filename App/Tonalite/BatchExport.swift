// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Export a few photos at once (PARITY.md, "Exports and batches": the phone's half; the web's batches run on the
// server, tonality-editor crates/api/src/export.rs): each photo chosen in Recent rendered through its edit by the same
// `Exporter` as the Export sheet, with the settings Export last used, and added to Photos. A batch of many photos and
// whole folders is the server's.

import Decode
import Develop
import Export
import Foundation
import ImageIO
import History
import Library
import Photos
import Render
import Server

@MainActor
enum BatchExport {
    /// What the batch uses: Export's last settings, said in words.
    static func describe(_ s: ExportSettings) -> String {
        let format = switch s.format {
        case .jpeg: "JPEG \(s.quality)"
        case .png: "PNG"
        case .tiff: "16-bit TIFF"
        }
        let size = s.longEdge.map { "\($0) px" } ?? "full size"
        let space = switch s.colorSpace {
        case .srgb: "sRGB"
        case .displayP3: "Display P3"
        case .rec2020: "Rec. 2020"
        }
        return "\(format), \(size), \(space)"
    }

    /// Renders each photo in turn and adds it to Photos; `progress` hears of each as it is done.
    static func run(
        _ keys: [String], settings: ExportSettings, progress: @escaping ([BatchResult]) -> Void
    ) async -> [BatchResult] {
        var done: [BatchResult] = []
        func report(_ key: String, _ reason: String?) {
            done.append(BatchResult(key: key, ok: reason == nil, reason: reason))
            progress(done)
        }
        let gpu: GPU
        let exporter: Exporter
        do {
            gpu = try GPU()
            exporter = try Exporter(gpu: gpu)
        } catch {
            for key in keys { report(key, "this iPhone’s GPU couldn’t be used: \(error.localizedDescription)") }
            return done
        }
        let decoder = ImageDecoder(gpu: gpu)
        let store = try? EditStore.standard()
        // Reading the library is asked for only when the batch holds a photo from it: photos shared from another app
        // are only added, which asks for add-only access (`PhotoLibrary.addPhoto`).
        let fromLibrary = keys.contains { !$0.hasPrefix(ServerPhoto.recentPrefix) && !$0.hasPrefix(ReceivedFiles.keyPrefix) }
        let status = fromLibrary ? await PhotoLibrary.requestAccess() : .notDetermined
        for key in keys {
            if key.hasPrefix(ServerPhoto.recentPrefix) {
                report(key, ExportError.onServer.description)
                continue
            }
            if key.hasPrefix(ReceivedFiles.keyPrefix) {
                // Shared from another app: its file is kept in the app while it is in Recent.
                guard let directory = RecentStore.shared.sharedDirectory, let url = ReceivedFiles.stored(key, in: directory) else {
                    report(key, "it was shared from another app and is no longer kept: share it again")
                    continue
                }
                do {
                    let recipe = (try store?.load(key))?.current ?? EditRecipe()
                    let name = RecentStore.shared.entries.first { $0.key == key }?.fileName ?? url.lastPathComponent
                    let file = try await render(
                        url, name: name, recipe: recipe, settings: settings, exporter: exporter, decoder: decoder)
                    defer { try? FileManager.default.removeItem(at: file) }
                    try await PhotoLibrary.addPhoto(file: file)
                    report(key, nil)
                } catch {
                    report(key, error is PhotoLibraryError || error is ExportError ? "\(error)" : error.localizedDescription)
                }
                continue
            }
            guard status == .authorized || status == .limited else {
                report(key, PhotoLibraryError.notAuthorized.description)
                continue
            }
            do {
                let original = try await PhotoLibrary.original(localIdentifier: key)
                defer { try? FileManager.default.removeItem(at: original.url) }
                let recipe = try await recipe(for: key, store: store)
                let file = try await render(
                    original.url, name: original.filename, recipe: recipe, settings: settings, exporter: exporter,
                    decoder: decoder)
                defer { try? FileManager.default.removeItem(at: file) }
                try await PhotoLibrary.addPhoto(file: file)
                if var edit = try? store?.load(key), edit.history.headNode.recipe == recipe {
                    edit.history.markExported()
                    try? store?.save(edit, for: key)
                }
                report(key, nil)
            } catch {
                report(key, error is PhotoLibraryError || error is ExportError ? "\(error)" : error.localizedDescription)
            }
        }
        return done
    }

    /// Redraws each photo's picture in Recent through its kept edit, after a look was applied to a selection: Recent
    /// would otherwise show the old picture until the photo is next opened. Read access is not asked for here: a
    /// photo from the library is redrawn only when the app may already read it.
    static func redrawRecent(_ keys: [String]) async {
        guard let gpu = try? GPU(), let exporter = try? Exporter(gpu: gpu) else { return }
        let decoder = ImageDecoder(gpu: gpu)
        let store = try? EditStore.standard()
        let settings = ExportSettings(format: .jpeg, quality: 80, longEdge: 512)
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        for key in keys where !key.hasPrefix(ServerPhoto.recentPrefix) {
            guard let recipe = (try? store?.load(key))?.current else { continue }
            var original: URL?
            defer { original.map { try? FileManager.default.removeItem(at: $0) } }
            do {
                let source: URL
                let name: String
                if key.hasPrefix(ReceivedFiles.keyPrefix) {
                    guard let directory = RecentStore.shared.sharedDirectory, let url = ReceivedFiles.stored(key, in: directory)
                    else { continue }
                    (source, name) = (url, url.lastPathComponent)
                } else {
                    guard status == .authorized || status == .limited else { continue }
                    let photo = try await PhotoLibrary.original(localIdentifier: key)
                    original = photo.url
                    (source, name) = (photo.url, photo.filename)
                }
                let file = try await render(
                    source, name: "recent-\(name)", recipe: recipe, settings: settings, exporter: exporter, decoder: decoder)
                defer { try? FileManager.default.removeItem(at: file) }
                if let image = CGImageSourceCreateWithURL(file as CFURL, nil).flatMap({ CGImageSourceCreateImageAtIndex($0, 0, nil) }) {
                    RecentStore.shared.keepThumbnail(image, for: key)
                }
            } catch {
                continue
            }
        }
    }

    /// The photo's edit: the one kept on this iPhone, else the one Photos holds, else none (the photo as it is).
    private static func recipe(for key: String, store: EditStore?) async throws -> EditRecipe {
        if let kept = try store?.load(key) { return kept.current }
        let session = try await PhotoLibrary.beginEditing(localIdentifier: key, format: EditorModel.format)
        return session.storedEdit.flatMap { try? EditRecipe.decoded($0) } ?? EditRecipe()
    }

    private static func render(
        _ source: URL, name: String, recipe: EditRecipe, settings: ExportSettings, exporter: Exporter,
        decoder: ImageDecoder
    ) async throws -> URL {
        let stem = (name as NSString).deletingPathExtension
        let size = settings.longEdge.map { "-\($0)px" } ?? ""
        let space = settings.colorSpace == .srgb ? "" : settings.colorSpace == .displayP3 ? "-p3" : "-rec2020"
        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(stem)-edit\(size)\(space).\(settings.fileExtension)")
        try? FileManager.default.removeItem(at: destination)
        let lut = recipe.lut.flatMap { LutLibrary.shared.table($0.id) }
        let stock: StockModel? = if let id = recipe.monochrome?.stock { await StockShelf.shared.model(id) } else { nil }
        let depthLayer = recipe.masks.contains { $0.mask == "depth" }
        let wantsDepth = recipe.lensBlur != nil || recipe.haze != 0 || depthLayer
        let ownDepth = wantsDepth
            ? ImageDecoder.photoDepth(source).flatMap { DepthMap(width: $0.width, height: $0.height, disparity: $0.disparity) }
            : nil
        // A version on your server's masks: those, as the editor reads them, and its depth where the photo has none
        // (the owner, 2026-12-19). The photo isn't sent again for an export: where the server has forgotten it, the
        // export says so, and opening the photo asks again.
        var server: [String: ModelMask] = [:]
        if recipe.masksFrom == "server", recipe.masks.contains(where: { $0.modelMask != nil }) || (wantsDepth && ownDepth == nil) {
            guard let (address, token) = YourServer.shared.credentials else {
                throw ServerMaskError("its edit uses your server's masks, and this iPhone is no longer paired with a server")
            }
            do {
                server = try await ServerMaskFetch.own(
                    client: ServerClient(), server: address, token: token, file: source, name: name, upload: false,
                    keepDepth: ownDepth != nil
                ).masks
            } catch {
                throw ServerMaskError("its edit uses your server's masks, which couldn't be read: \(ServerMaskFetch.why(error))")
            }
        }
        let serverMasks = server
        // A colour stock from the paired server, as the editor renders it. One that can't be had (no server paired,
        // or the server couldn't send it) is left out and the film's per-channel curves render, as the server's own
        // export does (its worker's `stocks::slide_for_edit`: "a stock the worker never got is left out, not an
        // error") and as the editor's single export does (`EditorModel.slideStock(for:)`). The owner's call.
        let slide: SlideStock? = if let id = recipe.film?.stock, !id.isEmpty, recipe.monochrome == nil {
            try? await ColourStocks.shared.stock(id)
        } else { nil }
        try await Task.detached(priority: .userInitiated) {
            // A layer on a model's mask needs the masks made from this photo, as the editor makes them: the iPhone's
            // own, or your server's for a version on them.
            var models = recipe.masksFrom == "server"
                ? serverMasks
                : recipe.masks.contains { $0.modelMask != nil }
                    ? (try? decoder.modelMasks(source, toneMap: recipe.cameraToneMap))?.masks ?? [:]
                    : [:]
            // Lens blur, haze by distance and a depth layer read the photo's own depth map, else your server's on a
            // version on its masks; without either they don't render, as in the editor.
            let depth = ownDepth ?? (wantsDepth ? serverMasks["depth"]?.depth : nil)
            if depthLayer, let depth { models["depth"] = ModelMask(depth: depth) }
            try exporter.render(
                source: source, recipe: recipe, settings: settings, to: destination, models: models, lut: lut, stock: stock,
                slide: slide, depth: depth)
        }.value
        return destination
    }
}
