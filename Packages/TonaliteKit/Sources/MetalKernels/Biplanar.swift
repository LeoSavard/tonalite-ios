// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios (from Tonalité NLE's NLEKit)
//
// 10-bit biplanar pixel buffers (P010, P210, P410), the frames the camera, the kernels and the encoders share: their
// chroma layout, and their two planes as textures a kernel reads or writes in place, through the buffer's IOSurface.

#if canImport(Metal)  // the GPU and the camera: Apple's platforms only; on Linux this compiles to nothing (docs/CI.md)
import CoreVideo
import Metal

/// A biplanar buffer's chroma layout: which buffer the output kernels fill, and which of them writes it.
public enum Chroma: String, CaseIterable, Codable, Sendable {
    case c420 = "4:2:0", c422 = "4:2:2", c444 = "4:4:4"

    /// P010, P210 and P410, in Core Video's names `x420`, `x422`, `x444`: each value in the top ten bits of 16.
    public var pixelFormat: OSType {
        switch self {
        case .c420: return kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
        case .c422: return kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange
        case .c444: return kCVPixelFormatType_444YpCbCr10BiPlanarVideoRange
        }
    }

    /// The output kernels' names end in it: `hlg_p010`, `rcd_hlg_p210`.
    public var kernelSuffix: String {
        switch self {
        case .c420: return "p010"
        case .c422: return "p210"
        case .c444: return "p410"
        }
    }
}

public enum Biplanar {
    /// The buffer's luma and chroma planes as textures (`r16Uint`, `rg16Uint`), without a copy.
    public static func planes(of pb: CVPixelBuffer, device: MTLDevice) throws -> (luma: MTLTexture, chroma: MTLTexture) {
        guard let surface = CVPixelBufferGetIOSurface(pb)?.takeUnretainedValue() else {
            throw SetupError("the pixel buffer has no IOSurface")
        }
        func plane(_ p: Int, _ format: MTLPixelFormat) throws -> MTLTexture {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: CVPixelBufferGetWidthOfPlane(pb, p),
                                                             height: CVPixelBufferGetHeightOfPlane(pb, p), mipmapped: false)
            d.usage = [.shaderWrite, .shaderRead]
            d.storageMode = surfaceStorage
            guard let t = device.makeTexture(descriptor: d, iosurface: surface, plane: p) else {
                throw SetupError("cannot bind plane \(p) of the pixel buffer")
            }
            return t
        }
        return (try plane(0, .r16Uint), try plane(1, .rg16Uint))
    }

    #if os(macOS)
    static let surfaceStorage = MTLStorageMode.managed
    #else
    static let surfaceStorage = MTLStorageMode.shared
    #endif
}
#endif
