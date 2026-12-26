// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The develop as tonality-editor generates it from its WGSL (`MetalKernels/Kernels/develop.metal`, the `develop`
// entry of kernels.json; its S-44), run on the phone's own textures beside the hand-written kernel (DevelopKernel,
// Shaders/Develop.metal) for docs/SHADER-COMPARISON.md step 3: the same source, the same parameters packed as the
// server packs them (`DevelopPack`), the tables and maps Render already makes, bound at the slots the table gives.
// Nothing the editor shows comes from it: the hand-written kernel renders until the owner decides (step 5).
//
// Written without a Mac to compile it: the owner runs it (the Debug screen under Settings, `dev/test`).

#if canImport(Metal)
import ColorScience
import Develop
import DevelopUniforms
import Foundation
import Metal
import MetalKernels

public final class GeneratedDevelop {
    public static let kernel = "develop"

    private let gpu: GPU
    private let kernels: Kernels
    private let sampler: MTLSamplerState
    private let packMaps: MTLComputePipelineState
    /// What binds where the develop reads no such table: a 1 × 1 texture, a 1 × 1 × 1 table, an empty mask (the
    /// server's `DevelopPass` binds the same).
    private let none2D: MTLTexture
    private let none3D: MTLTexture
    private let noMask: MTLTexture

    public init(gpu: GPU) throws {
        self.gpu = gpu
        // The kernels' binaries are kept where the camera's are (`Kernels.archiveRoot`: a Mac's caches; none on iOS yet).
        kernels = try Kernels(device: gpu.device)
        let s = MTLSamplerDescriptor()
        s.minFilter = .linear
        s.magFilter = .linear
        s.mipFilter = .notMipmapped
        s.sAddressMode = .clampToEdge
        s.tAddressMode = .clampToEdge
        s.normalizedCoordinates = true
        s.label = "mask_sampler"
        guard let sampler = gpu.device.makeSamplerState(descriptor: s) else { throw RenderError.commandFailed("sampler") }
        self.sampler = sampler
        packMaps = try gpu.pipeline("generated_develop_maps")
        none2D = try Self.texture2D(gpu.device, .r32Float, width: 1, height: 1, label: "no table", data: [Float(0)])
        none3D = try Self.texture3D(gpu.device, .r32Float, side: 1, label: "no table", data: [Float(0)])
        noMask = try Self.texture2D(gpu.device, .r16Float, width: 1, height: 1, label: "no mask", data: [UInt16(0)])
    }

    /// Compiles the kernel now (else at the first dispatch), so a timing does not include it. Throws a
    /// `KernelFailure` when this GPU cannot build it.
    public func prepare() throws { try kernels.prepare([Self.kernel]) }

    /// The kernel's build: seconds, and whether its binary came from the archive. Nil before `prepare` or a dispatch.
    public var compileTime: (seconds: Double, archived: Bool)? {
        kernels.compileTimes.first { $0.name == Self.kernel }.map { ($0.seconds, $0.archived) }
    }

    /// Throws the kernel's failure, if a dispatch found one.
    public func check() throws { try kernels.check() }

    /// Encodes the develop of `source` into `destination` (the source's size; any float format, the server's is
    /// rgba16float) with `parameters` and the `recipe` they came from, as `DevelopKernel.encode` takes them: the
    /// local-contrast map (`region`, with Clarity's wide band), the haze map, the density map, the mask layers'
    /// textures (one slice a layer) and `models`, the model masks the photo has. The uniforms are `DevelopPack`'s
    /// for the phone's working image (`camera` nil: white-balanced Rec. 2020 with the baseline applied), on Display P3
    /// as the editor shows.
    public func encode(
        into commands: MTLCommandBuffer, source: MTLTexture, destination: MTLTexture, parameters: DevelopParameters,
        recipe: EditRecipe, region: RegionMap? = nil, haze: HazeTexture? = nil, density: DensityTexture? = nil,
        masks: MaskTextures? = nil, models: Set<String> = []
    ) {
        let device = gpu.device
        let (params, maskParams) = DevelopPack.fill(parameters, recipe: recipe, display: parameters.display, models: models)
        guard let tone = try? Self.texture1D(device, .r32Float, width: parameters.curve.count, label: "tone_lut",
                                              data: parameters.curve.map { Float($0) })
        else { return }
        let mono: MTLTexture
        if parameters.mono, let t = try? Self.texture3D(device, .r32Float, side: Spectral.grid, label: "mono_lut", data: parameters.monoTable) {
            mono = t
        } else {
            mono = none3D
        }
        var slideExposures = none3D, slideResponses = none3D
        if let s = parameters.slide,
           let e = try? Self.texture3D(device, .rgba32Float, side: Spectral.grid, label: "slide_exposures", data: parameters.slideExposures),
           let r = try? Self.texture3D(device, .rgba32Float, side: s.side, label: "slide_responses", data: s.response) {
            (slideExposures, slideResponses) = (e, r)
        }
        // The maps: the phone's three textures and the airlight into the four layers the kernel reads.
        let mapSize = region.map { ($0.texture.width, $0.texture.height) } ?? haze.map { ($0.texture.width, $0.texture.height) } ?? (1, 1)
        let d = MTLTextureDescriptor()
        d.textureType = .type2DArray
        d.pixelFormat = .rgba32Float
        (d.width, d.height, d.arrayLength) = (mapSize.0, mapSize.1, 4)
        d.usage = [.shaderRead, .shaderWrite]
        d.storageMode = .private
        guard let maps = device.makeTexture(descriptor: d), let pack = commands.makeComputeCommandEncoder() else { return }
        maps.label = "maps"
        pack.label = "generated develop: maps"
        pack.setComputePipelineState(packMaps)
        pack.setTexture(parameters.needsLocalMap ? region?.texture ?? none2D : none2D, index: 0)
        pack.setTexture(parameters.needsHazeMap ? haze?.texture ?? none2D : none2D, index: 1)
        pack.setTexture(parameters.needsHazeMap ? haze?.air ?? none2D : none2D, index: 2)
        pack.setTexture(parameters.needsLocalMap ? region?.wide ?? none2D : none2D, index: 3)
        pack.setTexture(maps, index: 4)
        let w = packMaps.threadExecutionWidth, h = max(1, packMaps.maxTotalThreadsPerThreadgroup / w)
        pack.dispatchThreads(MTLSize(width: mapSize.0, height: mapSize.1, depth: 1), threadsPerThreadgroup: MTLSize(width: w, height: h, depth: 1))
        pack.endEncoding()
        // The masks: one 2D view a slice of the phone's array; the layers' curves as the server's rows (the identity
        // for a layer without one).
        var maskTextures: [MTLTexture] = []
        for i in 0..<MaskLayer.maxLayers {
            if let masks, i < masks.texture.arrayLength,
               let view = masks.texture.makeTextureView(pixelFormat: masks.texture.pixelFormat, textureType: .type2D, levels: 0..<1, slices: i..<(i + 1)) {
                maskTextures.append(view)
            } else {
                maskTextures.append(noMask)
            }
        }
        var rows: [Float] = []
        rows.reserveCapacity(MaskLayer.maxLayers * Tone.lutSize)
        for i in 0..<MaskLayer.maxLayers {
            if let masks, i < masks.parameters.layers.count, let curve = masks.parameters.layers[i]?.curve, curve.count == Tone.lutSize {
                rows += curve.map { Float($0) }
            } else {
                rows += (0..<Tone.lutSize).map { Float($0) / Float(Tone.lutSize - 1) }
            }
        }
        guard let curves = try? Self.texture2D(device, .r32Float, width: Tone.lutSize, height: MaskLayer.maxLayers, label: "layer_curves_tex", data: rows),
              let encoder = commands.makeComputeCommandEncoder()
        else { return }
        encoder.label = "generated develop"
        let densityTexture = parameters.needsDensityMap ? density?.texture ?? none2D : none2D
        kernels.dispatch(
            Self.kernel, encoder,
            uniforms: [Uniform("DevelopParams", bytes: params.bytes), Uniform("MaskParams", bytes: maskParams.bytes)],
            textures: [source, tone, mono, maps, densityTexture, slideExposures, slideResponses] + maskTextures + [curves, destination],
            samplers: [sampler], grid: (destination.width, destination.height))
        encoder.endEncoding()
    }

    // MARK: Textures from arrays

    private static func storage(_ device: MTLDevice) -> MTLStorageMode {
        #if os(macOS)
        device.hasUnifiedMemory ? .shared : .managed
        #else
        .shared
        #endif
    }

    static func texture1D<T>(_ device: MTLDevice, _ format: MTLPixelFormat, width: Int, label: String, data: [T]) throws -> MTLTexture {
        let d = MTLTextureDescriptor()
        d.textureType = .type1D
        d.pixelFormat = format
        d.width = width
        d.usage = .shaderRead
        d.storageMode = storage(device)
        guard let t = device.makeTexture(descriptor: d) else { throw RenderError.commandFailed("texture \(label)") }
        t.label = label
        data.withUnsafeBytes { t.replace(region: MTLRegionMake1D(0, width), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: $0.count) }
        return t
    }

    static func texture2D<T>(_ device: MTLDevice, _ format: MTLPixelFormat, width: Int, height: Int, label: String, data: [T]) throws -> MTLTexture {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: false)
        d.usage = .shaderRead
        d.storageMode = storage(device)
        guard let t = device.makeTexture(descriptor: d) else { throw RenderError.commandFailed("texture \(label)") }
        t.label = label
        data.withUnsafeBytes {
            t.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: $0.count / height)
        }
        return t
    }

    /// A `side`³ table of `data` (one or four values an entry, red fastest, as the tables are laid out).
    static func texture3D<T>(_ device: MTLDevice, _ format: MTLPixelFormat, side: Int, label: String, data: [T]) throws -> MTLTexture {
        let d = MTLTextureDescriptor()
        d.textureType = .type3D
        d.pixelFormat = format
        (d.width, d.height, d.depth) = (side, side, side)
        d.usage = .shaderRead
        d.storageMode = storage(device)
        guard let t = device.makeTexture(descriptor: d) else { throw RenderError.commandFailed("texture \(label)") }
        t.label = label
        let perEntry = max(1, data.count / (side * side * side)) * MemoryLayout<T>.stride
        data.withUnsafeBytes {
            t.replace(
                region: MTLRegion(origin: MTLOrigin(x: 0, y: 0, z: 0), size: MTLSize(width: side, height: side, depth: side)),
                mipmapLevel: 0, slice: 0, withBytes: $0.baseAddress!, bytesPerRow: side * perEntry, bytesPerImage: side * side * perEntry)
        }
        return t
    }

    // MARK: Reading the two pictures

    /// How far two developed pictures (rgba32Float, readable by the CPU) are apart in ΔE2000 over every `stride`-th
    /// pixel (both in the display's linear space, Display P3, negatives clipped): mean, 99th percentile, the largest,
    /// and how many pixels.
    public static func difference(_ a: MTLTexture, _ b: MTLTexture, stride: Int) -> (mean: Double, p99: Double, max: Double, samples: Int) {
        let (w, h) = (a.width, a.height)
        guard w == b.width, h == b.height, w > 0, h > 0 else { return (0, 0, 0, 0) }
        var pa = [Float](repeating: 0, count: w * h * 4), pb = pa
        a.getBytes(&pa, bytesPerRow: w * 16, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        b.getBytes(&pb, bytesPerRow: w * 16, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        let toXYZ = RGBColorSpace.displayP3.toXYZ
        var all: [Double] = []
        all.reserveCapacity(w * h / max(1, stride) + 1)
        for i in Swift.stride(from: 0, to: w * h, by: max(1, stride)) {
            let ca = RGB(max(Double(pa[4 * i]), 0), max(Double(pa[4 * i + 1]), 0), max(Double(pa[4 * i + 2]), 0))
            let cb = RGB(max(Double(pb[4 * i]), 0), max(Double(pb[4 * i + 1]), 0), max(Double(pb[4 * i + 2]), 0))
            let d = DeltaE.ciede2000(Lab(xyz: toXYZ * ca), Lab(xyz: toXYZ * cb))
            if d.isFinite { all.append(d) }
        }
        guard !all.isEmpty else { return (0, 0, 0, 0) }
        all.sort()
        let mean = all.reduce(0, +) / Double(all.count)
        let p99 = all[Swift.min(all.count - 1, Int((Double(all.count) * 0.99).rounded(.up)) - 1)]
        return (mean, p99, all[all.count - 1], all.count)
    }
}

/// What `PhotoRenderer.compareGeneratedDevelop` measures (docs/SHADER-COMPARISON.md step 3), written as JSON to share.
public struct GeneratedDevelopComparison: Codable, Sendable {
    public var date: String
    public var device: String
    public var width: Int
    public var height: Int
    public var isRAW: Bool
    /// The recipe both kernels ran, as the phone saves it.
    public var recipe: String
    public var runs: Int
    /// ΔE2000 between the two pictures over `samples` pixels: mean, 99th percentile, the largest.
    public var samples: Int
    public var deltaEMean: Double
    public var deltaEP99: Double
    public var deltaEMax: Double
    /// GPU milliseconds a develop, from the command buffers: median and 95th percentile over `runs`.
    public var handWrittenMedianMS: Double
    public var handWrittenP95MS: Double
    public var generatedMedianMS: Double
    public var generatedP95MS: Double
    /// The generated kernel's build on this device: seconds, and whether its binary came from the archive.
    public var compileSeconds: Double
    public var compiledFromArchive: Bool
    /// What the comparison leaves out, so the numbers are read right.
    public var notes: [String]

    public var summary: String {
        String(
            format: "ΔE2000 mean %.4f, p99 %.4f, max %.3f over %d pixels · GPU ms hand-written %.2f (p95 %.2f), generated %.2f (p95 %.2f) · build %.2f s%@",
            deltaEMean, deltaEP99, deltaEMax, samples, handWrittenMedianMS, handWrittenP95MS, generatedMedianMS, generatedP95MS,
            compileSeconds, compiledFromArchive ? " (archived)" : "")
    }
}
#endif
