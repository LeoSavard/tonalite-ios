// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios (from Tonalité NLE's NLEKit)
//
// The grey map at full size, and the colour beside it (docs/research/OPEN-GATE.md, "A grey map at full size"). Every
// sensel is read as grey, its value times its colour's correction (`shaders/raw/grey.wgsl`): for a subject that is
// mostly grey, a picture of the sensor's full size in which each pixel is one measurement, with nothing interpolated.
// The colour is the half size's, a pixel for each 2 × 2 block.
//
//   corrections   estimated from the subject, from the blocks that look grey in a frame a second of the take's first
//                 ten (`GreyCorrections`), and kept beside the take as `grey.json`, where they may be changed by hand
//   maps          for a program to measure: `grey/frameNNNNN.png`, 16-bit linear grey of the whole sensor, and
//                 `colour/frameNNNNN.png`, 16-bit linear camera RGB at half size, with `maps.json` (`GreyMaps.writeTake`)
//   picture       to look at: the grey given the colour, as HLG (RawDeveloper's `combined` size; `grey` without colour)
//
// The pixels are all the WGSL's; what is done here is arithmetic on a few thousand tiles' sums, and file writing.

#if canImport(Metal)  // the GPU and the camera: Apple's platforms only; on Linux this compiles to nothing (docs/CI.md)
import AVFoundation
import CoreGraphics
import CoreVideo
import Foundation
import ImageIO
import Metal
import Video
import MetalKernels
import RawIngest
import UniformTypeIdentifiers

/// Each colour's correction for the grey map, as estimated from a take or written by hand: `grey.json` beside it.
public struct GreyCorrections: Codable, Sendable, Equatable {
    public static let fileName = "grey.json"
    /// What a corrected sensel is multiplied by, in the order a BGGR block's sensels lie: blue, the green of the
    /// even rows, the green of the odd rows, red. The greens' mean stays where it was.
    public var gains: [Float]
    public var order = "blue, the green of the even rows, the green of the odd rows, red"
    /// The frames they were estimated from (empty when written by hand).
    public var frames: [Int] = []
    /// Tiles of 16 × 16 blocks in each frame, and those with enough blocks that look grey to count (a quarter).
    public var tiles = 0
    public var tilesUsed = 0
    public var blocksUsed = 0
    /// The middle half of the tiles' ratios, colour by colour: how far the subject is from one grey.
    public var spread: [[Float]] = []
    public var note = ""

    public init(gains: [Float] = [1, 1, 1, 1]) { self.gains = gains }

    /// Read leniently: a file written by hand needs only its gains (as `nle-develop` reads it).
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        gains = try c.decode([Float].self, forKey: .gains)
        order = try c.decodeIfPresent(String.self, forKey: .order) ?? order
        frames = try c.decodeIfPresent([Int].self, forKey: .frames) ?? []
        tiles = try c.decodeIfPresent(Int.self, forKey: .tiles) ?? 0
        tilesUsed = try c.decodeIfPresent(Int.self, forKey: .tilesUsed) ?? 0
        blocksUsed = try c.decodeIfPresent(Int.self, forKey: .blocksUsed) ?? 0
        spread = try c.decodeIfPresent([[Float]].self, forKey: .spread) ?? []
        note = try c.decodeIfPresent(String.self, forKey: .note) ?? ""
    }

    /// A tile counts with at least this many blocks that look grey…
    public static let tileMinimum: Float = 64
    /// …and the estimate with at least this many tiles; else the corrections are 1.
    public static let tilesMinimum = 16

    /// The corrections from the tiles' sums of their grey blocks' sensels (blue, even green, odd green, red) and
    /// their counts, added up over `frames`: for each colour, the median over the tiles of the greens' mean over its
    /// own. `nle-develop` estimates them the same way (crates/nle-develop, `grey.rs`).
    public static func estimate(sums: [SIMD4<Float>], counts: [Float], frames: [Int], tiles: Int) -> GreyCorrections {
        var ratios: [[Float]] = [[], [], [], []]
        var blocks = 0
        for (s, n) in zip(sums, counts) where n >= tileMinimum {
            let m = s / n
            let green = 0.5 * (m.y + m.z)
            guard m.x > 0, m.y > 0, m.z > 0, m.w > 0 else { continue }
            for c in 0..<4 { ratios[c].append(green / m[c]) }
            blocks += Int(n)
        }
        var out = GreyCorrections()
        (out.frames, out.tiles, out.tilesUsed, out.blocksUsed) = (frames, tiles, ratios[0].count, blocks)
        guard ratios[0].count >= tilesMinimum else {
            out.note = "too few tiles look grey (\(ratios[0].count), \(tilesMinimum) wanted): no correction"
            return out
        }
        func quantile(_ v: [Float], _ q: Double) -> Float {
            let s = v.sorted()
            let x = q * Double(s.count - 1)
            let i = Int(x.rounded(.down)), f = Float(x - Double(i))
            return i + 1 < s.count ? s[i] * (1 - f) + s[i + 1] * f : s[i]
        }
        out.gains = ratios.map { quantile($0, 0.5) }
        out.spread = ratios.map { [quantile($0, 0.25), quantile($0, 0.75)] }
        out.note = "estimated from the blocks that look grey: none near black or clipped, red and blue within 1.5 times their greens"
        return out
    }

    public static func read(_ take: URL) -> GreyCorrections? {
        guard let data = try? Data(contentsOf: take.appendingPathComponent(fileName)),
              let c = try? JSONDecoder().decode(GreyCorrections.self, from: data), c.gains.count == 4 else { return nil }
        return c
    }

    public func write(_ take: URL) throws {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        try e.encode(self).write(to: take.appendingPathComponent(Self.fileName))
    }

    /// The take's corrections: its `grey.json`, else estimated from its mosaic and written there.
    public static func of(take: URL, kernels: Kernels) throws -> GreyCorrections {
        if let c = read(take) { return c }
        let c = try estimate(take: take, kernels: kernels)
        try? c.write(take)
        return c
    }

    /// Estimated from a take's mosaic: a frame a second of its first ten.
    public static func estimate(take: URL, kernels: Kernels) throws -> GreyCorrections {
        let layout = try MosaicLayout.read(take)
        let frame = try GreyMaps.description(layout: layout)
        let maps = try GreyMaps(kernels: kernels, frame: frame)
        let params = layout.params()
        var sums = [SIMD4<Float>](repeating: .zero, count: maps.tiles.0 * maps.tiles.1)
        var counts = [Float](repeating: 0, count: sums.count)
        var used: [Int] = []
        let every = max(layout.fps, 1)
        try GreyMaps.frames(of: take, until: 10 * every) { n, _, pb in
            guard n % every == 0 else { return true }
            let src = try Biplanar.planes(of: pb, device: kernels.device)
            let (s, c) = try maps.stats(.mosaic(luma: src.luma, chroma: src.chroma, params: params))
            for i in s.indices { sums[i] += s[i]; counts[i] += c[i] }
            used.append(n)
            return true
        }
        return estimate(sums: sums, counts: counts, frames: used, tiles: sums.count)
    }
}

/// The grey map's GPU work for frames of one description: the map, the colour beside it, and the statistics its
/// corrections are estimated from. The input is a 'btp2' frame or a take's mosaic (`RawDeveloper.Input`), at the levels
/// of `frame`.
public final class GreyMaps {
    public let kernels: Kernels
    public var frame: Btp2Frame
    public var gains: [Float] = [1, 1, 1, 1]
    /// The colour's red and blue brought to the middle of their block.
    public var aligned = true
    /// Each sensel also corrected by the half size's colour where it lies (`GreyParams.local`). Off here, where the
    /// map is measured against the mosaic (MosaicQuality); a take's maps have it on (`writeTake`).
    public var local = false
    /// Tiles of 16 × 16 blocks across and down the frame.
    public let tiles: (Int, Int)
    private let sums: MTLTexture
    private let counts: MTLTexture

    public static let kernelNames = ["btp2_grey", "mosaic_grey", "btp2_colour", "mosaic_colour", "btp2_grey_stats", "mosaic_grey_stats"]

    public init(kernels: Kernels, frame: Btp2Frame) throws {
        (self.kernels, self.frame) = (kernels, frame)
        tiles = ((frame.width / 2 + 15) / 16, (frame.height / 2 + 15) / 16)
        sums = try Self.texture(kernels.device, .rgba32Float, tiles.0, tiles.1)
        counts = try Self.texture(kernels.device, .r32Float, tiles.0, tiles.1)
    }

    /// A take's frames as the develop reads them: the camera's levels at the layout's `developScale`.
    public static func description(layout: MosaicLayout) throws -> Btp2Frame {
        let s = layout.developScale
        return try Btp2Frame(width: layout.sensorWidth, height: layout.sensorHeight, pattern: layout.pattern,
                             black: layout.black * s, white: layout.white * s, cameraToXYZ: [1, 0, 0, 0, 1, 0, 0, 0, 1], gain: 1)
    }

    private var params: Uniform { RawDeveloper.greyParams(frame: frame, gains: gains, aligned: aligned, local: local) }

    private func dispatch(_ cmd: MTLCommandBuffer, _ input: RawDeveloper.Input, _ kernel: String, _ outputs: [MTLTexture], grid: (Int, Int)) {
        guard let enc = cmd.makeComputeCommandEncoder() else { return }
        switch input {
        case .btp2(let words):
            kernels.dispatch("btp2_" + kernel, enc, uniforms: [params], textures: [words] + outputs, grid: grid)
        case .mosaic(let luma, let chroma, let mosaic):
            kernels.dispatch("mosaic_" + kernel, enc, uniforms: [mosaic, params], textures: [luma, chroma] + outputs, grid: grid)
        case .sensels:
            preconditionFailure("the grey reads a 'btp2' frame or a take's mosaic")
        }
        enc.endEncoding()
    }

    private var blocks: (Int, Int) { (frame.width / 2, frame.height / 2) }

    /// The grey map into `dst`: 16-bit (`r16Uint`), the sensor's size.
    public func encodeGrey(_ cmd: MTLCommandBuffer, _ input: RawDeveloper.Input, into dst: MTLTexture) {
        precondition(dst.width >= frame.width && dst.height >= frame.height, "the grey map is the sensor's size")
        dispatch(cmd, input, "grey", [dst], grid: blocks)
    }

    /// The colour map into `dst`: 16-bit RGBA (`rgba16Uint`), half the sensor's size.
    public func encodeColour(_ cmd: MTLCommandBuffer, _ input: RawDeveloper.Input, into dst: MTLTexture) {
        precondition(dst.width >= frame.width / 2 && dst.height >= frame.height / 2, "the colour map is half the sensor's size")
        dispatch(cmd, input, "colour", [dst], grid: blocks)
    }

    /// Each tile's sums of the sensels of its blocks that look grey, and their counts, row by row; it waits for the
    /// GPU.
    public func stats(_ input: RawDeveloper.Input) throws -> ([SIMD4<Float>], [Float]) {
        guard let cmd = kernels.queue.makeCommandBuffer() else { throw SetupError("no command buffer") }
        // One workgroup a tile: the grid is the tiles' invocations.
        dispatch(cmd, input, "grey_stats", [sums, counts], grid: (tiles.0 * 16, tiles.1 * 16))
        Self.synchronize(cmd, [sums, counts])
        try kernels.check()
        cmd.commit()
        cmd.waitUntilCompleted()
        if let e = cmd.error { throw SetupError("GPU: \(e)") }
        let n = tiles.0 * tiles.1
        var s = [SIMD4<Float>](repeating: .zero, count: n)
        var c = [Float](repeating: 0, count: n)
        s.withUnsafeMutableBytes { sums.getBytes($0.baseAddress!, bytesPerRow: tiles.0 * 16, from: MTLRegionMake2D(0, 0, tiles.0, tiles.1), mipmapLevel: 0) }
        c.withUnsafeMutableBytes { counts.getBytes($0.baseAddress!, bytesPerRow: tiles.0 * 4, from: MTLRegionMake2D(0, 0, tiles.0, tiles.1), mipmapLevel: 0) }
        return (s, c)
    }

    /// A texture the CPU can read once the GPU is done (`synchronize` on a Mac).
    public static func texture(_ device: MTLDevice, _ format: MTLPixelFormat, _ w: Int, _ h: Int) throws -> MTLTexture {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: w, height: h, mipmapped: false)
        d.usage = [.shaderRead, .shaderWrite]
        #if os(macOS)
        d.storageMode = .managed
        #else
        d.storageMode = .shared
        #endif
        guard let t = device.makeTexture(descriptor: d) else { throw SetupError("no \(w)×\(h) texture") }
        return t
    }

    /// On a Mac, the GPU's writes to managed textures brought back for the CPU.
    public static func synchronize(_ cmd: MTLCommandBuffer, _ textures: [MTLTexture]) {
        #if os(macOS)
        if let blit = cmd.makeBlitCommandEncoder() {
            for t in textures { blit.synchronize(resource: t) }
            blit.endEncoding()
        }
        #endif
    }

    /// A 16-bit texture's values, row by row (`r16Uint`: one a texel; `rgba16Uint`: four).
    public static func values(_ t: MTLTexture, channels: Int) -> [UInt16] {
        var out = [UInt16](repeating: 0, count: t.width * t.height * channels)
        out.withUnsafeMutableBytes {
            t.getBytes($0.baseAddress!, bytesPerRow: t.width * channels * 2, from: MTLRegionMake2D(0, 0, t.width, t.height), mipmapLevel: 0)
        }
        return out
    }

    /// 16-bit values as a PNG: one channel (linear grey) or four (RGBA, the colour map's camera RGB tagged as linear;
    /// alpha is dropped by most readers' defaults, and is always 65535).
    public static func writePNG(_ values: [UInt16], width: Int, height: Int, channels: Int, to url: URL) throws {
        precondition(values.count == width * height * channels && (channels == 1 || channels == 4))
        let space = channels == 1 ? CGColorSpace(name: CGColorSpace.linearGray)! : CGColorSpace(name: CGColorSpace.linearSRGB)!
        let info = CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder16Little.rawValue
                                | (channels == 1 ? CGImageAlphaInfo.none.rawValue : CGImageAlphaInfo.noneSkipLast.rawValue))
        let data = values.withUnsafeBytes { Data($0) }
        guard let provider = CGDataProvider(data: data as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 16, bitsPerPixel: 16 * channels,
                                  bytesPerRow: width * channels * 2, space: space, bitmapInfo: info, provider: provider,
                                  decode: nil, shouldInterpolate: false, intent: .defaultIntent),
              let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { throw SetupError("cannot write \(url.lastPathComponent)") }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { throw SetupError("cannot write \(url.lastPathComponent)") }
    }

    /// A take's mosaic decoded frame by frame, in order, as the develop reads it: `body` is given each frame's number,
    /// its time from the first and its planes, until it returns false or `until` frames have been read.
    public static func frames(of take: URL, until: Int = .max, _ body: (Int, Double, CVPixelBuffer) throws -> Bool) throws {
        let layout = try MosaicLayout.read(take)
        let asset = MosaicLayout.asset(layout.movieURL(take))
        guard let track = try awaitValue({ try await asset.loadTracks(withMediaType: .video) }).first else {
            throw SetupError("\(layout.movieName) has no video")
        }
        let reader = try AVAssetReader(asset: asset)
        let out = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: layout.movieChroma.pixelFormat,
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
        ])
        out.alwaysCopiesSampleData = false
        reader.add(out)
        guard reader.startReading() else { throw SetupError("reader: \(String(describing: reader.error))") }
        defer { reader.cancelReading() }
        var n = 0, firstPts: CMTime?
        while n < until, let sb = out.copyNextSampleBuffer() {
            guard let pb = CMSampleBufferGetImageBuffer(sb) else { continue }
            let pts = CMSampleBufferGetPresentationTimeStamp(sb)
            if firstPts == nil { firstPts = pts }
            guard try body(n, CMTimeGetSeconds(CMTimeSubtract(pts, firstPts!)), pb) else { break }
            n += 1
        }
        if reader.status == .failed { throw SetupError("reader: \(String(describing: reader.error))") }
    }

    /// A take's maps, for a program to measure (`grey/`, `colour/` and `maps.json` under `out`, the take's folder by
    /// default): every `every`th frame, `limit` at most, with the take's corrections (`GreyCorrections.of`).
    /// `progress` is told each frame written and stops the work by returning false. Not for the main thread.
    @discardableResult
    public static func writeTake(_ take: URL, kernels: Kernels, out: URL? = nil, every: Int = 1, limit: Int = .max,
                                 aligned: Bool = true, local: Bool = true, progress: (Int) -> Bool = { _ in true }) throws -> [String: Any] {
        let folder = out ?? take
        let layout = try MosaicLayout.read(take)
        let corrections = try GreyCorrections.of(take: take, kernels: kernels)
        let lines = (try? MosaicFrameLog.read(take)) ?? []
        let maps = try GreyMaps(kernels: kernels, frame: try description(layout: layout))
        (maps.gains, maps.aligned, maps.local) = (corrections.gains, aligned, local)
        let (w, h) = (layout.sensorWidth, layout.sensorHeight)
        let grey = try texture(kernels.device, .r16Uint, w, h)
        let colour = try texture(kernels.device, .rgba16Uint, w / 2, h / 2)
        let greyDir = folder.appendingPathComponent("grey"), colourDir = folder.appendingPathComponent("colour")
        for d in [greyDir, colourDir] { try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
        let params = layout.params()
        var written: [[String: Any]] = []
        var cursor = 0
        try frames(of: take) { n, t, pb in
            guard n % max(every, 1) == 0 else { return true }
            let src = try Biplanar.planes(of: pb, device: kernels.device)
            guard let cmd = kernels.queue.makeCommandBuffer() else { throw SetupError("no command buffer") }
            let input = RawDeveloper.Input.mosaic(luma: src.luma, chroma: src.chroma, params: params)
            maps.encodeGrey(cmd, input, into: grey)
            maps.encodeColour(cmd, input, into: colour)
            synchronize(cmd, [grey, colour])
            try kernels.check()
            cmd.commit()
            cmd.waitUntilCompleted()
            if let e = cmd.error { throw SetupError("GPU: \(e)") }
            let name = String(format: "frame%05d.png", n)
            try writePNG(values(grey, channels: 1), width: w, height: h, channels: 1, to: greyDir.appendingPathComponent(name))
            try writePNG(values(colour, channels: 4), width: w / 2, height: h / 2, channels: 4, to: colourDir.appendingPathComponent(name))
            // The frame's line: its gain and colour matrix, nearest in time.
            while cursor + 1 < lines.count, abs(lines[cursor + 1].t - t) <= abs(lines[cursor].t - t) { cursor += 1 }
            var entry: [String: Any] = ["n": n, "t": t, "file": name]
            if cursor < lines.count { (entry["gain"], entry["cameraToXYZ"]) = (lines[cursor].gain, lines[cursor].matrix) }
            written.append(entry)
            return written.count < limit && progress(written.count)
        }
        let result: [String: Any] = [
            "take": take.lastPathComponent, "frames": written, "corrections": corrections.gains, "aligned": aligned, "local": local,
            "grey": ["size": [w, h], "values": "16-bit linear: 0 at black, 65535 at the sensor's white; each sensel times its colour's correction (grey.json)" + (local ? " and the ratio of the half size's grey to its colour's where it lies" : "") + "; a corrected value past white is clipped there; the sensor's own pattern, BGGR, from (0, 0)"],
            "colour": ["size": [w / 2, h / 2], "values": "16-bit linear camera RGB, white-balanced as the camera gave it (black 0, the sensor's white 65535), one pixel for each 2 × 2 block of the grey map; to XYZ (D65) by each frame's cameraToXYZ, row-major, then its gain" + (aligned ? "; red and blue brought to the middle of their block" : "")],
        ]
        try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]).write(to: folder.appendingPathComponent("maps.json"))
        return result
    }
}
#endif
