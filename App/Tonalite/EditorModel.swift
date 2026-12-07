// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The editor's state: the open photo, its edit (the recipe), and saving that edit back to Photos.

import ColorScience
import Decode
import Develop
import Export
import Foundation
import Library
import Observation
import PhotosUI
import Render
import SwiftUI

@MainActor
@Observable
final class EditorModel {
    enum Phase: Equatable {
        case empty
        case loading
        case showing
        case saving
        case failed(String)
    }

    struct PhotoInfo: Equatable {
        var isRAW: Bool
        var pixelWidth: Int
        var pixelHeight: Int
    }

    static let format = EditFormat(
        identifier: EditRecipe.formatIdentifier, version: EditRecipe.formatVersion,
        readableVersions: [EditRecipe.formatVersion])

    private(set) var phase: Phase = .empty
    private(set) var info: PhotoInfo?
    /// The photo's file name, as it came into the library.
    private(set) var filename: String?
    /// Something to tell the user once (a failed save, an edit we can't continue).
    var notice: String?

    /// The edit being made. Every change redraws.
    var recipe = EditRecipe() {
        didSet { renderer?.recipe = recipe }
    }
    /// The edit as Photos has it: what Save would replace.
    private(set) var savedRecipe = EditRecipe()
    /// The camera's white, as temperature and tint: what the white balance controls show until moved.
    private(set) var asShot = WhiteBalance(WhitePoint.d65)

    /// A developed file (JPEG, HEIC…), not a RAW: the tone pad doesn't apply, exposure has less room.
    var isDeveloped: Bool { !(info?.isRAW ?? true) }
    var hasUnsavedChanges: Bool { recipe != savedRecipe }
    var canRevert: Bool { session?.isEdited ?? false }

    /// Whether the edit is saved, in words, for the line under the photo's name (as in Tonalité's status line).
    var status: (text: String, kind: StatusKind) {
        switch phase {
        case .saving: ("Saving…", .working)
        case .loading: ("Opening…", .working)
        default:
            if hasUnsavedChanges { ("Unsaved", .unsaved) }
            else if session?.isEdited ?? false { ("Saved", .saved) }
            else { ("Original", .saved) }
        }
    }

    enum StatusKind { case saved, unsaved, working }

    // MARK: Undo

    /// The recipe as of the last finished gesture, and the ones before and after it.
    private var committed = EditRecipe()
    private(set) var undoStack: [EditRecipe] = []
    private(set) var redoStack: [EditRecipe] = []
    var canUndo: Bool { !undoStack.isEmpty && phase == .showing }
    var canRedo: Bool { !redoStack.isEmpty && phase == .showing }

    /// A gesture ended: what the recipe is now is a step undo can go back from.
    func commit() {
        guard recipe != committed else { return }
        undoStack.append(committed)
        redoStack.removeAll()
        committed = recipe
    }

    func undo() {
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(recipe)
        recipe = previous
        committed = previous
    }

    func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(recipe)
        recipe = next
        committed = next
    }

    private func startHistory(at recipe: EditRecipe) {
        undoStack.removeAll()
        redoStack.removeAll()
        committed = recipe
    }

    let renderer: PhotoRenderer?
    private let decoder: ImageDecoder?
    private let exporter: Exporter?
    private var loading: Task<Void, Never>?

    /// The open photo: its library identifier, its original file (kept for the full-size render when saving), and
    /// its Photos editing session.
    private var photoID: String?
    private var original: PhotoLibrary.Original?
    private var session: PhotoEditSession?

    init() {
        do {
            let gpu = try GPU()
            let renderer = try PhotoRenderer(gpu: gpu)
            let exporter = try Exporter(gpu: gpu)
            self.renderer = renderer
            self.exporter = exporter
            decoder = ImageDecoder(gpu: gpu)
        } catch {
            renderer = nil
            decoder = nil
            exporter = nil
            phase = .failed("The GPU couldn't start: \(error)")
        }
    }

    /// Opens a photo chosen in the picker, decoded to fit `longEdge` pixels (the screen's long side), and continues
    /// its edit if Tonalité made it.
    func open(_ item: PhotosPickerItem, longEdge: Int) {
        guard let id = item.itemIdentifier else {
            phase = .failed("That photo isn't in your library.")
            return
        }
        open(localIdentifier: id, longEdge: longEdge)
    }

    func open(localIdentifier id: String, longEdge: Int) {
        guard let decoder else { return }
        loading?.cancel()
        phase = .loading
        loading = Task {
            let status = await PhotoLibrary.requestAccess()
            guard status == .authorized || status == .limited else {
                phase = .failed(PhotoLibraryError.notAuthorized.description)
                return
            }
            do {
                let session = try await PhotoLibrary.beginEditing(localIdentifier: id, format: Self.format)
                let original = try await PhotoLibrary.original(localIdentifier: id)
                let decoded = try await Task.detached(priority: .userInitiated) {
                    try decoder.decode(original.url, maxDimension: longEdge)
                }.value
                if Task.isCancelled {
                    try? FileManager.default.removeItem(at: original.url)
                    return
                }
                close()
                photoID = id
                self.original = original
                self.session = session
                let stored = storedRecipe(session)
                renderer?.asShot = decoded.asShot
                renderer?.isRAW = decoded.isRAW
                renderer?.image = decoded.texture
                asShot = WhiteBalance(decoded.asShot)
                savedRecipe = stored
                recipe = stored
                startHistory(at: stored)
                filename = original.filename
                info = PhotoInfo(
                    isRAW: decoded.isRAW, pixelWidth: Int(decoded.fullSize.width),
                    pixelHeight: Int(decoded.fullSize.height))
                phase = .showing
            } catch is CancellationError {
                // A newer choice replaced this one.
            } catch {
                phase = .failed("\(error)")
            }
        }
    }

    #if DEBUG
    /// For checking the app without the picker or Photos access (simulator screenshots): `-TonaliteOpenFile <path>`
    /// shows that file, and `-TonaliteRecipe '<json>'` applies a recipe to it. Nothing can be saved.
    func openForTesting(longEdge: Int) {
        // Read raw: UserDefaults would parse the JSON as a property list.
        let arguments = ProcessInfo.processInfo.arguments
        func argument(_ name: String) -> String? {
            arguments.firstIndex(of: "-\(name)").flatMap { $0 + 1 < arguments.count ? arguments[$0 + 1] : nil }
        }
        guard let decoder, let path = argument("TonaliteOpenFile") else { return }
        do {
            let decoded = try decoder.decode(URL(fileURLWithPath: path), maxDimension: longEdge)
            renderer?.asShot = decoded.asShot
            renderer?.isRAW = decoded.isRAW
            renderer?.image = decoded.texture
            asShot = WhiteBalance(decoded.asShot)
            if let json = argument("TonaliteRecipe") {
                recipe = try EditRecipe.decoded(Data(json.utf8))
            }
            startHistory(at: EditRecipe())
            commit()
            filename = URL(fileURLWithPath: path).lastPathComponent
            info = PhotoInfo(
                isRAW: decoded.isRAW, pixelWidth: Int(decoded.fullSize.width),
                pixelHeight: Int(decoded.fullSize.height))
            phase = .showing
        } catch {
            phase = .failed("\(error)")
        }
    }
    #endif

    /// Renders the edit at full size and saves it to the photo in Photos (which asks the user first).
    func save() {
        guard let exporter, let session, let original, let photoID, phase == .showing else { return }
        let recipe = recipe
        phase = .saving
        Task {
            do {
                if recipe.isDefault {
                    // Nothing to keep: the original is the edit.
                    try await PhotoLibrary.revert(localIdentifier: photoID)
                } else {
                    let edit = try recipe.encoded()
                    let source = original.url
                    try await PhotoLibrary.save(session, edit: edit) { destination in
                        try await Task.detached(priority: .userInitiated) {
                            try exporter.renderHEIC(source: source, recipe: recipe, to: destination)
                        }.value
                    }
                }
                savedRecipe = recipe
                await refreshSession()
            } catch {
                notice = "Couldn't save: \(error.localizedDescription)"
            }
            phase = .showing
        }
    }

    /// Takes the photo in Photos back to its original, and the editor back to no edit.
    func revert() {
        guard let photoID, phase == .showing else { return }
        phase = .saving
        Task {
            do {
                try await PhotoLibrary.revert(localIdentifier: photoID)
                savedRecipe = EditRecipe()
                recipe = EditRecipe()
                commit()
                await refreshSession()
            } catch {
                notice = "Couldn't revert: \(error.localizedDescription)"
            }
            phase = .showing
        }
    }

    /// Clears every control, without saving.
    func reset() {
        recipe = EditRecipe()
        commit()
    }

    /// A new editing session after Photos changed the photo, so the next save builds on the current version.
    private func refreshSession() async {
        guard let photoID else { return }
        session = try? await PhotoLibrary.beginEditing(localIdentifier: photoID, format: Self.format)
    }

    private func storedRecipe(_ session: PhotoEditSession) -> EditRecipe {
        if let data = session.storedEdit {
            do {
                return try EditRecipe.decoded(data)
            } catch {
                notice = "\(error) Saving will replace it."
            }
        } else if session.hasForeignEdit {
            notice = "This photo was edited in another app. Tonalité starts from the original; saving replaces that edit."
        }
        return EditRecipe()
    }

    private func close() {
        if let original { try? FileManager.default.removeItem(at: original.url) }
        original = nil
        session = nil
        photoID = nil
    }
}
