// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Renders an edit at full size into a HEIC for Photos: an SDR picture (Display P3, 8-bit) that every viewer shows,
// with an HDR gain map that brighter screens use to show the highlights above SDR white. The same develop step as
// the screen, run twice: at headroom 1 for the SDR picture and at `hdrHeadroom` for the HDR one; Core Image works
// out the gain map from the pair.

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
    private let develop: DevelopKernel
    private let localMap: LocalMapKernel
    private let hazeMap: HazeMapKernel
    private let densityMap: DensityMapKernel
    private let detail: DetailKernel
    private let lens: LensKernel
    private let retouch: RetouchKernel
    private let depthPass: DepthKernel
    private let masks: MaskKernel
    private let warp: WarpKernel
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
        develop = try DevelopKernel(gpu: gpu)
        localMap = try LocalMapKernel(gpu: gpu)
        hazeMap = try HazeMapKernel(gpu: gpu)
        densityMap = try DensityMapKernel(gpu: gpu)
        detail = try DetailKernel(gpu: gpu)
        lens = try LensKernel(gpu: gpu)
        retouch = try RetouchKernel(gpu: gpu)
        depthPass = try DepthKernel(gpu: gpu)
        masks = try MaskKernel(gpu: gpu)
        warp = try WarpKernel(gpu: gpu)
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
        // Developed into Display P3, the space the HEIC is written in.
        let sdr = try developed(
            decoded, recipe, headroom: 1, profile: profile, models: models, look: look, stock: stock, slide: slide,
            distance: distance, display: .displayP3)
        let hdr = try developed(
            decoded, recipe, headroom: Self.hdrHeadroom, profile: profile, models: models, look: look, stock: stock,
            slide: slide, distance: distance, display: .displayP3)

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
            decoded, recipe, headroom: 1, profile: profile, models: textures(models, for: recipe), look: try look(recipe, lut),
            stock: stock, slide: slide, distance: distance(depth, airlight, recipe, decoded), opaque: settings.format != .tiff,
            display: settings.colorSpace.display)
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

    /// The photo developed for `headroom` into `display`, then through the edit's crop, straighten, keystone and turns
    /// (the warp, as Tonalité's export runs it after the develop), as a Core Image image (the right way up, tagged with
    /// `display`'s linear space).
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
        guard DepthParams.wanted(recipe), let depth, let map = depthPass.texture(depth),
              let airlight = airlight ?? depthPass.airlight(of: decoded.texture, map: depth)
        else { return nil }
        return (map, airlight)
    }

    private func developed(
        _ decoded: DecodedImage, _ recipe: EditRecipe, headroom: Double, profile: LensProfile? = nil, models: [String: MTLTexture] = [:],
        look: (lut: LookLut, table: LookTable)? = nil, stock: StockModel? = nil, slide: SlideStock? = nil,
        distance: (map: MTLTexture, airlight: SIMD3<Double>)? = nil, opaque: Bool = true, display: DevelopPack.Display
    ) throws -> CIImage {
        var source = decoded.texture
        let d = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float, width: source.width, height: source.height, mipmapped: false)
        d.usage = [.shaderRead, .shaderWrite]
        d.storageMode = .private
        guard var texture = gpu.device.makeTexture(descriptor: d),
              let commands = gpu.queue.makeCommandBuffer()
        else { throw ExportError.noTexture }
        texture.label = "export, headroom \(headroom)"
        // The spots first of all, as Tonalité's engine runs them, into the second texture, which then takes the
        // decoded one's place.
        if !recipe.spots.isEmpty {
            let frame = SIMD2(source.width, source.height)
            if retouch.encode(into: commands, source: source, destination: texture, spots: recipe.spots.map { PixelSpot($0, frame: frame) }) {
                swap(&source, &texture)
            }
        }
        // The lens correction, worked out ahead of its pass: the mask layers go through it, and Sharpening and noise
        // read them first.
        var maskLens: LensModel.Params?
        var lensParams: LensModel.Params?
        if let lens = recipe.lens, let profile {
            let frame = SIMD2(source.width, source.height)
            let effective = LensModel.effective(profile, lens, aspect: Double(frame.x) / Double(max(frame.y, 1)))
            if effective.flags != 0 {
                lensParams = LensModel.Params(effective, center: profile.center, frame: frame)
                maskLens = MaskRaster.lens(effective, center: profile.center, frameWidth: frame.x, frameHeight: frame.y)
            }
        }
        let parameters = DevelopParameters(
            recipe, asShot: decoded.asShot, headroom: headroom, isRAW: decoded.isRAW, stock: stock, slide: slide,
            sensor: decoded.camera, balance: decoded.balance, opaque: opaque, display: display)
        // Sharpening and noise reduction at full size, before the develop, as Tonalité's export runs them: into
        // the second texture, which then takes the decoded one's place (the develop writes over the decode, which
        // is not needed again), so a 48 MP export needs no third picture in memory. A mask layer's own sharpness and
        // noise reduction are added where its mask is (`DetailStrength`): the masks are the develop's, read at the
        // same place in this frame, before the lens correction moves it, as on the web; a colour range, which the
        // develop judges on the frame after these passes, judges the photo before them here.
        let detailLayers = DetailStrength.layers(recipe.masks, models: Set(models.keys))
        let layered = detailLayers.contains { $0 != nil }
        var layerMasks: MTLTexture?
        if let detail = recipe.detail ?? (layered ? Detail() : nil), !DetailStrength.most(detail, detailLayers).isNoop {
            // The noise is the decoded photo's, as the screen measures it: the spots are not in `source` until
            // `commands` runs, and change nothing of the noise.
            let noise = DetailStrength.most(detail, detailLayers).denoises
                ? self.detail.noise(of: decoded.texture, queue: gpu.queue) : nil
            var detailMasks: DetailMasks?
            if layered {
                layerMasks = masks.encode(
                    into: commands, layers: recipe.masks, frame: SIMD2(source.width, source.height), source: source,
                    whiteBalance: parameters.whiteBalance, models: models, lens: maskLens)
                detailMasks = layerMasks.map {
                    DetailMasks(texture: $0, layers: detailLayers, origin: .zero, frame: SIMD2(Float(source.width), Float(source.height)))
                }
            }
            if self.detail.encode(
                into: commands, source: source, destination: texture, detail: detail, noise: noise, masks: detailMasks) {
                swap(&source, &texture)
            }
        }
        // The develop's masks are these, unless a colour range has the frame after these passes to judge.
        if recipe.masks.contains(where: { $0.mask == MaskLayer.colorKind }) { layerMasks = nil }
        // Then the lens correction and the defringe, as Tonalité's engine orders them, each into the free texture.
        if let lensParams {
            self.lens.encodeRemap(into: commands, source: source, destination: texture, params: lensParams)
            swap(&source, &texture)
        }
        if let defringe = recipe.defringe, !defringe.isZero {
            self.lens.encodeDefringe(
                into: commands, source: source, destination: texture, defringe: defringe, longEdge: max(source.width, source.height))
            swap(&source, &texture)
        }
        // Then lens blur and haze by distance, last before the develop as Tonalité's engine orders them: the depth map
        // through the lens correction and refined to this frame's edges, then the effects into the free texture.
        if let distance {
            let frame = SIMD2(source.width, source.height)
            let masksSize = MaskRaster.size(frameWidth: frame.x, frameHeight: frame.y)
            if let params = DepthParams(recipe, airlight: distance.airlight, frame: frame),
               let map = depthPass.encodeRefine(
                into: commands, photo: source, depth: distance.map, frame: frame, lens: maskLens,
                lensFrame: SIMD2(masksSize.width, masksSize.height)),
               depthPass.encode(into: commands, source: source, destination: texture, depth: map, params: params) {
                swap(&source, &texture)
            }
        }
        // Texture, Clarity, Dehaze and Highlights by region read the frame they develop, at full size, as Tonalité's
        // export does.
        let region = parameters.needsLocalMap || parameters.needsHazeMap ? localMap.encode(into: commands, source: source) : nil
        let haze = parameters.needsHazeMap
            ? region.flatMap { hazeMap.encode(into: commands, region: $0, whiteBalance: parameters.whiteBalance) } : nil
        // A developer's adjacency reads the frame it develops, at full size, as Tonalité's export does.
        let density = densityMap.encode(into: commands, source: source, parameters: parameters)
        // The mask layers, their masks made for the frame developed (at most `MaskRaster.longEdge` across, read
        // through a linear filter at full size): a colour range judges that frame, and what is placed on the picture
        // before the lens (gradients, strokes, the models' masks) goes through the correction it went through.
        var maskReading: (textures: MaskTextures, origin: SIMD2<Float>, size: SIMD2<Float>)?
        let layers = MaskParameters(
            recipe, global: parameters, asShot: decoded.asShot, headroom: headroom, isRAW: decoded.isRAW, models: Set(models.keys))
        if !layers.isEmpty, let m = layerMasks ?? masks.encode(
            into: commands, layers: recipe.masks, frame: SIMD2(source.width, source.height), source: source,
            whiteBalance: parameters.whiteBalance, models: models, lens: maskLens) {
            maskReading = (MaskTextures(texture: m, parameters: layers), .zero, SIMD2(Float(source.width), Float(source.height)))
        }
        develop.encode(
            into: commands, source: source, destination: texture, parameters: parameters, region: region, haze: haze,
            density: density, masks: maskReading, look: look)
        var output = texture
        if let geometry = recipe.geometry, !geometry.isIdentity {
            guard let warped = WarpKernel.output(for: texture, geometry: geometry, on: gpu.device) else {
                throw ExportError.noTexture
            }
            warped.label = "export, warped"
            warp.encode(into: commands, source: texture, destination: warped, geometry: geometry)
            output = warped
        }
        commands.commit()
        commands.waitUntilCompleted()
        guard let linear = Self.linear(display), let image = CIImage(mtlTexture: output, options: [.colorSpace: linear]) else {
            throw ExportError.noTexture
        }
        // Metal's rows run top to bottom, Core Image's bottom to top.
        let upright = image.oriented(.downMirrored)
        // The kernel's colour is not multiplied by its opacity, which Core Image takes a picture's to be.
        return !opaque && recipe.channels?.isTransparent == true ? upright.premultiplyingAlpha() : upright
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
