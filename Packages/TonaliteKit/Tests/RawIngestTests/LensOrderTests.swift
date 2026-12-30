// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The telephoto's and the ultra wide's sensels start with red, the main camera's with blue (`Btp2Frame.readAsBGGR`).

#if canImport(Metal)
import Foundation
import RawIngest
import Testing

@Test func aFrameThatStartsWithRedIsReadWithItsMatrixTurned() throws {
    let m: [Float] = [1, 2, 3, 4, 5, 6, 7, 8, 9]
    var f = try Btp2Frame(width: 8, height: 8, pattern: 3, black: 0, white: 1, cameraToXYZ: m, gain: 1)
    #expect(f.readAsBGGR.cameraToXYZ == m && f.readAsBGGR.pattern == 3)
    f.pattern = 0
    let r = f.readAsBGGR
    #expect(r.cameraToXYZ == [3, 2, 1, 6, 5, 4, 9, 8, 7] && r.pattern == 3)
    // A block of red 0.5, green 0.2, blue 0.1, as a BGGR kernel gathers it (red and blue changed over), is the same XYZ.
    let rgb: [Float] = [0.5, 0.2, 0.1], read: [Float] = [0.1, 0.2, 0.5]
    for k in 0..<3 {
        let right = (0..<3).reduce(Float(0)) { $0 + m[3 * k + $1] * rgb[$1] }
        let got = (0..<3).reduce(Float(0)) { $0 + r.cameraToXYZ[3 * k + $1] * read[$1] }
        #expect(abs(right - got) < 1e-5)
    }
}

/// Every Bayer pattern is read as BGGR: from the right row, red and blue in the matrix's order. Checked on a sensor
/// of each kind, laid out here sensel by sensel: what a BGGR reader finds at each of its places is the colour the
/// description's matrix takes it for.
@Test func everyBayerPatternIsReadAsBGGR() throws {
    // 0 red, 1 green, 2 blue, in reading order over a 2 × 2 block.
    let sensors: [Int: [Int]] = [0: [0, 1, 1, 2], 1: [1, 0, 2, 1], 2: [1, 2, 0, 1], 3: [2, 1, 1, 0]]
    let m: [Float] = [1, 2, 3, 4, 5, 6, 7, 8, 9]
    for (pattern, block) in sensors {
        var f = try Btp2Frame(width: 8, height: 8, pattern: 3, black: 0, white: 1, cameraToXYZ: m, gain: 1)
        f.pattern = pattern
        let r = f.readAsBGGR
        #expect(r.pattern == 3 && r.width == 8 && r.height % 2 == 0 && r.height + 2 * r.firstRow == 8)
        // The first column of the matrix is what multiplies the sensels a BGGR reader calls red: those at (1, 1).
        let turned = r.cameraToXYZ == [3, 2, 1, 6, 5, 4, 9, 8, 7]
        #expect(turned || r.cameraToXYZ == m)
        func colour(_ x: Int, _ y: Int) -> Int { block[((y + r.firstRow) % 2) * 2 + x % 2] }
        #expect(colour(1, 0) == 1 && colour(0, 1) == 1, "pattern \(pattern): the greens are not a BGGR frame's")
        #expect(colour(1, 1) == (turned ? 2 : 0), "pattern \(pattern): what is read as red")
        #expect(colour(0, 0) == (turned ? 0 : 2), "pattern \(pattern): what is read as blue")
    }
    #expect(Btp2Frame.reading(pattern: 4) == nil)
}

/// A frame from the camera, whatever its sensor, is a BGGR frame to the video's kernels; a still's is as it came.
@Test func aVideoFrameIsDescribedAsBGGRAtTheDoor() throws {
    let matrix = [Float](arrayLiteral: 1, 2, 3, 4, 5, 6, 7, 8, 9).flatMap { withUnsafeBytes(of: $0.bitPattern.littleEndian) { Array($0) } }
    for pattern in 0...3 {
        let said: [String: Any] = ["ProResRAW_BayerPattern": pattern, "ProResRAW_BlackLevel": 256, "ProResRAW_WhiteLevel": 4095,
                                   "ProResRAW_GainFactor": 1, "ProResRAW_ColorMatrix": Data(matrix)]
        let video = try Btp2Frame(width: 16, height: 12, bytesPerRow: 24, attachments: said)
        #expect(video.pattern == 3 && video.sensorPattern == pattern)
        #expect(video.firstRow == (pattern == 1 || pattern == 2 ? 1 : 0) && video.height == 12 - 2 * video.firstRow)
        let still = try Btp2Frame(width: 16, height: 12, bytesPerRow: 24, attachments: said, stills: true)
        #expect(still.pattern == pattern && still.firstRow == 0 && still.height == 12)
    }
    #expect(throws: (any Error).self) {
        try Btp2Frame(width: 16, height: 12, bytesPerRow: 24, attachments: ["ProResRAW_BayerPattern": 7])
    }
}

/// The front camera's standing frames have rows longer than their sensels (3024 in 4608 bytes, 2026-12-28): read, as
/// long as the row is whole words; a row too short for its sensels is not.
@Test func aFrameWithPaddedRowsIsRead() throws {
    let matrix = [Float](arrayLiteral: 1, 2, 3, 4, 5, 6, 7, 8, 9).flatMap { withUnsafeBytes(of: $0.bitPattern.littleEndian) { Array($0) } }
    let said: [String: Any] = ["ProResRAW_BayerPattern": 0, "ProResRAW_BlackLevel": 256, "ProResRAW_WhiteLevel": 4095,
                               "ProResRAW_GainFactor": 1, "ProResRAW_ColorMatrix": Data(matrix)]
    let f = try Btp2Frame(width: 3024, height: 4224, bytesPerRow: 4608, attachments: said)
    #expect(f.wordsPerRow == 1152 && f.width == 3024 && f.height == 4224 && f.pattern == 3)
    #expect(throws: (any Error).self) { try Btp2Frame(width: 3024, height: 4224, bytesPerRow: 4532, attachments: said) }
    #expect(throws: (any Error).self) { try Btp2Frame(width: 3024, height: 4224, bytesPerRow: 4538, attachments: said) }
}
#endif
