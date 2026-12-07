// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The editor's state: which photo is open, and loading one from the library onto the GPU.

import Decode
import Foundation
import Library
import Observation
import Render
import SwiftUI
import PhotosUI

@MainActor
@Observable
final class EditorModel {
    enum Phase: Equatable {
        case empty
        case loading
        case showing
        case failed(String)
    }

    struct PhotoInfo: Equatable {
        var isRAW: Bool
        var pixelWidth: Int
        var pixelHeight: Int
    }

    private(set) var phase: Phase = .empty
    private(set) var info: PhotoInfo?

    /// Exposure for viewing, in stops. Milestone 3 makes it part of the edit.
    var stops: Float = 0 {
        didSet { renderer?.stops = stops }
    }

    let renderer: PhotoRenderer?
    private let decoder: ImageDecoder?
    private var loading: Task<Void, Never>?

    init() {
        do {
            let gpu = try GPU()
            renderer = try PhotoRenderer(gpu: gpu)
            decoder = ImageDecoder(gpu: gpu)
        } catch {
            renderer = nil
            decoder = nil
            phase = .failed("The GPU couldn't start: \(error)")
        }
    }

    /// Opens a photo chosen in the picker, decoded to fit `longEdge` pixels (the screen's long side).
    func open(_ item: PhotosPickerItem, longEdge: Int) {
        guard let decoder else { return }
        guard let id = item.itemIdentifier else {
            phase = .failed("That photo isn't in your library.")
            return
        }
        loading?.cancel()
        phase = .loading
        loading = Task {
            let status = await PhotoLibrary.requestAccess()
            guard status == .authorized || status == .limited else {
                phase = .failed(PhotoLibraryError.notAuthorized.description)
                return
            }
            do {
                let original = try await PhotoLibrary.original(localIdentifier: id)
                defer { try? FileManager.default.removeItem(at: original.url) }
                let decoded = try await Task.detached(priority: .userInitiated) {
                    try decoder.decode(original.url, maxDimension: longEdge)
                }.value
                try Task.checkCancellation()
                renderer?.image = decoded.texture
                info = PhotoInfo(
                    isRAW: decoded.isRAW, pixelWidth: Int(decoded.fullSize.width),
                    pixelHeight: Int(decoded.fullSize.height))
                stops = 0
                phase = .showing
            } catch is CancellationError {
                // A newer choice replaced this one.
            } catch {
                phase = .failed("\(error)")
            }
        }
    }
}
