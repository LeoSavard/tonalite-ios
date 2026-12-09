// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité NLE, by LeoSavard on GitHub.
//
// opengate-develop: the open-gate recorder's GPU path on a Mac, for testing without the phone.
//
//   opengate-develop still <frameNNNN.data.bin> <frameNNNN.json> <out> [--clip c] [--exposure stops] [--rotate degrees]
//       one OpenGateLab dump → <out>.heic (HLG, HDR) and <out>.png (standard range)
//   opengate-develop rgb <frameNNNN.data.bin> <frameNNNN.json> <out.f32> [--clip c]
//       the developed frame before the output (camera RGB and clip coverage), as 32-bit floats, for parity
//   opengate-develop profile <frameNNNN.data.bin> <frameNNNN.json>
//       GPU time of a frame in one command buffer, and of each pass in a command buffer of its own
//   opengate-develop movie <frameNNNN.json> <out.mov> [--fps 60] [--mbps 150] [--frames n] [--clip c] [--exposure stops]
//                          [--rotate degrees]
//       'btp2' frames on standard input (bytesPerRow × height bytes each, described by the JSON) → HEVC Main 10 HLG

import Accelerate
import CoreVideo
import Foundation
import Metal
import OpenGateKit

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
let rotate = option("--rotate").flatMap(Int.init) ?? 0

guard let device = MTLCreateSystemDefaultDevice() else { fail("no Metal device") }
let kernels: Kernels
do { kernels = try Kernels(device: device) } catch { fail("kernels: \(error)") }

func developer(_ json: String) -> RawDeveloper {
    do {
        let frame = try Btp2Frame(dumpDescription: Data(contentsOf: URL(fileURLWithPath: json)))
        let d = try RawDeveloper(kernels: kernels, frame: frame)
        if let clip { d.clip = clip }
        d.exposure = exposure
        return d
    } catch { fail("\(json): \(error)") }
}

/// The frame's rows as 32-bit words, for the unpacking kernel.
func wordsTexture(_ f: Btp2Frame) -> MTLTexture {
    let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r32Uint, width: f.wordsPerRow, height: f.height, mipmapped: false)
    d.usage = [.shaderRead]
    d.storageMode = .managed
    guard let t = device.makeTexture(descriptor: d) else { fail("no texture") }
    return t
}

func develop(_ dev: RawDeveloper, _ words: MTLTexture, _ bytes: Data, into pb: CVPixelBuffer) -> Double {
    let f = dev.frame
    bytes.withUnsafeBytes {
        words.replace(region: MTLRegionMake2D(0, 0, f.wordsPerRow, f.height), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: f.bytesPerRow)
    }
    let planes: (luma: MTLTexture, chroma: MTLTexture)
    do { planes = try HLG.planes(of: pb, device: device) } catch { fail("\(error)") }
    guard let cmd = kernels.queue.makeCommandBuffer() else { fail("no command buffer") }
    dev.encode(cmd, words: words, luma: planes.luma, chroma: planes.chroma)
    // The planes are the IOSurface's: bring the GPU's writes back to it.
    if let blit = cmd.makeBlitCommandEncoder() {
        blit.synchronize(resource: planes.luma)
        blit.synchronize(resource: planes.chroma)
        blit.endEncoding()
    }
    cmd.commit()
    cmd.waitUntilCompleted()
    if let e = cmd.error { fail("GPU: \(e)") }
    return (cmd.gpuEndTime - cmd.gpuStartTime) * 1000
}

func makeBuffer(_ w: Int, _ h: Int) -> CVPixelBuffer {
    do { return try HLG.makeBuffer(width: w, height: h) } catch { fail("\(error)") }
}

/// A dump's frame, in a words texture of its own.
func load(_ bin: String, _ dev: RawDeveloper) -> MTLTexture {
    let bytes: Data
    do { bytes = try Data(contentsOf: URL(fileURLWithPath: bin)) } catch { fail("\(error)") }
    let f = dev.frame
    guard bytes.count >= f.bytesPerRow * f.height else { fail("\(bin) is too short") }
    let words = wordsTexture(f)
    bytes.withUnsafeBytes {
        words.replace(region: MTLRegionMake2D(0, 0, f.wordsPerRow, f.height), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: f.bytesPerRow)
    }
    return words
}

switch args.first {
case "still":
    guard args.count == 4 else { fail("usage: opengate-develop still <frame.data.bin> <frame.json> <out>") }
    let dev = developer(args[2])
    let bytes: Data
    do { bytes = try Data(contentsOf: URL(fileURLWithPath: args[1])) } catch { fail("\(error)") }
    guard bytes.count >= dev.frame.bytesPerRow * dev.frame.height else { fail("\(args[1]) is too short") }
    let words = wordsTexture(dev.frame)
    let pb = makeBuffer(dev.outputWidth, dev.outputHeight)
    var times: [Double] = []
    for _ in 0..<5 { times.append(develop(dev, words, bytes, into: pb)) }
    do {
        try HLG.writeStill(pb, heic: URL(fileURLWithPath: args[3] + ".heic"), png: URL(fileURLWithPath: args[3] + ".png"), rotation: rotate)
    } catch { fail("\(error)") }
    print("\(dev.outputWidth)×\(dev.outputHeight), clip \(dev.clip), gain \(dev.frame.gain); GPU ms per frame: \(times.map { String(format: "%.1f", $0) }.joined(separator: " "))")
case "profile":
    guard args.count == 3 else { fail("usage: opengate-develop profile <frame.data.bin> <frame.json>") }
    let dev = developer(args[2])
    let words = load(args[1], dev)
    let planes: (luma: MTLTexture, chroma: MTLTexture)
    do { planes = try HLG.planes(of: makeBuffer(dev.outputWidth, dev.outputHeight), device: device) } catch { fail("\(error)") }
    let p: RawDeveloper.Profile
    do { p = try dev.profile(words: words, luma: planes.luma, chroma: planes.chroma) } catch { fail("\(error)") }
    func row(_ name: String, _ text: String) { print(name.padding(toLength: 18, withPad: " ", startingAt: 0) + text) }
    for k in p.kernels {
        row(k.name, String(format: "%6.2f ms %6.0f MB %5.0f GB/s  (%d dispatch%@)", k.ms, k.megabytes, k.megabytes / k.ms,
                           k.dispatches, k.dispatches == 1 ? "" : "es"))
    }
    let mb = p.kernels.reduce(0) { $0 + $1.megabytes }
    row("sum", String(format: "%6.2f ms %6.0f MB  pass by pass", p.kernels.reduce(0) { $0 + $1.ms }, mb))
    row("frame", String(format: "%6.2f ms (slowest %.2f), one command buffer", p.frameMs, p.frameMaxMs))
case "rgb":
    guard args.count == 4 else { fail("usage: opengate-develop rgb <frame.data.bin> <frame.json> <out.f32>") }
    let dev = developer(args[2])
    let words = load(args[1], dev)
    let rowBytes = dev.width * 8
    guard let cmd = kernels.queue.makeCommandBuffer(),
          let out = device.makeBuffer(length: rowBytes * dev.height, options: .storageModeShared) else { fail("no buffer") }
    dev.encode(cmd, words: words, luma: nil, chroma: nil)
    if let blit = cmd.makeBlitCommandEncoder() {
        blit.copy(from: dev.rgb, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                  sourceSize: MTLSize(width: dev.width, height: dev.height, depth: 1),
                  to: out, destinationOffset: 0, destinationBytesPerRow: rowBytes, destinationBytesPerImage: rowBytes * dev.height)
        blit.endEncoding()
    }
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
case "movie":
    guard args.count == 3 else { fail("usage: opengate-develop movie <frame.json> <out.mov>") }
    let dev = developer(args[1])
    let f = dev.frame
    let size = f.bytesPerRow * f.height
    let writer: HLGMovieWriter
    do {
        writer = try HLGMovieWriter(url: URL(fileURLWithPath: args[2]), width: dev.outputWidth, height: dev.outputHeight, fps: fps,
                                    bitsPerSecond: Int(mbps * 1e6), realTime: false, rotation: rotate)
    } catch { fail("\(error)") }
    let words = wordsTexture(f)
    let stdin = FileHandle.standardInput
    var n = 0, gpu = 0.0
    let t0 = Date()
    while n < maxFrames {
        var bytes = Data()
        while bytes.count < size, let more = try? stdin.read(upToCount: size - bytes.count), !more.isEmpty { bytes.append(more) }
        if bytes.count < size { break }
        do {
            let pb = try writer.makeBuffer()
            gpu += develop(dev, words, bytes, into: pb)
            try writer.append(pb, index: n)
        } catch { fail("frame \(n): \(error)") }
        n += 1
        if n % 60 == 0 { FileHandle.standardError.write("\(n) frames\n".data(using: .utf8)!) }
    }
    do { try writer.finish() } catch { fail("\(error)") }
    print(String(format: "%d frames, %.1f s; GPU %.1f ms a frame", n, Date().timeIntervalSince(t0), gpu / Double(max(n, 1))))
default:
    fail("usage: opengate-develop still|rgb|profile|movie …")
}
