// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The develop step on the GPU (Shaders/Develop.metal), from the same parameters as its reference (Develop.apply).

#if canImport(Metal)
import ColorScience
import Develop
import Metal

public final class DevelopKernel {
    private let pipeline: MTLComputePipelineState
    private let device: MTLDevice
    /// The user's curve as a buffer (16 KB: past what setBytes may carry), kept while the curve doesn't change.
    private var lutBuffer: MTLBuffer?
    private var lutCurve: [Double] = []
    /// Black and white's table (`DevelopParameters.monoTable`, 20 KB), kept while it doesn't change; a single zero
    /// in colour.
    private var monoBuffer: MTLBuffer?
    private var monoTable: [Float] = []
    /// Bound in the map's place when the develop step reads none.
    private let noMap: MTLTexture
    /// Bound in the masks' place when there are no layers: one slice, 1 × 1.
    private let noMasks: MTLTexture
    /// Bound in the LUT's place when the edit has none.
    private let noLook: MTLTexture
    /// The mask layers' own curves (`MaskTextures.layerCurves`, 16 KB a layer), kept while they don't change; a
    /// single zero when no layer has a curve.
    private var layerCurvesBuffer: MTLBuffer?
    private var layerCurves: [Float] = []
    /// A camera profile's tables (`CameraProfilePass`: the HueSatMap's floats, then the LookTable's; tens of KB),
    /// kept while they don't change; a single zero without a profile.
    private var profileBuffer: MTLBuffer?
    private var profileTables: [HSVTable?]?
    /// A colour stock's two tables (`DevelopParameters.slideExposures`, 78 KB, and its profile's response table, up to
    /// 4.4 MB): each kept while it doesn't change, the response table while the stock is the same; a single zero
    /// without a stock.
    private var slideExposureBuffer: MTLBuffer?
    private var slideExposures: [Float] = []
    private var slideResponseBuffer: MTLBuffer?
    private weak var slideStock: SlideStock?
    private var noSlide: MTLBuffer?

    public init(gpu: GPU) throws {
        pipeline = try gpu.pipeline("develop_image")
        device = gpu.device
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba32Float, width: 1, height: 1, mipmapped: false)
        d.usage = .shaderRead
        d.storageMode = .private
        guard let noMap = device.makeTexture(descriptor: d) else { throw RenderError.commandFailed("texture") }
        self.noMap = noMap
        let m = MTLTextureDescriptor()
        m.textureType = .type2DArray
        m.pixelFormat = .r16Float
        (m.width, m.height, m.arrayLength) = (1, 1, 1)
        m.usage = .shaderRead
        m.storageMode = .private
        guard let noMasks = device.makeTexture(descriptor: m) else { throw RenderError.commandFailed("texture") }
        self.noMasks = noMasks
        noLook = try LookTable.none(device: device)
    }

    private func lut(for curve: [Double]) -> MTLBuffer? {
        if let lutBuffer, curve == lutCurve { return lutBuffer }
        let floats = curve.map(Float.init)
        lutBuffer = floats.withUnsafeBytes {
            device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared)
        }
        lutCurve = curve
        return lutBuffer
    }

    private func curves(for layers: [Float]?) -> MTLBuffer? {
        let floats: [Float] = layers ?? [Float(0)]
        if let layerCurvesBuffer, floats == layerCurves { return layerCurvesBuffer }
        layerCurvesBuffer = floats.withUnsafeBytes {
            device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared)
        }
        layerCurves = floats
        return layerCurvesBuffer
    }

    private func profile(for pass: CameraProfilePass?) -> MTLBuffer? {
        let tables = ProfileUniforms.tables(pass)
        if let profileBuffer, tables == profileTables { return profileBuffer }
        let data = tables.compactMap { $0?.data }.joined()
        let floats = data.isEmpty ? [Float(0)] : [Float](data)
        profileBuffer = floats.withUnsafeBytes {
            device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared)
        }
        profileTables = tables
        return profileBuffer
    }

    private func floats(_ floats: [Float]) -> MTLBuffer? {
        let floats = floats.isEmpty ? [Float(0)] : floats
        return floats.withUnsafeBytes {
            device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared)
        }
    }

    private func slide(for p: DevelopParameters) -> (exposures: MTLBuffer, responses: MTLBuffer)? {
        guard let stock = p.slide else {
            if noSlide == nil { noSlide = floats([]) }
            return noSlide.map { ($0, $0) }
        }
        if slideExposureBuffer == nil || p.slideExposures != slideExposures {
            slideExposureBuffer = floats(p.slideExposures)
            slideExposures = p.slideExposures
        }
        if slideResponseBuffer == nil || slideStock !== stock {
            slideResponseBuffer = floats(stock.response)
            slideStock = stock
        }
        guard let e = slideExposureBuffer, let r = slideResponseBuffer else { return nil }
        return (e, r)
    }

    private func mono(for table: [Float]) -> MTLBuffer? {
        let floats = table.isEmpty ? [Float(0)] : table
        if let monoBuffer, floats == monoTable { return monoBuffer }
        monoBuffer = floats.withUnsafeBytes {
            device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared)
        }
        monoTable = floats
        return monoBuffer
    }

    /// Develops `source` into `destination` (the same size). `region`: the frame's local-contrast map, which Texture,
    /// Clarity and Highlights below zero read (`parameters.needsLocalMap`); without one each pixel is toned on its own.
    /// `haze`: the frame's haze map, which Dehaze reads (`parameters.needsHazeMap`); without one Dehaze does nothing.
    /// `frame`: where the image's first
    /// pixel sits in the whole frame and the frame's long edge, in the image's pixels, for what is laid over the
    /// frame (grain, the density map); by default the image is the whole frame. `density`: the frame's density map
    /// (`DensityMapKernel`), which a developer's adjacency reads (`parameters.needsDensityMap`); without one there is
    /// no adjacency. `masks`: the mask layers (`MaskKernel`), covering a frame `size` pixels big in which the image's
    /// first pixel sits at `origin`; nil is none. `look`: the edit's LUT (`EditRecipe.lut`) and its file's table,
    /// applied after everything else; nil is none.
    public func encode(
        into commands: MTLCommandBuffer, source: MTLTexture, destination: MTLTexture, parameters: DevelopParameters,
        region: RegionMap? = nil, haze: HazeTexture? = nil, frame: (origin: SIMD2<Float>, longEdge: Float)? = nil,
        density: DensityTexture? = nil, masks: (textures: MaskTextures, origin: SIMD2<Float>, size: SIMD2<Float>)? = nil,
        look: (lut: LookLut, table: LookTable)? = nil
    ) {
        guard let lut = lut(for: parameters.curve), let mono = mono(for: parameters.monoTable),
              let layerCurves = curves(for: masks?.textures.layerCurves),
              let profileTables = profile(for: parameters.profile),
              let slide = slide(for: parameters),
              let encoder = commands.makeComputeCommandEncoder()
        else { return }
        var uniforms = DevelopUniforms(parameters)
        let place = frame ?? (.zero, Float(max(destination.width, destination.height)))
        uniforms.frame = .init(place.origin.x, place.origin.y, place.longEdge, 0)
        let density = parameters.needsDensityMap ? density : nil
        if let density { uniforms.density = .init(density.scale.x, density.scale.y, 1, 0) }
        let map = parameters.needsLocalMap ? region : nil
        if let map {
            uniforms.region = .init(Float(parameters.regional), map.scale.x, map.scale.y, 1)
            uniforms.origin = .init(map.origin.x, map.origin.y, 0, 0)
        }
        // The haze map is on the region map's grid, placed the same way.
        let hazeMap = parameters.needsHazeMap ? haze : nil
        if let hazeMap {
            uniforms.haze = .init(1, 0, 0, 0)
            if map == nil {
                uniforms.region = .init(0, hazeMap.scale.x, hazeMap.scale.y, 0)
                uniforms.origin = .init(hazeMap.origin.x, hazeMap.origin.y, 0, 0)
            }
        }
        encoder.label = "develop"
        encoder.setComputePipelineState(pipeline)
        encoder.setTexture(source, index: 0)
        encoder.setTexture(destination, index: 1)
        encoder.setTexture(map?.texture ?? noMap, index: 2)
        encoder.setTexture(density?.texture ?? noMap, index: 3)
        encoder.setTexture(hazeMap?.texture ?? noMap, index: 4)
        encoder.setTexture(hazeMap?.air ?? noMap, index: 5)
        encoder.setBytes(&uniforms, length: MemoryLayout<DevelopUniforms>.stride, index: 0)
        encoder.setBuffer(lut, offset: 0, index: 1)
        encoder.setBuffer(mono, offset: 0, index: 2)
        var maskUniforms = masks.map { $0.textures.uniforms(origin: $0.origin, frame: $0.size) } ?? [Float](repeating: 0, count: 32)
        var layerUniforms = masks?.textures.layerUniforms ?? [SIMD4<Float>](repeating: .zero, count: MaskTextures.layerStride)
        encoder.setTexture(masks?.textures.texture ?? noMasks, index: 6)
        encoder.setBytes(&maskUniforms, length: maskUniforms.count * 4, index: 3)
        encoder.setBytes(&layerUniforms, length: layerUniforms.count * 16, index: 4)
        encoder.setBuffer(layerCurves, offset: 0, index: 6)
        var lookUniforms = look.map { LookUniforms($0.lut, $0.table.lut) } ?? LookUniforms()
        encoder.setTexture(look?.table.texture ?? noLook, index: 7)
        // Clarity's wide band (process version 14 on).
        encoder.setTexture(map?.wide ?? noMap, index: 8)
        encoder.setBytes(&lookUniforms, length: MemoryLayout<LookUniforms>.stride, index: 5)
        var profileUniforms = ProfileUniforms(parameters.profile)
        encoder.setBytes(&profileUniforms, length: MemoryLayout<ProfileUniforms>.stride, index: 7)
        encoder.setBuffer(profileTables, offset: 0, index: 8)
        encoder.setBuffer(slide.exposures, offset: 0, index: 9)
        encoder.setBuffer(slide.responses, offset: 0, index: 10)
        let w = pipeline.threadExecutionWidth
        let h = max(1, pipeline.maxTotalThreadsPerThreadgroup / w)
        encoder.dispatchThreads(
            MTLSize(width: destination.width, height: destination.height, depth: 1),
            threadsPerThreadgroup: MTLSize(width: w, height: h, depth: 1))
        encoder.endEncoding()
    }
}

/// Mirrors `DevelopUniforms` in Develop.metal: float4s only, so Swift and Metal agree on the layout.
struct DevelopUniforms {
    typealias F4 = SIMD4<Float>
    var wb: (F4, F4, F4)
    var toDisplay: (F4, F4, F4)
    var fromDisplay: (F4, F4, F4)
    var light: F4
    var toe: F4
    var shoulder: F4
    var levels: F4
    var look: F4
    var flags: F4
    var gradeSplit: F4
    var mixer: (F4, F4, F4, F4, F4, F4, F4, F4)
    var grade: (F4, F4, F4, F4)
    var region = F4(0, 0, 0, 0)  // regional, pixels per map texel (x, y), 1 with a map
    var origin = F4(0, 0, 0, 0)
    var film: F4
    var mono: F4
    var developer: F4
    var grain: F4
    var frame = F4(0, 0, 0, 0)
    var process: F4
    var processDark: F4
    var processLight: F4
    var density = F4(0, 0, 0, 0)  // pixels per map texel (x, y), 1 with a map
    var local = F4(0, 0, 0, 0)
    var haze = F4(0, 0, 0, 0)
    var negative = F4(0, 0, 0, 0)
    var stock = F4(0, 0, 0, 0)
    var stockShoulder = F4(0, 1, 0, 0)
    var primaries: (F4, F4, F4)
    var slide = F4(0, 0, 0, 0)
    var slideLogH = F4(0, 0, 0, 0)
    var slideTone = F4(0, 0, 0, 0)
    var clarityRange = F4(0, 0, 0, 0)
    var sites: (F4, F4, F4, F4, F4) = (.zero, .zero, .zero, .zero, .zero)
    var toSRGB: (F4, F4, F4)
    var fromSRGB: (F4, F4, F4)
    var channelRows: (F4, F4, F4, F4) = (.zero, .zero, .zero, .zero)
    var channelBack = F4(0, 0, 0, 0)
    var channelFlags = F4(0, 0, 0, 0)

    init(_ p: DevelopParameters) {
        func columns(_ m: Matrix3) -> (F4, F4, F4) {
            let c = m.transposed.rows
            return (F4(c.0), F4(c.1), F4(c.2))
        }
        func f4(_ v: SIMD3<Double>) -> F4 { F4(Float(v.x), Float(v.y), Float(v.z), 0) }
        wb = columns(p.whiteBalance)
        primaries = columns(p.primaries)
        func row(_ v: SIMD4<Double>) -> F4 { F4(Float(v.x), Float(v.y), Float(v.z), Float(v.w)) }
        toSRGB = columns(ChannelFinish.toSRGB)
        fromSRGB = columns(ChannelFinish.fromSRGB)
        if let s = p.sites { sites = (row(s.rows[0]), row(s.rows[1]), row(s.rows[2]), row(s.rows[3]), F4(1, 0, 0, 0)) }
        if let f = p.finish {
            channelRows = (row(f.rows[0]), row(f.rows[1]), row(f.rows[2]), row(f.rows[3]))
            channelBack = f.background.map { F4(Float($0.x), Float($0.y), Float($0.z), 1) } ?? .zero
            channelFlags = F4(1, f.swaps ? 1 : 0, 0, 0)
        }
        toDisplay = columns(p.toDisplay)
        fromDisplay = columns(p.fromDisplay)
        light = F4(Float(p.lightH), Float(p.lightS), Float(p.lightK), Float(p.gain))
        toe = F4(Float(p.black), Float(p.white), Float(p.toeK), Float(p.toePivot))
        shoulder = F4(Float(p.headroomStops), Float(p.shoulderWhite), Float(p.headroom), Float(p.encodedTop))
        levels = F4(Float(p.levelsBlack), Float(p.levelsWhite), Float(p.knee), p.isRAW ? 1 : 0)
        look = F4(Float(p.perChannel), Float(p.toWhite), Float(p.gamutMap), Float(p.saturation))
        flags = F4(Float(p.vibrance), p.mixerOn ? 1 : 0, p.gradeOn ? 1 : 0, p.mixerScene ? 1 : 0)
        gradeSplit = F4(Float(p.gradeMid), Float(p.gradeExponent), 0, 0)
        negative = F4(Float(p.negative.x), Float(p.negative.y), Float(p.negative.z), Float(p.negative.w))
        if let c = p.stockCurve {
            stock = F4(1, Float(c.toeAt), Float(c.toeWidth), Float(c.shoulder))
            stockShoulder = F4(Float(c.shoulderAt), Float(c.shoulderWidth), 0, 0)
        }
        let m = p.mixer.map(f4)
        mixer = (m[0], m[1], m[2], m[3], m[4], m[5], m[6], m[7])
        let g = p.grade.map(f4)
        grade = (g[0], g[1], g[2], g[3])
        film = F4(Float(p.filmAmount), Float(p.filmSpread), Float(p.halation), 0)
        if let s = p.slide, p.slideAmount > 0 {
            slide = F4(Float(p.slideAmount), Float(Spectral.grid), Float(s.side), 0)
            slideLogH = F4(Float(s.offsets.x), Float(s.offsets.y), Float(s.offsets.z), Float(s.scale))
            slideTone = F4(Float(p.levelsBlack), Float(p.levelsWhite), 1, 0)
        }
        mono = p.mono ? F4(1, Float(Spectral.grid), 0, 0) : F4(0, 0, 0, 0)
        developer = F4(
            Float(p.developerAdjacency), Float(p.developerReach), Float(p.developerGamma),
            Float(p.developerCompensation))
        grain = F4(Float(p.grainStops), Float(p.grainSize), Float(p.grainStain), p.grainLayers ? 1 : 0)
        // Before process version 14 [T, C, 1, D] as always; from it [T, Clarity's gain, 2, D] (`Presence::uniform`).
        local = p.local
        let range = p.clarityRange
        clarityRange = F4(Float(range.x), Float(range.y), 0, 0)
        if let t = p.process {
            process = F4(Float(t.kind), 0, Float(t.luminanceAbsorbance), 0)
            processDark = F4(Float(t.dark.x), Float(t.dark.y), Float(t.dark.z), Float(t.dark.w))
            processLight = F4(Float(t.light.x), Float(t.light.y), Float(t.light.z), Float(t.light.w))
        } else {
            (process, processDark, processLight) = (.zero, .zero, .zero)
        }
    }
}

/// Mirrors `ProfileUniforms` in Develop.metal: the camera profile's pass (`CameraProfilePass`).
struct ProfileUniforms {
    typealias F4 = SIMD4<Float>
    var toProPhoto: (F4, F4, F4) = (F4(1, 0, 0, 0), F4(0, 1, 0, 0), F4(0, 0, 1, 0))
    var fromProPhoto: (F4, F4, F4) = (F4(1, 0, 0, 0), F4(0, 1, 0, 0), F4(0, 0, 1, 0))
    var hueSat = F4(0, 0, 0, 0)
    var look = F4(0, 0, 0, 0)
    var flags = F4(1, 0, 0, 0)

    /// The pass's tables the kernel reads, in the buffer's order: the HueSatMap, then the LookTable. A table that
    /// isn't whole is left out, so the kernel never reads past the buffer.
    static func tables(_ pass: CameraProfilePass?) -> [HSVTable?] {
        [pass?.hueSat, pass?.look].map { $0.flatMap { $0.isValid ? $0 : nil } }
    }

    init(_ pass: CameraProfilePass?) {
        guard let pass else { return }
        let tables = Self.tables(pass)
        func columns(_ m: Matrix3) -> (F4, F4, F4) {
            let c = m.transposed.rows
            return (F4(c.0), F4(c.1), F4(c.2))
        }
        func dims(_ t: HSVTable?) -> F4 {
            t.map { F4(Float($0.dims[0]), Float($0.dims[1]), Float($0.dims[2]), 1) } ?? F4(0, 0, 0, 0)
        }
        toProPhoto = columns(pass.toProPhoto)
        fromProPhoto = columns(pass.fromProPhoto)
        hueSat = dims(tables[0])
        look = dims(tables[1])
        flags = F4(
            Float(pass.lookExposure), tables[0]?.srgb == true ? 1 : 0, tables[1]?.srgb == true ? 1 : 0,
            Float(tables[0]?.data.count ?? 0))
    }
}

private extension SIMD4 where Scalar == Float {
    init(_ v: SIMD3<Double>) { self.init(Float(v.x), Float(v.y), Float(v.z), 0) }
}
#endif
