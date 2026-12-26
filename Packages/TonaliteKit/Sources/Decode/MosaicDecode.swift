// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A RAW file decoded as Tonalité's server decodes it (docs/DESIGN.md, "The RAW decode, the server's"): the phone's
// own unpacker reads the mosaic (RawDecode's `RawFile`: whichever of its unpackers recognises the file, a camera's
// entry filling what the file does not state, as the server's LibRaw fills it), the server's ingest runs on it on the
// GPU (RawIngest's MosaicIngest: the server's kernels), its reduction and orientation follow, and the picture joins
// the pipeline where a server proxy does (ProxyDecode: the as-shot white, the camera's matrix, the stand-in baseline
// exposure). A file this cannot read (a format with no unpacker, a camera with no entry, a linear DNG, a compression
// without a decoder here) stays on Core Image, and the editor says so (`DecodedImage.rawDecode`). An Adobe DNG
// opened here teaches the device its camera's entry (`RawCameras`), so that the camera's own files are read later.

#if canImport(CoreImage) && canImport(Metal)
import ColorScience
import CoreImage
import Foundation
import Metal
import MetalKernels
import RawDecode
import RawIngest

/// Which decode made a RAW's picture.
public enum RawDecodeKind: String, Sendable, Equatable {
    /// The server's path, run on the phone: the picture is the server's.
    case tonalite
    /// Core Image's (`CIRAWFilter`), set as near the server's as its controls allow.
    case apple
}

/// Where the ingest found a picture clipped: its alpha, the clip coverage (the server's `rcd_rb_green`: any of
/// the pixel's sensels at the clip level; reduced, the share of them), above 0. A bit a pixel, row-major,
/// upright as the picture; nil where nothing clipped. Kept beside the picture rather than in its alpha: Core
/// Image takes a bitmap's alpha for coverage and would divide the colour by it, and the editor's picture is
/// opaque. The merges read it (`ImageDecoder.decodeRows`), and the white balance
/// eyedropper (`DecodedImage.clipped`), as the server's merge reads the alpha
/// (crates/devtools/src/merge.rs: `clipped`, `p[3] > 0`).
public struct ClipMask: Sendable {
    public let width: Int
    public let height: Int
    let bits: [UInt8]

    public func contains(x: Int, y: Int) -> Bool {
        let p = y * width + x
        return bits[p >> 3] & (1 << UInt8(p & 7)) != 0
    }

    /// From what `set` marks of `width × height` pixels, row-major; nil where it marks none.
    static func make(width: Int, height: Int, _ mark: (_ set: (Int) -> Void) -> Void) -> ClipMask? {
        var bits = [UInt8](repeating: 0, count: (width * height + 7) / 8)
        var any = false
        mark { p in bits[p >> 3] |= 1 << UInt8(p & 7); any = true }
        return any ? ClipMask(width: width, height: height, bits: bits) : nil
    }
}

enum MosaicDecode {
    /// A file's picture at full size, upright: camera-native linear RGB, alpha 1, half floats; and where it clipped.
    struct Full {
        let key: String
        let halves: Data
        let width: Int
        let height: Int
        let camera: CameraColor
        let clipped: ClipMask?
    }

    /// The GPU's ingest and the last file's picture at full size, one decode at a time: a loupe asks for tiles of
    /// the same file again and again, and an ingest's textures are several times the mosaic's bytes.
    private final class State: @unchecked Sendable {
        let lock = NSLock()
        var ingest: MosaicIngest?
        var kept: Full?
    }
    private static let state = State()

    /// Whether the ingest, and so its kernels, has been made in this process: it prepares its kernels before its
    /// first encode, and keeps them.
    static var kernelsReady: Bool {
        state.lock.lock()
        defer { state.lock.unlock() }
        return state.ingest != nil
    }

    /// Lets go of the picture kept for the loupe (some hundreds of megabytes for a large sensor).
    static func forget() {
        state.lock.lock()
        state.kept = nil
        state.lock.unlock()
    }

    private static func key(_ url: URL) -> String {
        let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        return "\(url.path)|\(values?.contentModificationDate?.timeIntervalSince1970 ?? 0)|\(values?.fileSize ?? 0)"
    }

    /// Whether a mosaic of `sensels` is decoded here on this device. The ingest holds about 26 bytes a sensel at its
    /// peak and the picture read back 16 more (docs/DESIGN.md, "The RAW decode, the server's": Memory); until the
    /// ingest runs in bands, a mosaic whose decode would take more than a quarter of the device's memory is left to
    /// Core Image, which reads in tiles (a 48 MP mosaic needs 8 GB by this rule, a 20 MP one 4 GB).
    static func fits(sensels: Int, memory: UInt64 = ProcessInfo.processInfo.physicalMemory) -> Bool {
        UInt64(sensels) * 42 <= memory / 4
    }

    /// The file's working image, reduced so that its long edge is at most `maxDimension` as the server reduces a
    /// proxy, with its size at full resolution and its as-shot white. Nil for a file this decode doesn't read.
    static func load(_ url: URL, maxDimension: CGFloat) -> (image: CIImage, fullSize: CGSize, asShot: Chromaticity, clipped: ClipMask?)? {
        guard let file = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        RawCameras.learn(from: file, url: url)
        let cameras = RawCameras.library
        guard let size = RawFile.mosaicSize(file, cameras: cameras), fits(sensels: size.width * size.height) else { return nil }
        let developed = try? develop(key: key(url), maxDimension: maxDimension) {
            let raw = try RawFile.unpack(file, cameras: cameras)
            return (raw.mosaic, raw.wb, nil, raw.camera)
        }
        return developed.map { ($0.image, $0.fullSize, $0.camera.asShot, $0.clipped) }
    }

    /// The camera's colour of a RAW file, where the file or a camera entry says it (`DecodedImage.camera`).
    static func camera(_ url: URL) -> CameraColor? {
        guard let file = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        return RawFile.camera(file, cameras: RawCameras.library)
    }

    /// A mosaic unpacked elsewhere (the server's, ServerMosaic.swift: its samples with its ingest's numbers) through
    /// the same ingest: `clip` the level the ingest compares samples against, as the server measured it. `key` names
    /// the mosaic for the picture kept for a loupe (the photo's key and the samples' ETag).
    static func load(key: String, sensels: Int, maxDimension: CGFloat,
                     mosaic: () throws -> (RawMosaic, wb: [Float], clip: Float?, camera: CameraColor)) throws
        -> (image: CIImage, fullSize: CGSize, asShot: Chromaticity, camera: CameraColor, clipped: ClipMask?) {
        guard fits(sensels: sensels) else { throw Ingest.Failure("a mosaic of \(sensels) sensels is more than this device decodes") }
        let developed = try develop(key: "mosaic|" + key, maxDimension: maxDimension, mosaic)
        return (developed.image, developed.fullSize, developed.camera.asShot, developed.camera, developed.clipped)
    }

    /// The ingest on the GPU, then the picture upright at full size (kept for the loupe) or reduced to `maxDimension`,
    /// with where it clipped (`ClipMask`).
    private static func develop(key: String, maxDimension: CGFloat,
                                _ make: () throws -> (RawMosaic, wb: [Float], clip: Float?, camera: CameraColor)) throws
        -> (image: CIImage, fullSize: CGSize, camera: CameraColor, clipped: ClipMask?) {
        state.lock.lock()
        defer { state.lock.unlock() }
        if let kept = state.kept, kept.key == key, maxDimension >= CGFloat(max(kept.width, kept.height)) {
            return (ImageDecoder.working(kept.halves, width: kept.width, height: kept.height, camera: kept.camera, developed: false),
                    CGSize(width: kept.width, height: kept.height), kept.camera, kept.clipped)
        }
        let (developed, flip, camera): (MosaicIngest.Developed, Int, CameraColor) = try {
            // The samples are let go as soon as they are on the GPU: they are not held through the reduction.
            let (mosaic, wb, clip, camera) = try make()
            if state.ingest == nil {
                guard let device = MTLCreateSystemDefaultDevice() else { throw Ingest.Failure("no GPU") }
                state.ingest = MosaicIngest(kernels: try Kernels(device: device))
            }
            guard let ingest = state.ingest else { throw Ingest.Failure("no GPU") }
            return (try ingest.demosaic(mosaic, wb: wb, clip: clip), mosaic.flip, camera)
        }()
        let upright = Orientation.size(width: developed.width, height: developed.height, flip: flip)
        let fullSize = CGSize(width: upright.width, height: upright.height)
        if maxDimension >= CGFloat(max(developed.width, developed.height)) {
            let (halves, clipped) = Self.upright(developed.halves(), width: developed.width, height: developed.height, flip: flip)
            let full = Full(key: key, halves: halves, width: upright.width, height: upright.height, camera: camera, clipped: clipped)
            state.kept = full
            return (ImageDecoder.working(halves, width: full.width, height: full.height, camera: camera, developed: false),
                    fullSize, camera, clipped)
        }
        let proxy = developed.proxy(longEdge: Int(maxDimension)).oriented(flip)
        var halves = Data(count: proxy.data.count * 2)
        let clipped = ClipMask.make(width: proxy.width, height: proxy.height) { mark in
            halves.withUnsafeMutableBytes { bytes in
                let out = bytes.bindMemory(to: UInt16.self)
                proxy.data.withUnsafeBufferPointer { values in
                    // The values are half floats already (the reduction stores each step as one); alpha, the clipped
                    // fraction, is set to 1: the picture is opaque (as ProxyDecode). Where it is above 0, the mask.
                    for i in 0..<values.count {
                        if i % 4 == 3 {
                            out[i] = 0x3C00
                            if values[i] > 0 { mark(i / 4) }
                        } else {
                            out[i] = Half.bits(values[i])
                        }
                    }
                }
            }
        }
        return (ImageDecoder.working(halves, width: proxy.width, height: proxy.height, camera: camera, developed: false),
                fullSize, camera, clipped)
    }

    /// A picture's half floats turned upright (`Orientation`), alpha set to 1; and where its alpha, the clip
    /// coverage, was above 0.
    private static func upright(_ halves: [UInt16], width: Int, height: Int, flip: Int) -> (Data, ClipMask?) {
        let size = Orientation.size(width: width, height: height, flip: flip)
        var out = Data(count: halves.count * 2)
        let clipped = ClipMask.make(width: size.width, height: size.height) { mark in
            out.withUnsafeMutableBytes { bytes in
                let to = bytes.bindMemory(to: UInt16.self)
                halves.withUnsafeBufferPointer { from in
                    for y in 0..<size.height {
                        for x in 0..<size.width {
                            let s = Orientation.source(x: x, y: y, width: width, height: height, flip: flip)
                            let (i, o) = ((s.y * width + s.x) * 4, (y * size.width + x) * 4)
                            to[o] = from[i]; to[o + 1] = from[i + 1]; to[o + 2] = from[i + 2]; to[o + 3] = 0x3C00
                            // Above 0 and finite (a half's bits that are not negative order as its values).
                            let a = from[i + 3]
                            if a != 0, a < 0x7C00 { mark(y * size.width + x) }
                        }
                    }
                }
            }
        }
        return (out, clipped)
    }
}

/// Where the open photo's picture at full resolution comes from, for what reads it whole or by tiles: the loupe, the
/// focus measure, the noise measured for the loupe (docs/DESIGN.md, "Inspecting"). A file on the phone (a server
/// photo's original brought here among them), or a mosaic unpacked elsewhere (a server photo's, ServerMosaic.swift)
/// through the phone's copy of the server's ingest, so that its detail is the picture's own: named by the same key the
/// picture was decoded with, the full size kept for the first tile serves the next ones as for a file.
public enum PhotoSource: Sendable {
    case file(URL)
    /// `input` reads the samples and the server's numbers (`ServerMosaic.ingestInput`): asked only when the picture at
    /// full size isn't kept already.
    case mosaic(key: String, sensels: Int, input: @Sendable () throws -> (RawMosaic, wb: [Float], clip: Float?, camera: CameraColor))

    /// Two sources are the same photo's when their ids are equal.
    public var id: String {
        switch self {
        case .file(let url): "file|" + url.path
        case .mosaic(let key, _, _): "mosaic|" + key
        }
    }

    /// The file, for a source that is one.
    public var url: URL? { if case .file(let url) = self { url } else { nil } }
}

extension ImageDecoder {
    /// The picture of `source` at full resolution, upright, lazily (Core Image reads what a crop of it needs), with
    /// whether it is a RAW, its size, the white made neutral, and whether it carries its own tone map.
    static func loadFull(_ source: PhotoSource, toneMap: Bool) throws -> (CIImage, Bool, CGSize, Chromaticity, Bool) {
        switch source {
        case .file(let url):
            return try load(url, maxDimension: .greatestFiniteMagnitude, toneMap: toneMap)
        case .mosaic(let key, let sensels, let input):
            let (image, fullSize, asShot, _, _) = try MosaicDecode.load(key: key, sensels: sensels, maxDimension: .greatestFiniteMagnitude, mosaic: input)
            return (image, true, fullSize, asShot, false)
        }
    }

    /// Which decode a RAW file's picture comes from, without decoding it: the server's path where the phone can
    /// unpack the file, Core Image's otherwise.
    public static func rawDecode(of url: URL) -> RawDecodeKind? {
        if let file = try? Data(contentsOf: url, options: .mappedIfSafe), let size = RawFile.mosaicSize(file, cameras: RawCameras.library),
           MosaicDecode.fits(sensels: size.width * size.height) { return .tonalite }
        return isRAW(url) ? .apple : nil
    }

    /// A mosaic someone else unpacked, through the server's ingest on this device (MosaicDecode.swift): a server
    /// photo's samples and its ingest's numbers (Server's `ServerMosaic`, the server's S-23), so that the picture is
    /// the server's at full resolution, reduced to `maxDimension` as a file's is. `key` names the samples (the
    /// photo's key and their ETag); `mosaic` is asked only when the picture isn't kept already. Throws for a mosaic
    /// too large for this device (`fits`) or one the ingest refuses: the caller develops the server's proxy then.
    public func decode(
        mosaicKey key: String, sensels: Int, maxDimension: Int, label: String,
        mosaic: () throws -> (RawMosaic, wb: [Float], clip: Float?, camera: CameraColor)
    ) throws -> DecodedImage {
        let (image, fullSize, asShot, camera, clipped) = try MosaicDecode.load(key: key, sensels: sensels, maxDimension: CGFloat(maxDimension), mosaic: mosaic)
        let texture = try render(image, label: label, managed: false)
        var decoded = DecodedImage(texture: texture, isRAW: true, fullSize: fullSize, asShot: asShot, carriesToneMap: false)
        decoded.rawDecode = .tonalite
        decoded.camera = camera
        decoded.clipped = clipped
        return decoded
    }

    /// Whether a mosaic of `sensels` is decoded on this device (`MosaicDecode.fits`).
    public static func decodesMosaic(sensels: Int) -> Bool { MosaicDecode.fits(sensels: sensels) }

    /// Lets go of what the RAW decode keeps between calls (the last file's picture at full size, for the loupe).
    public static func forgetRawPicture() { MosaicDecode.forget() }
}

/// The cameras' entries the decode completes a file with (RawDecode's `CameraLibrary`): the package's, under those
/// this device learned from the Adobe DNGs it opened (docs/DESIGN.md, "A file that is not a DNG": the learned layer).
/// Only an entry's calibration numbers are learned, as `CameraEntry` holds them: never a profile's tables (the
/// owner's decision, 2026-12-20).
public enum RawCameras {
    private final class State: @unchecked Sendable {
        let lock = NSLock()
        var folder: URL?
        var library: CameraLibrary?
        /// The files already offered to the learned layer in this run, by path, date and size.
        var offered: Set<String> = []
    }
    private static let state = State()

    /// Where the learned entries are kept (the app's Application Support): set once, as the app starts. Until it
    /// is (or when it is nil again), the package's entries alone are used and nothing is learned.
    public static func keepLearned(in folder: URL?) {
        state.lock.lock()
        defer { state.lock.unlock() }
        (state.folder, state.library, state.offered) = (folder, nil, [])
    }

    /// The library a file is resolved against now.
    public static var library: CameraLibrary {
        state.lock.lock()
        defer { state.lock.unlock() }
        if let library = state.library { return library }
        let library = state.folder.map { CameraLibrary.withLearned(in: $0) } ?? .shipped
        state.library = library
        return library
    }

    /// A DNG opened by the editor, offered to the learned layer once a run: an Adobe DNG (Lightroom's or DNG
    /// Converter's) becomes or joins its camera's entry; any other file is passed over (`CameraLibrary.learn`).
    /// Returns the entry learned or confirmed, nil when nothing was.
    @discardableResult
    public static func learn(from file: Data, url: URL) -> CameraEntry? {
        guard DNGFile.isDNG(file) else { return nil }
        // A fresh URL: one handed in may hold the values it read before the file changed.
        let values = try? URL(fileURLWithPath: url.path).resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        let key = "\(url.path)|\(values?.contentModificationDate?.timeIntervalSince1970 ?? 0)|\(values?.fileSize ?? file.count)"
        state.lock.lock()
        defer { state.lock.unlock() }
        guard let folder = state.folder, state.offered.insert(key).inserted else { return nil }
        let entry = CameraLibrary.learn(fromDNG: file, name: url.lastPathComponent, in: folder)
        if entry != nil { state.library = nil }
        return entry
    }
}
#endif
