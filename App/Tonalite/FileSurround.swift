// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// How an opened panorama lies around the camera, which is what looking around in it takes (docs/PANORAMA.md, "Looking
// around"): what its file says, or, for a merge of this phone's from before files said it, what `merge.json` beside
// the original does. nil for every other photo.

import CoreGraphics
import Develop
import Foundation
import Still
import Stitch

enum FileSurround {
    /// Reads files: not on the main thread. `fileName`: the photo's own name, whatever its copy is called; `size`:
    /// its full size; `shots`, where this phone's shots are kept.
    nonisolated static func read(_ url: URL, fileName: String, size: CGSize, shots: [URL]) -> Surround? {
        guard fileName.lowercased().hasSuffix(".dng") else { return nil }
        let place = PanoramaPlace(of: url)
            ?? shots.lazy.compactMap { root in
                Merge.place(of: fileName, in: root, width: Int(size.width.rounded()), height: Int(size.height.rounded()))
            }.first
        guard let place, let projection = Surround.Projection(rawValue: place.projection) else { return nil }
        let around = Surround(projection: projection, left: place.left, top: place.top, right: place.right, bottom: place.bottom)
        // The picture is the one it was said of: as wide for its height.
        guard size.height > 0, abs(around.width / around.height / (size.width / size.height) - 1) < 0.01 else { return nil }
        return around
    }
}
