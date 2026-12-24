// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The depth a photo carries, for its depth effects (tonality-editor's `depth` module, which has the server's model
// estimate a map, crates/worker/src/depth.rs; its DESIGN.md §15, "Depth effects"). On the phone, first the photo's
// own: the disparity a portrait's HEIC holds, or the LiDAR scanner's map photo mode puts inside its DNG
// (StillCamera's `depth`), read through ImageIO's auxiliary data, upright as the photo decodes. A photo without one
// has no depth effects on the phone; the server's model is its way to one (PARITY.md step 7).

#if canImport(CoreImage)
import CoreImage
import Foundation
import RawDecode

/// A photo's own depth: disparity (1 / metres: larger is nearer) at the map's own resolution, upright.
public struct PhotoDepth: Sendable, Equatable {
    public var width: Int
    public var height: Int
    /// Row after row from the top; NaN or ≤ 0 where the camera had no reading.
    public var disparity: [Float]
    /// Where it came from, for the panel: "portrait" (a portrait's depth) or "lidar" (photo mode's scanner).
    public var source: String

    public init(width: Int, height: Int, disparity: [Float], source: String) {
        (self.width, self.height, self.disparity, self.source) = (width, height, disparity, source)
    }

    /// Nearness 0…1 for each pixel: disparity between the map's own farthest and nearest valid readings (the 1st and
    /// 99th percentiles, so a stray reading doesn't set the scale); 0 where there was none.
    public func nearness() -> [Float] {
        let valid = disparity.filter { $0.isFinite && $0 > 0 }.sorted()
        guard valid.count > 1 else { return [Float](repeating: 0, count: disparity.count) }
        let lo = valid[valid.count / 100], hi = valid[(valid.count - 1) * 99 / 100]
        let span = max(hi - lo, 1e-6)
        return disparity.map { d in d.isFinite && d > 0 ? min(max((d - lo) / span, 0), 1) : 0 }
    }
}

extension ImageDecoder {
    /// The depth `url` carries, upright; nil for a photo without one.
    public static func photoDepth(_ url: URL) -> PhotoDepth? {
        let raw = isRAW(url)
        // Photo mode's DNG: ImageIO gives no depth for it, so the file's own map is read (RawDecode's DNGDepth).
        if raw, let file = try? Data(contentsOf: url, options: .mappedIfSafe), let d = DNGDepth(file) {
            return PhotoDepth(width: d.width, height: d.height, disparity: d.metres.map { $0 > 0 ? 1 / $0 : 0 }, source: "lidar")
        }
        // Disparity, which ImageIO makes from depth when the file stores depth.
        guard let image = CIImage(contentsOf: url, options: [.auxiliaryDisparity: true, .applyOrientationProperty: true])
        else { return nil }
        let extent = image.extent.integral
        let (w, h) = (Int(extent.width), Int(extent.height))
        guard w > 0, h > 0 else { return nil }
        var values = [Float](repeating: 0, count: w * h)
        let context = CIContext(options: [.workingColorSpace: NSNull(), .outputColorSpace: NSNull()])
        values.withUnsafeMutableBytes { bytes in
            context.render(
                image.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY)),
                toBitmap: bytes.baseAddress!, rowBytes: w * MemoryLayout<Float>.size,
                bounds: CGRect(x: 0, y: 0, width: w, height: h), format: .Rf, colorSpace: nil)
        }
        return PhotoDepth(width: w, height: h, disparity: values, source: raw ? "lidar" : "portrait")
    }
}
#endif
