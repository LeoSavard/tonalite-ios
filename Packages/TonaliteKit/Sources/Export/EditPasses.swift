// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Everything an edit does to a picture, in the order Tonalité's engine does it, in one place for an exported photo
// (Exporter.swift) and for each frame of a graded film (VideoGrade.swift). The film had its own, shorter, list, and what
// was missing from it was kept with a clip's grade and never drawn (the owner, 2026-12-29: "The clarity and dehaze edits
// […] don't seem to have stuck"; "I would want all the visual changes applicable to an image to also be available for
// video").
//
// In two parts, since a photo saved for Photos is developed twice, for an SDR and an HDR screen. `prepare`: what comes
// before the develop (the spots, Sharpening and noise, the lens, Defringe, the depth effects), in two textures of the
// picture's size, each step from the one into the other. `develop`: the develop, with the maps and masks it reads, then
// the crop. Until 2026-12-29 the two runs were whole ones, and the first wrote over the photo the second began from.

#if canImport(CoreImage) && canImport(Metal)
import ColorScience
import Develop
import Metal
import Render

final class EditPasses {
    /// What an edit is applied to, and what it names that is not in it.
    struct Given {
        var asShot: Chromaticity
        var isRAW: Bool
        /// A RAW's camera, and the one whose multipliers made the picture (`DecodedImage`).
        var camera: CameraColor?
        var balance: CameraColor?
        /// The space the develop ends in, and whether what Channels leaves out is black (true) or see-through.
        var display: DevelopPack.Display
        var opaque = true
        /// The lens's profile, for Lens's corrections.
        var profile: LensProfile?
        /// The masks from models, by name.
        var models: [String: MTLTexture] = [:]
        var look: (lut: LookLut, table: LookTable)?
        var stock: StockModel?
        var slide: SlideStock?
        /// The depth map and the light the haze tends to.
        var distance: (map: MTLTexture, airlight: SIMD3<Double>)?
        /// The picture's noise (`noise(of:)`), without which there is no noise reduction (`needsNoise`).
        var noise: DetailNoise?

        init(asShot: Chromaticity, isRAW: Bool, display: DevelopPack.Display) {
            (self.asShot, self.isRAW, self.display) = (asShot, isRAW, display)
        }
    }

    /// A picture ready to be developed: where it is, and the other texture of the two, free to be written over.
    struct Prepared {
        let picture: MTLTexture
        let free: MTLTexture
        fileprivate let lens: LensModel.Params?
        /// The layers' masks, where they were made for Sharpening and noise and are the develop's too.
        fileprivate let masks: MTLTexture?
    }

    private let gpu: GPU
    private let kernel: DevelopKernel
    private let localMap: LocalMapKernel
    private let hazeMap: HazeMapKernel
    private let densityMap: DensityMapKernel
    private let detail: DetailKernel
    private let lens: LensKernel
    private let retouch: RetouchKernel
    let depth: DepthKernel
    private let masks: MaskKernel
    private let warp: WarpKernel

    init(gpu: GPU) throws {
        self.gpu = gpu
        kernel = try DevelopKernel(gpu: gpu)
        localMap = try LocalMapKernel(gpu: gpu)
        hazeMap = try HazeMapKernel(gpu: gpu)
        densityMap = try DensityMapKernel(gpu: gpu)
        detail = try DetailKernel(gpu: gpu)
        lens = try LensKernel(gpu: gpu)
        retouch = try RetouchKernel(gpu: gpu)
        depth = try DepthKernel(gpu: gpu)
        masks = try MaskKernel(gpu: gpu)
        warp = try WarpKernel(gpu: gpu)
    }

    /// Whether `recipe` reduces noise, anywhere: the picture's is then to be measured, and given.
    static func needsNoise(_ recipe: EditRecipe, models: Set<String> = []) -> Bool {
        detail(recipe, models: models).map { DetailStrength.most($0.detail, $0.layers).denoises } ?? false
    }

    /// The noise of a picture as it came, read back from the GPU: what `queue` was given before is waited for.
    func noise(of picture: MTLTexture) -> DetailNoise? { detail.noise(of: picture, queue: gpu.queue) }

    /// Sharpening and noise as the edit and its mask layers ask for it; nil where nothing does.
    private static func detail(_ recipe: EditRecipe, models: Set<String>) -> (detail: Detail, layers: [DetailLayer?])? {
        let layers = DetailStrength.layers(recipe.masks, models: models)
        guard let d = recipe.detail ?? (layers.contains { $0 != nil } ? Detail() : nil), !DetailStrength.most(d, layers).isNoop else { return nil }
        return (d, layers)
    }

    private func parameters(_ recipe: EditRecipe, _ g: Given, headroom: Double) -> DevelopParameters {
        DevelopParameters(
            recipe, asShot: g.asShot, headroom: headroom, isRAW: g.isRAW, stock: g.stock, slide: g.slide,
            sensor: g.camera, balance: g.balance, opaque: g.opaque, display: g.display)
    }

    /// The masks a frame's layers have. With `scratch`, their texture is taken up again, and as it is while the layers and the
    /// frame's size are the same: only a colour range reads the frame itself.
    private func masks(
        into commands: MTLCommandBuffer, _ recipe: EditRecipe, source: MTLTexture, whiteBalance: Matrix3, _ g: Given,
        lens: LensModel.Params?, scratch: MapScratch?
    ) -> MTLTexture? {
        masks.encode(
            into: commands, layers: recipe.masks, frame: SIMD2(source.width, source.height), source: source,
            whiteBalance: whiteBalance, models: g.models, lens: lens, scratch: scratch)
    }

    /// Encodes what comes before the develop. `source`, the picture as it came, and `spare`, of its size, are both written
    /// over: what is ready is in one, and the other is free. `scratch`: the working textures kept from one frame of a film to
    /// the next; nil makes them anew.
    func prepare(
        into commands: MTLCommandBuffer, source: MTLTexture, spare: MTLTexture, recipe: EditRecipe, given g: Given,
        scratch: MapScratch? = nil
    ) -> Prepared {
        var source = source, spare = spare
        let frame = SIMD2(source.width, source.height)
        // The spots first of all.
        if !recipe.spots.isEmpty,
           retouch.encode(into: commands, source: source, destination: spare, spots: recipe.spots.map { PixelSpot($0, frame: frame) }) {
            swap(&source, &spare)
        }
        // The lens correction, worked out ahead of its pass: the mask layers go through it, and Sharpening and noise
        // read them first.
        var maskLens: LensModel.Params?, lensParams: LensModel.Params?
        if let lens = recipe.lens, let profile = g.profile {
            let effective = LensModel.effective(profile, lens, aspect: Double(frame.x) / Double(max(frame.y, 1)))
            if effective.flags != 0 {
                lensParams = LensModel.Params(effective, center: profile.center, frame: frame)
                maskLens = MaskRaster.lens(effective, center: profile.center, frameWidth: frame.x, frameHeight: frame.y)
            }
        }
        // Sharpening and noise reduction at full size, as Tonalité's export runs them. A mask layer's own sharpness and
        // noise reduction are added where its mask is (`DetailStrength`): the masks are the develop's, read at the
        // same place in this frame, before the lens correction moves it, as on the web; a colour range, which the
        // develop judges on the frame after these passes, judges the picture before them here.
        var layerMasks: MTLTexture?
        if let (d, layers) = Self.detail(recipe, models: Set(g.models.keys)) {
            var detailMasks: DetailMasks?
            if layers.contains(where: { $0 != nil }) {
                layerMasks = masks(
                    into: commands, recipe, source: source, whiteBalance: parameters(recipe, g, headroom: 1).whiteBalance, g, lens: maskLens,
                    scratch: scratch)
                detailMasks = layerMasks.map {
                    DetailMasks(texture: $0, layers: layers, origin: .zero, frame: SIMD2(Float(frame.x), Float(frame.y)))
                }
            }
            if detail.encode(into: commands, source: source, destination: spare, detail: d, noise: g.noise, masks: detailMasks) {
                swap(&source, &spare)
            }
        }
        // The develop's masks are these, unless a colour range has the frame after these passes to judge.
        if recipe.masks.contains(where: { $0.mask == MaskLayer.colorKind }) { layerMasks = nil }
        // Then the lens correction and the defringe.
        if let lensParams {
            lens.encodeRemap(into: commands, source: source, destination: spare, params: lensParams)
            swap(&source, &spare)
        }
        if let defringe = recipe.defringe, !defringe.isZero {
            lens.encodeDefringe(into: commands, source: source, destination: spare, defringe: defringe, longEdge: max(frame.x, frame.y))
            swap(&source, &spare)
        }
        // Then lens blur and haze by distance, last before the develop: the depth map through the lens correction and
        // refined to this frame's edges, then the effects.
        if let distance = g.distance {
            let masksSize = MaskRaster.size(frameWidth: frame.x, frameHeight: frame.y)
            if let params = DepthParams(recipe, airlight: distance.airlight, frame: frame),
               let map = depth.encodeRefine(
                into: commands, photo: source, depth: distance.map, frame: frame, lens: maskLens,
                lensFrame: SIMD2(masksSize.width, masksSize.height)),
               depth.encode(into: commands, source: source, destination: spare, depth: map, params: params) {
                swap(&source, &spare)
            }
        }
        return Prepared(picture: source, free: spare, lens: maskLens, masks: layerMasks)
    }

    /// Encodes the develop of what is `ready` for `headroom` into `destination` (its `free` texture, or another of its
    /// size), then the edit's crop, straighten, keystone and turns. Where the picture is then: `destination`, or a texture of the crop's
    /// size (`scratch`'s, or a new one); nil without the memory for it.
    func develop(
        into commands: MTLCommandBuffer, _ ready: Prepared, destination: MTLTexture, recipe: EditRecipe, given g: Given,
        headroom: Double, scratch: MapScratch? = nil
    ) -> MTLTexture? {
        let source = ready.picture
        let parameters = parameters(recipe, g, headroom: headroom)
        // Texture, Clarity, Dehaze and Highlights by region read the frame they develop, at full size, as Tonalité's
        // export does.
        let region = parameters.needsLocalMap || parameters.needsHazeMap ? localMap.encode(into: commands, source: source, scratch: scratch) : nil
        let haze = parameters.needsHazeMap
            ? region.flatMap { hazeMap.encode(into: commands, region: $0, whiteBalance: parameters.whiteBalance, scratch: scratch) } : nil
        // A developer's adjacency reads the frame it develops too.
        let density = densityMap.encode(into: commands, source: source, parameters: parameters)
        // The mask layers, their masks made for the frame developed (at most `MaskRaster.longEdge` across, read
        // through a linear filter at full size): a colour range judges that frame, and what is placed on the picture
        // before the lens (gradients, strokes, the models' masks) goes through the correction it went through.
        var reading: (textures: MaskTextures, origin: SIMD2<Float>, size: SIMD2<Float>)?
        let layers = MaskParameters(
            recipe, global: parameters, asShot: g.asShot, headroom: headroom, isRAW: g.isRAW, models: Set(g.models.keys))
        if !layers.isEmpty, let m = ready.masks ?? masks(
            into: commands, recipe, source: source, whiteBalance: parameters.whiteBalance, g, lens: ready.lens, scratch: scratch) {
            reading = (MaskTextures(texture: m, parameters: layers), .zero, SIMD2(Float(source.width), Float(source.height)))
        }
        kernel.encode(
            into: commands, source: source, destination: destination, parameters: parameters, region: region, haze: haze,
            density: density, masks: reading, look: g.look)
        guard let geometry = recipe.geometry, !geometry.isIdentity else { return destination }
        guard let warped = WarpKernel.output(for: destination, geometry: geometry, on: gpu.device, scratch: scratch) else { return nil }
        warp.encode(into: commands, source: destination, destination: warped, geometry: geometry)
        return warped
    }
}
#endif
