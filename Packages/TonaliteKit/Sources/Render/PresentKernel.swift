// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Draws a linear Rec. 2020 texture onto a linear display texture: fitted, with a gain, in the display's primaries.

#if canImport(Metal)
import ColorScience
import CoreGraphics
import Metal

public final class PresentKernel {
    private let pipeline: MTLComputePipelineState

    public init(gpu: GPU) throws {
        pipeline = try gpu.pipeline("present_linear")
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

    /// Encodes the draw. `placement` is where the output goes, in destination pixels; `geometry` takes the output
    /// (0…1) to the source's uv (the crop's map, `Geometry.Frame.toPicture`; the identity shows the whole source);
    /// `stops` is an exposure gain; `columns`, the destination's columns written (all by default).
    public func encode(
        into commands: MTLCommandBuffer, source: MTLTexture, destination: MTLTexture, placement: CGRect,
        geometry: Matrix3 = .identity, stops: Float = 0, displaySpace: RGBColorSpace = .displayP3,
        background: SIMD3<Float> = SIMD3(0.02, 0.02, 0.02), clip: Clipping = Clipping(), nearest: Bool = false,
        columns: Range<Float>? = nil
    ) {
        guard let encoder = commands.makeComputeCommandEncoder() else { return }
        var matrix = RGBColorSpace.rec2020.conversion(to: displaySpace).metalFloat3x3
        var map = geometry.metalFloat3x3
        var params = PresentParams(
            origin: SIMD2(Float(placement.minX), Float(placement.minY)),
            size: SIMD2(Float(placement.width), Float(placement.height)),
            gain: Float(exp2(Double(stops))), nearest: nearest ? 1 : 0, background: SIMD4(background, 1),
            clip: SIMD4(clip.high ? 1 : 0, clip.low ? 1 : 0, clip.highLevel, clip.lowLevel),
            span: SIMD4(columns?.lowerBound ?? 0, columns?.upperBound ?? Float(destination.width), 0, 0))
        encoder.label = "present"
        encoder.setComputePipelineState(pipeline)
        encoder.setTexture(source, index: 0)
        encoder.setTexture(destination, index: 1)
        encoder.setBytes(&matrix, length: matrix.count * MemoryLayout<Float>.stride, index: 0)
        encoder.setBytes(&params, length: MemoryLayout<PresentParams>.stride, index: 1)
        encoder.setBytes(&map, length: map.count * MemoryLayout<Float>.stride, index: 2)
        let w = pipeline.threadExecutionWidth
        let h = max(1, pipeline.maxTotalThreadsPerThreadgroup / w)
        encoder.dispatchThreads(
            MTLSize(width: destination.width, height: destination.height, depth: 1),
            threadsPerThreadgroup: MTLSize(width: w, height: h, depth: 1))
        encoder.endEncoding()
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

/// Mirrors `PresentParams` in Present.metal: float2, float2, float, float, float4, float4, float4 (16-byte aligned).
struct PresentParams {
    var origin: SIMD2<Float>
    var size: SIMD2<Float>
    var gain: Float
    var nearest: Float
    var background: SIMD4<Float>
    var clip: SIMD4<Float>
    var span: SIMD4<Float>
}
#endif
