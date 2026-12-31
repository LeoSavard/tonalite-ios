// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Edits kept in the Photos library itself, the way Photos expects: a rendered picture that every app sees, and our
// own adjustment data (the recipe) beside it, so that reopening the photo here continues the edit from the original.
// Photos always keeps the original; reverting goes back to it.

#if canImport(Photos)
import Foundation
import Photos

/// How an app's stored edit is recognised: a format and the versions of it this build reads.
public struct EditFormat: Sendable {
    public let identifier: String
    public let version: String
    public let readableVersions: Set<String>

    public init(identifier: String, version: String, readableVersions: Set<String>) {
        self.identifier = identifier
        self.version = version
        self.readableVersions = readableVersions
    }
}

/// A photo opened for editing. PhotoKit's objects aren't marked Sendable but are only read here, never mutated, and
/// used from the main actor (`@unchecked Sendable`).
public struct PhotoEditSession: @unchecked Sendable {
    let asset: PHAsset
    let input: PHContentEditingInput
    let format: EditFormat
    /// Our stored edit, when the photo's current edit is ours.
    public let storedEdit: Data?
    /// The photo has an edit we can't continue (another app's, or a newer Tonalité's): saving replaces it.
    public let hasForeignEdit: Bool
    /// A Portrait: the Camera filed its depth effect as an edit, so the photo counts as adjusted without anyone
    /// editing it (the owner, 2026-12-15: "it's only a portrait from Apple's camera").
    public var isDepthEffect: Bool { asset.mediaSubtypes.contains(.photoDepthEffect) }
    /// The photo has any edit at all (ours or not): reverting is possible.
    public var isEdited: Bool { asset.hasAdjustments }
}

extension PhotoLibrary {
    /// Opens the photo for editing, with our stored edit if its current edit is ours.
    @MainActor
    public static func beginEditing(localIdentifier: String, format: EditFormat) async throws -> PhotoEditSession {
        let asset = try asset(localIdentifier)
        let options = inputOptions(format)
        let input = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Box, Error>) in
            asset.requestContentEditingInput(with: options) { input, info in
                if let input {
                    continuation.resume(returning: Box(input))
                } else {
                    let error = info[PHContentEditingInputErrorKey] as? Error ?? PhotoLibraryError.noOriginal
                    continuation.resume(throwing: error)
                }
            }
        }
        .input
        // When we can't handle the stored data, Photos gives none, and the input is the edited picture.
        let ours = input.adjustmentData.flatMap { $0.formatIdentifier == format.identifier ? $0.data : nil }
        return PhotoEditSession(
            asset: asset, input: input, format: format, storedEdit: ours,
            hasForeignEdit: asset.hasAdjustments && ours == nil)
    }

    /// Saves an edit: `render` writes the picture (a HEIC) to the URL it is given, off the main actor, then Photos
    /// stores it with `edit` as our adjustment data. Photos asks the user to allow the change.
    @MainActor
    public static func save(
        _ session: PhotoEditSession, edit: Data, render: @Sendable (URL) async throws -> Void
    ) async throws {
        let output = PHContentEditingOutput(contentEditingInput: session.input)
        let url = try output.renderedContentURL(for: .heic)
        try await render(url)
        output.adjustmentData = PHAdjustmentData(
            formatIdentifier: session.format.identifier, formatVersion: session.format.version, data: edit)
        let asset = session.asset
        try await perform(.edit(asset, output))
    }

    /// Adds an exported file to the library as a photo of its own, beside the original: what Export makes for
    /// sharing. The file is copied in; the caller may delete it afterwards.
    /// Without access to the library (a photo shared from another app, never one from the library), it asks to add
    /// only.
    public static func addPhoto(file: URL) async throws {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        if status != .authorized && status != .limited {
            var adding = PHPhotoLibrary.authorizationStatus(for: .addOnly)
            if adding == .notDetermined { adding = await PHPhotoLibrary.requestAuthorization(for: .addOnly) }
            guard adding == .authorized else { throw PhotoLibraryError.notAuthorized }
        }
        try await perform(.create(file))
    }

    /// Adds a movie to the library as a video of its own (a developed take). The caller has asked for leave to add.
    public static func addVideo(file: URL) async throws {
        try await perform(.film(file))
    }

    /// Takes the photo back to its original, whoever edited it.
    @MainActor
    public static func revert(localIdentifier: String) async throws {
        let asset = try asset(localIdentifier)
        try await perform(.revert(asset))
    }

    /// What to ask Photos for. It may ask whether we read a stored edit from a queue of its own, so that question is
    /// written here, outside any actor (see `perform`).
    private nonisolated static func inputOptions(_ format: EditFormat) -> PHContentEditingInputRequestOptions {
        let options = PHContentEditingInputRequestOptions()
        options.isNetworkAccessAllowed = true
        options.canHandleAdjustmentData = { data in
            data.formatIdentifier == format.identifier && format.readableVersions.contains(data.formatVersion)
        }
        return options
    }

    /// Runs a change in Photos. Photos calls the change block on a queue of its own, so the block must not belong to
    /// the main actor. A closure written in a function on the main actor does, and Swift's isolation check stops the
    /// app when Photos runs it on that queue. So the change travels as a value, and its block is written here,
    /// outside any actor.
    private nonisolated static func perform(_ change: Change) async throws {
        #if DEBUG
        // A stress run (the app's `-TonaliteLibrary`, Storage.swift) presses anything: it never writes into Photos.
        if UserDefaults.standard.string(forKey: "TonaliteLibrary") != nil { throw CocoaError(.userCancelled) }
        #endif
        try await PHPhotoLibrary.shared().performChanges {
            switch change {
            case .edit(let asset, let output): PHAssetChangeRequest(for: asset).contentEditingOutput = output
            case .revert(let asset): PHAssetChangeRequest(for: asset).revertAssetContentToOriginal()
            case .create(let file):
                let options = PHAssetResourceCreationOptions()
                options.originalFilename = file.lastPathComponent
                PHAssetCreationRequest.forAsset().addResource(with: .photo, fileURL: file, options: options)
            case .film(let file): PHAssetCreationRequest.forAsset().addResource(with: .video, fileURL: file, options: nil)
            }
        }
    }

    /// A change to the library. PhotoKit's objects in it are only read, inside Photos' change block
    /// (`@unchecked Sendable`).
    private enum Change: @unchecked Sendable {
        case edit(PHAsset, PHContentEditingOutput)
        case revert(PHAsset)
        case create(URL)
        case film(URL)
    }

    /// Carries the editing input from PhotoKit's callback, which runs on the main thread, back to the caller there.
    private struct Box: @unchecked Sendable {
        let input: PHContentEditingInput
        init(_ input: PHContentEditingInput) { self.input = input }
    }

    static func asset(_ localIdentifier: String) throws -> PHAsset {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard status == .authorized || status == .limited else { throw PhotoLibraryError.notAuthorized }
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [localIdentifier], options: nil).firstObject else {
            throw PhotoLibraryError.notFound
        }
        return asset
    }
}
#endif
