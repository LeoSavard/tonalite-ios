// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The user's Photos library: access, and the original file of a photo (its RAW, when it has one).

#if canImport(Photos)
import Foundation
import Photos
import UniformTypeIdentifiers

public enum PhotoLibraryError: Error, CustomStringConvertible {
    case notAuthorized
    case notFound
    case noOriginal

    public var description: String {
        switch self {
        case .notAuthorized: "Tonalité doesn't have access to your photos. You can allow it in Settings."
        case .notFound: "That photo is no longer in your library."
        case .noOriginal: "That item has no photo to edit."
        }
    }
}

public enum PhotoLibrary {
    /// Asks for access the first time; afterwards returns what the user chose. Editing in place needs read and write.
    public static func requestAccess() async -> PHAuthorizationStatus {
        let current = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard current == .notDetermined else { return current }
        return await PHPhotoLibrary.requestAuthorization(for: .readWrite)
    }

    /// An original file of the photo, copied to a temporary file the caller owns (and should delete).
    public struct Original: Sendable {
        public let url: URL
        public let isRAW: Bool
        public let typeIdentifier: String
        /// The name the file had when it came into the library (IMG_1234.DNG).
        public let filename: String
    }

    /// Copies the photo's original to a temporary file, downloading it from iCloud if need be. Prefers the RAW: an
    /// Apple ProRAW DNG, or the RAW of a RAW + JPEG pair.
    public static func original(localIdentifier: String) async throws -> Original {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard status == .authorized || status == .limited else { throw PhotoLibraryError.notAuthorized }
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [localIdentifier], options: nil).firstObject else {
            throw PhotoLibraryError.notFound
        }
        guard let resource = bestOriginal(PHAssetResource.assetResources(for: asset)) else {
            throw PhotoLibraryError.noOriginal
        }
        let type = UTType(resource.uniformTypeIdentifier)
        let ext = type?.preferredFilenameExtension ?? (resource.originalFilename as NSString).pathExtension
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString).appendingPathExtension(ext)
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = true
        try await PHAssetResourceManager.default().writeData(for: resource, toFile: url, options: options)
        return Original(
            url: url, isRAW: type?.conforms(to: .rawImage) ?? false, typeIdentifier: resource.uniformTypeIdentifier,
            filename: resource.originalFilename)
    }

    /// The RAW original if there is one, else the original photo. Never an edited render (`fullSizePhoto`).
    static func bestOriginal(_ resources: [PHAssetResource]) -> PHAssetResource? {
        let originals = resources.filter { $0.type == .photo || $0.type == .alternatePhoto }
        return originals.first { UTType($0.uniformTypeIdentifier)?.conforms(to: .rawImage) ?? false }
            ?? originals.first { $0.type == .photo }
    }
}
#endif
