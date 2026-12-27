// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A server proxy as the phone's working image (tonality-editor, crates/worker: `/v1/assets/{key}/proxy`; the web's
// proxy.ts). The server sends camera-native linear RGB, the as-shot white balance divided back out after demosaic,
// half floats, rows top first. The phone's pipeline wants linear Rec. 2020 with the shot's white applied, as
// `ImageDecoder.decode` makes of a file: one matrix does it (`CameraColor.proxyMatrix`), as the web's packer applies
// `wb_mul` then `cam_to_work` to every frame.

#if canImport(CoreImage) && canImport(Metal)
import ColorScience
import CoreImage
import Foundation
import Metal

extension ImageDecoder {
    /// Camera-native linear RGB (`halves`: `width × height` half-float RGBA, alpha 1, rows top first) as the working
    /// image: the camera's as-shot white and its matrix to Rec. 2020 and, for a RAW, the baseline exposure. To be
    /// rendered without colour management (`render(_:label:managed: false)`): the matrix is the colour management.
    static func working(_ halves: Data, width: Int, height: Int, camera: CameraColor, developed: Bool) -> CIImage {
        // No colour space: the values pass through as they are, the matrix below doing the colour management.
        let image = CIImage(
            bitmapData: halves, bytesPerRow: width * 8, size: CGSize(width: width, height: height), format: .RGBAh,
            colorSpace: nil)
        let m = camera.proxyMatrix(developed: developed)
        return image.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: m[0, 0], y: m[0, 1], z: m[0, 2], w: 0),
            "inputGVector": CIVector(x: m[1, 0], y: m[1, 1], z: m[1, 2], w: 0),
            "inputBVector": CIVector(x: m[2, 0], y: m[2, 1], z: m[2, 2], w: 0),
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0),
            "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 1),
        ]).cropped(to: image.extent)  // the bias makes the extent infinite
    }

    /// The working image of a server proxy: `pixels`, `width × height` half-float RGBA, through `camera`'s as-shot
    /// white and matrix (and, for a RAW, the baseline exposure the server would apply). Alpha, the proxy's clipped
    /// fraction, is dropped: the picture is opaque; where it is above 0 is `DecodedImage.clipped`.
    public func decode(
        proxyPixels pixels: Data, width: Int, height: Int, camera: CameraColor, developed: Bool, fullSize: CGSize,
        label: String
    ) throws -> DecodedImage {
        guard width > 0, height > 0, pixels.count == width * height * 8 else { throw DecodeError.emptyImage }
        // Core Image reads a bitmap as premultiplied, and would divide the colour by the clipped fraction: the
        // alpha is set to 1 first.
        var opaque = pixels
        let clipped = ClipMask.make(width: width, height: height) { mark in
            opaque.withUnsafeMutableBytes { bytes in
                let halves = bytes.bindMemory(to: UInt16.self)
                for i in stride(from: 3, to: halves.count, by: 4) {
                    // Above 0: a sign bit alone is −0.
                    if halves[i] & 0x7FFF != 0 { mark(i / 4) }
                    halves[i] = 0x3C00
                }
            }
        }
        let converted = Self.working(opaque, width: width, height: height, camera: camera, developed: developed)
        let texture = try render(converted, label: label, managed: false)
        var decoded = DecodedImage(
            texture: texture, isRAW: !developed, fullSize: fullSize, asShot: camera.asShot, carriesToneMap: false)
        decoded.camera = developed ? nil : camera
        decoded.clipped = clipped
        return decoded
    }
}
#endif
