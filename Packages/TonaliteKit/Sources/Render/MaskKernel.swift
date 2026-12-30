// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The mask layers' masks on the GPU (Shaders/Masks.metal; `MaskRaster` is the reference): one slice of an array
// texture a layer, over the whole photo as shown, at `MaskRaster.size`; the develop step reads them through a linear
// filter at any size (Tonalité's browser draws them at the proxy's size, its worker at the export's). With a lens
// correction they are made in the corrected frame, as the develop reads them (the web's shaders/client/lens_mask.wgsl
// moves each painted mask through the correction in a pass of its own; here the mask is made where it lands, so no
// second set of textures is kept and nothing is resampled twice).

#if canImport(Metal)
import ColorScience
import Develop
import Metal

/// The layers' masks and what each layer adds, as the develop step takes them.
public struct MaskTextures {
    /// One slice a layer, in the recipe's order.
    public let texture: MTLTexture
    public let parameters: MaskParameters

    public init(texture: MTLTexture, parameters: MaskParameters) {
        self.texture = texture
        self.parameters = parameters
    }

    /// The float4s of one layer's uniforms (`MaskLayerUniforms` in Develop.metal).
    static let layerStride = 15

    /// The layers' uniforms (`MaskLayerUniforms` in Develop.metal), eight slots.
    var layerUniforms: [SIMD4<Float>] {
        var out: [SIMD4<Float>] = []
        for i in 0..<MaskLayer.maxLayers {
            guard i < parameters.layers.count, let l = parameters.layers[i] else {
                // A layer this version doesn't render: no amount, so it weighs nothing.
                out += [SIMD4(1, 1, 1, 0)] + [SIMD4<Float>](repeating: .zero, count: Self.layerStride - 1)
                continue
            }
            let bands: [SIMD4<Float>] = (0..<8).map { b in
                guard let m = l.mixer, b < m.count else { return .zero }
                return SIMD4(Float(m[b].x), Float(m[b].y), Float(m[b].z), 0)
            }
            out += [
                SIMD4(Float(l.cone.x), Float(l.cone.y), Float(l.cone.z), Float(l.ev)),
                SIMD4(Float(l.contrast), Float(l.saturation), Float(l.amount), l.invert ? 1 : 0),
                SIMD4(Float(l.black), Float(l.white), Float(l.toeK), Float(l.toePivot)),
                SIMD4(0, Float(l.shoulderWhite), 0, 0),
                SIMD4(Float(l.levelsBlack), Float(l.levelsWhite), Float(l.knee), 0),
                SIMD4(l.uniformity),
                SIMD4(l.curve != nil ? 1 : 0, l.mixer != nil ? 1 : 0, 0, 0),
            ] + bands
        }
        return out
    }

    /// The layers' own curves (`layerCurves` in Develop.metal): a row of `Tone.lutSize` entries a layer, up to the
    /// last layer with a curve; nil when none has one.
    var layerCurves: [Float]? {
        let layers = parameters.layers.prefix(MaskLayer.maxLayers)
        guard let last = layers.lastIndex(where: { $0?.curve != nil }) else { return nil }
        var out: [Float] = []
        out.reserveCapacity((last + 1) * Tone.lutSize)
        for layer in layers.prefix(last + 1) {
            if let curve = layer?.curve, curve.count == Tone.lutSize {
                out += curve.map { Float($0) }
            } else {
                out += [Float](repeating: 0, count: Tone.lutSize)
            }
        }
        return out
    }

    /// `MaskUniforms`: where the developed image sits in the frame the masks cover, in its own pixels, and the frame's
    /// size.
    func uniforms(origin: SIMD2<Float>, frame: SIMD2<Float>) -> [Float] {
        let cone = parameters.layers.contains { $0.map { $0.cone != RGB(1, 1, 1) } ?? false }
        let pulls = parameters.layers.contains { $0.map { $0.uniformity != .zero } ?? false }
        return [origin.x, origin.y, frame.x, frame.y,
                Float(min(parameters.layers.count, MaskLayer.maxLayers)), cone ? 1 : 0, pulls ? 1 : 0, 0]
            + parameters.toCone.metalFloat3x3 + parameters.fromCone.metalFloat3x3
    }
}

public final class MaskKernel {
    private let pipeline: MTLComputePipelineState
    private let edgeDown: MTLComputePipelineState
    private let edgeBlur: MTLComputePipelineState
    private let edgeThreshold: MTLComputePipelineState
    private let device: MTLDevice

    /// Bound for a layer on no model's mask: Metal wants every texture the kernel names.
    private let noModel: MTLTexture?

    public init(gpu: GPU) throws {
        pipeline = try gpu.pipeline("mask_layer")
        edgeDown = try gpu.pipeline("mask_edge_down")
        edgeBlur = try gpu.pipeline("mask_edge_blur")
        edgeThreshold = try gpu.pipeline("mask_edge_threshold")
        device = gpu.device
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r16Float, width: 1, height: 1, mipmapped: false)
        d.usage = .shaderRead
        noModel = gpu.device.makeTexture(descriptor: d)
    }

    private struct Params {
        var kind: UInt32 = 0
        var slice: UInt32 = 0
        var strokes: UInt32 = 0
        var within: UInt32 = 0
        var a = SIMD4<Float>.zero
        var b = SIMD4<Float>.zero
        var shape = SIMD4<Float>.zero
        var saturation = SIMD4<Float>.zero
        var toSRGB: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>) = (.zero, .zero, .zero)
        var toLMS: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>) = (.zero, .zero, .zero)
        var source = SIMD4<Float>.zero
        var lensFrame = SIMD4<Float>.zero
        var lens = SIMD4<Float>.zero
    }

    private struct StrokeUniforms {
        var brush: SIMD4<Float>
        var bounds: SIMD4<Float>
        var segments: SIMD2<UInt32>
        var unused = SIMD2<UInt32>.zero
    }

    private static func columns(_ m: Matrix3) -> (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>) {
        let f = m.metalFloat3x3
        return (SIMD4(f[0], f[1], f[2], 0), SIMD4(f[4], f[5], f[6], 0), SIMD4(f[8], f[9], f[10], 0))
    }

    /// The layers' masks over a frame `frame` pixels big. `source`: the frame being developed, linear Rec. 2020 (after
    /// the lens correction when there is one), whose first pixel sits at `sourceOrigin` in the frame (a colour range
    /// reads it, under `whiteBalance`, the develop's). `models`: the photo's model masks by name (one channel, 0…1,
    /// over the whole picture before the lens; `ModelMask`), which layers on a model's mask read. `lens`: the
    /// correction `source` went through, for the masks' size (`MaskRaster.lens`): the gradients, the strokes and the
    /// models' masks are read where the lens reads the picture; nil when `source` is the picture as decoded. Nil when
    /// there are no layers. With `scratch` the textures are its own, taken up again from one frame of a film to the next,
    /// and the masks are not drawn again while the layers and the frame's size are the same and none reads the frame.
    public func encode(
        into commands: MTLCommandBuffer, layers: [MaskLayer], frame: SIMD2<Int>, source: MTLTexture,
        sourceOrigin: SIMD2<Float> = .zero, whiteBalance: Matrix3, models: [String: MTLTexture] = [:],
        lens: LensModel.Params? = nil, scratch: MapScratch? = nil
    ) -> MTLTexture? {
        let layers = Array(layers.prefix(MaskLayer.maxLayers))
        guard !layers.isEmpty else { return nil }
        let size = MaskRaster.size(frameWidth: frame.x, frameHeight: frame.y)
        let made = scratch.map { $0.slices(device, width: size.width, height: size.height, count: layers.count, label: "masks", format: .r16Float) }
            ?? Self.slices(device, width: size.width, height: size.height, count: layers.count, format: .r16Float)
        guard let texture = made else { return nil }
        if let scratch {
            if let last = scratch.masksFor, last.layers == layers, last.frame == frame { return texture }
            let still = models.isEmpty && lens == nil && !layers.contains { $0.mask == MaskLayer.colorKind }
            scratch.masksFor = still ? (layers, frame) : nil
        }
        guard let encoder = commands.makeComputeCommandEncoder() else { return nil }
        encoder.label = "masks"
        encoder.setComputePipelineState(pipeline)
        encoder.setTexture(texture, index: 0)
        encoder.setTexture(source, index: 1)
        let toSRGB = Self.columns(RGBColorSpace.rec2020.conversion(to: .sRGB) * whiteBalance)
        let toLMS = Self.columns(OKLab.toLMSMatrix * RGBColorSpace.sRGB.conversion(to: .rec2020))
        let named = Set(models.keys)
        // Metal wants the buffer bound with or without a correction.
        var knots = (lens?.knots ?? []).map { SIMD4<Float>(Float($0.x), Float($0.y), Float($0.z), Float($0.w)) }
        if knots.count != LensModel.knots { knots = [SIMD4<Float>](repeating: SIMD4(repeating: 1), count: LensModel.knots) }
        knots.withUnsafeBytes { encoder.setBytes($0.baseAddress!, length: $0.count, index: 3) }
        for (i, layer) in layers.enumerated() {
            var p = Params()
            p.slice = UInt32(i)
            if let lens, lens.knots.count == LensModel.knots {
                p.lensFrame = SIMD4(Float(lens.center.x), Float(lens.center.y), Float(lens.halfDiag), Float(lens.zoom))
                p.lens = SIMD4(Float(lens.rScale), 1, 0, 0)
            }
            let model = layer.renders(models: named) && !layer.renders ? models[layer.mask] : nil
            // A colour range kept to a model's mask (skin) reads that one; without it, nothing is selected.
            let within = layer.mask == MaskLayer.colorKind ? layer.color?.within : nil
            encoder.setTexture(model ?? within.flatMap { models[$0] } ?? noModel, index: 2)
            if let within { p.within = models[within] != nil ? 1 : 2 }
            if model != nil {
                p.kind = 4
                // A band of the model's mask (a depth layer's distance): low, high, feather, and 1 for "applied".
                if let r = layer.range?.uniform { p.shape = SIMD4(Float(r.x), Float(r.y), Float(r.z), 1) }
            }
            if layer.renders {
                if layer.mask == MaskLayer.gradientKind, let g = layer.gradient {
                    let px = g.pixels(width: size.width, height: size.height)
                    p.kind = px.radial ? 2 : 1
                    p.a = SIMD4<Float>(px.a)
                    p.b = SIMD4<Float>(px.b)
                    p.shape = SIMD4(Float(px.inner), 0, 0, 0)
                } else if layer.mask == MaskLayer.colorKind, let c = layer.color {
                    p.kind = 3
                    p.shape = SIMD4(Float(c.hue), Float(min(max(c.width / 2, 0), 180)), Float(c.feather), 0)
                    p.saturation = SIMD4(Float(c.saturation[0]), Float(c.saturation[1]), 0, 0)
                    (p.toSRGB, p.toLMS) = (toSRGB, toLMS)
                    p.source = SIMD4(sourceOrigin.x, sourceOrigin.y, Float(frame.x), Float(frame.y))
                }
            }
            var strokes: [StrokeUniforms] = []
            var segments: [SIMD4<Float>] = []
            for s in layer.renders(models: named) ? layer.strokes : [] {
                let px = s.pixels(width: size.width, height: size.height)
                guard !px.segments.isEmpty else { continue }
                let r = px.radius
                let xs = px.segments.flatMap { [$0.x, $0.z] }, ys = px.segments.flatMap { [$0.y, $0.w] }
                strokes.append(StrokeUniforms(
                    brush: SIMD4(Float(r), Float(px.feather), Float(px.flow), s.erase ? 1 : 0),
                    bounds: SIMD4(Float(xs.min()! - r), Float(ys.min()! - r), Float(xs.max()! + r), Float(ys.max()! + r)),
                    segments: SIMD2(UInt32(segments.count), UInt32(px.segments.count))))
                segments += px.segments.map { SIMD4<Float>($0) }
            }
            p.strokes = UInt32(strokes.count)
            encoder.setBytes(&p, length: MemoryLayout<Params>.stride, index: 0)
            // setBytes carries at most 4 KB: a long path goes in a buffer.
            if strokes.isEmpty { strokes = [StrokeUniforms(brush: .zero, bounds: .zero, segments: .zero)] }
            if segments.isEmpty { segments = [.zero] }
            guard let strokeBuffer = device.makeBuffer(bytes: strokes, length: MemoryLayout<StrokeUniforms>.stride * strokes.count),
                  let segmentBuffer = device.makeBuffer(bytes: segments, length: MemoryLayout<SIMD4<Float>>.stride * segments.count)
            else { encoder.endEncoding(); return nil }
            encoder.setBuffer(strokeBuffer, offset: 0, index: 1)
            encoder.setBuffer(segmentBuffer, offset: 0, index: 2)
            let w = pipeline.threadExecutionWidth
            let h = max(1, pipeline.maxTotalThreadsPerThreadgroup / w)
            encoder.dispatchThreads(
                MTLSize(width: size.width, height: size.height, depth: 1), threadsPerThreadgroup: MTLSize(width: w, height: h, depth: 1))
        }
        // The edges last, over each layer's shape, colours and strokes (`MaskEdge`). The encoder runs its
        // dispatches in order, so each pass reads what the one before wrote.
        for (i, layer) in layers.enumerated() {
            guard let edge = layer.edge, let plan = edge.plan(width: size.width, height: size.height) else { continue }
            func working(_ label: String) -> MTLTexture? {
                scratch.map { $0.texture(device, width: plan.small.width, height: plan.small.height, label: "\(label) \(i)", format: .r32Float) }
                    ?? LocalMapKernel.texture(device, width: plan.small.width, height: plan.small.height, label: label, format: .r32Float)
            }
            guard let a = working("mask edge a"), let b = working("mask edge b") else { continue }
            var e = MaskEdgeParams(
                a: SIMD4(Float(i), Float(plan.scale), Float(plan.radius), 0),
                b: SIMD4(0, 0, Float(plan.threshold), Float(plan.ramp)),
                c: SIMD4(Float(size.width), Float(size.height), Float(plan.small.width), Float(plan.small.height)))
            func pass(_ p: MTLComputePipelineState, _ src: MTLTexture, _ dst: MTLTexture, _ grid: (Int, Int)) {
                encoder.setComputePipelineState(p)
                encoder.setTexture(src, index: 0)
                encoder.setTexture(dst, index: 1)
                encoder.setBytes(&e, length: MemoryLayout<MaskEdgeParams>.stride, index: 0)
                let w = p.threadExecutionWidth
                let h = max(1, p.maxTotalThreadsPerThreadgroup / w)
                encoder.dispatchThreads(
                    MTLSize(width: grid.0, height: grid.1, depth: 1), threadsPerThreadgroup: MTLSize(width: w, height: h, depth: 1))
            }
            let small = (plan.small.width, plan.small.height)
            pass(edgeDown, texture, a, small)
            e.b.x = 1
            pass(edgeBlur, a, b, small)
            (e.b.x, e.b.y) = (0, 1)
            pass(edgeBlur, b, a, small)
            pass(edgeThreshold, a, texture, (size.width, size.height))
        }
        encoder.endEncoding()
        return texture
    }

    /// A texture of `count` slices, one a layer.
    static func slices(_ device: MTLDevice, width: Int, height: Int, count: Int, format: MTLPixelFormat) -> MTLTexture? {
        let d = MTLTextureDescriptor()
        d.textureType = .type2DArray
        d.pixelFormat = format
        d.width = width
        d.height = height
        d.arrayLength = count
        d.usage = [.shaderRead, .shaderWrite]
        d.storageMode = .private
        return device.makeTexture(descriptor: d)
    }

    private struct MaskEdgeParams {
        var a: SIMD4<Float>
        var b: SIMD4<Float>
        var c: SIMD4<Float>
    }
}
#endif
