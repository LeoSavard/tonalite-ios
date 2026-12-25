// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Mac-only: the decoder (Core Image onto a Metal texture) against the plain-Swift references.

#if canImport(Metal) && canImport(CoreImage) && canImport(ImageIO)
import ColorScience
import CoreGraphics
import Decode
import Develop
import Export
import Evidence
import Foundation
import ImageIO
import Metal
import Render
import Testing
import UniformTypeIdentifiers

extension RenderTests {
    @Test("The decoder turns an sRGB PNG into linear Rec. 2020")
    func decodeSRGB() throws {
        let gpu = try GPU()
        let decoder = ImageDecoder(gpu: gpu)
        try run(EvidenceCatalog.decodeSRGB) { rgb in
            let width = rgb.count / 3
            var bytes = [UInt8](repeating: 255, count: width * 4)
            for i in 0..<width {
                for c in 0..<3 { bytes[4 * i + c] = UInt8(SRGB.quantize8(Double(rgb[3 * i + c])) * 255) }
            }
            let url = try writePNG(bytes, width: width, height: 1)
            defer { try? FileManager.default.removeItem(at: url) }
            let decoded = try decoder.decode(url, maxDimension: 8192)
            #expect(!decoded.isRAW)
            #expect(decoded.texture.width == width && decoded.texture.height == 1)
            let pixels = try readRGBA(decoded.texture, gpu: gpu)
            var result = [Float](repeating: 0, count: width * 3)
            for i in 0..<width {
                for c in 0..<3 { result[3 * i + c] = pixels[4 * i + c] }
            }
            return result
        }
    }

    @Test("The decoder keeps the image the right way up")
    func decodeOrientation() throws {
        let gpu = try GPU()
        // 3 × 2: the top-left pixel red, the bottom-right blue, the rest black.
        var bytes = [UInt8](repeating: 0, count: 3 * 2 * 4)
        for i in 0..<6 { bytes[4 * i + 3] = 255 }
        bytes[0] = 255
        bytes[4 * 5 + 2] = 255
        let url = try writePNG(bytes, width: 3, height: 2)
        defer { try? FileManager.default.removeItem(at: url) }
        let decoded = try ImageDecoder(gpu: gpu).decode(url, maxDimension: 64)
        let p = try readRGBA(decoded.texture, gpu: gpu)
        func pixel(_ x: Int, _ y: Int) -> SIMD3<Float> {
            let i = 4 * (y * 3 + x)
            return SIMD3(p[i], p[i + 1], p[i + 2])
        }
        #expect(pixel(0, 0).x > 0.5 && pixel(0, 0).z < 0.1, "top-left should be red: \(pixel(0, 0))")
        #expect(pixel(2, 1).z > 0.5 && pixel(2, 1).x < 0.1, "bottom-right should be blue: \(pixel(2, 1))")
        #expect(pixel(2, 0).x < 0.01 && pixel(0, 1).z < 0.01)
    }

    @Test("A downscaled decode fits the requested size")
    func decodeDownscale() throws {
        let gpu = try GPU()
        let bytes = [UInt8](repeating: 128, count: 400 * 300 * 4)
        let url = try writePNG(bytes, width: 400, height: 300)
        defer { try? FileManager.default.removeItem(at: url) }
        let decoded = try ImageDecoder(gpu: gpu).decode(url, maxDimension: 100)
        #expect(decoded.texture.width == 100 && decoded.texture.height == 75)
        #expect(decoded.fullSize == CGSize(width: 400, height: 300))
    }

    @Test("An export is a full-size HEIC with an HDR gain map, upright, mid-grey kept")
    func exportHEIC() throws {
        let gpu = try GPU()
        // 64 × 48: sRGB mid-grey (118, about 0.18 linear) with a white top-left quarter.
        let (w, h) = (64, 48)
        var bytes = [UInt8](repeating: 118, count: w * h * 4)
        for y in 0..<h / 2 {
            for x in 0..<w / 2 { for c in 0..<3 { bytes[4 * (y * w + x) + c] = 255 } }
        }
        let source = try writePNG(bytes, width: w, height: h)
        let output = FileManager.default.temporaryDirectory.appendingPathComponent("export-\(UUID()).heic")
        defer {
            try? FileManager.default.removeItem(at: source)
            try? FileManager.default.removeItem(at: output)
        }
        var recipe = EditRecipe()
        recipe.exposure = 1
        try Exporter(gpu: gpu).renderHEIC(source: source, recipe: recipe, to: output)

        let image = try #require(CGImageSourceCreateWithURL(output as CFURL, nil))
        #expect(CGImageSourceGetType(image) as String? == UTType.heic.identifier)
        let props = try #require(CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [String: Any])
        #expect(props[kCGImagePropertyPixelWidth as String] as? Int == w)
        #expect(props[kCGImagePropertyPixelHeight as String] as? Int == h)
        let gainMap = CGImageSourceCopyAuxiliaryDataInfoAtIndex(image, 0, kCGImageAuxiliaryDataTypeISOGainMap)
            ?? CGImageSourceCopyAuxiliaryDataInfoAtIndex(image, 0, kCGImageAuxiliaryDataTypeHDRGainMap)
        #expect(gainMap != nil, "no gain map")

        // Read back as 8-bit sRGB: each tone as the reference develops it at SDR, and the white corner still top-left.
        let cg = try #require(CGImageSourceCreateImageAtIndex(image, 0, nil))
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = try #require(CGContext(
            data: &rgba, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        let topLeft = rgba[4 * (2 * w + 2)], bottomRight = rgba[4 * ((h - 3) * w + w - 3)]
        let sdr = DevelopParameters(recipe, asShot: WhitePoint.d65, headroom: 1, isRAW: false)
        func expected(_ level: UInt8) -> Int {
            let linear = SRGB.decode(Double(level) / 255)
            return Int((SRGB.encode(Develop.apply(SIMD3(repeating: linear), sdr).x) * 255).rounded())
        }
        // HEVC at 8 bits: a few levels of difference.
        #expect(abs(Int(topLeft) - expected(255)) <= 4, "white: \(topLeft), expected \(expected(255))")
        #expect(abs(Int(bottomRight) - expected(118)) <= 4, "grey: \(bottomRight), expected \(expected(118))")
    }

    @Test("Export's JPEG and TIFF: the format, size and colour space chosen, the tones kept")
    func exportChoices() throws {
        let gpu = try GPU()
        let (w, h) = (64, 48)
        let source = try writePNG([UInt8](repeating: 118, count: w * h * 4), width: w, height: h)
        defer { try? FileManager.default.removeItem(at: source) }
        let exporter = try Exporter(gpu: gpu)
        let recipe = EditRecipe()

        // A JPEG with a long edge of 32 in Display P3.
        let jpeg = FileManager.default.temporaryDirectory.appendingPathComponent("export-\(UUID()).jpg")
        defer { try? FileManager.default.removeItem(at: jpeg) }
        try exporter.render(
            source: source, recipe: recipe,
            settings: ExportSettings(format: .jpeg, quality: 90, longEdge: 32, colorSpace: .displayP3), to: jpeg)
        let j = try #require(CGImageSourceCreateWithURL(jpeg as CFURL, nil))
        #expect(CGImageSourceGetType(j) as String? == UTType.jpeg.identifier)
        let jImage = try #require(CGImageSourceCreateImageAtIndex(j, 0, nil))
        #expect(jImage.width == 32 && jImage.height == 24)
        #expect(jImage.colorSpace?.name == CGColorSpace.displayP3)

        // A 16-bit TIFF at full size in sRGB: mid-grey as the reference develops it.
        let tiff = FileManager.default.temporaryDirectory.appendingPathComponent("export-\(UUID()).tif")
        defer { try? FileManager.default.removeItem(at: tiff) }
        try exporter.render(source: source, recipe: recipe, settings: ExportSettings(format: .tiff), to: tiff)
        let t = try #require(CGImageSourceCreateWithURL(tiff as CFURL, nil))
        #expect(CGImageSourceGetType(t) as String? == UTType.tiff.identifier)
        let tImage = try #require(CGImageSourceCreateImageAtIndex(t, 0, nil))
        #expect(tImage.width == w && tImage.height == h)
        #expect(tImage.bitsPerComponent == 16)
        #expect(tImage.colorSpace?.name == CGColorSpace.sRGB)
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = try #require(CGContext(
            data: &rgba, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.draw(tImage, in: CGRect(x: 0, y: 0, width: w, height: h))
        let sdr = DevelopParameters(recipe, asShot: WhitePoint.d65, headroom: 1, isRAW: false)
        let expected = Int((SRGB.encode(Develop.apply(SIMD3(repeating: SRGB.decode(118.0 / 255)), sdr).x) * 255).rounded())
        #expect(abs(Int(rgba[4 * (h / 2 * w + w / 2)]) - expected) <= 1, "grey: \(rgba[4 * (h / 2 * w + w / 2)]), expected \(expected)")

        // A PNG: the same grey, 8 bits, its size and colour space as chosen.
        let png = FileManager.default.temporaryDirectory.appendingPathComponent("export-\(UUID()).png")
        defer { try? FileManager.default.removeItem(at: png) }
        try exporter.render(
            source: source, recipe: recipe, settings: ExportSettings(format: .png, longEdge: 32, colorSpace: .displayP3), to: png)
        let p = try #require(CGImageSourceCreateWithURL(png as CFURL, nil))
        #expect(CGImageSourceGetType(p) as String? == UTType.png.identifier)
        let pImage = try #require(CGImageSourceCreateImageAtIndex(p, 0, nil))
        #expect(pImage.width == 32 && pImage.height == 24 && pImage.bitsPerComponent == 8)
        #expect(pImage.colorSpace?.name == CGColorSpace.displayP3)
        let pixel = try Self.middle(pImage)
        #expect(abs(Int(pixel[0]) - expected) <= 1 && pixel[3] == 255, "\(pixel), expected \(expected)")
    }

    @Test("A photo with a colour in Alpha and no fill: a PNG and a TIFF are as opaque as that colour is bright, a JPEG is over black")
    func exportTransparency() throws {
        let gpu = try GPU()
        let (w, h) = (64, 48)
        // Red 102 of 255 is an opacity of 0.4; red's own column then holds alpha, which is full.
        let source = try writePNG((0..<(w * h)).flatMap { _ in [UInt8(102), 118, 200, 255] }, width: w, height: h)
        defer { try? FileManager.default.removeItem(at: source) }
        var recipe = EditRecipe()
        var channels = Channels()
        channels.trade(.alpha, .red)
        channels.fill = false
        recipe.channels = channels
        let exporter = try Exporter(gpu: gpu)
        for format in ExportSettings.Format.allCases {
            let settings = ExportSettings(format: format)
            let out = FileManager.default.temporaryDirectory.appendingPathComponent("export-\(UUID()).\(settings.fileExtension)")
            defer { try? FileManager.default.removeItem(at: out) }
            try exporter.render(source: source, recipe: recipe, settings: settings, to: out)
            let file = try #require(CGImageSourceCreateWithURL(out as CFURL, nil))
            // Drawn premultiplied: red is full, so it reads as the opacity does.
            let pixel = try Self.middle(try #require(CGImageSourceCreateImageAtIndex(file, 0, nil)))
            #expect(abs(Int(pixel[3]) - (format.holdsTransparency ? 102 : 255)) <= 2, "\(format): \(pixel)")
            #expect(abs(Int(pixel[0]) - 102) <= 4, "\(format): \(pixel)")
        }
    }

    /// The middle pixel in sRGB, 8 bits, premultiplied.
    static func middle(_ image: CGImage) throws -> [UInt8] {
        let (w, h) = (image.width, image.height)
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = try #require(CGContext(
            data: &rgba, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let i = 4 * (h / 2 * w + w / 2)
        return Array(rgba[i..<(i + 4)])
    }
}

/// Writes 8-bit sRGB RGBA pixels as a PNG in the temporary directory.
func writePNG(_ bytes: [UInt8], width: Int, height: Int) throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("decode-\(UUID()).png")
    guard let provider = CGDataProvider(data: Data(bytes) as CFData),
          let image = CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
          let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
    else { throw RenderError.commandFailed("could not make the PNG") }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { throw RenderError.commandFailed("could not write the PNG") }
    return url
}

/// Reads an `rgba16Float` texture back as Float32 RGBA, through a shared buffer (the texture may be private).
private func readRGBA(_ texture: MTLTexture, gpu: GPU) throws -> [Float] {
    let count = texture.width * texture.height * 4
    guard let buffer = gpu.device.makeBuffer(length: count * 2, options: .storageModeShared),
          let commands = gpu.queue.makeCommandBuffer(), let blit = commands.makeBlitCommandEncoder()
    else { throw RenderError.commandFailed("readback") }
    blit.copy(
        from: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
        sourceSize: MTLSize(width: texture.width, height: texture.height, depth: 1),
        to: buffer, destinationOffset: 0, destinationBytesPerRow: texture.width * 8,
        destinationBytesPerImage: count * 2)
    blit.endEncoding()
    commands.commit()
    commands.waitUntilCompleted()
    let halves = buffer.contents().bindMemory(to: UInt16.self, capacity: count)
    return (0..<count).map { halfToFloat(halves[$0]) }
}

/// IEEE 754 binary16 to Float, without `Float16` (which Intel Macs lack).
private func halfToFloat(_ h: UInt16) -> Float {
    let sign: Float = (h & 0x8000) != 0 ? -1 : 1
    let exponent = Int((h >> 10) & 0x1F)
    let fraction = Float(h & 0x3FF)
    switch exponent {
    case 0: return sign * fraction * 0x1p-24                      // subnormal
    case 31: return fraction == 0 ? sign * .infinity : .nan
    default: return sign * (1 + fraction / 1024) * Float(sign: .plus, exponent: exponent - 15, significand: 1)
    }
}
@Suite("Match the camera, on the GPU")
struct CameraMatchTests {
    /// Opt-in, on a real RAW: TONALITE_RAW_SAMPLE=<path> (never committed: the owner's photos stay theirs).
    @Test(
        "Match the camera brings a RAW closer to its camera rendering",
        .enabled(if: ProcessInfo.processInfo.environment["TONALITE_RAW_SAMPLE"] != nil))
    func onARAW() async throws {
        let url = URL(fileURLWithPath: ProcessInfo.processInfo.environment["TONALITE_RAW_SAMPLE"]!)
        let gpu = try GPU()
        let outcome = try await CameraMatch.run(url: url, start: EditRecipe(), gpu: gpu, decoder: ImageDecoder(gpu: gpu))
        print("match-camera: from \(outcome.from), ΔE \(outcome.fit.before) → \(outcome.fit.after), \(outcome.fit.renders) renders")
        print("match-camera: \(String(decoding: try outcome.fit.recipe.encoded(), as: UTF8.self))")
        #expect(outcome.fit.after <= outcome.fit.before)
    }

    @Test("Match the camera refuses a file that isn't a RAW")
    func needsRAW() async throws {
        let gpu = try GPU()
        let png = try writePNG([UInt8](repeating: 128, count: 4 * 4 * 4), width: 4, height: 4)
        await #expect(throws: CameraMatch.Failure.self) {
            _ = try await CameraMatch.run(url: png, start: EditRecipe(), gpu: gpu, decoder: ImageDecoder(gpu: gpu))
        }
    }
}
#endif
