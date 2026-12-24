// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The telephoto's and the ultra wide's sensels start with red, the main camera's with blue (`Btp2Frame.readAsBGGR`).

#if canImport(Metal)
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
#endif
