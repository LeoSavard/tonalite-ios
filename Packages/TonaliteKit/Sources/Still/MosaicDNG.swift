// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The camera's photo as a DNG: the sensor's whole mosaic as it came (the open gate, every sensel, its own black and
// white), its colour as the camera described the frame, a small preview, and the LiDAR's depth map in the same file.
// Tonalité opens it as it opens any RAW, and so does any DNG reader (docs/PHOTO-MODE.md).
//
// Written from the DNG specification 1.7.1 (the depth map's, from 1.5: NewSubfileType 8, PhotometricInterpretation
// 51177, DepthFormat, DepthNear, DepthFar, DepthUnits, DepthMeasureType), TIFF 6.0, TIFF/EP and EXIF 2.32, as Tonalité's linear DNG writer is
// (tonality-editor, crates/raw/src/dng_write.rs, the owner's: its layout, directories first, then the pixels). Plain
// Swift, so it is tested on Linux.
//
// The file's layout: IFD0 is the preview (8-bit RGB, NewSubfileType 1) and carries the camera's colour; its SubIFDs
// are the mosaic (NewSubfileType 0, a colour filter array of 16-bit samples, uncompressed) and, if any, the depth map
// (NewSubfileType 8, 16-bit, linear between DepthNear and DepthFar, in metres).

import Foundation

/// The LiDAR's depth for a photo: metres along the camera's optical axis, registered to the photo's view.
public struct DepthMap: Equatable, Sendable {
    public var width: Int
    public var height: Int
    /// Row-major from the top left, metres; 0 or not finite where the scanner measured nothing (the DNG gets an
    /// estimate there: `filled`).
    public var metres: [Float]

    public init(width: Int, height: Int, metres: [Float]) {
        (self.width, self.height, self.metres) = (width, height, metres)
    }

    /// The nearest and farthest depths measured: the range the file's 16-bit values span.
    public var range: (near: Float, far: Float)? {
        var lo = Float.infinity, hi = -Float.infinity
        for d in metres where d.isFinite && d > 0 { lo = min(lo, d); hi = max(hi, d) }
        return lo <= hi ? (lo, max(hi, lo + 0.001)) : nil
    }
}

public struct MosaicDNG: Sendable {
    public var width: Int
    public var height: Int
    /// The sensels, row-major from the top left.
    public var sensels: [UInt16]
    /// The colour of the 2 × 2 block's four sensels in reading order: 0 red, 1 green, 2 blue (BGGR is [2, 1, 1, 0]).
    public var pattern: [UInt8]
    public var black: Float
    public var white: Float
    /// White-balanced camera RGB → CIE XYZ (D65), row-major: the frame's own matrix.
    public var cameraToXYZ: [Float]
    /// The camera's neutral in the file's RGB; (1, 1, 1) when the frame came white-balanced.
    public var asShotNeutral: [Float] = [1, 1, 1]
    /// Stops the camera would brighten a normal exposure by (its gain factor, in stops).
    public var baselineExposure: Float = 0
    /// TIFF orientation, 1 for none.
    public var orientation: UInt16 = 1
    public var make = "Apple"
    public var model = "iPhone"
    public var software = "Tonalité"
    /// When it was taken, as EXIF writes it ("yyyy:MM:dd HH:mm:ss").
    public var dateTime: String?
    /// How it was taken, for EXIF's own directory (other apps' info panels, the merge's focal length).
    public var exif = Exif()
    public var depth: DepthMap?
    /// The preview's long edge, at most.
    public var previewEdge = 512

    public init(width: Int, height: Int, sensels: [UInt16], pattern: [UInt8], black: Float, white: Float,
                cameraToXYZ: [Float]) {
        (self.width, self.height, self.sensels, self.pattern) = (width, height, sensels, pattern)
        (self.black, self.white, self.cameraToXYZ) = (black, white, cameraToXYZ)
    }

    public enum Failure: Error, Equatable, CustomStringConvertible {
        case shape(String)
        public var description: String {
            switch self { case .shape(let s): s }
        }
    }

    public func write(to url: URL) throws {
        try data().write(to: url, options: .atomic)
    }

    /// The whole file.
    public func data() throws -> Data {
        guard width >= 2, height >= 2, width % 2 == 0, height % 2 == 0, sensels.count == width * height else {
            throw Failure.shape("\(width) × \(height) with \(sensels.count) sensels is not a mosaic of whole 2 × 2 blocks")
        }
        guard pattern.count == 4, pattern.allSatisfy({ $0 <= 2 }) else { throw Failure.shape("the pattern is four colours, 0 to 2") }
        guard cameraToXYZ.count == 9, asShotNeutral.count == 3 else { throw Failure.shape("a 3 × 3 matrix and three neutrals") }
        if let d = depth, d.metres.count != d.width * d.height || d.width < 1 || d.height < 1 {
            throw Failure.shape("the depth map is \(d.width) × \(d.height) with \(d.metres.count) values")
        }

        let preview = previewPixels()
        // The sensels' bytes, the low one first, written in place: appended a byte at a time (Foundation's call for
        // each), a frame of 12.8 million sensels took seconds, and a burst has eight.
        var raw = Data(count: sensels.count * 2)
        raw.withUnsafeMutableBytes { bytes in
            let out = bytes.bindMemory(to: UInt8.self)
            sensels.withUnsafeBufferPointer { p in
                for i in 0..<p.count {
                    out[2 * i] = UInt8(truncatingIfNeeded: p[i])
                    out[2 * i + 1] = UInt8(truncatingIfNeeded: p[i] >> 8)
                }
            }
        }
        // DNG allows no holes in a depth map: where nothing was measured, an estimate (DepthRegister.swift). 0 is then
        // DepthNear, the nearest depth, and 65535 DepthFar, the farthest.
        let depthBytes = depth.flatMap { $0.filled() }.flatMap { d in d.range.map { r in (d, r, Self.depthSamples(d, r)) } }

        // IFD0: the preview, and what describes the whole photo.
        var ifd0: [TIFF.Entry] = [
            .long(254, [1]),
            .long(256, [UInt32(preview.width)]),
            .long(257, [UInt32(preview.height)]),
            .short(258, [8, 8, 8]),
            .short(259, [1]),
            .short(262, [2]),
            .ascii(271, make),
            .ascii(272, model),
            .long(273, [0]),                       // StripOffsets, placed below
            .short(274, [min(max(orientation, 1), 8)]),
            .short(277, [3]),
            .long(278, [UInt32(preview.height)]),
            .long(279, [UInt32(preview.rgb.count)]),
            .short(284, [1]),
            .ascii(305, software),
            .long(330, depthBytes == nil ? [0] : [0, 0]),  // SubIFDs, placed below
            .bytes(50706, [1, 7, 1, 0]),           // DNGVersion: written to DNG 1.7.1.0
            .bytes(50707, [1, 2, 0, 0]),           // DNGBackwardVersion: 1.2 for PreviewColorSpace (DNG 1.7.1, Appendix A)
            .ascii(50708, "\(make) \(model)"),
            .srational(50721, Self.inverse(cameraToXYZ).map(Double.init)),
            .rational(50728, asShotNeutral.map(Double.init)),
            .srational(50730, [Double(baselineExposure)]),
            .short(50778, [21]),                   // CalibrationIlluminant1: D65
            TIFF.Entry.previewSRGB,
        ] + TIFF.Entry.resolution
        if let dateTime { ifd0.append(.ascii(306, dateTime)) }
        let exifEntries = exif.entries(dateTime: dateTime)
        if !exifEntries.isEmpty { ifd0.append(.long(34665, [0])) }   // ExifIFD, placed below
        if let (_, range, _) = depthBytes {
            ifd0 += [
                .short(51177, [1]),                // DepthFormat: linear
                .rational(51178, [Double(range.near)]),
                .rational(51179, [Double(range.far)]),
                .short(51180, [1]),                // DepthUnits: metres
                .short(51181, [1]),                // DepthMeasureType: along the optical axis
            ]
        }

        // The mosaic.
        let mosaic: [TIFF.Entry] = [
            .long(254, [0]),
            .long(256, [UInt32(width)]),
            .long(257, [UInt32(height)]),
            .short(258, [16]),
            .short(259, [1]),
            .short(262, [32803]),
            .long(273, [0]),
            .short(277, [1]),
            .long(278, [UInt32(height)]),
            .long(279, [UInt32(raw.count)]),
            .short(284, [1]),
            .short(33421, [2, 2]),                 // CFARepeatPatternDim
            .bytes(33422, pattern),                // CFAPattern
            .bytes(50710, [0, 1, 2]),              // CFAPlaneColor
            .short(50711, [1]),                    // CFALayout: rectangular
            .short(50713, [1, 1]),                 // BlackLevelRepeatDim
            .rational(50714, [Double(black)]),
            .long(50717, [UInt32(white.rounded())]),
            .long(50719, [0, 0]),                  // DefaultCropOrigin: the whole open gate
            .long(50720, [UInt32(width), UInt32(height)]),
        ] + TIFF.Entry.resolution

        var ifds = [TIFF.IFD(entries: ifd0, pixels: preview.rgb), TIFF.IFD(entries: mosaic, pixels: raw)]
        if let (d, _, samples) = depthBytes {
            ifds.append(TIFF.IFD(entries: [
                .long(254, [8]),
                .long(256, [UInt32(d.width)]),
                .long(257, [UInt32(d.height)]),
                .short(258, [16]),
                .short(259, [1]),
                .short(262, [51177]),              // Depth Map
                .long(273, [0]),
                .short(277, [1]),
                .long(278, [UInt32(d.height)]),
                .long(279, [UInt32(samples.count)]),
                .short(284, [1]),
            ] + TIFF.Entry.resolution, pixels: samples))
        }
        let subIFDs = ifds.count - 1
        if !exifEntries.isEmpty { ifds.append(TIFF.IFD(entries: exifEntries, pixels: Data())) }
        return TIFF.file(ifds) { offsets in
            // IFD0's SubIFDs: the mosaic and the depth; then EXIF's directory, last.
            var links: [TIFF.Entry] = [.long(330, offsets[1...subIFDs].map(UInt32.init))]
            if !exifEntries.isEmpty { links.append(.long(34665, [UInt32(offsets[subIFDs + 1])])) }
            return [0: links]
        }
    }

    /// EXIF's own directory: what the camera said of the exposure and the lens.
    public struct Exif: Sendable, Equatable {
        public var exposureSeconds: Double?
        public var iso: Double?
        public var focalLength: Double?
        public var focalLength35: Double?

        public init() {}

        func entries(dateTime: String?) -> [TIFF.Entry] {
            var e: [TIFF.Entry] = []
            if let s = exposureSeconds, s > 0 { e.append(.rational(33434, [s])) }
            if let iso, iso > 0 { e.append(.short(34855, [UInt16(min(iso, 65535).rounded())])) }
            if !e.isEmpty || focalLength != nil || focalLength35 != nil, let dateTime { e.append(.ascii(36867, dateTime)) }
            if let f = focalLength, f > 0 { e.append(.rational(37386, [f])) }
            if let f = focalLength35, f > 0 { e.append(.short(41989, [UInt16(min(f, 65535).rounded())])) }
            // ExifVersion, which EXIF 2.32 makes mandatory in its directory.
            if !e.isEmpty { e.append(.undefined(36864, Array("0232".utf8))) }
            return e
        }
    }

    /// The depth (with no holes: `filled`) as 16-bit samples, linear from `near` (0) to `far` (65535).
    static func depthSamples(_ d: DepthMap, _ range: (near: Float, far: Float)) -> Data {
        var out = Data(capacity: d.metres.count * 2)
        let span = range.far - range.near
        for m in d.metres {
            let v = UInt16(max(0, min(65535, ((m - range.near) / span * 65535).rounded())))
            out.append(UInt8(v & 0xFF)); out.append(UInt8(v >> 8))
        }
        return out
    }

    /// A small sRGB picture of it, `edge` pixels on the long side at most, as the sensor reads (not turned).
    public func thumbnail(edge: Int) -> (width: Int, height: Int, rgb: Data) {
        var d = self
        d.previewEdge = edge
        return d.previewPixels()
    }

    /// A small picture of the photo, for a file browser: each block's red, mean green and blue, at the camera's
    /// gain, into sRGB. Not the develop: no demosaic, no tone curve beyond sRGB's.
    func previewPixels() -> (width: Int, height: Int, rgb: Data) {
        let blocksW = width / 2, blocksH = height / 2
        let step = max(1, Int((Double(max(blocksW, blocksH)) / Double(max(previewEdge, 16))).rounded(.up)))
        let pw = max(1, blocksW / step), ph = max(1, blocksH / step)
        let toSRGB: [Float] = [3.2406, -1.5372, -0.4986, -0.9689, 1.8758, 0.0415, 0.0557, -0.2040, 1.0570]
        let m = Self.multiply(toSRGB, cameraToXYZ)
        let scale = pow(2, baselineExposure) / max(white - black, 1)
        var out = [UInt8](repeating: 0, count: pw * ph * 3)
        do {
            for y in 0..<ph {
                for x in 0..<pw {
                    var c: [Float] = [0, 0, 0], n: [Float] = [0, 0, 0]
                    let bx = x * step * 2, by = y * step * 2
                    for k in 0..<4 {
                        let v = Float(sensels[(by + k / 2) * width + bx + k % 2]) - black
                        let colour = Int(pattern[k])
                        c[colour] += v; n[colour] += 1
                    }
                    let cam = (0..<3).map { i in c[i] / max(n[i], 1) * scale / max(asShotNeutral[i], 1e-6) }
                    for i in 0..<3 {
                        let lin = max(0, min(1, m[i * 3] * cam[0] + m[i * 3 + 1] * cam[1] + m[i * 3 + 2] * cam[2]))
                        let s = lin <= 0.0031308 ? 12.92 * lin : 1.055 * pow(lin, 1 / 2.4) - 0.055
                        out[(y * pw + x) * 3 + i] = UInt8((s * 255).rounded())
                    }
                }
            }
        }
        return (pw, ph, Data(out))
    }

    public static func multiply(_ a: [Float], _ b: [Float]) -> [Float] {
        var out = [Float](repeating: 0, count: 9)
        for r in 0..<3 {
            for c in 0..<3 {
                var v: Float = 0
                for k in 0..<3 { v += a[r * 3 + k] * b[k * 3 + c] }
                out[r * 3 + c] = v
            }
        }
        return out
    }

    /// The inverse of a 3 × 3 matrix: DNG's ColorMatrix goes from XYZ to the camera.
    public static func inverse(_ m: [Float]) -> [Float] {
        let (a, b, c, d, e, f, g, h, i) = (m[0], m[1], m[2], m[3], m[4], m[5], m[6], m[7], m[8])
        let det = a * (e * i - f * h) - b * (d * i - f * g) + c * (d * h - e * g)
        guard abs(det) > 1e-12 else { return [1, 0, 0, 0, 1, 0, 0, 0, 1] }
        return [e * i - f * h, c * h - b * i, b * f - c * e,
                f * g - d * i, a * i - c * g, c * d - a * f,
                d * h - e * g, b * g - a * h, a * e - b * d].map { $0 / det }
    }
}

/// The iPhone's 'btp2' frames: 12-bit sensels, two in three bytes, the first's bits 11–4, the second's, then their
/// bits 3–0, the first's in the low half (tonality-nle's docs/research/OPEN-GATE.md, "The frames: format").
public enum Btp2 {
    /// The sensels of `height` rows of `bytesPerRow` bytes, `width` of them a row.
    public static func unpack(_ bytes: UnsafeRawBufferPointer, width: Int, height: Int, bytesPerRow: Int) -> [UInt16] {
        var out = [UInt16](repeating: 0, count: width * height)
        out.withUnsafeMutableBufferPointer { o in
            for y in 0..<height {
                let row = y * bytesPerRow
                for x in stride(from: 0, to: width - 1, by: 2) {
                    let i = row + x / 2 * 3
                    let lo = UInt16(bytes[i + 2])
                    o[y * width + x] = UInt16(bytes[i]) << 4 | (lo & 0xF)
                    o[y * width + x + 1] = UInt16(bytes[i + 1]) << 4 | (lo >> 4)
                }
            }
        }
        return out
    }

    /// The other way, for tests and stand-ins.
    public static func pack(_ sensels: [UInt16], width: Int, height: Int) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: width * 3 / 2 * height)
        for y in 0..<height {
            for x in stride(from: 0, to: width - 1, by: 2) {
                let a = sensels[y * width + x], b = sensels[y * width + x + 1]
                let i = y * width * 3 / 2 + x / 2 * 3
                out[i] = UInt8(a >> 4 & 0xFF)
                out[i + 1] = UInt8(b >> 4 & 0xFF)
                out[i + 2] = UInt8(a & 0xF) | UInt8(b & 0xF) << 4
            }
        }
        return out
    }
}
