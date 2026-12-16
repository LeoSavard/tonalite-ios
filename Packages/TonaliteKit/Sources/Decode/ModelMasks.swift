// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The masks models make for a photo, on the phone (tonality-editor's `masks` module, web/src/lib/modules/masks/
// library.ts, and the worker's model_masks.rs, which make them on the server): the subject from Apple's Vision
// (its foreground instance mask, every instance), and the sky, skin and hair the iPhone marked when it took the photo
// (Core Image's semantic segmentation mattes; the sky's brought to the photo's edges by `SkyMatteKernel`, as the
// owner chose). Each at the photo's mask size (`MaskRaster.longEdge`), upright, before the lens correction, as the
// server's are. The web's other masks (face and body skin, clothes, depth, any camera's sky) are the server's.

#if canImport(Vision) && canImport(Metal)
import CoreImage
import Develop
import ImageIO
import Metal
import Render
import Vision

/// A photo's model masks, and which made each (the web's `MaskSet.madeBy`, which its panel credits).
public struct PhotoModelMasks: Sendable {
    public var masks: [String: ModelMask] = [:]
    public var madeBy: [String: String] = [:]

    public init() {}
}

extension ImageDecoder {
    /// The mattes an iPhone stores in its photos, by the mask names they stand for.
    public enum AppleMatte: String, CaseIterable, Sendable {
        case sky, skin, hair
    }

    /// The credit for the iPhone's mattes, and for Vision's subject.
    public static let cameraCredit = "The iPhone's camera"
    public static let visionCredit = "Apple's Vision"

    /// Apple's semantic matte of `kind` in `url`, upright as the photo decodes (`appleSkyMatte` for each). Nil for a
    /// file without one.
    public static func appleMatte(_ url: URL, _ kind: AppleMatte) -> CIImage? {
        if isRAW(url) {
            guard let raw = CIRAWFilter(imageURL: url) else { return nil }
            let matte: CIImage? = switch kind {
            case .sky: raw.semanticSegmentationSkyMatte
            case .skin: raw.semanticSegmentationSkinMatte
            case .hair: raw.semanticSegmentationHairMatte
            }
            return matte?.oriented(raw.orientation)
        }
        let option: CIImageOption = switch kind {
        case .sky: .auxiliarySemanticSegmentationSkyMatte
        case .skin: .auxiliarySemanticSegmentationSkinMatte
        case .hair: .auxiliarySemanticSegmentationHairMatte
        }
        return CIImage(contentsOf: url, options: [option: true, .applyOrientationProperty: true])
    }

    /// The photo's model masks: decoded at the masks' size, the sky refined against it, skin and hair scaled to it,
    /// the subject found by Vision in it. A photo with no subject Vision can find has no subject mask; a failure of
    /// Vision's throws (the panel says why).
    public func modelMasks(_ url: URL, toneMap: Bool) throws -> PhotoModelMasks {
        let decoded = try decode(url, maxDimension: MaskRaster.longEdge, toneMap: toneMap, skyMatte: true)
        let (w, h) = (decoded.texture.width, decoded.texture.height)
        var out = PhotoModelMasks()
        if let coarse = decoded.skyMatte, let kernel = try? SkyMatteKernel(gpu: gpu), let refined = kernel.makeMatte(width: w, height: h),
           let commands = gpu.queue.makeCommandBuffer(),
           kernel.encode(into: commands, source: decoded.texture, coarse: coarse, destination: refined) {
            commands.commit()
            commands.waitUntilCompleted()
            if commands.status == .completed, let image = Self.upright(refined, colorSpace: nil), let grey = grey(image, width: w, height: h) {
                out.masks[AppleMatte.sky.rawValue] = grey
                out.madeBy[AppleMatte.sky.rawValue] = Self.cameraCredit
            }
        }
        for kind in [AppleMatte.skin, .hair] {
            if let matte = Self.appleMatte(url, kind), let grey = grey(matte, width: w, height: h) {
                out.masks[kind.rawValue] = grey
                out.madeBy[kind.rawValue] = Self.cameraCredit
            }
        }
        if let picture = Self.upright(decoded.texture, colorSpace: linearRec2020),
           let subject = try subject(in: picture), let grey = grey(subject, width: w, height: h) {
            out.masks["subject"] = grey
            out.madeBy["subject"] = Self.visionCredit
        }
        return out
    }

    /// Vision's foreground instance mask of `image`, every instance in it, at the image's size; nil when it finds
    /// none.
    func subject(in image: CIImage) throws -> CIImage? {
        let request = VNGenerateForegroundInstanceMaskRequest()
        let handler = VNImageRequestHandler(ciImage: image, options: [.ciContext: context])
        try handler.perform([request])
        guard let found = request.results?.first, !found.allInstances.isEmpty else { return nil }
        let buffer = try found.generateScaledMaskForImage(forInstances: found.allInstances, from: handler)
        return CIImage(cvPixelBuffer: buffer, options: [.colorSpace: NSNull()])
    }

    /// A texture as Core Image sees it, the right way up (Metal's rows run down, Core Image's up).
    static func upright(_ texture: MTLTexture, colorSpace: CGColorSpace?) -> CIImage? {
        guard let image = CIImage(mtlTexture: texture, options: [.colorSpace: colorSpace ?? NSNull()]) else { return nil }
        return image.transformed(by: CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: CGFloat(texture.height)))
    }

    /// `image`'s first channel stretched over `width` × `height` and read as 8-bit grey, first row at the top, as
    /// stored (no colour management: a matte is data). Its edge pixels reach to the edge. Core Image sees a
    /// one-channel texture as red alone and writes grey as the luma: the red is copied to all three first.
    func grey(_ image: CIImage, width: Int, height: Int) -> ModelMask? {
        let e = image.extent
        guard e.width > 0, e.height > 0, e.width.isFinite, e.height.isFinite, width > 0, height > 0 else { return nil }
        let red = CIVector(x: 1, y: 0, z: 0, w: 0)
        let first = image.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": red, "inputGVector": red, "inputBVector": red,
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0), "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 1),
        ])
        let fitted = first.clampedToExtent()
            .transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY))
            .transformed(by: CGAffineTransform(scaleX: CGFloat(width) / e.width, y: CGFloat(height) / e.height))
            .cropped(to: CGRect(x: 0, y: 0, width: width, height: height))
        var bytes = [UInt8](repeating: 0, count: width * height)
        bytes.withUnsafeMutableBytes { b in
            context.render(
                fitted, toBitmap: b.baseAddress!, rowBytes: width, bounds: CGRect(x: 0, y: 0, width: width, height: height),
                format: .L8, colorSpace: nil)
        }
        return ModelMask(width: width, height: height, values: bytes)
    }
}
#endif

extension ModelMask {
    /// A server's mask, a greyscale PNG (any bit depth or colour type the server writes), read as eight-bit values at
    /// its own size.
    public init?(png: Data) {
        guard let source = CGImageSourceCreateWithData(png as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        let (w, h) = (image.width, image.height)
        guard w > 0, h > 0 else { return nil }
        // Eight-bit grey, as the server writes its masks: the bytes as they are, with no colour conversion.
        if image.bitsPerComponent == 8, image.bitsPerPixel == 8, image.colorSpace?.model == .monochrome,
           let data = image.dataProvider?.data, let bytes = CFDataGetBytePtr(data) {
            let row = image.bytesPerRow
            guard CFDataGetLength(data) >= row * h else { return nil }
            var values = [UInt8](repeating: 0, count: w * h)
            for y in 0..<h {
                for x in 0..<w { values[y * w + x] = bytes[y * row + x] }
            }
            self.init(width: w, height: h, values: values)
            return
        }
        var values = [UInt8](repeating: 0, count: w * h)
        let drawn = values.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.interpolationQuality = .none
            context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return nil }
        self.init(width: w, height: h, values: values)
    }
}
