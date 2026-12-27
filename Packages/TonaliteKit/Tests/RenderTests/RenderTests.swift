// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Mac-only: the Metal kernels against their references. With TONALITE_EVIDENCE_DIR set (dev/mac-evidence), each
// case's raw output is written there, for the signed evidence that other machines check (docs/CI.md).

#if canImport(Metal)
import ColorScience
import Develop
import Evidence
import CoreGraphics
import Foundation
import Masks
import Metal
import Render
import simd
import Testing

@Suite("Metal kernels")
struct RenderTests {
    /// Where to write evidence, if this run is producing it.
    static let evidenceDirectory: URL? = ProcessInfo.processInfo.environment["TONALITE_EVIDENCE_DIR"]
        .map { URL(fileURLWithPath: $0, isDirectory: true) }

    /// Runs one evidence case's kernel, checks it here, and records the output for the checker.
    func run(_ evidenceCase: EvidenceCase, _ kernel: ([Float]) throws -> [Float]) throws {
        let output = try kernel(evidenceCase.inputs())
        let result = EvidenceCheck.compare(evidenceCase, output: output)
        #expect(result.passed, "\(result)")
        if let dir = Self.evidenceDirectory {
            try EvidenceFile.write(output, to: EvidenceFile.url(for: evidenceCase, in: dir))
        }
    }

    @Test("The colour matrix kernel matches Matrix3 (Rec. 2020 to Display P3)")
    func colorMatrix() throws {
        let gpu = try GPU()
        if let dir = Self.evidenceDirectory {
            try gpu.name.write(to: dir.appendingPathComponent("gpu.txt"), atomically: true, encoding: .utf8)
        }
        let kernel = try ColorMatrixKernel(gpu: gpu)
        let matrix = RGBColorSpace.rec2020.conversion(to: .displayP3)
        try run(EvidenceCatalog.rec2020ToDisplayP3) { try kernel.apply(matrix, to: $0) }
    }

    @Test("The display kernel applies exposure and keeps values above 1")
    func present() throws {
        let gpu = try GPU()
        let kernel = try PresentKernel(gpu: gpu)
        try run(EvidenceCatalog.present) { rgb in
            try Self.throughTextures(gpu, rgb) { commands, source, destination in
                kernel.encode(
                    into: commands, source: source, space: .developed, destination: destination,
                    placement: CGRect(x: 0, y: 0, width: source.width, height: 1),
                    stops: Float(EvidenceCatalog.presentStops))
            }
        }
    }

    @Test("The display kernel takes an undeveloped Rec. 2020 picture (the camera's rendering) to the screen's space")
    func presentUndeveloped() throws {
        let gpu = try GPU()
        let kernel = try PresentKernel(gpu: gpu)
        try run(EvidenceCatalog.presentRec2020) { rgb in
            try Self.throughTextures(gpu, rgb) { commands, source, destination in
                kernel.encode(
                    into: commands, source: source, space: .rec2020(display: .displayP3), destination: destination,
                    placement: CGRect(x: 0, y: 0, width: source.width, height: 1),
                    stops: Float(EvidenceCatalog.presentStops))
            }
        }
    }

    @Test("The develop kernel matches Develop.apply, every control moved", arguments: [
        (EvidenceCatalog.develop, EvidenceCatalog.developRAW),
        (EvidenceCatalog.developHDR, EvidenceCatalog.developRAWHDR),
        (EvidenceCatalog.developFile, EvidenceCatalog.developDeveloped),
        (EvidenceCatalog.developMixerAfter, EvidenceCatalog.developMixerAfterRAW),
        (EvidenceCatalog.developFilm, EvidenceCatalog.developFilmRAW),
        (EvidenceCatalog.developProfile, EvidenceCatalog.developProfileRAW),
        (EvidenceCatalog.developProfileValues, EvidenceCatalog.developProfileValuesRAW),
        (EvidenceCatalog.developProfileNegative, EvidenceCatalog.developProfileNegativeRAW),
        (EvidenceCatalog.developSlide, EvidenceCatalog.slideRAW),
        (EvidenceCatalog.developSlideTungsten, EvidenceCatalog.slideTungstenRAW),
        (EvidenceCatalog.developSlideWhiteBalance, EvidenceCatalog.slideWhiteBalanceRAW),
        (EvidenceCatalog.developChannelSites, EvidenceCatalog.channelSitesRAW),
        (EvidenceCatalog.developChannelPicture, EvidenceCatalog.channelPictureRAW),
    ])
    func develop(evidenceCase: EvidenceCase, parameters: DevelopParameters) throws {
        let gpu = try GPU()
        let kernel = try DevelopKernel(gpu: gpu)
        try run(evidenceCase) { rgb in
            try Self.throughTextures(gpu, rgb) { commands, source, destination in
                kernel.encode(into: commands, source: source, destination: destination, parameters: parameters)
            }
        }
    }

    @Test("Black and white, its developer, grain on the frame (colour film's per dye layer) and a print: the kernel matches Develop.apply", arguments: [
        (EvidenceCatalog.developMono, EvidenceCatalog.developMonoRAW),
        (EvidenceCatalog.developMonoDeveloped, EvidenceCatalog.developMonoFile),
        (EvidenceCatalog.developStock, EvidenceCatalog.developStockRAW),
        (EvidenceCatalog.developFilmGrain, EvidenceCatalog.developFilmGrainRAW),
    ])
    func developMono(evidenceCase: EvidenceCase, parameters: DevelopParameters) throws {
        let gpu = try GPU()
        let kernel = try DevelopKernel(gpu: gpu)
        let origin = SIMD2<Float>(Float(EvidenceCatalog.monoOrigin.x), Float(EvidenceCatalog.monoOrigin.y))
        try run(evidenceCase) { rgb in
            try Self.throughTextures(gpu, rgb, width: evidenceCase.width) { commands, source, destination in
                kernel.encode(
                    into: commands, source: source, destination: destination, parameters: parameters,
                    frame: (origin, Float(EvidenceCatalog.monoFrame)))
            }
        }
    }

    @Test("A stock under mask layers: a layer's Blacks and Whites give the toe its own steepness, as Develop.apply")
    func developStockMask() throws {
        let gpu = try GPU()
        let develop = try DevelopKernel(gpu: gpu)
        let maskKernel = try MaskKernel(gpu: gpu)
        let evidenceCase = EvidenceCatalog.developStockMask
        let parameters = EvidenceCatalog.stockMaskRAW
        let origin = SIMD2<Float>(Float(EvidenceCatalog.monoOrigin.x), Float(EvidenceCatalog.monoOrigin.y))
        try run(evidenceCase) { input in
            let scene = EvidenceCatalog.stockMaskScene(input)
            return try Self.throughTextures(gpu, scene, width: evidenceCase.width) { commands, source, destination in
                let frame = SIMD2(source.width, source.height)
                guard let texture = maskKernel.encode(
                    into: commands, layers: EvidenceCatalog.stockMaskRecipe.masks, frame: frame, source: source,
                    whiteBalance: parameters.whiteBalance)
                else { Issue.record("no masks"); return }
                develop.encode(
                    into: commands, source: source, destination: destination, parameters: parameters,
                    frame: (origin, Float(EvidenceCatalog.monoFrame)),
                    masks: (MaskTextures(texture: texture, parameters: EvidenceCatalog.stockMaskLayers), .zero, SIMD2<Float>(frame)))
            }
        }
    }

    @Test("A developer's adjacency and colour film's halation: the density map and the develop kernel match DensityMap and Develop.apply", arguments: [
        (EvidenceCatalog.developAdjacency, EvidenceCatalog.developAdjacencyRAW),
        (EvidenceCatalog.developAdjacencyWide, EvidenceCatalog.developAdjacencyRAW),
        (EvidenceCatalog.developHalation, EvidenceCatalog.developHalationRAW),
        (EvidenceCatalog.developHalationWide, EvidenceCatalog.developHalationRAW),
    ])
    func developAdjacency(evidenceCase: EvidenceCase, parameters: DevelopParameters) throws {
        let gpu = try GPU()
        let kernel = try DevelopKernel(gpu: gpu)
        let map = try DensityMapKernel(gpu: gpu)
        try run(evidenceCase) { rgb in
            try Self.throughTextures(gpu, rgb, width: evidenceCase.width) { commands, source, destination in
                let density = map.encode(into: commands, source: source, parameters: parameters)
                #expect(density != nil)
                kernel.encode(
                    into: commands, source: source, destination: destination, parameters: parameters, density: density)
            }
        }
    }

    @Test("Highlights by region: the map and the develop kernel match LocalMap and Develop.apply", arguments: [
        EvidenceCatalog.developRegion, EvidenceCatalog.developRegionWide,
    ])
    func developRegion(evidenceCase: EvidenceCase) throws {
        let gpu = try GPU()
        let kernel = try DevelopKernel(gpu: gpu)
        let map = try LocalMapKernel(gpu: gpu)
        let parameters = EvidenceCatalog.regionRAW
        try run(evidenceCase) { rgb in
            try Self.throughTextures(gpu, rgb, width: evidenceCase.width) { commands, source, destination in
                let region = map.encode(into: commands, source: source)
                #expect(region != nil)
                kernel.encode(
                    into: commands, source: source, destination: destination, parameters: parameters, region: region)
            }
        }
    }

    @Test("Texture and Clarity: the map's bands and the develop kernel match LocalMap and Develop.apply", arguments: [
        (EvidenceCatalog.developPresence, EvidenceCatalog.presenceRAW),
        (EvidenceCatalog.developPresenceWide, EvidenceCatalog.presenceRAW),
        (EvidenceCatalog.developPresenceCalibrated, EvidenceCatalog.presenceCalibratedRAW),
        (EvidenceCatalog.developPresenceCalibratedWide, EvidenceCatalog.presenceCalibratedRAW),
        (EvidenceCatalog.developPresenceLowered, EvidenceCatalog.presenceLoweredRAW),
    ])
    func developPresence(evidenceCase: EvidenceCase, parameters: DevelopParameters) throws {
        let gpu = try GPU()
        let kernel = try DevelopKernel(gpu: gpu)
        let map = try LocalMapKernel(gpu: gpu)
        try run(evidenceCase) { rgb in
            try Self.throughTextures(gpu, rgb, width: evidenceCase.width) { commands, source, destination in
                let region = map.encode(into: commands, source: source)
                #expect(region != nil)
                kernel.encode(
                    into: commands, source: source, destination: destination, parameters: parameters, region: region)
            }
        }
    }

    @Test("A camera profile with Texture and Clarity: the develop kernel reads the maps against the decoded pixel, as Develop.apply")
    func developProfilePresence() throws {
        let gpu = try GPU()
        let kernel = try DevelopKernel(gpu: gpu)
        let map = try LocalMapKernel(gpu: gpu)
        let evidenceCase = EvidenceCatalog.developProfilePresence
        let parameters = EvidenceCatalog.profilePresenceRAW
        #expect(parameters.profile != nil)
        try run(evidenceCase) { rgb in
            try Self.throughTextures(gpu, rgb, width: evidenceCase.width) { commands, source, destination in
                let region = map.encode(into: commands, source: source)
                #expect(region != nil)
                kernel.encode(
                    into: commands, source: source, destination: destination, parameters: parameters, region: region)
            }
        }
    }

    @Test("Dehaze: the haze map, the airlight and the develop kernel match HazeMap and Develop.apply", arguments: [
        EvidenceCatalog.developHaze, EvidenceCatalog.developHazeWide,
    ])
    func developHaze(evidenceCase: EvidenceCase) throws {
        let gpu = try GPU()
        let kernel = try DevelopKernel(gpu: gpu)
        let map = try LocalMapKernel(gpu: gpu)
        let hazeMap = try HazeMapKernel(gpu: gpu)
        let parameters = EvidenceCatalog.hazeRAW
        try run(evidenceCase) { rgb in
            try Self.throughTextures(gpu, rgb, width: evidenceCase.width) { commands, source, destination in
                let region = map.encode(into: commands, source: source)
                let haze = region.flatMap { hazeMap.encode(into: commands, region: $0, whiteBalance: parameters.whiteBalance) }
                #expect(haze != nil)
                kernel.encode(
                    into: commands, source: source, destination: destination, parameters: parameters, region: region,
                    haze: haze)
            }
        }
    }

    @Test("The sky's edge: the kernel matches SkyMatte.refine", arguments: [
        EvidenceCatalog.skyEdge, EvidenceCatalog.skyEdgeWide,
    ])
    func skyEdge(evidenceCase: EvidenceCase) throws {
        let gpu = try GPU()
        let kernel = try SkyMatteKernel(gpu: gpu)
        let width = try #require(evidenceCase.width), height = evidenceCase.count / width
        let m = EvidenceCatalog.skyMatte(width: width, height: height, seed: evidenceCase.seed)
        let coarse = try Self.matteTexture(gpu, m.values, width: m.width, height: m.height)
        try run(evidenceCase) { rgb in
            let alpha = try Self.throughTextures(gpu, rgb, width: width) { commands, source, destination in
                #expect(kernel.encode(into: commands, source: source, coarse: coarse, destination: destination))
            }
            // The kernel writes the matte to every channel; the image is darkened by it here, as the reference does.
            return rgb.indices.map { rgb[$0] * Float(EvidenceCatalog.darkening(Double(alpha[$0 - $0 % 3]))) }
        }
    }

    @Test("The sky's edge on a larger frame, its grid averaging two pixels each way, matches the reference")
    func skyEdgeLarge() throws {
        let gpu = try GPU()
        let kernel = try SkyMatteKernel(gpu: gpu)
        let (width, height) = (2100, 96)
        var random = SplitMix64(seed: 0x5C1E_0003)
        // Blocks of colour with noise on them, so the windows meet edges as well as texture.
        let rgb = (0..<(width * height)).flatMap { i -> [Float] in
            let block = ((i % width) / 70 + (i / width) / 50) % 3
            let base: [Double] = [[0.25, 0.4, 0.6], [0.03, 0.05, 0.02], [0.4, 0.38, 0.3]][block]
            return base.map { Float($0 * (0.9 + 0.2 * random.unit())) }
        }
        let m = EvidenceCatalog.skyMatte(width: width, height: height, seed: 0x5C1E_0003)
        let coarse = try Self.matteTexture(gpu, m.values, width: m.width, height: m.height)
        let alpha = try Self.throughTextures(gpu, rgb, width: width) { commands, source, destination in
            #expect(kernel.encode(into: commands, source: source, coarse: coarse, destination: destination))
        }
        let expected = SkyMatte.refine(
            rgb: rgb, width: width, height: height, matte: m.values, matteWidth: m.width, matteHeight: m.height)
        let worst = (0..<(width * height)).map { abs(Double(alpha[3 * $0]) - expected[$0]) }.max() ?? .infinity
        #expect(worst < 1e-3, "largest difference \(worst)")
    }

    /// A matte's values in a one-channel float texture the kernels read.
    static func matteTexture(_ gpu: GPU, _ values: [Float], width: Int, height: Int) throws -> MTLTexture {
        let d = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .r32Float, width: width, height: height, mipmapped: false)
        d.usage = [.shaderRead]
        d.storageMode = gpu.device.hasUnifiedMemory ? .shared : .managed
        guard let t = gpu.device.makeTexture(descriptor: d) else { throw RenderError.commandFailed("texture") }
        t.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: values, bytesPerRow: width * 4)
        return t
    }

    @Test("Sharpening and noise: the detail kernel matches DetailFilter, noise measured the same way", arguments: [
        EvidenceCatalog.detailDenoise, EvidenceCatalog.detailSharpen, EvidenceCatalog.detailBoth,
    ])
    func detail(evidenceCase: EvidenceCase) throws {
        let gpu = try GPU()
        let kernel = try DetailKernel(gpu: gpu)
        let width = evidenceCase.width!
        let settings: Detail = switch evidenceCase.name {
        case "detail.denoise-128x128": Detail(denoiseLuminance: 60, denoiseChroma: 40)
        case "detail.sharpen-128x128": Detail(sharpenAmount: 70, sharpenRadius: 1.2)
        default: Detail(sharpenAmount: 50, sharpenRadius: 0.8, denoiseLuminance: 40, denoiseChroma: 60)
        }
        try run(evidenceCase) { input in
            let scene = EvidenceCatalog.detailScene(input, width: width)
            return try Self.throughTextures(gpu, scene, width: width) { commands, source, destination in
                let noise = settings.denoises ? kernel.noise(of: source, queue: gpu.queue) : nil
                #expect(!settings.denoises || noise != nil)
                #expect(kernel.encode(into: commands, source: source, destination: destination, detail: settings, noise: noise))
            }
        }
    }

    @Test("Lens correction: the remap and the defringe match their references", arguments: [
        EvidenceCatalog.lensRemap, EvidenceCatalog.lensDefringe,
    ])
    func lens(evidenceCase: EvidenceCase) throws {
        let gpu = try GPU()
        let kernel = try LensKernel(gpu: gpu)
        let width = evidenceCase.width!, height = evidenceCase.count / width
        try run(evidenceCase) { input in
            if evidenceCase.name == EvidenceCatalog.lensRemap.name {
                return try Self.throughTextures(gpu, input, width: width) { commands, source, destination in
                    kernel.encodeRemap(into: commands, source: source, destination: destination, params: EvidenceCatalog.lensParams(width: width, height: height))
                }
            }
            let scene = EvidenceCatalog.defringeScene(input, width: width)
            return try Self.throughTextures(gpu, scene, width: width) { commands, source, destination in
                kernel.encodeDefringe(into: commands, source: source, destination: destination, defringe: EvidenceCatalog.lensDefringeSettings, longEdge: 4000)
            }
        }
    }

    @Test("Retouch: heal, clone and red eye over their boxes match RetouchFilter")
    func retouch() throws {
        let gpu = try GPU()
        let kernel = try RetouchKernel(gpu: gpu)
        let evidenceCase = EvidenceCatalog.retouch
        let width = evidenceCase.width!
        try run(evidenceCase) { input in
            let scene = EvidenceCatalog.retouchScene(input, width: width)
            return try Self.throughTextures(gpu, scene, width: width) { commands, source, destination in
                #expect(kernel.encode(into: commands, source: source, destination: destination, spots: EvidenceCatalog.retouchSpots))
            }
        }
    }

    @Test("Mask layers: the masks, their edges and the develop kernel's layers match MaskRaster and Develop.apply",
          arguments: [EvidenceCatalog.masks, EvidenceCatalog.masksEdge])
    func masks(_ evidenceCase: EvidenceCase) throws {
        let gpu = try GPU()
        let develop = try DevelopKernel(gpu: gpu)
        let maskKernel = try MaskKernel(gpu: gpu)
        let recipe = evidenceCase.name == EvidenceCatalog.masksEdge.name
            ? EvidenceCatalog.masksEdgeRecipe : EvidenceCatalog.masksRecipe
        let width = evidenceCase.width!
        try run(evidenceCase) { input in
            let scene = EvidenceCatalog.masksScene(input, width: width)
            return try Self.throughTextures(gpu, scene, width: width) { commands, source, destination in
                let frame = SIMD2(source.width, source.height)
                guard let texture = maskKernel.encode(
                    into: commands, layers: recipe.masks, frame: frame, source: source,
                    whiteBalance: EvidenceCatalog.masksRAW.whiteBalance)
                else { Issue.record("no masks"); return }
                develop.encode(
                    into: commands, source: source, destination: destination, parameters: EvidenceCatalog.masksRAW,
                    masks: (MaskTextures(texture: texture, parameters: EvidenceCatalog.masksLayers), .zero, SIMD2<Float>(frame)))
            }
        }
    }

    @Test("Masks: a layer's curve, colour mixer and Detail match the reference", arguments: [
        EvidenceCatalog.masksTone, EvidenceCatalog.masksToneFile,
    ])
    func masksTone(evidenceCase: EvidenceCase) throws {
        let gpu = try GPU()
        let develop = try DevelopKernel(gpu: gpu)
        let detail = try DetailKernel(gpu: gpu)
        let maskKernel = try MaskKernel(gpu: gpu)
        let width = evidenceCase.width!
        let raw = evidenceCase.name == EvidenceCatalog.masksTone.name
        let recipe = raw ? EvidenceCatalog.masksToneRecipe : EvidenceCatalog.masksToneFileRecipe
        let parameters = raw ? EvidenceCatalog.masksToneRAW : EvidenceCatalog.masksToneFileParameters
        let layers = raw ? EvidenceCatalog.masksToneLayers : EvidenceCatalog.masksToneFileLayers
        try run(evidenceCase) { input in
            let scene = EvidenceCatalog.masksToneScene(input, width: width)
            // The detail pass into a texture of its own, which the develop then reads.
            let d = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .rgba32Float, width: width, height: scene.count / 3 / width, mipmapped: false)
            d.usage = [.shaderRead, .shaderWrite]
            d.storageMode = .private
            let detailed = try #require(gpu.device.makeTexture(descriptor: d))
            return try Self.throughTextures(gpu, scene, width: width) { commands, source, destination in
                let frame = SIMD2(source.width, source.height)
                guard let texture = maskKernel.encode(
                    into: commands, layers: recipe.masks, frame: frame, source: source, whiteBalance: parameters.whiteBalance)
                else { Issue.record("no masks"); return }
                let noise = detail.noise(of: source, queue: gpu.queue)
                #expect(noise != nil)
                #expect(detail.encode(
                    into: commands, source: source, destination: detailed, detail: recipe.detail ?? Detail(), noise: noise,
                    masks: DetailMasks(
                        texture: texture, layers: DetailStrength.layers(recipe.masks), origin: .zero, frame: SIMD2<Float>(frame))))
                develop.encode(
                    into: commands, source: detailed, destination: destination, parameters: parameters,
                    masks: (MaskTextures(texture: texture, parameters: layers), .zero, SIMD2<Float>(frame)))
            }
        }
    }

    @Test("Masks: a colour range kept to skin matches the reference")
    func masksSkin() throws {
        let gpu = try GPU()
        let develop = try DevelopKernel(gpu: gpu)
        let maskKernel = try MaskKernel(gpu: gpu)
        let evidenceCase = EvidenceCatalog.masksSkin
        let width = evidenceCase.width!
        let model = try #require(EvidenceCatalog.masksModelMask.texture(on: gpu.device, label: "skin"))
        try run(evidenceCase) { input in
            let scene = EvidenceCatalog.masksScene(input, width: width)
            return try Self.throughTextures(gpu, scene, width: width) { commands, source, destination in
                let frame = SIMD2(source.width, source.height)
                guard let texture = maskKernel.encode(
                    into: commands, layers: EvidenceCatalog.masksSkinRecipe.masks, frame: frame, source: source,
                    whiteBalance: EvidenceCatalog.masksSkinRAW.whiteBalance, models: ["skin": model])
                else { Issue.record("no masks"); return }
                develop.encode(
                    into: commands, source: source, destination: destination, parameters: EvidenceCatalog.masksSkinRAW,
                    masks: (MaskTextures(texture: texture, parameters: EvidenceCatalog.masksSkinLayers), .zero, SIMD2<Float>(frame)))
            }
        }
    }

    @Test("Masks: a depth layer's band of distance matches the reference")
    func masksDepth() throws {
        let gpu = try GPU()
        let develop = try DevelopKernel(gpu: gpu)
        let maskKernel = try MaskKernel(gpu: gpu)
        let evidenceCase = EvidenceCatalog.masksDepth
        let width = evidenceCase.width!
        let model = try #require(EvidenceCatalog.masksDepthMask.texture(on: gpu.device, label: "depth"))
        try run(evidenceCase) { input in
            let scene = EvidenceCatalog.masksScene(input, width: width)
            return try Self.throughTextures(gpu, scene, width: width) { commands, source, destination in
                let frame = SIMD2(source.width, source.height)
                guard let texture = maskKernel.encode(
                    into: commands, layers: EvidenceCatalog.masksDepthRecipe.masks, frame: frame, source: source,
                    whiteBalance: EvidenceCatalog.masksDepthRAW.whiteBalance, models: ["depth": model])
                else { Issue.record("no masks"); return }
                develop.encode(
                    into: commands, source: source, destination: destination, parameters: EvidenceCatalog.masksDepthRAW,
                    masks: (MaskTextures(texture: texture, parameters: EvidenceCatalog.masksDepthLayers), .zero, SIMD2<Float>(frame)))
            }
        }
    }

    @Test("Masks: a layer on a model's mask, read from a mask of another size, matches the reference")
    func masksModel() throws {
        let gpu = try GPU()
        let develop = try DevelopKernel(gpu: gpu)
        let maskKernel = try MaskKernel(gpu: gpu)
        let evidenceCase = EvidenceCatalog.masksModel
        let width = evidenceCase.width!
        let model = try #require(EvidenceCatalog.masksModelMask.texture(on: gpu.device, label: "subject"))
        try run(evidenceCase) { input in
            let scene = EvidenceCatalog.masksScene(input, width: width)
            return try Self.throughTextures(gpu, scene, width: width) { commands, source, destination in
                let frame = SIMD2(source.width, source.height)
                guard let texture = maskKernel.encode(
                    into: commands, layers: EvidenceCatalog.masksModelRecipe.masks, frame: frame, source: source,
                    whiteBalance: EvidenceCatalog.masksModelRAW.whiteBalance, models: ["subject": model])
                else { Issue.record("no masks"); return }
                develop.encode(
                    into: commands, source: source, destination: destination, parameters: EvidenceCatalog.masksModelRAW,
                    masks: (MaskTextures(texture: texture, parameters: EvidenceCatalog.masksModelLayers), .zero, SIMD2<Float>(frame)))
            }
        }
    }

    @Test("Masks: through the lens correction, the layers land where the lens takes the picture")
    func masksLens() throws {
        let gpu = try GPU()
        let develop = try DevelopKernel(gpu: gpu)
        let maskKernel = try MaskKernel(gpu: gpu)
        let lensKernel = try LensKernel(gpu: gpu)
        let evidenceCase = EvidenceCatalog.masksLens
        let width = evidenceCase.width!
        let model = try #require(EvidenceCatalog.masksModelMask.texture(on: gpu.device, label: "subject"))
        try run(evidenceCase) { input in
            let scene = EvidenceCatalog.masksScene(input, width: width)
            return try Self.throughTextures(gpu, scene, width: width) { commands, source, destination in
                let frame = SIMD2(source.width, source.height)
                let d = MTLTextureDescriptor.texture2DDescriptor(
                    pixelFormat: .rgba32Float, width: frame.x, height: frame.y, mipmapped: false)
                d.usage = [.shaderRead, .shaderWrite]
                d.storageMode = .private
                guard let corrected = gpu.device.makeTexture(descriptor: d) else { Issue.record("no texture"); return }
                lensKernel.encodeRemap(
                    into: commands, source: source, destination: corrected,
                    params: EvidenceCatalog.lensParams(width: frame.x, height: frame.y))
                guard let texture = maskKernel.encode(
                    into: commands, layers: EvidenceCatalog.masksLensRecipe.masks, frame: frame, source: corrected,
                    whiteBalance: EvidenceCatalog.masksLensRAW.whiteBalance, models: ["subject": model],
                    lens: EvidenceCatalog.masksLensParams(width: frame.x, height: frame.y))
                else { Issue.record("no masks"); return }
                develop.encode(
                    into: commands, source: corrected, destination: destination, parameters: EvidenceCatalog.masksLensRAW,
                    masks: (MaskTextures(texture: texture, parameters: EvidenceCatalog.masksLensLayers), .zero, SIMD2<Float>(frame)))
            }
        }
    }

    @Test("Lens correction: a tile remapped from a crop with offsets matches the whole frame's rectangle")
    func lensTile() throws {
        let gpu = try GPU()
        let kernel = try LensKernel(gpu: gpu)
        let (w, h) = (160, 120)
        var scene = [Float](repeating: 0, count: w * h * 3)
        for y in 0..<h { for x in 0..<w {
            scene[3 * (y * w + x)] = Float(sin(Double(x) * 0.07) * 0.4 + 0.5)
            scene[3 * (y * w + x) + 1] = Float(cos(Double(y) * 0.05) * 0.4 + 0.5)
            scene[3 * (y * w + x) + 2] = Float(sin(Double(x + y) * 0.03) * 0.4 + 0.5)
        } }
        let params = EvidenceCatalog.lensParams(width: w, height: h)
        let whole = LensModel.remap(rgb: scene, inWidth: w, inHeight: h, params: params, outWidth: w, outHeight: h)
        let tile = (x: 96, y: 60, w: 48, h: 40)
        let sb = params.sourceBounds(x: Double(tile.x), y: Double(tile.y), width: Double(tile.w), height: Double(tile.h))
        let (cx, cy) = (max(Int(sb.x0.rounded(.down)) - 3, 0), max(Int(sb.y0.rounded(.down)) - 3, 0))
        let (cw, ch) = (min(Int(sb.x1.rounded(.up)) + 3, w) - cx, min(Int(sb.y1.rounded(.up)) + 3, h) - cy)
        var crop = [Float](repeating: 0, count: cw * ch * 3)
        for y in 0..<ch { for x in 0..<cw { for c in 0..<3 { crop[3 * (y * cw + x) + c] = scene[3 * ((cy + y) * w + cx + x) + c] } } }
        let placed = LensModel.Params(
            LensModel.effective(EvidenceCatalog.lensProfile, Lens(), aspect: Double(w) / Double(h)), center: EvidenceCatalog.lensProfile.center,
            frame: SIMD2(w, h), outOffset: SIMD2(Double(tile.x), Double(tile.y)), inOffset: SIMD2(Double(cx), Double(cy)))
        let got = try Self.throughTextures(gpu, crop, width: cw, output: (tile.w, tile.h)) { commands, source, destination in
            kernel.encodeRemap(into: commands, source: source, destination: destination, params: placed)
        }
        var worst = 0.0
        for y in 0..<tile.h { for x in 0..<tile.w {
            let a = whole[(tile.y + y) * w + tile.x + x]
            let b = SIMD3(Double(got[3 * (y * tile.w + x)]), Double(got[3 * (y * tile.w + x) + 1]), Double(got[3 * (y * tile.w + x) + 2]))
            worst = max(worst, abs(a.x - b.x), abs(a.y - b.y), abs(a.z - b.z))
        } }
        #expect(worst < 2e-3, "tile against whole: \(worst)")
    }

    @Test("Depth: the airlight, the map refined through the lens, haze and a blur match Develop's reference")
    func depthWhole() throws {
        let gpu = try GPU()
        let kernel = try DepthKernel(gpu: gpu)
        let evidenceCase = EvidenceCatalog.depthWhole
        let width = evidenceCase.width!
        let map = EvidenceCatalog.depthMap(width: 32, height: 24)
        let coarse = try #require(kernel.texture(map))
        try run(evidenceCase) { input in
            let scene = EvidenceCatalog.depthScene(input, width: width)
            // The airlight is read from the photo on the GPU, ahead of the passes, as the renderer reads it.
            var airlight: SIMD3<Double>?
            _ = try Self.throughTextures(gpu, scene, width: width) { _, source, _ in
                airlight = kernel.airlight(of: source, map: map)
            }
            let air = try #require(airlight)
            let expected = map.airlight(rgb: scene, width: width, height: scene.count / 3 / width)
            #expect(simd_length(air - expected) < 1e-5, "airlight \(air), expected \(expected)")
            return try Self.throughTextures(gpu, scene, width: width) { commands, source, destination in
                let frame = SIMD2(source.width, source.height)
                guard let params = DepthParams(EvidenceCatalog.depthWholeRecipe, airlight: air, frame: frame),
                      let refined = kernel.encodeRefine(
                        into: commands, photo: source, depth: coarse, frame: frame,
                        lens: EvidenceCatalog.masksLensParams(width: frame.x, height: frame.y), lensFrame: frame)
                else { Issue.record("no depth pass"); return }
                #expect(refined.width == frame.x && refined !== coarse)
                #expect(kernel.encode(into: commands, source: source, destination: destination, depth: refined, params: params))
            }
        }
    }

    @Test("Depth: a part of a larger frame, blurred at half size, matches the reference", arguments: [
        (EvidenceCatalog.depthTile, EvidenceCatalog.depthTileParams),
        (EvidenceCatalog.depthFocus, EvidenceCatalog.depthFocusParams),
    ])
    func depthTile(evidenceCase: EvidenceCase, params: DepthParams) throws {
        let gpu = try GPU()
        let kernel = try DepthKernel(gpu: gpu)
        let width = evidenceCase.width!
        let coarse = try #require(kernel.texture(EvidenceCatalog.depthMap(width: 64, height: 48)))
        #expect(params.scale == 2)
        try run(evidenceCase) { input in
            try Self.throughTextures(gpu, EvidenceCatalog.depthScene(input, width: width), width: width) { commands, source, destination in
                // The map is read as it is here, by the kernel and by the reference (the renderer would first refine
                // it for a frame this much larger than the map, which the whole-frame case covers).
                #expect(kernel.encode(into: commands, source: source, destination: destination, depth: coarse, params: params))
            }
        }
    }

    /// Puts RGB triples in a texture `width` pixels across (one row by default), runs `encode` from it into another,
    /// and reads that back.
    static func throughTextures(
        _ gpu: GPU, _ rgb: [Float], width rowWidth: Int? = nil, output: (width: Int, height: Int)? = nil,
        encode: (MTLCommandBuffer, MTLTexture, MTLTexture) -> Void
    ) throws -> [Float] {
        let count = rgb.count / 3
        let width = rowWidth ?? count, height = count / width
        // The destination is the source's size unless `output` says otherwise (a tile from a crop).
        let (outWidth, outHeight) = output ?? (width, height)
        let outCount = outWidth * outHeight
        // RGBA32Float textures: the kernels read and write them as floats, as they do rgba16Float.
        func texture(_ width: Int = width, _ height: Int = height) throws -> MTLTexture {
            let d = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .rgba32Float, width: width, height: height, mipmapped: false)
            d.usage = [.shaderRead, .shaderWrite]
            // A discrete GPU (an Intel Mac's Radeon) doesn't see CPU writes to shared textures, nor the CPU its
            // writes: managed storage, synchronised explicitly. Apple GPUs share memory and need neither.
            d.storageMode = gpu.device.hasUnifiedMemory ? .shared : .managed
            guard let t = gpu.device.makeTexture(descriptor: d) else { throw RenderError.commandFailed("texture") }
            return t
        }
        let source = try texture()
        let destination = try texture(outWidth, outHeight)
        var rgba = [Float](repeating: 1, count: count * 4)
        for i in 0..<count {
            for c in 0..<3 { rgba[4 * i + c] = rgb[3 * i + c] }
        }
        source.replace(
            region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: rgba, bytesPerRow: width * 16)
        guard let commands = gpu.queue.makeCommandBuffer() else { throw RenderError.commandFailed("commands") }
        encode(commands, source, destination)
        if destination.storageMode == .managed, let blit = commands.makeBlitCommandEncoder() {
            blit.synchronize(resource: destination)
            blit.endEncoding()
        }
        commands.commit()
        commands.waitUntilCompleted()
        var out = [Float](repeating: 0, count: outCount * 4)
        destination.getBytes(
            &out, bytesPerRow: outWidth * 16, from: MTLRegionMake2D(0, 0, outWidth, outHeight), mipmapLevel: 0)
        var result = [Float](repeating: 0, count: outCount * 3)
        for i in 0..<outCount {
            for c in 0..<3 { result[3 * i + c] = out[4 * i + c] }
        }
        return result
    }

    @Test("The histogram counts what the screen shows, as a plain count does", arguments: [1.0, 3.0])
    func histogram(headroom: Double) throws {
        let gpu = try GPU()
        let kernel = try HistogramKernel(gpu: gpu)
        let buffer = try #require(kernel.makeBuffer())
        var random = SplitMix64(seed: 0x4157_0001)
        let n = 8192
        // Linear Display P3 (the develop's output, counted as it is) up to 1.2 × the headroom; a few exact blacks.
        let rgb: [Float] = (0..<n * 3).map { i in
            i % 997 < 3 ? 0 : Float(random.unit() * 1.2 * headroom)
        }
        _ = try Self.throughTextures(gpu, rgb) { commands, source, _ in
            kernel.encode(into: commands, developed: source, buffer: buffer, headroom: headroom, stride: 1)
        }
        let gpuCounts = HistogramKernel.read(buffer)

        // The same count in Double.
        func encode(_ v: Double) -> Double { v <= 0.0031308 ? 12.92 * max(v, 0) : 1.055 * pow(v, 1 / 2.4) - 0.055 }
        func bin(_ e: Double) -> Int { min(Int(max(e, 0) * 256), 255) }
        let levels = HistogramKernel.thresholds(headroom: headroom)
        var red = [Int](repeating: 0, count: 256), luma = red
        var atWhite = 0, atBlack = 0
        for i in 0..<n {
            let c = SIMD3(Double(rgb[3 * i]), Double(rgb[3 * i + 1]), Double(rgb[3 * i + 2]))
            let e = SIMD3(encode(c.x), encode(c.y), encode(c.z))
            red[bin(e.x)] += 1
            luma[bin(0.2126 * e.x + 0.7152 * e.y + 0.0722 * e.z)] += 1
            let m = c.max()
            if m >= Double(levels.high) { atWhite += 1 }
            if m <= Double(levels.low) { atBlack += 1 }
        }
        #expect(gpuCounts.total == UInt32(n))
        // Float32 against Double: a value on a bin's edge may land in the next. A handful, out of 8192.
        let redOff = zip(gpuCounts.red, red).map { abs(Int($0) - $1) }.reduce(0, +)
        let lumaOff = zip(gpuCounts.luma, luma).map { abs(Int($0) - $1) }.reduce(0, +)
        #expect(redOff <= 8 && lumaOff <= 8, "red \(redOff), luma \(lumaOff)")
        #expect(abs(Int(gpuCounts.atWhite) - atWhite) <= 2 && abs(Int(gpuCounts.atBlack) - atBlack) <= 2)
        #expect(atWhite > 0 && atBlack > 0)
    }

    @Test("Fitting keeps the aspect ratio and centres the image")
    func fit() {
        let r = PresentKernel.fit(CGSize(width: 6000, height: 4000), in: CGSize(width: 1206, height: 2622))
        #expect(abs(r.width - 1206) < 1e-9 && abs(r.height - 804) < 1e-9)
        #expect(abs(r.minX) < 1e-9 && abs(r.midY - 1311) < 1e-9)
    }
}
#endif
