// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Photo mode's DNG, read back: by a small TIFF reader here (on Linux too), and on Apple platforms by Core Image's
// own RAW decoder, an independent reader, which must see a neutral grey where the mosaic is one.

import Foundation
import Testing
@testable import Still
#if canImport(CoreImage)
import CoreImage
#endif

/// A TIFF's directories, as a reader finds them: enough to check what the writer wrote.
private struct Reader {
    let d: [UInt8]
    init(_ data: Data) { d = Array(data) }

    func u16(_ at: Int) -> Int { Int(d[at]) | Int(d[at + 1]) << 8 }
    func u32(_ at: Int) -> Int { u16(at) | u16(at + 2) << 16 }

    struct Field { let kind: Int; let count: Int; let at: Int }

    func ifd(_ at: Int) -> [Int: Field] {
        var out: [Int: Field] = [:]
        for k in 0..<u16(at) {
            let e = at + 2 + 12 * k
            let (kind, count) = (u16(e + 2), u32(e + 4))
            let size = [1: 1, 2: 1, 3: 2, 4: 4, 5: 8, 10: 8][kind]! * count
            out[u16(e)] = Field(kind: kind, count: count, at: size <= 4 ? e + 8 : u32(e + 8))
        }
        return out
    }

    func ints(_ f: Field?) -> [Int] {
        guard let f else { return [] }
        return (0..<f.count).map { i in
            switch f.kind {
            case 1: Int(d[f.at + i])
            case 3: u16(f.at + 2 * i)
            default: u32(f.at + 4 * i)
            }
        }
    }

    func rationals(_ f: Field?) -> [Double] {
        guard let f else { return [] }
        return (0..<f.count).map { i in
            let (n, den) = (u32(f.at + 8 * i), u32(f.at + 8 * i + 4))
            return f.kind == 10 ? Double(Int32(truncatingIfNeeded: n)) / Double(Int32(truncatingIfNeeded: den)) : Double(n) / Double(den)
        }
    }
}

/// A mosaic of one grey, as a white-balanced sensor sees it: every sensel the same.
private func grey(_ w: Int, _ h: Int, level: Float = 0.18, black: Float = 256, white: Float = 4095) -> MosaicDNG {
    let v = UInt16((black + level * (white - black)).rounded())
    var m = MosaicDNG(width: w, height: h, sensels: [UInt16](repeating: v, count: w * h), pattern: [2, 1, 1, 0],
                      black: black, white: white,
                      cameraToXYZ: [0.4124, 0.3576, 0.1805, 0.2126, 0.7152, 0.0722, 0.0193, 0.1192, 0.9505])
    m.dateTime = "2026:12:13 10:15:30"
    return m
}

@Test func btp2UnpacksAsTheSensorPacks() {
    let w = 16, h = 3
    let sensels = (0..<(w * h)).map { UInt16(($0 * 2731) % 4096) }
    let packed = Btp2.pack(sensels, width: w, height: h)
    #expect(packed.count == w * 3 / 2 * h)
    // The first two sensels: their high bits, then their low bits, the first's in the low half.
    #expect(packed[0] == UInt8(sensels[0] >> 4) && packed[1] == UInt8(sensels[1] >> 4))
    #expect(packed[2] == UInt8(sensels[0] & 0xF) | UInt8(sensels[1] & 0xF) << 4)
    let back = packed.withUnsafeBytes { Btp2.unpack($0, width: w, height: h, bytesPerRow: w * 3 / 2) }
    #expect(back == sensels)
}

@Test func theMosaicIsASubIFDWithItsPatternLevelsAndSensels() throws {
    var m = grey(64, 48)
    m.sensels[0] = 4095
    m.sensels[64 * 48 - 1] = 300
    m.baselineExposure = 1.5
    m.orientation = 6
    let r = Reader(try m.data())
    #expect(r.d[0] == 0x49 && r.u16(2) == 42)
    let ifd0 = r.ifd(r.u32(4))
    #expect(r.ints(ifd0[254]) == [1], "IFD0 is the preview")
    #expect(r.ints(ifd0[50706]) == [1, 7, 1, 0])
    #expect(r.ints(ifd0[274]) == [6])
    #expect(abs(r.rationals(ifd0[50730])[0] - 1.5) < 1e-6)
    #expect(r.rationals(ifd0[50728]) == [1, 1, 1])
    // ColorMatrix1 is the inverse of the frame's camera → XYZ: XYZ's D65 white goes to the camera's (1, 1, 1).
    let cm = r.rationals(ifd0[50721])
    let d65 = [0.9505, 1.0, 1.089]
    for row in 0..<3 {
        let v = (0..<3).reduce(0.0) { $0 + cm[row * 3 + $1] * d65[$1] }
        #expect(abs(v - 1) < 0.01)
    }
    let subs = r.ints(ifd0[330])
    #expect(subs.count == 1, "no depth: one SubIFD")
    let raw = r.ifd(subs[0])
    #expect(r.ints(raw[254]) == [0])
    #expect(r.ints(raw[262]) == [32803])
    #expect(r.ints(raw[256]) == [64] && r.ints(raw[257]) == [48])
    #expect(r.ints(raw[33422]) == [2, 1, 1, 0])
    #expect(r.rationals(raw[50714]) == [256])
    #expect(r.ints(raw[50717]) == [4095])
    let at = r.ints(raw[273])[0]
    #expect(r.ints(raw[279]) == [64 * 48 * 2])
    #expect(r.u16(at) == 4095 && r.u16(at + 2) == m.sensels[1] && r.u16(at + (64 * 48 - 1) * 2) == 300)
    // The preview: 8-bit RGB, a neutral grey where the mosaic is one.
    let pw = r.ints(ifd0[256])[0], ph = r.ints(ifd0[257])[0]
    #expect(pw == 32 && ph == 24)
    let p = r.ints(ifd0[273])[0] + (ph / 2 * pw + pw / 2) * 3
    #expect(abs(Int(r.d[p]) - Int(r.d[p + 1])) <= 2 && abs(Int(r.d[p + 1]) - Int(r.d[p + 2])) <= 2)
}

@Test func theDepthMapIsDNGsOwnInMetres() throws {
    var m = grey(64, 48)
    var metres = [Float](repeating: 2, count: 8 * 6)
    metres[0] = 0.5
    metres[47] = 4.5
    metres[10] = .nan
    metres[11] = 0
    m.depth = DepthMap(width: 8, height: 6, metres: metres)
    let r = Reader(try m.data())
    let ifd0 = r.ifd(r.u32(4))
    #expect(r.ints(ifd0[51177]) == [1], "linear")
    let near = r.rationals(ifd0[51178])[0], far = r.rationals(ifd0[51179])[0]
    #expect(near == 0.5 && far == 4.5, "0 is the nearest depth, 65535 the farthest")
    #expect(r.ints(ifd0[51180]) == [1] && r.ints(ifd0[51181]) == [1])
    let subs = r.ints(ifd0[330])
    #expect(subs.count == 2)
    let depth = r.ifd(subs[1])
    #expect(r.ints(depth[254]) == [8])
    #expect(r.ints(depth[262]) == [51177])
    #expect(r.ints(depth[256]) == [8] && r.ints(depth[257]) == [6])
    let at = r.ints(depth[273])[0]
    func metresAt(_ i: Int) -> Double { near + Double(r.u16(at + 2 * i)) / 65535 * (far - near) }
    #expect(r.u16(at) == 0 && r.u16(at + 47 * 2) == 65535)
    #expect(abs(metresAt(1) - 2) < 0.0001)
    // DNG allows no holes: the two unmeasured samples are estimated from what is around them (2 m, and the 0.5 m corner).
    #expect(abs(metresAt(10) - 2) < 0.15 && abs(metresAt(11) - 2) < 0.15, "holes filled: \(metresAt(10)), \(metresAt(11))")
}

@Test func holesAreFilledFromWhatWasMeasuredAroundThem() throws {
    // A ramp, its middle third unmeasured, and a map with nothing measured at all.
    let w = 30, h = 10
    var metres = (0..<(w * h)).map { Float(1 + Double($0 % w) / 10) }
    for y in 0..<h { for x in 10..<20 { metres[y * w + x] = 0 } }
    let filled = try #require(DepthMap(width: w, height: h, metres: metres).filled())
    #expect(filled.metres.allSatisfy { $0.isFinite && $0 > 0 }, "no holes")
    #expect(filled.metres[5 * w + 3] == metres[5 * w + 3], "measurements kept")
    // Estimates lie between the measurements on either side.
    #expect(filled.metres[(5 * w + 10)...(5 * w + 19)].allSatisfy { (1.85...3.05).contains($0) }, "between 1.9 m and 3 m")
    #expect(DepthMap(width: 4, height: 3, metres: [Float](repeating: 0, count: 12)).filled() == nil)
}

@Test func theDepthIsRegisteredToTheFramesView() throws {
    // The phone's case: a 4:3 depth map (its camera's 4032 × 3024) for a 4224 × 3024 frame, one lens, one focal
    // length: the frame sees 96 pixels more on each side. A depth that grows along the reference's x.
    let kf: [Double] = [3000, 0, 2112, 0, 3000, 1512, 0, 0, 1]
    let kd: [Double] = [3000, 0, 2016, 0, 3000, 1512, 0, 0, 1]
    let (dw, dh) = (320, 240)
    let metres = (0..<(dw * dh)).map { i -> Float in Float(1 + (Double(i % dw) + 0.5) * 4032 / Double(dw) / 4032) }
    let d = DepthMap(width: dw, height: dh, metres: metres)
    let r = d.registered(toFrame: 4224, 3024, frameIntrinsics: kf, intrinsics: kd, reference: (4032, 3024))
    #expect(r.width == 335 && r.height == 240, "the frame's aspect at the map's rows")
    for i in [20, 100, 167, 250, 314] {
        let x = (Double(i) + 0.5) * 4224 / 335
        let want = 1 + (x - 96) / 4032
        #expect(abs(Double(r.metres[120 * 335 + i]) - want) < 0.002, "column \(i): \(r.metres[120 * 335 + i]) for \(want)")
    }
    #expect(r.metres[120 * 335] == 0 && r.metres[120 * 335 + 334] == 0, "the frame's edges are beyond the depth's view")
    // Without intrinsics: the same view, stretched.
    let s = d.registered(toFrame: 4224, 3024, frameIntrinsics: nil, intrinsics: nil, reference: nil)
    #expect(abs(Double(s.metres[0]) - Double(metres[0])) < 0.01 && s.width == 335)
}

@Test func aMosaicOfTheWrongShapeIsRefused() {
    var m = grey(64, 48)
    m.sensels.removeLast()
    #expect(throws: MosaicDNG.Failure.self) { try m.data() }
}

@Test func aShotIsNamedByWhenItWasTaken() throws {
    let utc = try #require(TimeZone(identifier: "UTC"))
    let date = Date(timeIntervalSince1970: 1_797_157_730)  // 2026-12-13 10:28:50 UTC
    #expect(Shot.fileName("main", takenAt: date, timeZone: utc) == "20261213-102850-main.dng")
    #expect(Shot.exifDate(date, timeZone: utc) == "2026:12:13 10:28:50")
    var shot = Shot(taken: "2026-12-13T10:28:50Z", together: .synchronised,
                    cameras: [Shot.Camera(name: "main", file: "20261213-102850-main.dng", width: 4224, height: 3024, time: 1.0)])
    shot.cameras.append(Shot.Camera(name: "ultraWide", file: "20261213-102850-ultraWide.dng", width: 4224, height: 3024, time: 1.001))
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("shot-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try shot.write(dir)
    #expect(try Shot.read(dir) == shot)
    #expect(shot.main?.name == "main")
}

#if canImport(CoreImage)
@Test func coreImagesDecoderOpensItAsANeutralGrey() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("grey-\(UUID().uuidString).dng")
    var m = grey(256, 192)
    var metres = [Float](repeating: 1.5, count: 32 * 24)
    metres[5] = 3
    m.depth = DepthMap(width: 32, height: 24, metres: metres)
    try m.write(to: url)
    let filter = try #require(CIRAWFilter(imageURL: url), "Core Image reads it as a RAW")
    filter.boostAmount = 0
    let image = try #require(filter.outputImage)
    #expect(image.extent.width == 256 && image.extent.height == 192)
    // The middle pixel, linear: neutral.
    let ctx = CIContext(options: [.workingColorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!])
    var px = [Float](repeating: 0, count: 4)
    ctx.render(image, toBitmap: &px, rowBytes: 16, bounds: CGRect(x: 128, y: 96, width: 1, height: 1),
               format: .RGBAf, colorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB))
    #expect(px[1] > 0.02, "not black: \(px)")
    #expect(abs(px[0] - px[1]) / px[1] < 0.05 && abs(px[2] - px[1]) / px[1] < 0.05, "neutral: \(px)")
}
#endif

@Test func aShotOfThreeCamerasIsThreeDNGsTheDepthInTheMains() throws {
    let utc = try #require(TimeZone(identifier: "UTC"))
    let date = Date(timeIntervalSince1970: 1_797_157_730)
    func frame(_ name: String, _ w: Int, _ h: Int, level: UInt16) -> ShotWriter.Frame {
        let packed = Btp2.pack([UInt16](repeating: level, count: w * h), width: w, height: h)
        return ShotWriter.Frame(camera: Shot.Camera(name: name, file: "", width: w, height: h, time: 10),
                                packed: Data(packed), bytesPerRow: w * 3 / 2, pattern: ShotWriter.pattern(bayer: 3)!,
                                black: 256, white: 4095,
                                cameraToXYZ: [0.4124, 0.3576, 0.1805, 0.2126, 0.7152, 0.0722, 0.0193, 0.1192, 0.9505], gain: 2)
    }
    var depth = ShotWriter.Depth(map: DepthMap(width: 4, height: 3, metres: [Float](repeating: 1.2, count: 12)), time: 10.01)
    depth.intrinsics = [100, 0, 2, 0, 100, 1.5, 0, 0, 1]
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("shot-\(UUID().uuidString)")
    let shot = try ShotWriter.write([frame("main", 64, 48, level: 900), frame("ultraWide", 32, 24, level: 700),
                                     frame("telephoto", 32, 24, level: 1100)],
                                    depth: depth, into: dir, date: date, orientation: 6, together: .synchronised, timeZone: utc)
    #expect(shot.together == .synchronised)
    #expect(shot.cameras.map(\.file) == ["20261213-102850-main.dng", "20261213-102850-ultraWide.dng", "20261213-102850-telephoto.dng"])
    #expect(shot.depth?.file == "20261213-102850-main.dng" && shot.depth?.intrinsics?.first == 100)
    #expect(try Shot.read(dir) == shot)
    let main = Reader(try Data(contentsOf: dir.appendingPathComponent(shot.cameras[0].file)))
    let ifd0 = main.ifd(main.u32(4))
    #expect(main.ints(ifd0[330]).count == 2, "the main camera's carries the depth")
    #expect(abs(main.rationals(ifd0[50730])[0] - 1) < 1e-6, "a gain of 2 is a stop")
    #expect(main.ints(ifd0[274]) == [6])
    let raw = main.ifd(main.ints(ifd0[330])[0])
    #expect(main.u16(main.ints(raw[273])[0]) == 900)
    let wide = Reader(try Data(contentsOf: dir.appendingPathComponent(shot.cameras[1].file)))
    #expect(wide.ints(wide.ifd(wide.u32(4))[330]).count == 1)
}

@Test func theTestChartIsAShotTheEditorsDecoderReads() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("chart-\(UUID().uuidString)")
    let shot = try TestChart.shot(into: dir, date: Date(), threeCameras: true, depth: true, width: 256, height: 192)
    #expect(shot.cameras.count == 3 && shot.depth != nil)
    #expect(try Shot.read(dir) == shot)
    #if canImport(CoreImage)
    let url = dir.appendingPathComponent(shot.cameras[0].file)
    let raw = try #require(CIRAWFilter(imageURL: url))
    let image = try #require(raw.outputImage)
    #expect(image.extent.width >= 250)
    #endif
}

@Test func theOtherLensesPatternIsRGGB() {
    // 0 is what the ultra wide and telephoto say (docs/PHOTO-MODE.md).
    #expect(ShotWriter.pattern(bayer: 3) == [2, 1, 1, 0])
    #expect(ShotWriter.pattern(bayer: 0) == [0, 1, 1, 2])
    // CoreVideo's numbers for the other two (docs/SENSORS.md): no camera of ours has given one, and neither is refused.
    #expect(ShotWriter.pattern(bayer: 1) == [1, 0, 2, 1] && ShotWriter.pattern(bayer: 2) == [1, 2, 0, 1])
    #expect(ShotWriter.pattern(bayer: 4) == nil, "no Bayer pattern")
}

@Test func aLongExposureIsItsFramesMeanAndTheirSumsBrightness() throws {
    let w = 8, h = 4
    var stack = Stack(width: w, height: h)
    // Four frames of a flat 100 above a black of 16, one sensel noisy, one clipped in every frame.
    for k in 0..<4 {
        var s = [UInt16](repeating: 116, count: w * h)
        s[3] = UInt16(116 + (k % 2 == 0 ? 5 : -5))
        s[5] = 4095
        let packed = Btp2.pack(s, width: w, height: h)
        packed.withUnsafeBytes { stack.add(packed: $0, bytesPerRow: w * 3 / 2, exposure: 0.25) }
    }
    #expect(stack.count == 4 && stack.seconds == 1)
    let mean = stack.mean16()
    #expect(mean[0] == 116 * 16 && mean[3] == 116 * 16, "the mean, in 16 bits")
    #expect(mean[5] == 4095 * 16, "a highlight clipped in every frame stays at white")
    let dng = stack.dng(pattern: [2, 1, 1, 0], black: 16, white: 4095, cameraToXYZ: [1, 0, 0, 0, 1, 0, 0, 0, 1], gain: 2)
    #expect(dng.black == 256 && dng.white == 65520)
    #expect(abs(dng.baselineExposure - 3) < 1e-6, "the gain's stop and two for four frames")
    // The preview brightens with each frame.
    var one = Stack(width: w, height: h)
    one.add(sensels: [UInt16](repeating: 116, count: w * h), exposure: 0.25)
    let a = one.preview(edge: 4, pattern: [2, 1, 1, 0], black: 16, white: 4095, cameraToXYZ: [1, 0, 0, 0, 1, 0, 0, 0, 1], gain: 1)
    let b = stack.preview(edge: 4, pattern: [2, 1, 1, 0], black: 16, white: 4095, cameraToXYZ: [1, 0, 0, 0, 1, 0, 0, 0, 1], gain: 1)
    #expect(b.rgb[0] > a.rgb[0])
    // And it is a DNG the writer takes.
    #expect(try dng.data().count > w * h * 2)
}
