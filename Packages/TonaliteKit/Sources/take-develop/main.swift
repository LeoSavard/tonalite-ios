// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios (from Tonalité NLE's NLEKit)
//
// opengate-develop: the open-gate recorder's GPU path on a Mac, for testing without the phone.
//
//   opengate-develop still <frameNNNN.data.bin> <frameNNNN.json> <out> [--clip c] [--exposure stops] [--rotate degrees]
//       one OpenGateLab dump → <out>.heic (HLG, HDR) and <out>.png (standard range)
//   opengate-develop rgb <frameNNNN.data.bin> <frameNNNN.json> <out.f32> [--clip c]
//       the developed frame before the output (camera RGB and clip coverage), as 32-bit floats, for parity
//   opengate-develop profile <frameNNNN.data.bin> <frameNNNN.json>
//       GPU time of a frame in one command buffer, and of each pass in a command buffer of its own
//   opengate-develop planes <frameNNNN.data.bin> <frameNNNN.json> <out.p010>
//       the developed frame's planes (luma, then chroma) as they go to the encoder, for comparisons
//   opengate-develop preview <frameNNNN.data.bin> <frameNNNN.json> <out> [--waveform luma|rgb|parade]
//       what the camera screen shows of the frame: <out>-preview.png (the output small, HLG) and <out>-waveform.png
//   opengate-develop monitor <frameNNNN.data.bin> <frameNNNN.json> <out> [--waveform luma|rgb|parade] [--exposure stops]
//       a dump, or a take's reference frame (ref/frameNNNNN.bin and .json): the camera screen's monitor while the mosaic records (NLECapture's SensorMonitor): <out>-<look>-<overlay>.png
//       for each look and overlay (HLG), <out>-waveform.png (stops under the sensor's clip), and the shares of the frame
//       clipped, near the clip and in the noise
//   opengate-develop movie <frameNNNN.json> <out.mov> [--fps 60] [--mbps 150] [--frames n] [--clip c] [--exposure stops]
//                          [--rotate degrees] [--codec hevc|hevc422|proRes422Proxy|proRes422LT|proRes422|proRes422HQ|
//                          proRes4444|proRes4444XQ] [--speed] [--keyframes seconds]
//       'btp2' frames on standard input (bytesPerRow × height bytes each, described by the JSON) → HLG in that codec
//       (HEVC Main 10 by default; --speed puts the HEVC encoder's speed before its quality), then the movie's tracks
//   opengate-develop mosaic <frameNNNN.data.bin> <frameNNNN.json> <out> [--red-blue values|differences]
//                           [--arrangement planes|picture]
//       the capture and develop stages' GPU work without the codec (MosaicCodec.swift): the frame packed as the
//       recorder packs it, unpacked, developed, and compared with the frame developed as it comes; <out>-direct.png and
//       <out>-mosaic.png
//   opengate-develop quality <take folder> [--stills n]
//       a take of the mosaic recorded with reference frames (MosaicQuality.swift): each reference developed as it is
//       and from the decoded movie, compared; quality.json and HEIC stills into the take (--stills n: the first n pairs)
//   opengate-develop mosaic-take <frameNNNN.json> <take folder> [--codec proRes422HQ] [--mbps 400] [--fps 30] [--every n]
//                                [--red-blue values|differences] [--arrangement planes|picture]
//                                [--sound aac|lpcm [--tone 1000] [--tone-level -12]]
//       'btp2' frames on standard input → a take of the mosaic as the phone's capture stage writes it (mosaic.mov,
//       mosaic.json, mosaic-frames.jsonl), every nth frame also kept as a reference (1 by default); on a Mac, whose
//       encoders lack HEVC 4:2:2, ProRes 422 HQ by default; the mosaic as a picture (4:2:0) in HEVC Main 10. Without
//       sound unless --sound: then the stand-in's sound (StandInTone.swift) in the movie as the phone records its
//       microphone's (AAC 256 kbit/s or 24-bit PCM, 48 kHz stereo), a sine of --tone Hz at --tone-level dB under full
//       scale for the whole take (dev/crawl's stand-in take, whose sound the timeline's meter reads)
//   opengate-develop develop-take <take folder> [--codec …] [--mbps 150] [--size …] [--segment-seconds 10] [--stop-after n]
//                                 [--in-flight 3] [--repeat n]
//       a take of the mosaic developed as the phone's Develop screen does it, into its developed.mov and develop.json,
//       in segments of that many seconds (MosaicDevelop.Checkpoint); --stop-after stops it after n frames, as leaving
//       the app does, and the next develop-take goes on from the last segment finished; --in-flight: frames on the GPU
//       at once at most (MosaicDevelop.framesInFlight; 1 develops them one after another); --repeat n: the take developed
//       n times in one process, as the phone's queue develops one take after another, with the GPU memory still
//       allocated after each (MTLDevice.currentAllocatedSize), to find what one take leaves behind
//   opengate-develop synthetic <frame.json> [--width 1024] [--height 768] [--frames n]
//       a made-up scene in the iPhone's 'btp2' format, for a stand-in camera (dev/stand-in-take; docs/CRAWL.md): its
//       description into <frame.json>, then, with --frames, that many frames on standard output (bars of colour
//       drifting across a grey ramp, linear Rec. 709 through the sensor's levels), to pipe into mosaic-take
//   opengate-develop maps <frameNNNN.data.bin> <frameNNNN.json> <out> [--unaligned]
//       one dump's grey map at full size and its colour map at half (GreyMaps.swift): <out>-grey.png (16-bit linear
//       grey, every sensel times its colour's correction) and <out>-colour.png (16-bit linear camera RGB), with the
//       corrections estimated from the frame itself in <out>-grey.json
//   opengate-develop grey-maps <take folder> [--every n] [--frames n] [--out folder] [--unaligned]
//       a take's maps, for a program to measure: grey/ and colour/ as for maps, a PNG each a frame, and maps.json;
//       the corrections are the take's grey.json, estimated from its first seconds when it has none
//
// Standard input holds frames back to back, each exactly bytesPerRow × height bytes. A dump is longer than its frame
// (its JSON's dataSize: 64 bytes more for the 17 Pro's 4224 × 3024), so trim each one, or every frame after the first
// starts in the wrong place and comes out in false colours:
//   for f in frame0000 frame0030; do head -c $((6336 * 3024)) $f.data.bin; done | opengate-develop movie …
//
// --red-blue: what the mosaic's chroma plane holds (MosaicChroma): red and blue (the default), or their differences
// from their greens.
// --size full|half|half-highlights|grey|combined [--unaligned]: the develop's size (TonalityRaw's DevelopChoice) for
// still, profile, planes, preview, movie and develop-take: every sensel a pixel (the default); or one pixel for each
// 2 × 2 block of the mosaic with no demosaic, exactly half the frame, in one pass (half) or after the highlight
// reconstruction (half-highlights); or every sensel read as grey at the sensor's full size, alone (grey) or given the
// half size's colour (combined). --unaligned leaves the half size's red and blue where the sensor has them. For a
// dump, grey and combined take no corrections (--gains b,g,g,r: these); a take's are its grey.json. The grey's sensels
// are corrected by the half size's colour where they lie too, so that a patch of colour reads as grey; --global
// leaves them to the corrections alone (for still, the movies, maps and grey-maps).
//
// --half pyramid,rcd,mosaic|all: those intermediates in 16-bit floats (RawDeveloper.HalfFloats), for comparison.
//
// --schedule passes|tiles: Tonalité's ingest as its own passes, or (the default) in fewer passes that work a tile at a
// time in workgroup memory (RawDeveloper.Schedule), which give the same developed frame.
//
// --off highlights,fusedInput,packedRCD,sharedFilters|all: those optimisations switched off
// (RawDeveloper.Optimisations; the same pixels, more memory traffic). Tonalité's own passes are
// `--schedule passes --off all`.
//
// --chroma 4:2:0|4:2:2|4:4:4: the output's layout for still, profile and planes (4:2:0, P010, by default); a movie's
// is its codec's.
//
// --sensels black:white: the frames (in the file, or on standard input) are a decoded ProRes RAW frame's whole mosaic
// instead, width × height little-endian 16-bit sensels at those levels (256:65520 from the clean decoder for the main
// camera); the JSON still gives the size, the colour matrix and the gain.

#if canImport(Metal) && os(macOS)  // a Mac command: elsewhere this compiles to nothing (docs/CI.md)
import Accelerate
import CoreVideo
import Foundation
import ImageIO
import Metal
import Capture
import Video
import MetalKernels
import RawIngest
import UniformTypeIdentifiers

func fail(_ s: String) -> Never {
    FileHandle.standardError.write((s + "\n").data(using: .utf8)!)
    exit(1)
}

var args = Array(CommandLine.arguments.dropFirst())
func option(_ name: String) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    defer { args.removeSubrange(i...(i + 1)) }
    return args[i + 1]
}
let clip = option("--clip").flatMap(Float.init)
let exposure = option("--exposure").flatMap(Float.init) ?? 0
let fps = option("--fps").flatMap(Int.init) ?? 60
let mbps = option("--mbps").flatMap(Double.init) ?? 150
let maxFrames = option("--frames").flatMap(Int.init) ?? Int.max
let each = args.contains("--each")
args.removeAll { $0 == "--each" }
let halfFloats: RawDeveloper.HalfFloats = option("--half").map { s in
    s.split(separator: ",").reduce(into: []) { set, name in
        switch name {
        case "pyramid": set.insert(.pyramid)
        case "rcd": set.insert(.rcd)
        case "mosaic": set.insert(.mosaic)
        case "all": set.formUnion(.all)
        default: fail("--half takes pyramid, rcd, mosaic or all, separated by commas")
        }
    }
} ?? []
var developChoice = DevelopChoice()
if let s = option("--size") {
    switch s {
    case "full": break
    case "half": developChoice.size = .half
    case "half-highlights": (developChoice.size, developChoice.highlights) = (.half, true)
    case "grey": developChoice.size = .grey
    case "combined": developChoice.size = .combined
    default: fail("--size takes full, half, half-highlights, grey or combined")
    }
}
let greyGains: [Float]? = option("--gains").map { s in
    let g = s.split(separator: ",").compactMap { Float($0) }
    guard g.count == 4 else { fail("--gains takes four corrections, blue, even-row green, odd-row green, red: as 1.02,1,1,0.97") }
    return g
}
developChoice.aligned = !args.contains("--unaligned")
args.removeAll { $0 == "--unaligned" }
developChoice.local = !args.contains("--global")
args.removeAll { $0 == "--global" }
let rotate = option("--rotate").flatMap(Int.init) ?? 0
let schedule: RawDeveloper.Schedule = option("--schedule").map { s in
    switch s {
    case "passes": return .passes
    case "tiles": return .tiles
    default: fail("--schedule takes passes or tiles")
    }
} ?? .tiles
var optimisations = RawDeveloper.Optimisations.all
for name in (option("--off") ?? "").split(separator: ",") {
    if name == "all" { optimisations = []; continue }
    guard let o = RawDeveloper.Optimisations.names.first(where: { $0.0 == name })?.1 else {
        fail("--off takes \(RawDeveloper.Optimisations.names.map(\.0).joined(separator: ", ")) or all, separated by commas")
    }
    optimisations.remove(o)
}
var movieFormat = MovieFormat()
movieFormat.audio = .none
var codecGiven = false
if let c = option("--codec") {
    guard let codec = Codec(rawValue: c) else { fail("--codec takes \(Codec.allCases.map(\.rawValue).joined(separator: ", "))") }
    movieFormat.codec = codec
    codecGiven = true
}
movieFormat.speedOverQuality = args.contains("--speed")
args.removeAll { $0 == "--speed" }
if let k = option("--keyframes").flatMap(Double.init) { movieFormat.keyFrameSeconds = k }
let chroma: Chroma = option("--chroma").map { s in
    guard let c = Chroma(rawValue: s) else { fail("--chroma takes 4:2:0, 4:2:2 or 4:4:4") }
    return c
} ?? .c420
let redBlue: MosaicChroma = option("--red-blue").map { s in
    guard let c = MosaicChroma(rawValue: s) else { fail("--red-blue takes values or differences") }
    return c
} ?? .values
let arrangement: MosaicArrangement = option("--arrangement").map { s in
    guard let a = MosaicArrangement(rawValue: s) else { fail("--arrangement takes planes or picture") }
    return a
} ?? .planes
let waveformMode: LivePreview.WaveformMode = option("--waveform").map { s in
    switch s {
    case "luma": return .luma
    case "rgb": return .rgb
    case "parade": return .parade
    default: fail("--waveform takes luma, rgb or parade")
    }
} ?? .rgb
let sensels: (black: Float, white: Float)? = option("--sensels").map { s in
    let l = s.split(separator: ":").compactMap { Float($0) }
    guard l.count == 2, l[0] < l[1] else { fail("--sensels takes black:white, as 256:65520") }
    return (l[0], l[1])
}

guard let device = MTLCreateSystemDefaultDevice() else { fail("no Metal device") }
let kernels: Kernels
do { kernels = try Kernels(device: device) } catch { fail("kernels: \(error)") }

func developer(_ json: String) -> RawDeveloper {
    do {
        let frame = try Btp2Frame(dumpDescription: Data(contentsOf: URL(fileURLWithPath: json)))
        let d = try developChoice.developer(kernels: kernels, frame: frame, halfFloats: halfFloats)
        if sensels != nil, d.onePass { fail("--size half, grey and combined read a 'btp2' frame or a take's mosaic; with --sensels, use --size full or half-highlights") }
        if let sensels { (d.frame.black, d.frame.white) = sensels }
        if let clip { d.clip = clip }
        d.schedule = schedule
        d.optimisations = optimisations
        d.exposure = exposure
        if let greyGains { d.greyGains = greyGains }
        return d
    } catch { fail("\(json): \(error)") }
}

/// The bytes of a frame in a file or on standard input.
func frameBytes(_ f: Btp2Frame) -> Int { sensels == nil ? f.bytesPerRow * f.height : f.width * f.height * 2 }

/// Where a frame's bytes go on the GPU: its rows as 32-bit words, for the unpacking kernel, or (--sensels) the
/// sensels from the frame's origin on.
func inputTexture(_ dev: RawDeveloper) -> MTLTexture {
    let f = dev.frame
    let (format, w, h): (MTLPixelFormat, Int, Int) = sensels == nil ? (.r32Uint, f.wordsPerRow, f.height) : (.r16Uint, dev.width, dev.height)
    let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: w, height: h, mipmapped: false)
    d.usage = [.shaderRead]
    d.storageMode = .managed
    guard let t = device.makeTexture(descriptor: d) else { fail("no texture") }
    return t
}

/// Copies a frame's bytes into `t` (from `inputTexture`) and says how the developer reads them.
func fill(_ t: MTLTexture, _ bytes: Data, _ f: Btp2Frame) -> RawDeveloper.Input {
    precondition(bytes.count >= frameBytes(f))
    bytes.withUnsafeBytes { b in
        if sensels == nil {
            t.replace(region: MTLRegionMake2D(0, 0, f.wordsPerRow, f.height), mipmapLevel: 0,
                      withBytes: b.baseAddress! + f.firstRow * f.bytesPerRow, bytesPerRow: f.bytesPerRow)
        } else {
            let rowBytes = f.width * 2
            t.replace(region: MTLRegionMake2D(0, 0, t.width, t.height), mipmapLevel: 0,
                      withBytes: b.baseAddress! + (f.firstRow + f.origin.y) * rowBytes + f.origin.x * 2, bytesPerRow: rowBytes)
        }
    }
    return sensels == nil ? .btp2(t) : .sensels(t)
}

func develop(_ dev: RawDeveloper, _ texture: MTLTexture, _ bytes: Data, into pb: CVPixelBuffer) -> Double {
    let input = fill(texture, bytes, dev.frame)
    let planes: (luma: MTLTexture, chroma: MTLTexture)
    do { planes = try Biplanar.planes(of: pb, device: device) } catch { fail("\(error)") }
    guard let cmd = kernels.queue.makeCommandBuffer() else { fail("no command buffer") }
    dev.encode(cmd, input, luma: planes.luma, chroma: planes.chroma)
    // The planes are the IOSurface's: bring the GPU's writes back to it.
    if let blit = cmd.makeBlitCommandEncoder() {
        blit.synchronize(resource: planes.luma)
        blit.synchronize(resource: planes.chroma)
        blit.endEncoding()
    }
    if let f = kernels.firstFailure { fail("\(f)") }
    cmd.commit()
    cmd.waitUntilCompleted()
    if let e = cmd.error { fail("GPU: \(e)") }
    return (cmd.gpuEndTime - cmd.gpuStartTime) * 1000
}

func makeBuffer(_ w: Int, _ h: Int) -> CVPixelBuffer {
    do { return try HLG.makeBuffer(width: w, height: h, chroma: chroma) } catch { fail("\(error)") }
}

/// A frame from a file, in a texture of its own.
func load(_ bin: String, _ dev: RawDeveloper) -> RawDeveloper.Input {
    let bytes: Data
    do { bytes = try Data(contentsOf: URL(fileURLWithPath: bin)) } catch { fail("\(error)") }
    guard bytes.count >= frameBytes(dev.frame) else { fail("\(bin) is too short") }
    return fill(inputTexture(dev), bytes, dev.frame)
}

/// An image of the screen's, read back as it is, half floats, and written as a PNG in the colour space its layer would
/// have: encoded into `cmd`, written by the closure returned once `cmd` has completed.
func save(_ t: MTLTexture, _ space: CFString, _ path: String, _ cmd: MTLCommandBuffer) -> () -> Void {
    let rowBytes = t.width * 8
    guard let out = device.makeBuffer(length: rowBytes * t.height, options: .storageModeShared),
          let blit = cmd.makeBlitCommandEncoder() else { fail("no buffer") }
    blit.copy(from: t, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
              sourceSize: MTLSize(width: t.width, height: t.height, depth: 1), to: out, destinationOffset: 0,
              destinationBytesPerRow: rowBytes, destinationBytesPerImage: rowBytes * t.height)
    blit.endEncoding()
    return {
        let info = CGBitmapInfo(rawValue: CGBitmapInfo.floatComponents.rawValue | CGBitmapInfo.byteOrder16Little.rawValue
                                | CGImageAlphaInfo.noneSkipLast.rawValue)
        guard let provider = CGDataProvider(data: Data(bytes: out.contents(), count: out.length) as CFData),
              let image = CGImage(width: t.width, height: t.height, bitsPerComponent: 16, bitsPerPixel: 64, bytesPerRow: rowBytes,
                                  space: CGColorSpace(name: space)!, bitmapInfo: info, provider: provider, decode: nil,
                                  shouldInterpolate: false, intent: .defaultIntent),
              let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { fail("cannot write \(path)") }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { fail("cannot write \(path)") }
    }
}

switch args.first {
case "still":
    guard args.count == 4 else { fail("usage: opengate-develop still <frame.data.bin> <frame.json> <out>") }
    let dev = developer(args[2])
    let bytes: Data
    do { bytes = try Data(contentsOf: URL(fileURLWithPath: args[1])) } catch { fail("\(error)") }
    guard bytes.count >= frameBytes(dev.frame) else { fail("\(args[1]) is too short") }
    let texture = inputTexture(dev)
    let pb = makeBuffer(dev.outputWidth, dev.outputHeight)
    var times: [Double] = []
    for _ in 0..<5 { times.append(develop(dev, texture, bytes, into: pb)) }
    do {
        try HLG.writeStill(pb, heic: URL(fileURLWithPath: args[3] + ".heic"), png: URL(fileURLWithPath: args[3] + ".png"), rotation: rotate)
    } catch { fail("\(error)") }
    print("\(dev.outputWidth)×\(dev.outputHeight), clip \(dev.clip), gain \(dev.frame.gain); GPU ms per frame: \(times.map { String(format: "%.1f", $0) }.joined(separator: " "))")
case "profile":
    guard args.count == 3 else { fail("usage: opengate-develop profile <frame.data.bin> <frame.json>") }
    let dev = developer(args[2])
    let input = load(args[1], dev)
    let planes: (luma: MTLTexture, chroma: MTLTexture)
    do { planes = try Biplanar.planes(of: makeBuffer(dev.outputWidth, dev.outputHeight), device: device) } catch { fail("\(error)") }
    let p: RawDeveloper.Profile
    do { p = try dev.profile(input, luma: planes.luma, chroma: planes.chroma) } catch { fail("\(error)") }
    func row(_ name: String, _ text: String) { print(name.padding(toLength: 18, withPad: " ", startingAt: 0) + text) }
    for k in p.kernels {
        row(k.name, String(format: "%6.2f ms %6.0f MB %5.0f GB/s  (%d dispatch%@)", k.ms, k.megabytes, k.megabytes / k.ms,
                           k.dispatches, k.dispatches == 1 ? "" : "es"))
    }
    if each {
        for d in p.dispatches { row("  " + d.kernel, String(format: "%6.2f ms  %d × %d", d.ms, d.grid.0, d.grid.1)) }
    }
    let mb = p.kernels.reduce(0) { $0 + $1.megabytes }
    row("sum", String(format: "%6.2f ms %6.0f MB  pass by pass", p.kernels.reduce(0) { $0 + $1.ms }, mb))
    row("frame", String(format: "%6.2f ms (slowest %.2f), one command buffer", p.frameMs, p.frameMaxMs))
case "rgb":
    guard args.count == 4 else { fail("usage: opengate-develop rgb <frame.data.bin> <frame.json> <out.f32>") }
    guard developChoice.size == .full else { fail("rgb is the full size's developed frame: the half size keeps none") }
    let dev = developer(args[2])
    let input = load(args[1], dev)
    let rowBytes = dev.width * 8
    guard let cmd = kernels.queue.makeCommandBuffer(),
          let out = device.makeBuffer(length: rowBytes * dev.height, options: .storageModeShared) else { fail("no buffer") }
    dev.encode(cmd, input, luma: nil, chroma: nil)
    if let blit = cmd.makeBlitCommandEncoder() {
        blit.copy(from: dev.rgb, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                  sourceSize: MTLSize(width: dev.width, height: dev.height, depth: 1),
                  to: out, destinationOffset: 0, destinationBytesPerRow: rowBytes, destinationBytesPerImage: rowBytes * dev.height)
        blit.endEncoding()
    }
    if let f = kernels.firstFailure { fail("\(f)") }
    cmd.commit()
    cmd.waitUntilCompleted()
    // Half floats to single (Float16 does not exist on Intel Macs).
    let count = dev.width * dev.height * 4
    var floats = [Float](repeating: 0, count: count)
    floats.withUnsafeMutableBytes { dst in
        var src = vImage_Buffer(data: out.contents(), height: 1, width: vImagePixelCount(count), rowBytes: count * 2)
        var d = vImage_Buffer(data: dst.baseAddress!, height: 1, width: vImagePixelCount(count), rowBytes: count * 4)
        _ = vImageConvert_Planar16FtoPlanarF(&src, &d, 0)
    }
    do { try floats.withUnsafeBytes { try Data($0).write(to: URL(fileURLWithPath: args[3])) } } catch { fail("\(error)") }
    print("\(dev.width)×\(dev.height) RGBA, clip \(dev.clip), GPU \(String(format: "%.1f", (cmd.gpuEndTime - cmd.gpuStartTime) * 1000)) ms")
case "planes":
    // The planes as developed, luma then chroma, rows packed, little-endian 16-bit codes (the 10 bits on top).
    guard args.count == 4 else { fail("usage: opengate-develop planes <frame.data.bin> <frame.json> <out.p010>") }
    let dev = developer(args[2])
    let bytes: Data
    do { bytes = try Data(contentsOf: URL(fileURLWithPath: args[1])) } catch { fail("\(error)") }
    guard bytes.count >= frameBytes(dev.frame) else { fail("\(args[1]) is too short") }
    let pb = makeBuffer(dev.outputWidth, dev.outputHeight)
    _ = develop(dev, inputTexture(dev), bytes, into: pb)
    CVPixelBufferLockBaseAddress(pb, .readOnly)
    var out = Data()
    for p in 0..<2 {
        let base = CVPixelBufferGetBaseAddressOfPlane(pb, p)!, stride = CVPixelBufferGetBytesPerRowOfPlane(pb, p)
        let row = CVPixelBufferGetWidthOfPlane(pb, p) * (p == 0 ? 2 : 4)
        for y in 0..<CVPixelBufferGetHeightOfPlane(pb, p) { out.append(Data(bytes: base + y * stride, count: row)) }
    }
    CVPixelBufferUnlockBaseAddress(pb, .readOnly)
    do { try out.write(to: URL(fileURLWithPath: args[3])) } catch { fail("\(error)") }
    print("\(dev.outputWidth)×\(dev.outputHeight) \(chroma.rawValue) (\(chroma.kernelSuffix))")
case "mosaic":
    guard args.count == 4 else { fail("usage: opengate-develop mosaic <frame.data.bin> <frame.json> <out>") }
    guard developChoice.size == .full else { fail("mosaic compares at full size; for the half size: mosaic-take, then develop-take --size half") }
    let dev = developer(args[2])
    let bytes: Data
    do { bytes = try Data(contentsOf: URL(fileURLWithPath: args[1])) } catch { fail("\(error)") }
    guard bytes.count >= frameBytes(dev.frame) else { fail("\(args[1]) is too short") }
    let words = inputTexture(dev)
    let direct = makeBuffer(dev.outputWidth, dev.outputHeight)
    let gpuDirect = develop(dev, words, bytes, into: direct)
    // The capture stage: packed into a 4:2:2 buffer half as tall as the sensor, or as a picture into a 4:2:0 one.
    let layout = MosaicLayout(frame: dev.frame, fps: fps, rotation: 0, codec: arrangement == .picture ? .hevc : .hevc422, bitsPerSecond: 0,
                              chroma: redBlue, arrangement: arrangement)
    let packer = MosaicPacker(kernels: kernels, layout: layout)
    let packed: CVPixelBuffer, sensels: MTLTexture
    do { packed = try HLG.makeBuffer(width: layout.movieWidth, height: layout.movieHeight, chroma: layout.movieChroma) } catch { fail("\(error)") }
    let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r16Uint, width: dev.width, height: dev.height, mipmapped: false)
    d.usage = [.shaderRead, .shaderWrite]
    d.storageMode = .private
    guard let t = device.makeTexture(descriptor: d) else { fail("no texture") }
    sensels = t
    // The develop stage: unpacked into the sensels the ingest reads, at 16 times the camera's levels, and developed.
    let viaMosaic = makeBuffer(dev.outputWidth, dev.outputHeight)
    let dev2: RawDeveloper
    do {
        var f = dev.frame
        (f.black, f.white) = (layout.black * layout.developScale, layout.white * layout.developScale)
        dev2 = try RawDeveloper(kernels: kernels, frame: f, halfFloats: halfFloats)
        if let clip { dev2.clip = clip }
        dev2.schedule = schedule
        dev2.optimisations = optimisations
        dev2.exposure = exposure
    } catch { fail("\(error)") }
    let src: (luma: MTLTexture, chroma: MTLTexture), dst: (luma: MTLTexture, chroma: MTLTexture)
    do { src = try Biplanar.planes(of: packed, device: device); dst = try Biplanar.planes(of: viaMosaic, device: device) } catch { fail("\(error)") }
    guard let cmd = kernels.queue.makeCommandBuffer() else { fail("no command buffer") }
    packer.encode(cmd, words: words, luma: src.luma, chroma: src.chroma)
    guard let enc = cmd.makeComputeCommandEncoder() else { fail("no encoder") }
    kernels.dispatch("mosaic_unpack", enc, uniforms: [layout.params(origin: dev.frame.origin, outSize: (dev.width, dev.height))],
                     textures: [src.luma, src.chroma, sensels], grid: layout.planeSize)
    enc.endEncoding()
    dev2.encode(cmd, .sensels(sensels), luma: dst.luma, chroma: dst.chroma)
    if let blit = cmd.makeBlitCommandEncoder() {
        for p in [src.luma, src.chroma, dst.luma, dst.chroma] { blit.synchronize(resource: p) }
        blit.endEncoding()
    }
    if let f = kernels.firstFailure { fail("\(f)") }
    cmd.commit()
    cmd.waitUntilCompleted()
    if let e = cmd.error { fail("GPU: \(e)") }
    // The codes each way, plane by plane.
    func codes(_ pb: CVPixelBuffer, _ p: Int) -> [UInt16] {
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        let base = CVPixelBufferGetBaseAddressOfPlane(pb, p)!, stride = CVPixelBufferGetBytesPerRowOfPlane(pb, p)
        let n = CVPixelBufferGetWidthOfPlane(pb, p) * (p == 0 ? 1 : 2), h = CVPixelBufferGetHeightOfPlane(pb, p)
        var out = [UInt16](repeating: 0, count: n * h)
        for y in 0..<h { for x in 0..<n { out[y * n + x] = (base + y * stride).load(fromByteOffset: 2 * x, as: UInt16.self) >> 6 } }
        return out
    }
    let packedLuma = codes(packed, 0), packedChroma = codes(packed, 1)
    print("packed: luma codes \(packedLuma.min()!)…\(packedLuma.max()!), chroma \(packedChroma.min()!)…\(packedChroma.max()!)")
    for (p, name) in [(0, "luma"), (1, "chroma")] {
        let a = codes(direct, p), b = codes(viaMosaic, p)
        var hist: [Int: Int] = [:], sum = 0
        for (x, y) in zip(a, b) { let e = abs(Int(x) - Int(y)); hist[min(e, 8), default: 0] += 1; sum += e }
        let n = Double(a.count)
        let line = (0...8).map { k in String(format: "%@%d %.3f%%", k == 8 ? "≥" : "", k, Double(hist[k] ?? 0) / n * 100) }.joined(separator: ", ")
        print(String(format: "%@: mean |Δ| %.4f codes, max %d; %@", name, Double(sum) / n, zip(a, b).map { abs(Int($0) - Int($1)) }.max() ?? 0, line))
        if p == 0 {
            // Where the largest differences are: the direct codes there, and how far up the frame.
            let w = dev.outputWidth
            let big = zip(a, b).enumerated().filter { abs(Int($0.element.0) - Int($0.element.1)) >= 16 }
            let levels = big.map { Int($0.element.0) }.sorted()
            if !levels.isEmpty {
                print("  \(big.count) luma codes move by 16 or more; direct codes there: min \(levels.first!), median \(levels[levels.count / 2]), max \(levels.last!); "
                      + "rows \(big.map { $0.offset / w }.min()!)…\(big.map { $0.offset / w }.max()!)")
                let top = big.max { abs(Int($0.element.0) - Int($0.element.1)) < abs(Int($1.element.0) - Int($1.element.1)) }!
                print("  the largest at (\(top.offset % w), \(top.offset / w)): \(top.element.0) direct, \(top.element.1) via the mosaic")
            }
        }
    }
    do {
        try HLG.writeStill(direct, heic: nil, png: URL(fileURLWithPath: args[3] + "-direct.png"), rotation: rotate)
        try HLG.writeStill(viaMosaic, heic: nil, png: URL(fileURLWithPath: args[3] + "-mosaic.png"), rotation: rotate)
    } catch { fail("\(error)") }
    print(String(format: "GPU ms: direct %.1f; pack, unpack and develop %.1f", gpuDirect, (cmd.gpuEndTime - cmd.gpuStartTime) * 1000))
case "quality":
    let stills = option("--stills").flatMap(Int.init) ?? 1
    guard args.count == 2 else { fail("usage: opengate-develop quality <take folder> [--stills n]") }
    do {
        let r = try MosaicQuality.run(kernels: kernels, take: URL(fileURLWithPath: args[1]), stills: stills)
        let data = try JSONSerialization.data(withJSONObject: ["summary": r["summary"] ?? [:], "compared": r["compared"] ?? 0,
                                                               "movieMegabitsPerSecond": r["movieMegabitsPerSecond"] ?? 0],
                                              options: [.prettyPrinted, .sortedKeys])
        print(String(decoding: data, as: UTF8.self))
    } catch { fail("\(error)") }
case "develop-take":
    let stopAfter = option("--stop-after").flatMap(Int.init)
    let segmentSeconds = option("--segment-seconds").flatMap(Double.init)
    let inFlight = option("--in-flight").flatMap(Int.init)
    let repeats = max(1, option("--repeat").flatMap(Int.init) ?? 1)
    guard args.count == 2 else { fail("usage: opengate-develop develop-take <take folder>") }
    var format = movieFormat
    format.bitsPerSecond = Int(mbps * 1e6)
    for run in 1...repeats {
    if run > 1 { try? FileManager.default.removeItem(at: URL(fileURLWithPath: args[1]).appendingPathComponent(MosaicDevelop.outputName)) }
    defer {
        if repeats > 1 {
            print(String(format: "after develop %d of %d: GPU memory still allocated %.0f MB", run, repeats, Double(device.currentAllocatedSize) / 1e6))
        }
    }
    do {
        let d = try MosaicDevelop(kernels: kernels, take: URL(fileURLWithPath: args[1]))
        if let segmentSeconds { d.segmentSeconds = segmentSeconds }
        if let inFlight { d.framesInFlight = inFlight }
        if let c = MosaicDevelop.checkpoint(d.take) { print("going on from frame \(c.frames), \(c.segments.count) segment(s) kept") }
        let stats = try d.run(format: format, makeDeveloper: { try developChoice.developer(kernels: kernels, frame: $0) }) { p in
            if p.frame % 30 == 1 { print(String(format: "frame %d of %d, %.1f fps, GPU %.1f ms", p.frame, p.frames, p.fps, p.gpuMs)) }
            return stopAfter.map { p.frame < $0 } ?? true
        }
        try Json.write(stats, to: d.take.appendingPathComponent(MosaicDevelop.statsName))
        print("\(stats["frames"] ?? 0) frames in \(stats["seconds"] ?? 0) s; segments \(stats["segments"] ?? [:])")
    } catch MosaicDevelop.Stop.cancelled {
        let c = MosaicDevelop.checkpoint(URL(fileURLWithPath: args[1]))
        print("stopped (--stop-after); the checkpoint keeps \(c?.frames ?? 0) frames in \(c?.segments.count ?? 0) segment(s)")
    } catch { fail("\(error)") }
    }
case "preview":
    guard args.count == 4 else { fail("usage: opengate-develop preview <frame.data.bin> <frame.json> <out>") }
    let dev = developer(args[2])
    let bytes: Data
    do { bytes = try Data(contentsOf: URL(fileURLWithPath: args[1])) } catch { fail("\(error)") }
    guard bytes.count >= frameBytes(dev.frame) else { fail("\(args[1]) is too short") }
    let pb = makeBuffer(dev.outputWidth, dev.outputHeight)
    _ = develop(dev, inputTexture(dev), bytes, into: pb)
    let preview: LivePreview
    let planes: (luma: MTLTexture, chroma: MTLTexture)
    do {
        preview = try LivePreview(kernels: kernels, outputWidth: dev.outputWidth, outputHeight: dev.outputHeight)
        planes = try Biplanar.planes(of: pb, device: device)
    } catch { fail("\(error)") }
    preview.mode = waveformMode
    var times: [Double] = []
    for _ in 0..<5 {
        guard let cmd = kernels.queue.makeCommandBuffer() else { fail("no command buffer") }
        preview.encode(cmd, luma: planes.luma, chroma: planes.chroma, layout: chroma, slot: 0)
        if let f = kernels.firstFailure { fail("\(f)") }
        cmd.commit()
        cmd.waitUntilCompleted()
        if let e = cmd.error { fail("GPU: \(e)") }
        times.append((cmd.gpuEndTime - cmd.gpuStartTime) * 1000)
    }
    guard let cmd = kernels.queue.makeCommandBuffer() else { fail("no command buffer") }
    let writes = [save(preview.images[0], CGColorSpace.itur_2100_HLG, args[3] + "-preview.png", cmd),
                  save(preview.waves[0], CGColorSpace.extendedLinearSRGB, args[3] + "-waveform.png", cmd)]
    if let f = kernels.firstFailure { fail("\(f)") }
    cmd.commit()
    cmd.waitUntilCompleted()
    writes.forEach { $0() }
    print("preview \(preview.width)×\(preview.height), waveform \(LivePreview.waveColumns)×\(LivePreview.waveLevels) (\(waveformMode)); GPU ms: "
          + times.map { String(format: "%.2f", $0) }.joined(separator: " "))
case "monitor":
    guard args.count == 4 else { fail("usage: opengate-develop monitor <frame.data.bin> <frame.json> <out>") }
    let frame: Btp2Frame
    let bytes: Data
    let monitor: SensorMonitor
    do {
        // An OpenGateLab dump's description, or a take's reference frame's (`ref/frameNNNNN.json`, MosaicQuality).
        let json = try Data(contentsOf: URL(fileURLWithPath: args[2]))
        if let f = try? Btp2Frame(dumpDescription: json) {
            frame = f
        } else {
            guard let r = try JSONSerialization.jsonObject(with: json) as? [String: Any], let w = r["width"] as? Int,
                  let h = r["height"] as? Int, let pattern = r["pattern"] as? Int, let black = (r["black"] as? NSNumber)?.floatValue,
                  let white = (r["white"] as? NSNumber)?.floatValue, let gain = (r["gain"] as? NSNumber)?.floatValue,
                  let matrix = (r["matrix"] as? [NSNumber])?.map(\.floatValue) else { fail("\(args[2]): not a frame's description") }
            frame = try Btp2Frame(width: w, height: h, pattern: pattern, black: black, white: white, cameraToXYZ: matrix, gain: gain)
        }
        bytes = try Data(contentsOf: URL(fileURLWithPath: args[1]))
        monitor = try SensorMonitor(kernels: kernels, frame: frame)
    } catch { fail("\(error)") }
    guard bytes.count >= frame.bytesPerRow * frame.height else { fail("\(args[1]) is too short") }
    let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r32Uint, width: frame.wordsPerRow, height: frame.height, mipmapped: false)
    d.usage = [.shaderRead]
    d.storageMode = .managed
    guard let words = device.makeTexture(descriptor: d) else { fail("no texture") }
    bytes.withUnsafeBytes { b in
        words.replace(region: MTLRegionMake2D(0, 0, frame.wordsPerRow, frame.height), mipmapLevel: 0, withBytes: b.baseAddress!,
                      bytesPerRow: frame.bytesPerRow)
    }
    (monitor.mode, monitor.exposure) = (waveformMode, exposure)
    func run(_ also: ((MTLCommandBuffer) -> [() -> Void])? = nil) -> Double {
        guard let cmd = kernels.queue.makeCommandBuffer() else { fail("no command buffer") }
        monitor.encode(cmd, words: words, frame: frame, slot: 0)
        let writes = also?(cmd) ?? []
        if let f = kernels.firstFailure { fail("\(f)") }
        cmd.commit()
        cmd.waitUntilCompleted()
        if let e = cmd.error { fail("GPU: \(e)") }
        writes.forEach { $0() }
        return (cmd.gpuEndTime - cmd.gpuStartTime) * 1000
    }
    let looks: [(SensorMonitor.Look, String)] = [(.hlg, "hlg"), (.standard, "standard"), (.rendered, "final")]
    let overlays: [(SensorMonitor.Overlay, String)] = [(.none, "picture"), (.zebras, "zebras"), (.falseColour, "false-colour")]
    for (look, l) in looks {
        for (overlay, o) in overlays {
            (monitor.look, monitor.overlay) = (look, overlay)
            _ = run { [save(monitor.images[0], CGColorSpace.itur_2100_HLG, args[3] + "-\(l)-\(o).png", $0)] }
        }
    }
    (monitor.look, monitor.overlay) = (.hlg, .none)
    _ = run { [save(monitor.waves[0], CGColorSpace.extendedLinearSRGB, args[3] + "-waveform.png", $0)] }
    let times = (0..<5).map { _ in run() }
    let f = monitor.figures(slot: 0)
    monitor.waveforms = false
    let alone = (0..<5).map { _ in run() }
    print(String(format: "monitor %d×%d; clipped %.3f %%, within half a stop of the clip %.3f %%, in the noise %.2f %%; middle grey %.2f stops "
                 + "under the clip (gain %.2f)", monitor.width, monitor.height, f.clipped * 100, f.near * 100, f.dark * 100,
                 monitor.greyStops(frame), frame.gain))
    print("GPU ms with the waveforms: " + times.map { String(format: "%.2f", $0) }.joined(separator: " ")
          + "; without: " + alone.map { String(format: "%.2f", $0) }.joined(separator: " "))
case "movie":
    guard args.count == 3 else { fail("usage: opengate-develop movie <frame.json> <out.mov>") }
    let dev = developer(args[1])
    let size = frameBytes(dev.frame)
    let writer: HLGMovieWriter
    do {
        movieFormat.bitsPerSecond = Int(mbps * 1e6)
        writer = try HLGMovieWriter(url: URL(fileURLWithPath: args[2]), width: dev.outputWidth, height: dev.outputHeight, fps: fps,
                                    format: movieFormat, realTime: false, rotation: rotate)
    } catch { fail("\(error)") }
    for note in writer.notes { FileHandle.standardError.write("note: \(note)\n".data(using: .utf8)!) }
    let texture = inputTexture(dev)
    let stdin = FileHandle.standardInput
    var n = 0, gpu = 0.0
    let t0 = Date()
    while n < maxFrames {
        var bytes = Data()
        while bytes.count < size, let more = try? stdin.read(upToCount: size - bytes.count), !more.isEmpty { bytes.append(more) }
        if bytes.count < size { break }
        do {
            let pb = try writer.makeBuffer()
            gpu += develop(dev, texture, bytes, into: pb)
            try writer.append(pb, index: n)
        } catch { fail("frame \(n): \(error)") }
        n += 1
        if n % 60 == 0 { FileHandle.standardError.write("\(n) frames\n".data(using: .utf8)!) }
    }
    do { try writer.finish() } catch { fail("\(error)") }
    print(String(format: "%d frames, %.1f s; GPU %.1f ms a frame", n, Date().timeIntervalSince(t0), gpu / Double(max(n, 1))))
    let info = MovieInfo.describe(URL(fileURLWithPath: args[2]))
    if let data = try? JSONSerialization.data(withJSONObject: info, options: [.prettyPrinted, .sortedKeys]) {
        print(String(decoding: data, as: UTF8.self))
    }
case "mosaic-take":
    let every = option("--every").flatMap(Int.init) ?? 1
    var sound = AudioFormat.none
    var tone: StandInSound?
    if let s = option("--sound") {
        guard let a = AudioFormat(rawValue: s), a != .none else { fail("--sound takes aac or lpcm") }
        sound = a
        tone = StandInSound(StandInTone(hertz: option("--tone").flatMap(Double.init) ?? 1000,
                                        level: option("--tone-level").flatMap(Double.init) ?? -12))
    }
    guard args.count == 3 else { fail("usage: opengate-develop mosaic-take <frame.json> <take folder>") }
    let dev = developer(args[1])
    let take = URL(fileURLWithPath: args[2])
    let size = frameBytes(dev.frame)
    var format = movieFormat
    format.audio = sound
    // The picture is 4:2:0: HEVC Main 10, which a Mac's encoder has.
    if !codecGiven { format.codec = arrangement == .picture ? .hevc : .proRes422HQ }
    if arrangement == .picture, format.codec.chroma != .c420 { fail("the mosaic as a picture is 4:2:0: --codec hevc") }
    format.bitsPerSecond = Int(mbps * 1e6)
    var layout = MosaicLayout(frame: dev.frame, fps: fps, rotation: rotate, codec: format.codec, bitsPerSecond: format.bitsPerSecond,
                              chroma: redBlue, arrangement: arrangement)
    layout.movie = MosaicLayout.movieName(recordedAt: Date())
    let packer = MosaicPacker(kernels: kernels, layout: layout)
    let writer: HLGMovieWriter
    do {
        try FileManager.default.createDirectory(at: take, withIntermediateDirectories: true)
        try layout.write(take)
        writer = try HLGMovieWriter(url: layout.movieURL(take), width: layout.movieWidth,
                                    height: layout.movieHeight, fps: fps, format: format, realTime: false, hlg: false)
    } catch { fail("\(error)") }
    let log = MosaicFrameLog(take: take)
    let words = inputTexture(dev)
    let stdin = FileHandle.standardInput
    var n = 0
    while n < maxFrames {
        var bytes = Data()
        while bytes.count < size, let more = try? stdin.read(upToCount: size - bytes.count), !more.isEmpty { bytes.append(more) }
        if bytes.count < size { break }
        do {
            guard case .btp2(let w) = fill(words, bytes, dev.frame) else { fail("mosaic-take reads 'btp2' frames, not --sensels") }
            let pb = try writer.makeBuffer()
            let planes = try Biplanar.planes(of: pb, device: device)
            guard let cmd = kernels.queue.makeCommandBuffer() else { fail("no command buffer") }
            packer.encode(cmd, words: w, luma: planes.luma, chroma: planes.chroma)
            if let blit = cmd.makeBlitCommandEncoder() {
                blit.synchronize(resource: planes.luma)
                blit.synchronize(resource: planes.chroma)
                blit.endEncoding()
            }
            if let f = kernels.firstFailure { fail("\(f)") }
            cmd.commit()
            cmd.waitUntilCompleted()
            if let tone { try tone.append(pb, index: n, to: writer) } else { try writer.append(pb, index: n) }
            let t = Double(n) / Double(fps)
            log.write(MosaicFrame(t: t, frame: dev.frame))
            if n % every == 0 { try MosaicQuality.write(take: take, n: n, t: t, frame: dev.frame, rows: bytes.prefix(size)) }
        } catch { fail("frame \(n): \(error)") }
        n += 1
    }
    log.close()
    do {
        if let tone { try tone.finish(writer, frames: n) } else { try writer.finish() }
    } catch { fail("\(error)") }
    print("\(n) frames of the mosaic, \(format.codec.label), "
          + (tone.map { String(format: "with a %.0f Hz tone at %.0f dBFS (%@), ", $0.tone.hertz, $0.tone.level, format.audio.rawValue) } ?? "")
          + "into \(take.path)")
case "synthetic":
    let w = option("--width").flatMap(Int.init) ?? 1024
    let h = option("--height").flatMap(Int.init) ?? 768
    guard args.count == 2 else { fail("usage: opengate-develop synthetic <frame.json> [--width w] [--height h] [--frames n]") }
    guard w % 8 == 0, w >= 64, h % 2 == 0, h >= 64 else { fail("--width a multiple of 8, --height even, both 64 or more") }
    let (black, white): (Float, Float) = (256, 4095)
    // White-balanced camera RGB → XYZ: the scene is made in linear Rec. 709, so the matrix is Rec. 709's (D65).
    let rec709: [Float] = [0.4124, 0.3576, 0.1805, 0.2126, 0.7152, 0.0722, 0.0193, 0.1192, 0.9505]
    let matrix = rec709.map { String(format: "%08x", $0.bitPattern.bigEndian) }.joined()
    let description: [String: Any] = [
        "width": w, "height": h, "bytesPerRow": w * 3 / 2,
        "attachments": ["propagate": [
            "ProResRAW_BayerPattern": 3, "ProResRAW_BlackLevel": black, "ProResRAW_WhiteLevel": white,
            "ProResRAW_GainFactor": 1, "ProResRAW_ColorMatrix": ["hex": matrix],
        ] as [String: Any]],
    ]
    do {
        try JSONSerialization.data(withJSONObject: description, options: [.prettyPrinted, .sortedKeys])
            .write(to: URL(fileURLWithPath: args[1]))
    } catch { fail("\(error)") }
    guard maxFrames != Int.max else { break }
    let bars: [SIMD3<Float>] = [[0.6, 0.6, 0.6], [0.6, 0.6, 0.05], [0.05, 0.6, 0.6], [0.05, 0.6, 0.05],
                                [0.6, 0.05, 0.6], [0.6, 0.05, 0.05], [0.05, 0.05, 0.6], [0.02, 0.02, 0.02]]
    var row = [UInt8](repeating: 0, count: w * 3 / 2)
    let out = FileHandle.standardOutput
    for n in 0..<maxFrames {
        var frame = Data(capacity: row.count * h)
        for y in 0..<h {
            for x in stride(from: 0, to: w, by: 2) {
                // BGGR: blue at (0, 0), red at (1, 1), green elsewhere.
                func sensel(_ x: Int) -> Int {
                    let rgb: SIMD3<Float>
                    if y < h * 2 / 3 {
                        rgb = bars[((x + n * 4) * bars.count / w) % bars.count]
                    } else {
                        let v = Float(x) / Float(w)
                        rgb = SIMD3(repeating: v * v * 0.9)
                    }
                    let c = (y % 2 == 0) ? (x % 2 == 0 ? rgb.z : rgb.y) : (x % 2 == 0 ? rgb.y : rgb.x)
                    return Int((black + c * (white - black)).rounded())
                }
                // Two sensels in three bytes: the first's bits 11–4, the second's, then their bits 3–0, the first's low.
                let a = sensel(x), b = sensel(x + 1)
                let i = x / 2 * 3
                row[i] = UInt8(a >> 4)
                row[i + 1] = UInt8(b >> 4)
                row[i + 2] = UInt8((a & 0xF) | ((b & 0xF) << 4))
            }
            frame.append(contentsOf: row)
        }
        out.write(frame)
    }
case "maps":
    guard args.count == 4 else { fail("usage: opengate-develop maps <frame.data.bin> <frame.json> <out>") }
    let dev = developer(args[2])
    guard sensels == nil else { fail("maps reads a 'btp2' frame") }
    let input = load(args[1], dev)
    do {
        let maps = try GreyMaps(kernels: kernels, frame: dev.frame)
        (maps.aligned, maps.local) = (developChoice.aligned, developChoice.local)
        let (s, c) = try maps.stats(input)
        let corrections = greyGains.map { GreyCorrections(gains: $0) }
            ?? GreyCorrections.estimate(sums: s, counts: c, frames: [], tiles: s.count)
        maps.gains = corrections.gains
        let (w, h) = (dev.frame.width, dev.frame.height)
        let grey = try GreyMaps.texture(device, .r16Uint, w, h), colour = try GreyMaps.texture(device, .rgba16Uint, w / 2, h / 2)
        guard let cmd = kernels.queue.makeCommandBuffer() else { fail("no command buffer") }
        maps.encodeGrey(cmd, input, into: grey)
        maps.encodeColour(cmd, input, into: colour)
        GreyMaps.synchronize(cmd, [grey, colour])
        if let f = kernels.firstFailure { fail("\(f)") }
        cmd.commit()
        cmd.waitUntilCompleted()
        if let e = cmd.error { fail("GPU: \(e)") }
        try GreyMaps.writePNG(GreyMaps.values(grey, channels: 1), width: w, height: h, channels: 1, to: URL(fileURLWithPath: args[3] + "-grey.png"))
        try GreyMaps.writePNG(GreyMaps.values(colour, channels: 4), width: w / 2, height: h / 2, channels: 4,
                              to: URL(fileURLWithPath: args[3] + "-colour.png"))
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        try e.encode(corrections).write(to: URL(fileURLWithPath: args[3] + "-grey.json"))
        print(String(format: "%d×%d grey, %d×%d colour; corrections (blue, even green, odd green, red) %@; %d of %d tiles counted; GPU %.1f ms",
                     w, h, w / 2, h / 2, corrections.gains.map { String(format: "%.4f", $0) }.joined(separator: ", "),
                     corrections.tilesUsed, corrections.tiles, (cmd.gpuEndTime - cmd.gpuStartTime) * 1000))
    } catch { fail("\(error)") }
case "grey-maps":
    let every = option("--every").flatMap(Int.init) ?? 1
    let out = option("--out").map { URL(fileURLWithPath: $0) }
    guard args.count == 2 else { fail("usage: opengate-develop grey-maps <take folder>") }
    do {
        let t0 = Date()
        let r = try GreyMaps.writeTake(URL(fileURLWithPath: args[1]), kernels: kernels, out: out, every: every, limit: maxFrames,
                                       aligned: developChoice.aligned, local: developChoice.local) { n in
            if n % 10 == 1 { print("\(n) frames") }
            return true
        }
        let frames = (r["frames"] as? [Any])?.count ?? 0
        print(String(format: "%d frames' maps in %.1f s; corrections %@", frames, Date().timeIntervalSince(t0),
                     ((r["corrections"] as? [Float]) ?? []).map { String(format: "%.4f", $0) }.joined(separator: ", ")))
    } catch { fail("\(error)") }
default:
    fail("usage: opengate-develop still|rgb|planes|profile|preview|movie|mosaic|mosaic-take|quality|develop-take|maps|grey-maps …")
}
#endif
