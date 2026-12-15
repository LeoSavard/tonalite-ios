// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A model's mask (`ModelMask`) as the mask kernel reads it: one 8-bit channel, sampled as 0…1.

#if canImport(Metal)
import Develop
import Metal

extension ModelMask {
    /// The mask as an `r8Unorm` texture on `device`.
    public func texture(on device: MTLDevice, label: String) -> MTLTexture? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: width, height: height, mipmapped: false)
        d.usage = .shaderRead
        guard let texture = device.makeTexture(descriptor: d) else { return nil }
        values.withUnsafeBytes { bytes in
            texture.replace(
                region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: bytes.baseAddress!, bytesPerRow: width)
        }
        texture.label = label
        return texture
    }
}
#endif
