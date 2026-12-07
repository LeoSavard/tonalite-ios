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
    /// The photo has any edit at all (ours or not): reverting is possible.
    public var isEdited: Bool { asset.hasAdjustments }
}

extension PhotoLibrary {
    /// Opens the photo for editing, with our stored edit if its current edit is ours.
    @MainActor
    public static func beginEditing(localIdentifier: String, format: EditFormat) async throws -> PhotoEditSession {
        let asset = try asset(localIdentifier)
        let options = PHContentEditingInputRequestOptions()
        options.isNetworkAccessAllowed = true
        options.canHandleAdjustmentData = { data in
            data.formatIdentifier == format.identifier && format.readableVersions.contains(data.formatVersion)
        }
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
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetChangeRequest(for: asset).contentEditingOutput = output
        }
    }

    /// Takes the photo back to its original, whoever edited it.
    @MainActor
    public static func revert(localIdentifier: String) async throws {
        let asset = try asset(localIdentifier)
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetChangeRequest(for: asset).revertAssetContentToOriginal()
        }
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
