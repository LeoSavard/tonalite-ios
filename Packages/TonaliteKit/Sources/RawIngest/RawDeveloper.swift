// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios (from Tonalité NLE's NLEKit)
//
// One 'btp2' frame, or a decoded ProRes RAW frame's mosaic, → HLG planes (4:2:0, 4:2:2 or 4:4:4), on the GPU:
// this project's unpacking (for 'btp2'), then Tonalité's RAW ingest as `tonality_engine::ingest::Ingest::demosaic`
// runs it for a Bayer sensor (normalisation, the highlight reconstruction pyramid, RCD), then this project's output.
// The order of passes, their sizes and their uniforms follow `third_party/tonality/crates/engine/src/ingest.rs`; a
// change there is a change here. The pixels are all the WGSL's.
//
// Or, at half size, one pixel for each 2 × 2 block of the mosaic with no demosaic (`shaders/raw/half.wgsl`): in one
// pass from the frame as it comes, or after Tonalité's normalisation and highlight reconstruction. Or the grey at
// full size, every sensel read as grey, alone or given the half size's colour (`shaders/raw/grey.wgsl`), in one pass.
// `nle-develop` (crates/nle-develop) runs the same passes on a Linux machine, and its tests check these kernels'
// arithmetic.

#if canImport(Metal)  // the GPU and the camera: Apple's platforms only; on Linux this compiles to nothing (docs/CI.md)
import Foundation
import Metal
import MetalKernels

/// What a develop makes of the mosaic.
public enum DevelopSize: String, Codable, Sendable, CaseIterable {
    /// Every sensel a pixel, demosaiced by RCD: 4216 × 3016 from the open gate.
    case full
    /// One pixel for each 2 × 2 block, nothing demosaiced: exactly half the open gate, 2112 × 1512.
    case half
    /// Every sensel read as grey, times its colour's correction (`shaders/raw/grey.wgsl`): the sensor's whole size,
    /// 4224 × 3024, nothing demosaiced or interpolated. For a subject that is mostly grey.
    case grey
    /// The grey at full size given the half size's colour: detail from every sensel, colour from each 2 × 2 block.
    case combined
}

/// How a frame is developed: its size and, at half size, its two choices. Kept in the recorder's settings.
public struct DevelopChoice: Codable, Sendable, Equatable {
    public var size = DevelopSize.full
    /// The half size after Tonalité's hot-pixel test and highlight reconstruction (four more passes); else straight
    /// from the frame in one pass, a clipped highlight left white.
    public var highlights = false
    /// The half size's red and blue brought to the middle of their block, where its green is; else left where the
    /// sensor has them, half a sensel off either way.
    public var aligned = true
    /// The grey: each sensel also corrected by the half size's colour where it lies, so that a patch of colour reads
    /// as grey without the mosaic's pattern (the default); else by the take's corrections alone
    /// (`shaders/raw/grey.wgsl`).
    public var local = true
    /// A take's develop: frames on the GPU at once, at most (`MosaicDevelop.framesInFlight`). Nothing in the picture
    /// changes with it.
    public var framesInFlight = 3

    public init() {}

    /// Choices kept by an earlier version lack the newer fields: those take their defaults.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let v = try c.decodeIfPresent(DevelopSize.self, forKey: .size) { size = v }
        if let v = try c.decodeIfPresent(Bool.self, forKey: .highlights) { highlights = v }
        if let v = try c.decodeIfPresent(Bool.self, forKey: .aligned) { aligned = v }
        if let v = try c.decodeIfPresent(Bool.self, forKey: .local) { local = v }
        if let v = try c.decodeIfPresent(Int.self, forKey: .framesInFlight) { framesInFlight = v }
    }

    public var label: String {
        switch size {
        case .full: return "full size"
        case .half: return "half size" + (highlights ? ", highlights reconstructed" : "") + (aligned ? "" : ", red and blue as sited")
        case .grey: return "grey, full size" + (local ? ", corrected locally" : "")
        case .combined: return "grey with the half size's colour" + (local ? ", corrected locally" : "") + (aligned ? "" : ", red and blue as sited")
        }
    }

    /// The develop reads a take's mosaic as it is, in one pass: the half size without the highlights, and the grey.
    public var onePass: Bool { (size == .half && !highlights) || size == .grey || size == .combined }

    /// The developer this choice makes for a frame.
    public func developer(kernels: Kernels, frame: Btp2Frame, halfFloats: RawDeveloper.HalfFloats = []) throws -> RawDeveloper {
        let d = try RawDeveloper(kernels: kernels, frame: frame, halfFloats: halfFloats, size: size, halfHighlights: highlights)
        d.aligned = aligned
        d.greyLocal = local
        return d
    }
}

public final class RawDeveloper {
    public let kernels: Kernels
    /// The frame's description. Its size is fixed when the developer is made; the levels, matrix and gain may be
    /// replaced from frame to frame.
    public var frame: Btp2Frame {
        didSet { precondition(frame.developedSize == oldValue.developedSize, "a developer serves one frame size") }
    }
    /// The developed frame's size: the sensor's, less the crop to Tonalité's RGGB phase.
    public let width: Int
    public let height: Int
    /// What the output writes: the developed frame less `border` pixels on each side (RCD's outermost two rows and
    /// columns are off colour: it has no neighbours there), even in both directions: the output kernels write 2 × 2
    /// blocks. 4216 × 3016 from the main camera's 4224 × 3024. At half size, a pixel for each 2 × 2 block of the
    /// whole sensor: 2112 × 1512. The grey, the whole sensor: 4224 × 3024.
    public let outputWidth: Int
    public let outputHeight: Int
    public let border = 3
    /// Full size, or half with no demosaic; fixed when the developer is made, as its textures are.
    public let size: DevelopSize
    /// At half size: after Tonalité's normalisation, hot-pixel test and highlight reconstruction (`half_hlg`), else in
    /// one pass from the frame (`btp2_half_hlg`, `mosaic_half_hlg`), which needs none of the working textures.
    public let halfHighlights: Bool
    /// At half size, and for the grey's colour: red and blue brought to the middle of their block
    /// (`HalfParams.aligned`, `GreyParams.aligned`).
    public var aligned = true
    /// The grey: each colour's correction, in the order a BGGR block's sensels lie (blue, the green of the even rows,
    /// the green of the odd rows, red): a take's are in its `grey.json` (NLECapture's `GreyCorrections`).
    public var greyGains: [Float] = [1, 1, 1, 1]
    /// The grey given colour: added to both sides of the colour's ratio, so that in the noise near black it holds
    /// still (`GreyParams.floor`; 1 is the sensor's white).
    public var greyFloor: Float = 1.0 / 512
    /// The grey: each sensel also corrected by the half size's colour where it lies (`GreyParams.local`).
    public var greyLocal = true
    /// The develop in one pass from the frame or the take's mosaic to the output's planes, with no working texture:
    /// the half size without the highlights, and the grey.
    public var onePass: Bool { (size == .half && !halfHighlights) || size == .grey || size == .combined }
    /// `IngestParams::clip`, the normalised level a sample counts as clipped from. Tonalité measures it for each
    /// photo (`tonality_color::levels::ingest_clip`); for video it must not move from frame to frame. 0.98 is what
    /// that rule gives a frame whose channels all reach the declared white.
    public var clip: Float = 0.98
    /// Highlight desaturation, as Tonalité's ingest sets it.
    public let desat: Float = 0.3
    /// Stops of exposure on top of the camera's gain.
    public var exposure: Float = 0

    /// How RCD's fill runs after its first pass (`rcd_conv`).
    public enum Schedule {
        /// Tonalité's three full-size passes (`rcd_green`, `rcd_rb_diag`, `rcd_rb_green`), then the output.
        case passes
        /// One pass a 32 × 32 tile at a time, in workgroup memory (Tonalité's `ingest/rcd_tile.wgsl`): the same
        /// pixels without writing green, red and blue full size; with the output, the tile writes the output's planes
        /// itself (`rcd_hlg_p010` and its kin), and the developed frame is not written either. The pixels are the
        /// passes', to the bit, but for the output's: the passes round the developed frame to 16 bits before it.
        case tiles
    }
    public var schedule: Schedule = .tiles

    /// What else saves memory traffic, each of which can be switched off to measure what it saves on a given phone.
    /// The pixels are the same either way, to the bit. Tonalité's own passes are `.passes` with none of them.
    public struct Optimisations: OptionSet, Sendable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }
        /// The highlight pyramid reduced a tile at a time (`hilite_reduce_tile`), and its finest level assembled
        /// inside doub (`hilite_doub_assemble`) and not written. Either schedule.
        public static let highlights = Optimisations(rawValue: 1)
        /// The frame unpacked, normalised and halved into the pyramid's first level in one pass
        /// (`btp2_normalize_half`, `normalize_half`), without writing the unpacked mosaic. Either schedule.
        public static let fusedInput = Optimisations(rawValue: 2)
        /// RCD's diagonal discriminator and low-pass green in one texture of the red and blue pixels only, half as
        /// wide (`rcd_conv_tile`; `_wide` without). Tiles only.
        public static let packedRCD = Optimisations(rawValue: 4)
        /// RCD's discriminators from high-passes computed once for each centre and shared through workgroup memory
        /// (`rcd_conv_tile`; `_direct` without). Tiles only.
        public static let sharedFilters = Optimisations(rawValue: 8)
        public static let all: Optimisations = [.highlights, .fusedInput, .packedRCD, .sharedFilters]
        public static let names: [(String, Optimisations)] =
            [("highlights", .highlights), ("fusedInput", .fusedInput), ("packedRCD", .packedRCD), ("sharedFilters", .sharedFilters)]
        public var names: [String] { Self.names.filter { contains($0.1) }.map(\.0) }
    }
    public var optimisations: Optimisations = .all

    private let norm, cfa, vh: MTLTexture
    /// The working textures a plan makes when it first needs them (`made`), by name. `mosaic`: the passes' unpacked
    /// 'btp2' frame (sensels of 16 bits or fewer: 16 bits hold them exactly, at half the traffic of the kernels'
    /// declared r32uint; Metal reads and writes a `uint` texture of either, and a `float` texture of any precision).
    /// `pq` and `lp`: RCD's diagonal discriminator and low-pass green, full size, for the passes; for the tiles,
    /// together in one texture of the red and blue pixels only, half as wide (`pqlp`, `ingest/rcd_conv_tile.wgsl`),
    /// or as large as the frame without `packedRCD` (`pqlpWide`). `green` and `rb`: the passes' green and red/blue.
    /// `rgb`: the developed frame. A texture the phone cannot give is an error of the plan's, not the app's end.
    private var working: [String: MTLTexture] = [:]
    /// The developed frame, once a develop that writes it has been planned: white-balanced camera RGB, 1 at the clip
    /// level (alpha: clip coverage). The tiles writing the output's planes never write it.
    public var rgb: MTLTexture? { working["rgb"] }
    private var levels: [MTLTexture] = []
    private var assembled: [MTLTexture] = []

    /// Intermediates kept in 16-bit floats instead of 32: half their memory traffic, and a slightly different
    /// picture. The kernels compute in 32 bits either way; Metal rounds what they store. Tonalité keeps all of them in
    /// 32 bits, and so does the default.
    public struct HalfFloats: OptionSet, Sendable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }
        /// The highlight reconstruction's pyramid, reduced and assembled. On the takes of 2026-12-09, 0.01 % of the
        /// P010 codes move, nearly all by one; 2.3 ms of the Mac's 20.6.
        public static let pyramid = HalfFloats(rawValue: 1)
        /// RCD's discriminators and low-pass green (`vh`, `pq`, `lp`): 0.5 % more codes move by one; 0.6 ms more.
        public static let rcd = HalfFloats(rawValue: 2)
        /// The normalised and the reconstructed mosaic: 11 significant bits for 12-bit sensels, and 4 % of the codes
        /// move by one; 1 ms more.
        public static let mosaic = HalfFloats(rawValue: 4)
        public static let all: HalfFloats = [.pyramid, .rcd, .mosaic]
        public var names: [String] { [("pyramid", HalfFloats.pyramid), ("rcd", .rcd), ("mosaic", .mosaic)].filter { contains($0.1) }.map(\.0) }
    }
    public let halfFloats: HalfFloats

    public init(kernels: Kernels, frame: Btp2Frame, halfFloats: HalfFloats = [], size: DevelopSize = .full,
                halfHighlights: Bool = false) throws {
        self.halfFloats = halfFloats
        self.kernels = kernels
        self.frame = frame
        (self.size, self.halfHighlights) = (size, size == .half && halfHighlights)
        (width, height) = frame.developedSize
        switch size {
        case .full: (outputWidth, outputHeight) = ((width - 2 * border) / 2 * 2, (height - 2 * border) / 2 * 2)
        case .half: (outputWidth, outputHeight) = (frame.width / 2, frame.height / 2)
        case .grey, .combined: (outputWidth, outputHeight) = (frame.width / 2 * 2, frame.height / 2 * 2)
        }
        let device = kernels.device
        func texture(_ w: Int, _ h: Int, _ format: MTLPixelFormat) throws -> MTLTexture {
            try Self.texture(device, w, h, format)
        }
        let (w, h) = (width, height)
        func one(_ group: HalfFloats) -> MTLPixelFormat { halfFloats.contains(group) ? .r16Float : .r32Float }
        let four: MTLPixelFormat = halfFloats.contains(.pyramid) ? .rgba16Float : .rgba32Float
        // The half size and the grey in one pass read the frame and write the output: they have no working textures
        // (these three stand in, never read), and no pyramid. With the highlights, RCD's alone is not needed.
        if (size == .half && !halfHighlights) || size == .grey || size == .combined {
            let none = try texture(2, 2, .r32Float)
            (norm, cfa, vh) = (none, none, none)
            return
        }
        let normalised = try texture(w, h, one(.mosaic))
        norm = normalised
        cfa = try texture(w, h, one(.mosaic))
        if size == .half {
            vh = normalised
        } else {
            vh = try texture(w, h, one(.rcd))
        }
        // The pyramid: half size, then halved (rounding up) while both sides exceed 1, fifteen levels at most.
        var (pw, ph) = (w / 2, h / 2)
        levels.append(try texture(pw, ph, four))
        while pw > 1, ph > 1, levels.count < 15 {
            (pw, ph) = ((pw - 1) / 2 + 1, (ph - 1) / 2 + 1)
            levels.append(try texture(pw, ph, four))
        }
        for level in levels.dropLast() { assembled.append(try texture(level.width, level.height, four)) }
    }

    /// The settings, for a run's log.
    public var settings: [String: Any] {
        ["schedule": schedule == .tiles ? "tiles" : "passes", "optimisations": optimisations.names, "halfFloats": halfFloats.names,
         "clip": clip, "exposure": exposure, "developedSize": [width, height], "outputSize": [outputWidth, outputHeight],
         "size": size.rawValue, "halfHighlights": halfHighlights, "aligned": aligned]
            .merging(size == .grey || size == .combined ? ["greyGains": greyGains, "greyFloor": greyFloor, "greyLocal": greyLocal] : [:]) { a, _ in a }
    }

    private static func texture(_ device: MTLDevice, _ w: Int, _ h: Int, _ format: MTLPixelFormat) throws -> MTLTexture {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: w, height: h, mipmapped: false)
        d.usage = [.shaderRead, .shaderWrite]
        d.storageMode = .private
        guard let t = device.makeTexture(descriptor: d) else { throw SetupError("no \(w)×\(h) texture") }
        return t
    }

    private func texture(_ w: Int, _ h: Int, _ format: MTLPixelFormat) throws -> MTLTexture {
        try Self.texture(kernels.device, w, h, format)
    }

    /// The working texture `name`, made at `w` × `h` in `format` the first time it is asked for.
    private func made(_ name: String, _ w: Int, _ h: Int, _ format: MTLPixelFormat) throws -> MTLTexture {
        if let t = working[name] { return t }
        let t = try texture(w, h, format)
        working[name] = t
        return t
    }

    /// `IngestParams` (`shaders/uniforms/ingest_params.wgsl`, from Tonalité's `tonality_engine::ingest`).
    private func ingestParams(in i: (Int, Int), out o: (Int, Int)) -> Uniform {
        var u = Uniform("IngestParams")
        u.set("in_size", [UInt32(i.0), UInt32(i.1)])
        u.set("out_size", [UInt32(o.0), UInt32(o.1)])
        u.set("black", [Float](repeating: frame.black, count: 4))
        u.set("wb", [Float](repeating: 1, count: 4)) // the frames arrive white-balanced
        u.set("white", frame.white)
        u.set("clip", clip)
        u.set("desat", desat)
        u.set("sensor", UInt32(0)) // Bayer, on the RGGB phase
        // 6 × 6 colour indices after the crop, row-major: R 0, G 1, B 2, G2 3.
        let pattern: [UInt32] = (0..<36).map { i in [[0, 1], [3, 2]][(i / 6) % 2][(i % 6) % 2] }
        u.set("pattern", pattern)
        return u
    }

    /// White-balanced camera RGB → scene-linear BT.2020 at HLG's scale, as a `mat3x3f`: column by column, each
    /// column padded to four.
    private func toOutput() -> [Float] { Self.toOutput(frame: frame, exposure: exposure) }

    /// `toOutput` for a frame of that description, `exposure` stops on top of the camera's gain: the develop's, and
    /// the camera screen's monitor's (NLECapture's `SensorMonitor`).
    public static func toOutput(frame: Btp2Frame, exposure: Float) -> [Float] {
        // XYZ (D65) → linear BT.2020 (ITU-R BT.2020's primaries and white).
        let toBT2020: [Float] = [1.7166512, -0.3556708, -0.2533663,
                                 -0.6666844, 1.6164812, 0.0157685,
                                 0.0176399, -0.0427706, 0.9421031]
        // HLG's scale: diffuse white (1 after the camera's gain) at E = 0.2647, 75 % signal (ITU-R BT.2408).
        let scale = 0.2647 * frame.gain * powf(2, exposure)
        var m = [Float](repeating: 0, count: 9)
        for r in 0..<3 { for c in 0..<3 { for k in 0..<3 { m[3 * r + c] += toBT2020[3 * r + k] * frame.cameraToXYZ[3 * k + c] } } }
        return (0..<3).flatMap { c in [m[c] * scale, m[3 + c] * scale, m[6 + c] * scale, 0] }
    }

    /// `OutputParams` (`shaders/uniforms/output_params.wgsl`).
    private func outputParams() -> Uniform {
        var u = Uniform("OutputParams")
        u.set("in_size", [UInt32(width), UInt32(height)])
        u.set("out_size", [UInt32(outputWidth), UInt32(outputHeight)])
        u.set("origin", [UInt32(border), UInt32(border)])
        u.set("to_output", toOutput())
        return u
    }

    /// `HalfParams` (`shaders/uniforms/half_params.wgsl`). `normalised`: the kernel reads Tonalité's normalised
    /// mosaic, cropped to its RGGB phase (`half_hlg`); else the frame's own sensels, at its levels.
    private func halfParams(normalised: Bool) -> Uniform {
        var u = Uniform("HalfParams")
        u.set("plane_size", [UInt32(frame.width / 2), UInt32(frame.height / 2)])
        u.set("in_size", normalised ? [UInt32(width), UInt32(height)] : [0, 0])
        u.set("origin", normalised ? [UInt32(frame.origin.x), UInt32(frame.origin.y)] : [0, 0])
        u.set("aligned", UInt32(aligned ? 1 : 0))
        u.set("black", normalised ? 0 : frame.black)
        u.set("white", normalised ? 1 : frame.white)
        u.set("to_output", toOutput())
        return u
    }

    /// `GreyParams` (`shaders/uniforms/grey_params.wgsl`), for the frame's own sensels at its levels: the grey, its
    /// statistics and its colour map (NLECapture's `GreyMaps`), and the grey as a picture.
    public func greyParams() -> Uniform {
        Self.greyParams(frame: frame, gains: greyGains, aligned: aligned, colour: size == .combined, local: greyLocal,
                        floor: greyFloor, toOutput: toOutput())
    }

    /// `GreyParams` for a frame of that description; `toOutput` only for a picture.
    public static func greyParams(frame: Btp2Frame, gains: [Float], aligned: Bool, colour: Bool = false, local: Bool = false,
                                  floor: Float = 1.0 / 512, toOutput: [Float] = [Float](repeating: 0, count: 12)) -> Uniform {
        precondition(gains.count == 4, "a correction for each of a block's four sensels")
        var u = Uniform("GreyParams")
        u.set("plane_size", [UInt32(frame.width / 2), UInt32(frame.height / 2)])
        u.set("aligned", UInt32(aligned ? 1 : 0))
        u.set("colour", UInt32(colour ? 1 : 0))
        u.set("black", frame.black)
        u.set("white", frame.white)
        u.set("floor", floor)
        u.set("gains", gains)
        // The blocks the corrections are estimated from (`grey_counts`): no sensel near black or clipped, and red and
        // blue within half as much again of their greens, either way.
        u.set("low", Float(0.02))
        u.set("high", Float(0.85))
        u.set("ratio", Float(1.5))
        u.set("local", UInt32(local ? 1 : 0))
        u.set("to_output", toOutput)
        return u
    }

    /// Where a frame's sensels come from.
    public enum Input {
        /// A 'btp2' frame's rows as 32-bit words (`r32Uint`, `frame.wordsPerRow` wide), unpacked on the GPU.
        case btp2(MTLTexture)
        /// The sensels from `frame.origin` on, one in each texel (`r16Uint` or `r32Uint`, at least the developed
        /// size), at `frame`'s levels: a decoded ProRes RAW frame (black 256, white 65520 for the main camera).
        case sensels(MTLTexture)
        /// A take's mosaic as its movie holds it: the decoded frame's two planes and the take's `MosaicParams`
        /// (`MosaicLayout.params()`), with `frame`'s levels at the layout's `developScale`. For the develops in one
        /// pass only (`onePass`); any other develop is given the sensels `mosaic_unpack` writes.
        case mosaic(luma: MTLTexture, chroma: MTLTexture, params: Uniform)
    }

    /// One dispatch of a frame's work.
    public struct Pass {
        public let kernel: String
        let uniforms: [Uniform]
        let textures: [MTLTexture]
        let grid: (Int, Int)
    }

    /// A frame's passes, in order: `luma` and `chroma` are the output's planes (`r16Uint` at the output size,
    /// `rg16Uint` at half of it for 4:2:0, half its width for 4:2:2, its size for 4:4:4), or nil to stop at the
    /// developed frame (`rgb`).
    public func passes(_ input: Input, luma: MTLTexture?, chroma: MTLTexture?) throws -> [Pass] {
        guard let luma, let chroma else { return try plan(input, output: nil) }
        precondition(luma.width == outputWidth && luma.height == outputHeight, "the luma plane is not the output's size")
        return try plan(input, output: (luma, chroma, outputChroma(of: chroma)))
    }

    /// The output's chroma layout, from the size of its chroma plane.
    public func outputChroma(of plane: MTLTexture) -> Chroma {
        switch (plane.width, plane.height) {
        case (outputWidth / 2, outputHeight / 2): return .c420
        case (outputWidth / 2, outputHeight): return .c422
        case (outputWidth, outputHeight): return .c444
        default: preconditionFailure("a \(plane.width) × \(plane.height) chroma plane for a \(outputWidth) × \(outputHeight) output")
        }
    }

    /// The kernels a frame runs with the present settings, in order and each once: what to compile before a
    /// recording (`Kernels.prepare`).
    /// `btp2`: for frames as the camera gives them; else for a take's mosaic or a decoded frame's sensels.
    public func kernelNames(btp2: Bool, output: Chroma?) throws -> [String] {
        // Any texture serves: only the passes' kernels are wanted, never run.
        let any = norm
        let input: Input = btp2 ? .btp2(any) : (onePass ? .mosaic(luma: any, chroma: any, params: Uniform("MosaicParams")) : .sensels(any))
        var names: [String] = []
        for p in try plan(input, output: output.map { (any, any, $0) }, namesOnly: true) where !names.contains(p.kernel) {
            names.append(p.kernel)
        }
        return names
    }

    private func plan(_ input: Input, output: (luma: MTLTexture, chroma: MTLTexture, layout: Chroma)?, namesOnly: Bool = false) throws -> [Pass] {
        var out: [Pass] = []
        // For the names alone, the textures made when first used are not made.
        func made(_ name: String, _ w: Int, _ h: Int, _ format: MTLPixelFormat) throws -> MTLTexture {
            if namesOnly { return norm }
            return try self.made(name, w, h, format)
        }
        let rcdOne: MTLPixelFormat = halfFloats.contains(.rcd) ? .r16Float : .r32Float
        let rcdTwo: MTLPixelFormat = halfFloats.contains(.rcd) ? .rg16Float : .rg32Float
        func add(_ k: String, _ u: Uniform, _ t: [MTLTexture], _ g: (Int, Int)) { out.append(Pass(kernel: k, uniforms: [u], textures: t, grid: g)) }
        // One invocation of a half-size kernel writes a 2 × 2 block of the output.
        let halfGrid = (outputWidth / 2, outputHeight / 2)
        if size == .grey || size == .combined {
            // The grey in one pass: a 2 × 2 block of sensels → the same block of the output.
            guard let (luma, chroma, layout) = output else { preconditionFailure("the grey writes the output's planes: it keeps no developed frame") }
            switch input {
            case .btp2(let words):
                add("btp2_combined_hlg_" + layout.kernelSuffix, greyParams(), [words, luma, chroma], halfGrid)
            case .mosaic(let srcLuma, let srcChroma, let params):
                out.append(Pass(kernel: "mosaic_combined_hlg_" + layout.kernelSuffix, uniforms: [params, greyParams()],
                                textures: [srcLuma, srcChroma, luma, chroma], grid: halfGrid))
            case .sensels:
                preconditionFailure("the grey reads a 'btp2' frame or a take's mosaic")
            }
            return out
        }
        if onePass {
            // The half size in one pass: the frame as it comes → the output's planes.
            guard let (luma, chroma, layout) = output else { preconditionFailure("the half size writes the output's planes: it keeps no developed frame") }
            switch input {
            case .btp2(let words):
                add("btp2_half_hlg_" + layout.kernelSuffix, halfParams(normalised: false), [words, luma, chroma], halfGrid)
            case .mosaic(let srcLuma, let srcChroma, let params):
                out.append(Pass(kernel: "mosaic_half_hlg_" + layout.kernelSuffix, uniforms: [params, halfParams(normalised: false)],
                                textures: [srcLuma, srcChroma, luma, chroma], grid: halfGrid))
            case .sensels:
                preconditionFailure("the half size in one pass reads a 'btp2' frame or a take's mosaic; unpacked sensels go through the highlights (halfHighlights)")
            }
            return out
        }
        if case .mosaic = input { preconditionFailure("a take's mosaic is unpacked first (mosaic_unpack) for any develop but the half size in one pass") }
        let (w, h) = (width, height)
        let base = ingestParams(in: (w, h), out: (w, h))
        let (hw, hh) = (w / 2, h / 2)
        let tiled = schedule == .tiles
        let (highlights, fused) = (optimisations.contains(.highlights), optimisations.contains(.fusedInput))
        let packed = optimisations.contains(.packedRCD)
        // A tiled kernel runs 16 × 16 invocations for each tile: 32 × 32 pixels, or 32 × 16 for RCD's discriminators.
        func tiles(_ w: Int, _ h: Int, height: Int = 32) -> (Int, Int) { ((w + 31) / 32 * 16, (h + height - 1) / height * 16) }
        var unpack = Uniform("Btp2Params")
        unpack.set("out_size", [UInt32(w), UInt32(h)])
        unpack.set("origin", [UInt32(frame.origin.x), UInt32(frame.origin.y)])
        switch (input, fused) {
        // The normalisation and the highlight pyramid's first level in one pass, from the frame as it comes
        // (`btp2_normalize_half`, `normalize_half`).
        case (.btp2(let words), true):
            out.append(Pass(kernel: "btp2_normalize_half", uniforms: [ingestParams(in: (w, h), out: (hw, hh)), unpack],
                            textures: [words, norm, levels[0]], grid: tiles(w, h)))
        case (.sensels(let texture), true):
            precondition(texture.width >= w && texture.height >= h, "the sensels are smaller than the developed frame")
            add("normalize_half", ingestParams(in: (w, h), out: (hw, hh)), [texture, norm, levels[0]], tiles(w, h))
        case (.btp2(let words), false):
            let mosaic = try made("mosaic", w, h, .r16Uint)
            add("btp2_mosaic", unpack, [words, mosaic], (w, h))
            add("ingest_normalize", base, [mosaic, norm], (w, h))
            add("hilite_half", ingestParams(in: (w, h), out: (hw, hh)), [norm, levels[0]], (hw, hh))
        case (.sensels(let texture), false):
            precondition(texture.width >= w && texture.height >= h, "the sensels are smaller than the developed frame")
            add("ingest_normalize", base, [texture, norm], (w, h))
            add("hilite_half", ingestParams(in: (w, h), out: (hw, hh)), [norm, levels[0]], (hw, hh))
        case (.mosaic, _):
            preconditionFailure("unreachable: refused above")
        }

        // Highlight reconstruction.
        for i in 1..<levels.count {
            let (p, c) = (levels[i - 1], levels[i])
            add(highlights ? "hilite_reduce_tile" : "hilite_reduce", ingestParams(in: (p.width, p.height), out: (c.width, c.height)), [p, c], (c.width, c.height))
        }
        // The finest level assembled where doub reads it, one pixel to one block (`hilite_doub_assemble`), and not
        // written.
        let merged = highlights && levels.count > 1
        var coarse = levels[levels.count - 1]
        for i in stride(from: levels.count - 2, through: merged ? 1 : 0, by: -1) {
            let (fine, next) = (levels[i], assembled[i])
            add("hilite_assemble", ingestParams(in: (coarse.width, coarse.height), out: (fine.width, fine.height)),
                [fine, coarse, next], (fine.width, fine.height))
            coarse = next
        }
        if merged {
            add("hilite_doub_assemble", ingestParams(in: (w, h), out: (hw, hh)), [norm, levels[0], coarse, cfa], (hw, hh))
        } else {
            add("hilite_doub", ingestParams(in: (w, h), out: (hw, hh)), [norm, coarse, cfa], (hw, hh))
        }

        // The half size: each block of the reconstructed mosaic → one pixel, and no demosaic.
        if size == .half {
            guard let (luma, chroma, layout) = output else { preconditionFailure("the half size writes the output's planes: it keeps no developed frame") }
            add("half_hlg_" + layout.kernelSuffix, halfParams(normalised: true), [cfa, luma, chroma], halfGrid)
            return out
        }

        // RCD demosaic.
        let wide = packed ? "" : "_wide"
        func discr() throws -> MTLTexture {
            try packed ? made("pqlp", (w + 1) / 2, h, rcdTwo) : made("pqlpWide", w, h, rcdTwo)
        }
        if tiled {
            let direct = optimisations.contains(.sharedFilters) ? "" : "_direct"
            let d = try discr()
            add("rcd_conv_tile" + wide + direct, base, [cfa, vh, d], tiles(w, h, height: 16))
        } else {
            let pq = try made("pq", w, h, rcdOne)
            let lp = try made("lp", w, h, rcdOne)
            add("rcd_conv", base, [cfa, vh, pq, lp], (w, h))
        }
        switch (tiled, output) {
        case (true, let (luma, chroma, layout)?):
            let d = try discr()
            out.append(Pass(kernel: "rcd_hlg_" + layout.kernelSuffix + wide, uniforms: [base, outputParams()],
                            textures: [cfa, vh, d, luma, chroma], grid: tiles(outputWidth, outputHeight)))
        case (true, nil):
            let d = try discr()
            let rgb = try made("rgb", w, h, .rgba16Float)
            add("rcd_fill" + wide, base, [cfa, vh, d, norm, rgb], tiles(w, h))
        case (false, _):
            let pq = try made("pq", w, h, rcdOne)
            let lp = try made("lp", w, h, rcdOne)
            let green = try made("green", w, h, .r32Float)
            let rb = try made("rb", w, h, .rgba32Float)
            let rgb = try made("rgb", w, h, .rgba16Float)
            add("rcd_green", base, [cfa, vh, lp, green], (w, h))
            add("rcd_rb_diag", base, [cfa, pq, green, rb], (w, h))
            add("rcd_rb_green", base, [vh, green, rb, norm, rgb], (w, h))
            if let (luma, chroma, layout) = output {
                add("hlg_" + layout.kernelSuffix, outputParams(), [rgb, luma, chroma], (outputWidth / 2, outputHeight / 2))
            }
        }
        return out
    }

    public func encode(_ pass: Pass, _ enc: MTLComputeCommandEncoder) {
        kernels.dispatch(pass.kernel, enc, uniforms: pass.uniforms, textures: pass.textures, grid: pass.grid)
    }

    /// Encodes one frame's passes into `cmd` (see `passes`). A working texture the phone cannot give, or a kernel it
    /// cannot run (`Kernels.firstFailure`), is thrown, and nothing of the frame is encoded.
    public func encode(_ cmd: MTLCommandBuffer, _ input: Input, luma: MTLTexture?, chroma: MTLTexture?) throws {
        let passes = try passes(input, luma: luma, chroma: chroma)
        guard let enc = cmd.makeComputeCommandEncoder() else { throw SetupError("no command encoder") }
        for pass in passes { encode(pass, enc) }
        enc.endEncoding()
        if let f = kernels.firstFailure { throw SetupError("\(f.kernel): \(f.error)") }
    }

    /// Where a frame's GPU time goes.
    public struct Profile {
        public struct Kernel {
            public let name: String
            /// GPU milliseconds a frame, all its dispatches together.
            public let ms: Double
            public let dispatches: Int
            /// The textures its dispatches bind, each counted once: the least memory traffic it can have.
            public let megabytes: Double
        }
        /// In the order the frame runs them. Each pass ran in a command buffer of its own, so their sum is above
        /// `frameMs`.
        public let kernels: [Kernel]
        /// Each dispatch on its own, in order: its kernel, the size of its grid and its GPU milliseconds.
        public let dispatches: [(kernel: String, grid: (Int, Int), ms: Double)]
        /// A whole frame in one command buffer, as the recorder runs it: the mean and the slowest of the rounds.
        public let frameMs: Double
        public let frameMaxMs: Double
        public let rounds: Int

        public var json: [String: Any] {
            [
                "rounds": rounds, "frameMs": frameMs, "frameMaxMs": frameMaxMs,
                "kernels": kernels.map { ["name": $0.name, "ms": $0.ms, "dispatches": $0.dispatches, "megabytes": $0.megabytes] as [String: Any] },
                "each": dispatches.map { ["kernel": $0.kernel, "grid": [$0.grid.0, $0.grid.1], "ms": $0.ms] as [String: Any] },
            ]
        }
    }

    /// Runs the frame in `input` `rounds` times as one command buffer, then `rounds` times pass by pass, and
    /// times them; it waits for the GPU, so it belongs on a thread that may block.
    public func profile(_ input: Input, luma: MTLTexture?, chroma: MTLTexture?, rounds: Int = 5) throws -> Profile {
        func run(_ body: (MTLComputeCommandEncoder) -> Void) throws -> Double {
            guard let cmd = kernels.queue.makeCommandBuffer(), let enc = cmd.makeComputeCommandEncoder() else {
                throw SetupError("no command encoder")
            }
            body(enc)
            enc.endEncoding()
            cmd.commit()
            cmd.waitUntilCompleted()
            if let e = cmd.error { throw SetupError("GPU: \(e)") }
            return (cmd.gpuEndTime - cmd.gpuStartTime) * 1000
        }
        let all = try passes(input, luma: luma, chroma: chroma)
        _ = try run { enc in all.forEach { encode($0, enc) } } // the first frame pays for setting up
        if let f = kernels.firstFailure { throw SetupError("\(f.kernel): \(f.error)") }
        var frames: [Double] = []
        for _ in 0..<rounds { frames.append(try run { enc in all.forEach { encode($0, enc) } }) }
        var order: [String] = []
        var totals: [String: (ms: Double, n: Int, bytes: Int)] = [:]
        var each = [Double](repeating: 0, count: all.count)
        for round in 0..<rounds {
            for (i, pass) in all.enumerated() {
                let ms = try run { encode(pass, $0) }
                each[i] += ms / Double(rounds)
                if totals[pass.kernel] == nil { order.append(pass.kernel) }
                let t = totals[pass.kernel, default: (0, 0, 0)]
                let bytes = round == 0 ? pass.textures.reduce(0) { $0 + Self.bytes($1) } : 0
                totals[pass.kernel] = (t.ms + ms, t.n + 1, t.bytes + bytes)
            }
        }
        let r = Double(rounds)
        return Profile(kernels: order.map { k in
                           let t = totals[k]!
                           return Profile.Kernel(name: k, ms: t.ms / r, dispatches: t.n / rounds, megabytes: Double(t.bytes) / 1e6)
                       },
                       dispatches: zip(all, each).map { ($0.kernel, $0.grid, $1) },
                       frameMs: frames.reduce(0, +) / r, frameMaxMs: frames.max() ?? 0, rounds: rounds)
    }

    private static func bytes(_ t: MTLTexture) -> Int {
        let texel: Int
        switch t.pixelFormat {
        case .r16Uint, .r16Float: texel = 2
        case .r32Uint, .r32Float, .rg16Uint, .rg16Float: texel = 4
        case .rgba16Float, .rg32Float: texel = 8
        case .rgba32Float: texel = 16
        default: texel = 4
        }
        return t.width * t.height * texel
    }
}
#endif
