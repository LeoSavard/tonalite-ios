// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Decodes a photo file into a linear Rec. 2020 Metal texture, on the GPU.
//
// RAW files go through Core Image's CIRAWFilter, with its look turned off (no boost, no local tone mapping), so the
// result is scene-referred: proportional to the light, values above 1 kept. Other files (HEIC, JPEG, …) are read with
// their HDR gain map applied where they have one, then linearised by Core Image's colour management.

#if canImport(CoreImage) && canImport(Metal)
import ColorScience
import CoreImage
import CoreImage.CIFilterBuiltins
import Metal
import ImageIO
import Render
import UniformTypeIdentifiers

public enum DecodeError: Error, CustomStringConvertible {
    case unreadable(URL)
    case emptyImage
    case noTexture

    public var description: String {
        switch self {
        case .unreadable(let url): "can't read \(url.lastPathComponent) as an image"
        case .emptyImage: "the image is empty"
        case .noTexture: "couldn't allocate the image on the GPU"
        }
    }
}

/// A decoded photo, linear Rec. 2020 in an `rgba16Float` texture. The texture is fully written before `decode`
/// returns and only read afterwards, so it may cross threads (`@unchecked Sendable`).
public struct DecodedImage: @unchecked Sendable {
    public let texture: MTLTexture
    /// Whether it came from a RAW file (through CIRAWFilter).
    public let isRAW: Bool
    /// The file's own size, before any reduction for the screen.
    public let fullSize: CGSize
    /// The white the decoder made neutral: the camera's as-shot white for a RAW, D65 for other files (already
    /// balanced, and in a D65 colour space).
    public let asShot: Chromaticity
}

/// Decodes files with Core Image on the shared GPU. Core Image contexts are thread-safe (`@unchecked Sendable`).
public final class ImageDecoder: @unchecked Sendable {
    private let gpu: GPU
    private let context: CIContext
    private let linearRec2020 = CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020)!

    public init(gpu: GPU) {
        self.gpu = gpu
        context = CIContext(mtlCommandQueue: gpu.queue, options: [
            .workingColorSpace: linearRec2020,
            .workingFormat: CIFormat.RGBAh,
            .cacheIntermediates: false,
            .name: "Tonalité decode",
        ])
    }

    /// Decodes `url`, reduced so that its long edge is at most `maxDimension` pixels (never enlarged).
    public func decode(_ url: URL, maxDimension: Int) throws -> DecodedImage {
        let (image, isRAW, fullSize, asShot) = try load(url, maxDimension: CGFloat(maxDimension))
        let extent = image.extent.integral
        guard extent.width > 0, extent.height > 0, extent.width.isFinite, extent.height.isFinite else {
            throw DecodeError.emptyImage
        }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float, width: Int(extent.width), height: Int(extent.height), mipmapped: false)
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .private
        guard let texture = gpu.device.makeTexture(descriptor: descriptor) else { throw DecodeError.noTexture }
        texture.label = url.lastPathComponent

        // Metal's rows run top to bottom, Core Image's bottom to top: the destination flips.
        let destination = CIRenderDestination(mtlTexture: texture, commandBuffer: nil)
        destination.isFlipped = true
        destination.colorSpace = linearRec2020
        let task = try context.startTask(
            toRender: image.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY)),
            to: destination)
        _ = try task.waitUntilCompleted()
        return DecodedImage(texture: texture, isRAW: isRAW, fullSize: fullSize, asShot: asShot)
    }

    /// Whether the file is a RAW, by its content (ImageIO reads the header), not its name. CIRAWFilter alone won't
    /// tell: it opens ordinary images too.
    public static func isRAW(_ url: URL) -> Bool {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let type = CGImageSourceGetType(source).map({ UTType($0 as String) }) ?? nil
        else { return false }
        return type.conforms(to: .rawImage)
    }

    private func load(_ url: URL, maxDimension: CGFloat) throws -> (CIImage, Bool, CGSize, Chromaticity) {
        if Self.isRAW(url), let raw = CIRAWFilter(imageURL: url) {
            let native = raw.nativeSize
            let longEdge = max(native.width, native.height)
            // Decode at a reduced size directly: much faster than decoding in full and scaling down.
            raw.scaleFactor = Float(min(1, maxDimension / max(longEdge, 1)))
            raw.boostAmount = 0             // no tone curve: linear in the light
            raw.localToneMapAmount = 0      // no local tone mapping (ProRAW)
            raw.extendedDynamicRangeAmount = 1  // keep highlights above 1
            raw.isGamutMappingEnabled = false   // keep colours outside the display gamut; Rec. 2020 holds them
            guard let image = raw.outputImage else { throw DecodeError.unreadable(url) }
            let neutral = raw.neutralChromaticity
            let asShot = neutral.x > 0 && neutral.y > 0
                ? Chromaticity(x: Double(neutral.x), y: Double(neutral.y)) : WhitePoint.d65
            return (image, true, native, asShot)
        }
        guard let image = CIImage(contentsOf: url, options: [.applyOrientationProperty: true, .expandToHDR: true])
        else { throw DecodeError.unreadable(url) }
        let size = image.extent.size
        let scale = min(1, maxDimension / max(size.width, size.height, 1))
        guard scale < 1 else { return (image, false, size, WhitePoint.d65) }
        let lanczos = CIFilter.lanczosScaleTransform()
        lanczos.inputImage = image
        lanczos.scale = Float(scale)
        lanczos.aspectRatio = 1
        return (lanczos.outputImage ?? image, false, size, WhitePoint.d65)
    }
}
#endif
