// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Draws a texture onto the display texture: fitted, with a gain, through the matrix its colour asks for
// (`PresentSource`): the identity for the develop's output, which is in the screen's linear space already (the develop
// ends there), Rec. 2020 → the screen's for an undeveloped picture (the camera's rendering).

import ColorScience
import Develop

/// What Present is given, and the matrix it draws it through. The develop ends in the display's space
/// (`DevelopParameters.display`), so its output needs none; a picture that never went through the develop is linear
/// Rec. 2020 (`ImageDecoder.cameraTexture`, shown beside the edit as the camera rendered it) and is taken to the
/// screen's space with the server's constant for it (`DisplayMatrices`, PR numerics-canonical). Before
/// output-display Present always converted from Rec. 2020; with the develop ending in display space the camera's
/// rendering was, for a while, shown as if its Rec. 2020 were P3: skin and sky about ΔE 5 off, foliage 2, greys 0.
public enum PresentSource: Sendable, Equatable {
    /// The develop's output: in the display's linear space already.
    case developed
    /// An undeveloped linear Rec. 2020 texture, shown on a screen of `display`'s space (Display P3, the screen's, by
    /// default: what the develop ends in on screen).
    case rec2020(display: DevelopPack.Display = .displayP3)

    /// The matrix Present multiplies the source by.
    public var toDisplay: Matrix3 {
        switch self {
        case .developed: .identity
        case .rec2020(let display): display.fromRec2020
        }
    }
}

#if canImport(Metal)
import CoreGraphics
import Metal

public final class PresentKernel {
    private let pipeline: MTLComputePipelineState
    /// Bound when no mask is shown: Metal wants every texture the kernel names.
    private let noMask: MTLTexture?
    /// Bound without focus peaking.
    private let noFocus: MTLTexture?

    public init(gpu: GPU) throws {
        pipeline = try gpu.pipeline("present_linear")
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r16Float, width: 1, height: 1, mipmapped: false)
        d.textureType = .type2DArray
        d.arrayLength = 1
        d.usage = .shaderRead
        noMask = gpu.device.makeTexture(descriptor: d)
        d.textureType = .type2D
        noFocus = gpu.device.makeTexture(descriptor: d)
    }

    /// Focus peaking's colour as the kernel writes it: view.wgsl's `PEAK_COLOUR` (`FocusMeasure.colour`), which the
    /// web writes encoded, here in the display's linear light.
    static let peakColour: SIMD3<Float> = {
        let c = SRGB.decode(FocusMeasure.colour)
        return SIMD3(Float(c.x), Float(c.y), Float(c.z))
    }()

    /// A mask to show over the picture (the masks panel's Show): what it leaves out goes grey and dim. `place` takes
    /// the source's uv to the mask's: offset in xy, scale in zw (the identity, (0, 0, 1, 1), for the whole photo).
    public struct ShownMask {
        public var texture: MTLTexture
        public var slice: Int
        public var invert: Bool
        public var place: SIMD4<Float>

        public init(texture: MTLTexture, slice: Int, invert: Bool, place: SIMD4<Float> = SIMD4(0, 0, 1, 1)) {
            self.texture = texture
            self.slice = slice
            self.invert = invert
            self.place = place
        }
    }

    /// Where an image of `imageSize` lands when fitted inside `destinationSize`, centred.
    public static func fit(_ imageSize: CGSize, in destinationSize: CGSize) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0 else { return .zero }
        let scale = min(destinationSize.width / imageSize.width, destinationSize.height / imageSize.height)
        let size = CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
        return CGRect(
            x: (destinationSize.width - size.width) / 2, y: (destinationSize.height - size.height) / 2,
            width: size.width, height: size.height)
    }

    /// Encodes the draw. `space` says what `source` holds (the develop's output, or an undeveloped Rec. 2020 picture)
    /// and so what it is drawn through; `placement` is where the output goes, in destination pixels; `geometry` takes the output
    /// (0…1) to the source's uv (the crop's map, `Geometry.Frame.toPicture`; the identity shows the whole source), or,
    /// with a `pane`, to the pane's, which goes on from there (`Pane.Map`);
    /// `stops` is an exposure gain; `columns`, the destination's columns written (all by default); `focus`, the focus
    /// mask over the source (one channel, 0…1) for focus peaking: where it is `FocusMeasure.inFocus` or above the
    /// peaking colour is drawn, unless a clipping mark is; `transparent`, the source's alpha is its opacity (the channels'
    /// tool with no fill) and a board shows through it: any other source's alpha says nothing, and is not read.
    public func encode(
        into commands: MTLCommandBuffer, source: MTLTexture, space: PresentSource, destination: MTLTexture,
        placement: CGRect, geometry: Matrix3 = .identity, pane: Pane.Map? = nil, stops: Float = 0,
        background: SIMD3<Float> = SIMD3(0.02, 0.02, 0.02), clip: Clipping = Clipping(), nearest: Bool = false,
        columns: Range<Float>? = nil, mask: ShownMask? = nil, focus: MTLTexture? = nil,
        transparent: Bool = false
    ) {
        guard let encoder = commands.makeComputeCommandEncoder() else { return }
        // The identity for the develop's output (it ends in the screen's space, `DevelopParameters.display`); Rec. 2020
        // to the screen's for a picture that never went through it.
        var matrix = space.toDisplay.metalFloat3x3
        var map = geometry.metalFloat3x3
        var through = Pane.Map.metal(pane)
        var params = PresentParams(
            origin: SIMD2(Float(placement.minX), Float(placement.minY)),
            size: SIMD2(Float(placement.width), Float(placement.height)),
            gain: Float(exp2(Double(stops))), nearest: nearest ? 1 : 0, background: SIMD4(background, 1),
            clip: SIMD4(clip.high ? 1 : 0, clip.low ? 1 : 0, clip.highLevel, clip.lowLevel),
            span: SIMD4(columns?.lowerBound ?? 0, columns?.upperBound ?? Float(destination.width), transparent ? 1 : 0, 0),
            mask: mask.map { SIMD4(1, $0.invert ? 1 : 0, Float($0.slice), 0) } ?? .zero,
            maskPlace: mask?.place ?? SIMD4(0, 0, 1, 1),
            peak: SIMD4(Self.peakColour, focus != nil ? Float(FocusMeasure.inFocus) : 0))
        encoder.label = "present"
        encoder.setComputePipelineState(pipeline)
        encoder.setTexture(source, index: 0)
        encoder.setTexture(destination, index: 1)
        encoder.setTexture(mask?.texture ?? noMask, index: 2)
        encoder.setTexture(focus ?? noFocus, index: 3)
        encoder.setBytes(&matrix, length: matrix.count * MemoryLayout<Float>.stride, index: 0)
        encoder.setBytes(&params, length: MemoryLayout<PresentParams>.stride, index: 1)
        encoder.setBytes(&map, length: map.count * MemoryLayout<Float>.stride, index: 2)
        encoder.setBytes(&through, length: through.count * MemoryLayout<Float>.stride, index: 3)
        let w = pipeline.threadExecutionWidth
        let h = max(1, pipeline.maxTotalThreadsPerThreadgroup / w)
        encoder.dispatchThreads(
            MTLSize(width: destination.width, height: destination.height, depth: 1),
            threadsPerThreadgroup: MTLSize(width: w, height: h, depth: 1))
        encoder.endEncoding()
    }
}

extension Pane.Map {
    /// `PaneParams` in Present.metal and Warp.metal: a pane's numbers, or none's.
    static func metal(_ pane: Pane.Map?) -> [Float] {
        pane?.numbers ?? [Float](repeating: 0, count: 20) + [-1, 0, 0, 0]
    }
}

/// Which clipped pixels to mark, and the display-linear levels that count as at white and at black.
public struct Clipping: Sendable, Equatable {
    public var high = false
    public var low = false
    public var highLevel: Float = 1
    public var lowLevel: Float = 0

    public init(high: Bool = false, low: Bool = false, highLevel: Float = 1, lowLevel: Float = 0) {
        self.high = high
        self.low = low
        self.highLevel = highLevel
        self.lowLevel = lowLevel
    }
}

/// Mirrors `PresentParams` in Present.metal: float2, float2, float, float, float4 ×6 (16-byte aligned).
struct PresentParams {
    var origin: SIMD2<Float>
    var size: SIMD2<Float>
    var gain: Float
    var nearest: Float
    var background: SIMD4<Float>
    var clip: SIMD4<Float>
    var span: SIMD4<Float>
    var mask: SIMD4<Float>
    var maskPlace: SIMD4<Float>
    var peak: SIMD4<Float>
}
#endif
