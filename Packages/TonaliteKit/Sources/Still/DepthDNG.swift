// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A depth map as a DNG holds one, the same in a camera's frame (MosaicDNG) and in a merge (LinearDNG). From the DNG
// specification 1.7.1: a directory of its own, NewSubfileType 8 and PhotometricInterpretation Depth, 16-bit samples
// linear from DepthNear (0) to DepthFar (65535), which the first directory says. Plain Swift, tested on Linux.

import Foundation

struct DepthDNG {
    /// What the first directory says of the map.
    let main: [TIFF.Entry]
    /// The map's own directory.
    let directory: [TIFF.Entry]
    let samples: Data

    /// nil for a map in which nothing was measured. DNG allows no holes: they are estimated (DepthRegister.swift).
    init?(_ map: DepthMap) {
        guard let d = map.filled(), let range = d.range else { return nil }
        samples = MosaicDNG.depthSamples(d, range)
        main = [
            .short(51177, [1]),                    // DepthFormat: linear
            .rational(51178, [Double(range.near)]),
            .rational(51179, [Double(range.far)]),
            .short(51180, [1]),                    // DepthUnits: metres
            .short(51181, [1]),                    // DepthMeasureType: along the optical axis
        ]
        directory = [
            .long(254, [8]),
            .long(256, [UInt32(d.width)]),
            .long(257, [UInt32(d.height)]),
            .short(258, [16]),
            .short(259, [1]),
            .short(262, [51177]),                  // Depth Map
            .long(273, [0]),
            .short(277, [1]),
            .long(278, [UInt32(d.height)]),
            .long(279, [UInt32(samples.count)]),
            .short(284, [1]),
        ] + TIFF.Entry.resolution
    }
}
