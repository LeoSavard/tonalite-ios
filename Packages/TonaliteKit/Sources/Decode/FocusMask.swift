// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Focus peaking's mask for a photo's file, on the phone. Tonalité's server makes it with the proxy (tonality-editor,
// crates/worker/src/lib.rs: `focus_energy` on the full-resolution decode, before any develop setting, then
// `max_pooled` to the proxy's edge, kept with it). Here the file is decoded at full resolution a tile at a time, as
// the loupe decodes its tile (Core Image decodes only what a tile needs), each measured and pooled into the mask by
// `FocusKernel` and let go before the next: a 48-megapixel ProRAW whole in half floats is 390 MB, a tile 34 MB.

#if canImport(CoreImage) && canImport(Metal)
import CoreImage
import Develop
import Metal
import Render

extension ImageDecoder {
    /// The focus mask of `url` for a picture shown at `width` × `height` (the screen's picture, as `decode` made it):
    /// the measure at full resolution, max-pooled to that size, a byte a pixel, upright as the photo decodes. The
    /// file's own tone map is left out, as every develop setting is: the mask is the photo's, whatever the edit. Waits
    /// for the GPU, tile after tile: call it off the main thread. Nil when `cancelled` says so between two tiles.
    public func focusMask(
        _ url: URL, kernel: FocusKernel, width: Int, height: Int, side: Int = FocusKernel.side,
        cancelled: () -> Bool = { false }
    ) throws -> ModelMask? {
        try focusMask(.file(url), kernel: kernel, width: width, height: height, side: side, cancelled: cancelled)
    }

    /// `focusMask` of a photo's picture wherever it comes from (`PhotoSource`): a server photo's mosaic among them.
    public func focusMask(
        _ source: PhotoSource, kernel: FocusKernel, width: Int, height: Int, side: Int = FocusKernel.side,
        cancelled: () -> Bool = { false }
    ) throws -> ModelMask? {
        let (image, _, _, _, _) = try Self.loadFull(source, toneMap: false)
        let extent = image.extent.integral
        guard extent.width >= 1, extent.height >= 1, extent.width.isFinite, extent.height.isFinite else { throw DecodeError.emptyImage }
        return try kernel.measure(
            width: Int(extent.width), height: Int(extent.height), pooledWidth: width, pooledHeight: height, side: side,
            cancelled: cancelled
        ) { tile in
            // Core Image's y runs up from the bottom; the tile's down from the top.
            let crop = CGRect(
                x: extent.minX + CGFloat(tile.read.x), y: extent.maxY - CGFloat(tile.read.y + tile.read.w),
                width: CGFloat(tile.read.z), height: CGFloat(tile.read.w))
            return try render(image.cropped(to: crop), label: "focus tile")
        }
    }
}
#endif
