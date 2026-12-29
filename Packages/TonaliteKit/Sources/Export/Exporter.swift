// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Renders an edit at full size into a HEIC for Photos: an SDR picture (Display P3, 8-bit) that every viewer shows,
// with an HDR gain map that brighter screens use to show the highlights above SDR white. The same develop step as
// the screen, run twice: at headroom 1 for the SDR picture and at `hdrHeadroom` for the HDR one; Core Image works
// out the gain map from the pair. Every step of an edit and their order are EditPasses.swift's, as a graded film's.

#if canImport(CoreImage) && canImport(Metal) && canImport(ImageIO)
import ColorScience
import CoreImage
import Decode
import Develop
import Foundation
import ImageIO
import Metal
import Render

public enum ExportError: Error, CustomStringConvertible {
    case noTexture
    case encodeFailed
    /// The photo lives on the server, which renders its exports (DEVICES.md step 3 brings them to the phone).
    case onServer

    public var description: String {
        switch self {
        case .noTexture: "not enough GPU memory to render the photo at full size"
        case .encodeFailed: "couldn't write the edited photo"
        case .onServer: "a photo on your server is exported there: open it in the server's editor to export"
        }
    }
}

/// What an export makes: Tonalité's Export sheet's choices (tonality-editor, web/src/lib/ui/ExportSheet.svelte).
public struct ExportSettings: Codable, Equatable, Sendable {
    public enum Format: String, Codable, CaseIterable, Sendable { case jpeg, tiff }
    public enum Space: String, Codable, CaseIterable, Sendable {
        case srgb, displayP3 = "display-p3", rec2020

        var cgName: CFString {
            switch self {
            case .srgb: CGColorSpace.sRGB
            case .displayP3: CGColorSpace.displayP3
            case .rec2020: CGColorSpace.itur_2020
            }
        }

        /// The space the develop ends in for this export, as the server's export develops into its `DisplaySpace`.
        var display: DevelopPack.Display {
            switch self {
            case .srgb: .srgb
            case .displayP3: .displayP3
            case .rec2020: .rec2020
            }
        }
    }

    public var format = Format.jpeg
    /// JPEG quality, 60…100.
    public var quality = 92
    /// The long edge in pixels; nil for full size.
    public var longEdge: Int?
    public var colorSpace = Space.srgb

    public init(format: Format = .jpeg, quality: Int = 92, longEdge: Int? = nil, colorSpace: Space = .srgb) {
        self.format = format
        self.quality = quality
        self.longEdge = longEdge
        self.colorSpace = colorSpace
    }

    public var fileExtension: String { format == .jpeg ? "jpg" : "tif" }
}

/// Full-size rendering. Thread-safe as `ImageDecoder` is; meant to run off the main actor.
public final class Exporter: @unchecked Sendable {
    /// How much brighter than SDR white the HDR rendition may go: two stops. A placeholder until the owner chooses
    /// by eye (docs/DESIGN.md).
    public static let hdrHeadroom = 4.0

    private let gpu: GPU
    private let decoder: ImageDecoder
    private let passes: EditPasses
    private let context: CIContext
    private let linearRec2020 = CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020)!

    /// The linear colour space the developed texture is in, by the space the develop ended in.
    private static func linear(_ display: DevelopPack.Display) -> CGColorSpace? {
        switch display {
        case .srgb: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)
        case .displayP3: CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)
        case .rec2020: CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020)
        }
    }

    public init(gpu: GPU) throws {
        self.gpu = gpu
        decoder = ImageDecoder(gpu: gpu)
        passes = try EditPasses(gpu: gpu)
        context = CIContext(mtlCommandQueue: gpu.queue, options: [
            .workingColorSpace: linearRec2020,
            .workingFormat: CIFormat.RGBAh,
            .cacheIntermediates: false,
            .name: "Tonalité export",
        ])
    }

    /// Renders `recipe` applied to the photo at `source` (its original file) into a HEIC at `destination`, a ProRAW
    /// with its own tone map as the recipe says (`EditRecipe.cameraToneMap`).
    /// `models`: the photo's masks from models, by name, which layers on them read (`PhotoRenderer.modelMasks`).
    /// `lut`: the table of the `.cube` file the recipe's LUT names (`EditRecipe.lut`); without it there is no look.
    /// `stock`: the model of the stock the recipe's black and white names (`Monochrome.stock`, from
    /// `StockLibrary.model`); without it the stock renders as panchromatic film with no curve of its own.
    /// `slide`: the colour stock the recipe's film names (`Film.stock`), its model and profile from the paired server
    /// (`ServerClient.filmStock`); without it colour film renders with its per-channel curves.
    /// `depth`: the photo's depth map (`PhotoRenderer.depth`), which the recipe's lens blur and haze by distance read;
    /// without it neither renders. `airlight`: the light the haze tends to, as the screen read it
    /// (`PhotoRenderer.depthAirlight`), so the export hazes toward the same; nil reads it from the photo decoded here.
    public func renderHEIC(
        source: URL, recipe: EditRecipe, to destination: URL, models: [String: ModelMask] = [:], lut: CubeLut? = nil,
        stock: StockModel? = nil, slide: SlideStock? = nil, depth: DepthMap? = nil, airlight: SIMD3<Double>? = nil
    ) throws {
        let decoded = try decoder.decode(source, maxDimension: .max, toneMap: recipe.cameraToneMap)
        let profile = recipe.lens == nil ? nil : ImageDecoder.lensProfile(url: source)
        let models = textures(models, for: recipe)
        let look = try look(recipe, lut)
        let distance = self.distance(depth, airlight, recipe, decoded)
        // Developed into Display P3, the space the HEIC is written in, for an SDR screen and for an HDR one.
        let made = try developed(
            decoded, recipe, headrooms: [1, Self.hdrHeadroom], profile: profile, models: models, look: look, stock: stock, slide: slide,
            distance: distance, display: .displayP3)
        let (sdr, hdr) = (made[0], made[1])

        let properties = Self.carriedProperties(from: source)
        let options: [CIImageRepresentationOption: Any] = [.hdrImage: hdr]
        guard let p3 = CGColorSpace(name: CGColorSpace.displayP3) else { throw ExportError.encodeFailed }
        try context.writeHEIFRepresentation(
            of: sdr.settingProperties(properties), to: destination, format: .RGBA8, colorSpace: p3,
            options: options)
    }

    /// Renders `recipe` applied to the photo at `source` into a file at `destination`, as Tonalité's Export sheet
    /// makes one: JPEG or 16-bit TIFF, at full size or a long edge, in sRGB, Display P3 or Rec.2020, developed for
    /// an SDR screen, with the original's capture metadata. `models`, `lut`, `stock`, `slide`, `depth` and `airlight`: as
    /// `renderHEIC`'s.
    public func render(
        source: URL, recipe: EditRecipe, settings: ExportSettings, to destination: URL, models: [String: ModelMask] = [:],
        lut: CubeLut? = nil, stock: StockModel? = nil, slide: SlideStock? = nil, depth: DepthMap? = nil,
        airlight: SIMD3<Double>? = nil
    ) throws {
        let decoded = try decoder.decode(source, maxDimension: settings.longEdge ?? .max, toneMap: recipe.cameraToneMap)
        let profile = recipe.lens == nil ? nil : ImageDecoder.lensProfile(url: source)
        // Developed into the file's own space (sRGB, Display P3 or Rec. 2020), as the server's export develops into
        // its `DisplaySpace`: the gamut the picture is held to is the file's.
        let image = try developed(
            decoded, recipe, headrooms: [1], profile: profile, models: textures(models, for: recipe), look: try look(recipe, lut),
            stock: stock, slide: slide, distance: distance(depth, airlight, recipe, decoded), opaque: settings.format != .tiff,
            display: settings.colorSpace.display)[0]
            .settingProperties(Self.carriedProperties(from: source))
        guard let space = CGColorSpace(name: settings.colorSpace.cgName) else { throw ExportError.encodeFailed }
        switch settings.format {
        case .jpeg:
            let quality = Double(min(max(settings.quality, 60), 100)) / 100
            try context.writeJPEGRepresentation(
                of: image, to: destination, colorSpace: space,
                options: [CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): quality])
        case .tiff:
            try context.writeTIFFRepresentation(of: image, to: destination, format: .RGBA16, colorSpace: space)
        }
    }

    /// The model masks the recipe's layers read, as textures.
    private func textures(_ models: [String: ModelMask], for recipe: EditRecipe) -> [String: MTLTexture] {
        var out: [String: MTLTexture] = [:]
        for name in Set(recipe.masks.map(\.mask)) {
            if let m = models[name], let t = m.texture(on: gpu.device, label: "model mask, \(name)") { out[name] = t }
        }
        return out
    }

    /// The recipe's LUT with its file's table on the GPU, when it has one and the table was given.
    private func look(_ recipe: EditRecipe, _ lut: CubeLut?) throws -> (lut: LookLut, table: LookTable)? {
        guard let look = recipe.lut, let lut else { return nil }
        return (look, try LookTable(lut, id: look.id, gpu: gpu))
    }

    /// The photo's depth map on the GPU and its airlight, when the recipe has a lens blur or haze by distance and the
    /// map was given: the airlight as given, else read from the photo as decoded (before any pass writes over it).
    private func distance(
        _ depth: DepthMap?, _ airlight: SIMD3<Double>?, _ recipe: EditRecipe, _ decoded: DecodedImage
    ) -> (map: MTLTexture, airlight: SIMD3<Double>)? {
        guard DepthParams.wanted(recipe), let depth, let map = passes.depth.texture(depth),
              let airlight = airlight ?? passes.depth.airlight(of: decoded.texture, map: depth)
        else { return nil }
        return (map, airlight)
    }

    /// The photo developed for each of `headrooms` into `display`, then through the edit's crop, straighten, keystone and
    /// turns (the warp, as Tonalité's export runs it after the develop), as Core Image images (the right way up, tagged with
    /// `display`'s linear space). What comes before the develop is done once, for all of them (EditPasses.swift), and the
    /// photo as decoded is written over: a 48 MP export has two textures of its size, and one more for each picture
    /// after the first.
    private func developed(
        _ decoded: DecodedImage, _ recipe: EditRecipe, headrooms: [Double], profile: LensProfile? = nil, models: [String: MTLTexture] = [:],
        look: (lut: LookLut, table: LookTable)? = nil, stock: StockModel? = nil, slide: SlideStock? = nil,
        distance: (map: MTLTexture, airlight: SIMD3<Double>)? = nil, opaque: Bool = true, display: DevelopPack.Display
    ) throws -> [CIImage] {
        let d = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float, width: decoded.texture.width, height: decoded.texture.height, mipmapped: false)
        d.usage = [.shaderRead, .shaderWrite]
        d.storageMode = .private
        func texture(_ label: String) throws -> MTLTexture {
            guard let t = gpu.device.makeTexture(descriptor: d) else { throw ExportError.noTexture }
            t.label = label
            return t
        }
        var given = EditPasses.Given(asShot: decoded.asShot, isRAW: decoded.isRAW, display: display)
        (given.camera, given.balance, given.opaque, given.profile, given.models) = (decoded.camera, decoded.balance, opaque, profile, models)
        (given.look, given.stock, given.slide, given.distance) = (look, stock, slide, distance)
        // The noise is the decoded photo's, as the screen measures it: the spots change nothing of it.
        if EditPasses.needsNoise(recipe, models: Set(models.keys)) { given.noise = passes.noise(of: decoded.texture) }
        let spare = try texture("export")
        guard var commands = gpu.queue.makeCommandBuffer() else { throw ExportError.noTexture }
        let ready = passes.prepare(into: commands, source: decoded.texture, spare: spare, recipe: recipe, given: given)
        var made: [MTLTexture] = []
        for (i, headroom) in headrooms.enumerated() {
            if i > 0 {
                // A run of its own on the GPU: a 48 MP photo's two in one would hold it long.
                commands.commit()
                guard let next = gpu.queue.makeCommandBuffer() else { throw ExportError.noTexture }
                commands = next
            }
            let to = i == 0 ? ready.free : try texture("export, headroom \(headroom)")
            guard let t = passes.develop(into: commands, ready, destination: to, recipe: recipe, given: given, headroom: headroom) else {
                throw ExportError.noTexture
            }
            made.append(t)
        }
        commands.commit()
        commands.waitUntilCompleted()
        guard let linear = Self.linear(display) else { throw ExportError.noTexture }
        return try made.map {
            guard let image = CIImage(mtlTexture: $0, options: [.colorSpace: linear]) else { throw ExportError.noTexture }
            // Metal's rows run top to bottom, Core Image's bottom to top.
            let upright = image.oriented(.downMirrored)
            // The kernel's colour is not multiplied by its opacity, which Core Image takes a picture's to be.
            return !opaque && recipe.channels?.isTransparent == true ? upright.premultiplyingAlpha() : upright
        }
    }

    /// The original's metadata that still describes the edit: capture details (Exif, GPS, IPTC, TIFF), but not its
    /// orientation (the render is upright), its size, or Apple's notes on its own HDR rendering.
    static func carriedProperties(from url: URL) -> [String: Any] {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let all = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any]
        else { return [:] }
        var kept = [String: Any]()
        for key in [kCGImagePropertyExifDictionary, kCGImagePropertyGPSDictionary, kCGImagePropertyIPTCDictionary] {
            if let value = all[key as String] { kept[key as String] = value }
        }
        if var tiff = all[kCGImagePropertyTIFFDictionary as String] as? [String: Any] {
            tiff[kCGImagePropertyTIFFOrientation as String] = 1
            kept[kCGImagePropertyTIFFDictionary as String] = tiff
        }
        if var exif = kept[kCGImagePropertyExifDictionary as String] as? [String: Any] {
            exif.removeValue(forKey: kCGImagePropertyExifPixelXDimension as String)
            exif.removeValue(forKey: kCGImagePropertyExifPixelYDimension as String)
            kept[kCGImagePropertyExifDictionary as String] = exif
        }
        kept[kCGImagePropertyOrientation as String] = 1
        return kept
    }
}
#endif
