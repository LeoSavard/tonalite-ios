// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The DNGs Tonalité's server decodes itself, as linear RGB (tonality-editor, crates/raw/src/linear_dng.rs:
// `layout`, `decodable` and `is_supported`, translated): Apple's ProRAW, Lightroom's merges, Tonalité's own. Those
// keep the BaselineExposure they state in Tonalité's rendering; every other RAW, the server reads through LibRaw
// and gives Tonalité's stand-in (`ImageDecoder.standInBaselineEV`).

import Foundation

enum LinearDNG {
    /// The BaselineExposure (DNG tag 50730) of a linear DNG the server decodes itself, in stops, when it states a
    /// finite one within ±8; nil for any other file, or one that states none.
    static func baselineExposure(_ url: URL) -> Double? {
        // The IFDs sit near the start in every DNG seen; the tile data is what's large (the server reads 1 MiB too).
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: 1 << 20), let tiff = Tiff(Array(head)),
              let ifd0 = tiff.ifd(at: tiff.u32(4)), ifd0[50706] != nil,  // DNGVersion: a DNG, whatever its name
              let main = tiff.main(ifd0), decodable(main),
              let ev = ifd0[50730]?.first, ev.isFinite, abs(ev) <= 8
        else { return nil }
        return ev
    }

    /// The BaselineExposure any DNG states, a mosaic's too, in stops, when it is finite and within ±8.
    static func statedBaselineExposure(_ url: URL) -> Double? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: 1 << 20), let tiff = Tiff(Array(head)),
              let ifd0 = tiff.ifd(at: tiff.u32(4)), ifd0[50706] != nil,
              let ev = ifd0[50730]?.first, ev.isFinite, abs(ev) <= 8
        else { return nil }
        return ev
    }

    /// Linear RGB the server decodes: JPEG XL tiles, or float samples in Deflate tiles.
    static func decodable(_ main: [UInt16: [Double]]) -> Bool {
        guard main[262]?.first == 34892 else { return false }  // PhotometricInterpretation: LinearRaw
        switch main[259]?.first {
        case 52546: return true                                 // JPEG XL
        case 8, 32946: return main[339]?.first == 3             // Deflate, with float samples
        default: return false
        }
    }

    /// Just enough of TIFF to find the full-resolution image and read a few numeric tags.
    struct Tiff {
        let d: [UInt8]
        let le: Bool

        init?(_ d: [UInt8]) {
            guard d.count >= 8 else { return nil }
            switch (d[0], d[1]) {
            case (0x49, 0x49): le = true
            case (0x4D, 0x4D): le = false
            default: return nil
            }
            self.d = d
            guard u16(2) == 42 else { return nil }
        }

        func u16(_ at: Int) -> Int? {
            guard at >= 0, at + 2 <= d.count else { return nil }
            let (a, b) = (Int(d[at]), Int(d[at + 1]))
            return le ? a | b << 8 : a << 8 | b
        }

        func u32(_ at: Int) -> Int? {
            guard let a = u16(at), let b = u16(at + 2) else { return nil }
            return le ? a | b << 16 : a << 16 | b
        }

        /// The IFD at `at`: each tag's numeric values (BYTE, SHORT, LONG, IFD, RATIONAL and SRATIONAL; others empty).
        func ifd(at: Int?) -> [UInt16: [Double]]? {
            guard let at, let n = u16(at) else { return nil }
            var tags: [UInt16: [Double]] = [:]
            for i in 0..<n {
                let e = at + 2 + 12 * i
                guard let tag = u16(e), let type = u16(e + 2), let count = u32(e + 4) else { return nil }
                let size = [1: 1, 3: 2, 4: 4, 13: 4, 5: 8, 10: 8][type] ?? 0
                guard size > 0, count <= 1 << 16 else { tags[UInt16(tag)] = []; continue }
                let base = size * count <= 4 ? e + 8 : (u32(e + 8) ?? -1)
                var values: [Double] = []
                for k in 0..<count {
                    let p = base + size * k
                    switch type {
                    case 1: if p >= 0, p < d.count { values.append(Double(d[p])) }
                    case 3: if let v = u16(p) { values.append(Double(v)) }
                    case 4, 13: if let v = u32(p) { values.append(Double(v)) }
                    case 5: if let a = u32(p), let b = u32(p + 4), b != 0 { values.append(Double(a) / Double(b)) }
                    default:  // 10, SRATIONAL
                        if let a = u32(p), let b = u32(p + 4), b != 0 {
                            values.append(Double(Int32(truncatingIfNeeded: a)) / Double(Int32(truncatingIfNeeded: b)))
                        }
                    }
                }
                tags[UInt16(tag)] = values
            }
            return tags
        }

        /// The full-resolution image (NewSubfileType 0): IFD0 itself when it holds tiles, else the first such SubIFD.
        func main(_ ifd0: [UInt16: [Double]]) -> [UInt16: [Double]]? {
            mainOffset(ifd0).flatMap { ifd(at: $0) }
        }

        /// Where the full-resolution image's IFD sits (`main`), given IFD0 and its own offset.
        func mainOffset(_ ifd0: [UInt16: [Double]], ifd0At: Int? = nil) -> Int? {
            func full(_ t: [UInt16: [Double]]) -> Bool { (t[254]?.first ?? 0) == 0 }
            if full(ifd0), ifd0[324] != nil || ifd0[273] != nil { return ifd0At ?? u32(4) }
            return (ifd0[330] ?? []).lazy.map { Int($0) }.first { ifd(at: $0).map(full) ?? false }
        }

        /// One tag's bytes in the IFD at `at`, for a BYTE or UNDEFINED entry (an opcode list): where they are in
        /// the file and how many, so a caller can read past what it holds of the file.
        func bytesEntry(_ tag: Int, at: Int?) -> (offset: Int, count: Int)? {
            guard let at, let n = u16(at) else { return nil }
            for i in 0..<n {
                let e = at + 2 + 12 * i
                guard let t = u16(e), let type = u16(e + 2), let count = u32(e + 4) else { return nil }
                guard t == tag else { continue }
                guard type == 1 || type == 7, count > 0 else { return nil }
                return (count <= 4 ? e + 8 : (u32(e + 8) ?? -1), count)
            }
            return nil
        }
    }
}
