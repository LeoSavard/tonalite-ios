// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Mac-only: the take develop on this machine's GPU, on drawn mosaics whose answer is known (as tonality-nle's
// crates/nle-develop/tests/develop.rs draws them). A mosaic of one colour develops to that colour at full size and
// at half size; the full size's tiles give what Tonalité's passes give; and the full and the half size of one smooth
// scene agree. The full size goes the way the app's develop does (MosaicDevelop): unpacked sensels to
// `RawDeveloper`, its default schedule and optimisations; and from the camera's frame packed into a take's mosaic and
// unpacked again (`mosaic_pack`, `mosaic_unpack`), as a take is recorded and developed, less the movie's encoder.

#if canImport(Metal)
import Capture
import Foundation
import Metal
import MetalKernels
import RawIngest
import Testing
import Video

@Suite("The develop's full size")
struct FullSizeTests {
    /// The sensor: BGGR, the main camera's levels. Not whole tiles, so that the last tiles hang over the edge.
    static let sensor = (width: 264, height: 200)
    static let (black, white): (Float, Float) = (16, 4095)
    /// A flat scene's colour: white-balanced camera RGB, 1 at the sensor's white.
    static let flat: [Float] = [0.30, 0.42, 0.24]
    static let matrix: [Float] = [0.60, 0.25, 0.10, 0.28, 0.66, 0.06, 0.03, 0.12, 0.94]
    static let gain: Float = 2

    /// A scene's slow changes of colour: nothing a demosaic can get wrong.
    static func smooth(_ x: Int, _ y: Int) -> [Float] {
        let (u, v) = (Float(x) / Float(sensor.width), Float(y) / Float(sensor.height))
        return [0.08 + 0.50 * u, 0.10 + 0.35 * (0.5 + 0.5 * sin(6.3 * v)), 0.06 + 0.45 * (1 - v)]
    }

    /// The scene as the sensor's 12-bit sensels, BGGR, row after row.
    static func sensels(sensor: (width: Int, height: Int) = sensor, _ rgb: (Int, Int) -> [Float]) -> [UInt16] {
        var out = [UInt16](repeating: 0, count: sensor.width * sensor.height)
        for y in 0..<sensor.height {
            for x in 0..<sensor.width {
                let channel = (x % 2, y % 2) == (0, 0) ? 2 : ((x % 2, y % 2) == (1, 1) ? 0 : 1)
                let s = black + (white - black) * rgb(x, y)[channel]
                out[y * sensor.width + x] = UInt16(min(max(s.rounded(), 0), white))
            }
        }
        return out
    }

    struct Picture {
        var width = 0, height = 0
        /// 10-bit codes, each plane at the picture's size (4:4:4).
        var y: [Int] = [], cb: [Int] = [], cr: [Int] = []
    }

    static func texture(_ device: MTLDevice, _ w: Int, _ h: Int, _ format: MTLPixelFormat) throws -> MTLTexture {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: w, height: h, mipmapped: false)
        d.usage = [.shaderRead, .shaderWrite]
        d.storageMode = device.hasUnifiedMemory ? .shared : .managed
        guard let t = device.makeTexture(descriptor: d) else { throw SetupError("no \(w)×\(h) texture") }
        return t
    }

    /// Where the develop's sensels come from.
    enum Source {
        /// The half size in one pass from the camera's packed frame; any other develop from unpacked sensels at 16
        /// times the camera's levels.
        case camera
        /// The camera's frame packed into a take's mosaic (`mosaic_pack`), its chroma plane holding that; then as
        /// `MosaicDevelop` develops a take: the half size in one pass from the mosaic, any other from the sensels
        /// `mosaic_unpack` writes.
        case take(MosaicChroma)
    }

    /// The camera's frame as its 32-bit words: 'btp2', two sensels in three bytes, their high bytes, then both low
    /// nibbles, the first's in the low half.
    static func words(_ device: MTLDevice, _ sensels: [UInt16], _ frame: Btp2Frame) throws -> MTLTexture {
        var bytes = [UInt8]()
        for i in stride(from: 0, to: sensels.count, by: 2) {
            let (a, b) = (sensels[i], sensels[i + 1])
            bytes += [UInt8(a >> 4), UInt8(b >> 4), UInt8((a & 15) | ((b & 15) << 4))]
        }
        let t = try texture(device, frame.wordsPerRow, frame.height, .r32Uint)
        t.replace(region: MTLRegionMake2D(0, 0, frame.wordsPerRow, frame.height), mipmapLevel: 0, withBytes: bytes, bytesPerRow: frame.bytesPerRow)
        return t
    }

    /// Develops the sensels to 4:4:4 planes.
    static func develop(_ sensels: [UInt16], size: DevelopSize, highlights: Bool = false, schedule: RawDeveloper.Schedule = .tiles,
                        optimisations: RawDeveloper.Optimisations = .all, from source: Source = .camera,
                        sensor: (width: Int, height: Int) = sensor) throws -> Picture {
        guard let device = MTLCreateSystemDefaultDevice() else { throw SetupError("no Metal device") }
        let kernels = try Kernels(device: device)
        let (w, h) = sensor
        func described(_ scale: Float) throws -> Btp2Frame {
            try Btp2Frame(width: w, height: h, pattern: 3, black: black * scale, white: white * scale, cameraToXYZ: matrix, gain: gain)
        }
        let onePass = size == .half && !highlights
        var camera = true
        if case .take = source { camera = false }
        let frame = try described(onePass && camera ? 1 : 16)
        let dev = try RawDeveloper(kernels: kernels, frame: frame, size: size, halfHighlights: highlights)
        dev.schedule = schedule
        dev.optimisations = optimisations
        guard let cmd = kernels.queue.makeCommandBuffer() else { throw SetupError("no command buffer") }
        let input: RawDeveloper.Input
        switch source {
        case .camera where onePass:
            input = .btp2(try words(device, sensels, frame))
        case .camera:
            // From the first red sensel on (`frame.origin`), as `mosaic_unpack` writes them.
            let (dw, dh) = frame.developedSize
            var cropped = [UInt16](repeating: 0, count: dw * dh)
            for y in 0..<dh { for x in 0..<dw { cropped[y * dw + x] = sensels[(y + frame.origin.y) * w + x + frame.origin.x] * 16 } }
            let t = try texture(device, dw, dh, .r16Uint)
            t.replace(region: MTLRegionMake2D(0, 0, dw, dh), mipmapLevel: 0, withBytes: cropped, bytesPerRow: dw * 2)
            input = .sensels(t)
        case .take(let chroma):
            let shot = try described(1)
            let layout = MosaicLayout(frame: shot, fps: 30, rotation: 0, codec: .hevc422, bitsPerSecond: 0, chroma: chroma)
            let plane = layout.planeSize
            let packedLuma = try texture(device, layout.movieWidth, layout.movieHeight, .r16Uint)
            let packedChroma = try texture(device, plane.width, plane.height, .rg16Uint)
            MosaicPacker(kernels: kernels, layout: layout).encode(cmd, words: try words(device, sensels, shot), luma: packedLuma, chroma: packedChroma)
            if dev.onePass {
                input = .mosaic(luma: packedLuma, chroma: packedChroma, params: layout.params())
            } else {
                let unpacked = try texture(device, dev.width, dev.height, .r16Uint)
                guard let enc = cmd.makeComputeCommandEncoder() else { throw SetupError("no command encoder") }
                kernels.dispatch("mosaic_unpack", enc, uniforms: [layout.params(origin: frame.origin, outSize: (dev.width, dev.height))],
                                 textures: [packedLuma, packedChroma, unpacked], grid: plane)
                enc.endEncoding()
                input = .sensels(unpacked)
            }
        }
        let (ow, oh) = (dev.outputWidth, dev.outputHeight)
        let luma = try texture(device, ow, oh, .r16Uint), chroma = try texture(device, ow, oh, .rg16Uint)
        dev.encode(cmd, input, luma: luma, chroma: chroma)
        if luma.storageMode == .managed, let blit = cmd.makeBlitCommandEncoder() {
            blit.synchronize(resource: luma)
            blit.synchronize(resource: chroma)
            blit.endEncoding()
        }
        cmd.commit()
        cmd.waitUntilCompleted()
        if let e = cmd.error { throw SetupError("GPU: \(e)") }
        var l = [UInt16](repeating: 0, count: ow * oh), c = [UInt16](repeating: 0, count: ow * oh * 2)
        luma.getBytes(&l, bytesPerRow: ow * 2, from: MTLRegionMake2D(0, 0, ow, oh), mipmapLevel: 0)
        chroma.getBytes(&c, bytesPerRow: ow * 4, from: MTLRegionMake2D(0, 0, ow, oh), mipmapLevel: 0)
        return Picture(width: ow, height: oh, y: l.map { Int($0 >> 6) }, cb: (0..<ow * oh).map { Int(c[2 * $0] >> 6) },
                       cr: (0..<ow * oh).map { Int(c[2 * $0 + 1] >> 6) })
    }

    // video/hlg.wgsl and video/hlg_block.wgsl, on the CPU.
    static func codes(_ cam: [Float]) -> [Int] {
        let frame = try! Btp2Frame(width: 8, height: 8, pattern: 3, black: black, white: white, cameraToXYZ: matrix, gain: gain)
        let m = RawDeveloper.toOutput(frame: frame, exposure: 0)
        let rgb: [Float] = (0..<3).map { r in
            let e = min(max(m[r] * cam[0] + m[4 + r] * cam[1] + m[8 + r] * cam[2], 0), 1)
            return e <= 1.0 / 12.0 ? (3 * e).squareRoot() : 0.17883277 * log(12 * e - 0.28466892) + 0.5599107
        }
        let y = 0.2627 * rgb[0] + 0.6780 * rgb[1] + 0.0593 * rgb[2]
        return [Int((64 + 876 * y).rounded()), Int((512 + 896 * (rgb[2] - y) / 1.8814).rounded()), Int((512 + 896 * (rgb[0] - y) / 1.4746).rounded())]
    }

    /// The largest and the mean difference of two planes.
    static func apart(_ a: [Int], _ b: [Int]) -> (worst: Int, mean: Double) {
        precondition(a.count == b.count)
        let d = zip(a, b).map { abs($0 - $1) }
        return (d.max() ?? 0, Double(d.reduce(0, +)) / Double(max(d.count, 1)))
    }

    /// Every way the full size runs: the app's (the tiles, every optimisation), the tiles without each of the
    /// kernels' switches, and Tonalité's passes.
    static let fullSizes: [(name: String, schedule: RawDeveloper.Schedule, optimisations: RawDeveloper.Optimisations)] = [
        ("tiles", .tiles, .all),
        ("tiles, wide", .tiles, [.highlights, .fusedInput, .sharedFilters]),
        ("tiles, direct", .tiles, [.highlights, .fusedInput, .packedRCD]),
        ("tiles, wide and direct", .tiles, [.highlights, .fusedInput]),
        ("passes", .passes, []),
    ]

    @Test("One colour develops to that colour, at full size and at half")
    func oneColour() throws {
        let scene = Self.sensels { _, _ in Self.flat }
        let wanted = Self.codes(Self.flat)
        func check(_ name: String, _ p: Picture) {
            let worst = [p.y.map { abs($0 - wanted[0]) }.max()!, p.cb.map { abs($0 - wanted[1]) }.max()!, p.cr.map { abs($0 - wanted[2]) }.max()!]
            print("one colour, \(name): luma, Cb, Cr at most \(worst) codes from \(wanted)")
            #expect(worst.max()! <= 1, "\(name): luma, Cb, Cr are \(worst) codes from \(wanted) somewhere")
        }
        for f in Self.fullSizes {
            check("full size, \(f.name)", try Self.develop(scene, size: .full, schedule: f.schedule, optimisations: f.optimisations))
        }
        check("half size", try Self.develop(scene, size: .half))
        check("half size after the highlights", try Self.develop(scene, size: .half, highlights: true))
    }

    @Test("A take of one colour develops to that colour", arguments: [MosaicChroma.values, .differences])
    func oneColourTake(chroma: MosaicChroma) throws {
        let scene = Self.sensels { _, _ in Self.flat }
        let wanted = Self.codes(Self.flat)
        for (name, size, highlights) in [("full size", DevelopSize.full, false), ("half size", .half, false), ("half size after the highlights", .half, true)] {
            let p = try Self.develop(scene, size: size, highlights: highlights, from: .take(chroma))
            let worst = [p.y.map { abs($0 - wanted[0]) }.max()!, p.cb.map { abs($0 - wanted[1]) }.max()!, p.cr.map { abs($0 - wanted[2]) }.max()!]
            print("one colour, a take (\(chroma.rawValue)), \(name): luma, Cb, Cr at most \(worst) codes from \(wanted)")
            // The mosaic keeps 12 bits in 10 through a square root: a code of it is at most a code here.
            #expect(worst.max()! <= 1, "\(name): luma, Cb, Cr are \(worst) codes from \(wanted) somewhere")
        }
    }

    @Test("A take of one colour at the open gate's size develops to that colour")
    func oneColourOpenGate() throws {
        // The main camera's whole sensor: 132 × 95 tiles, as the phone develops them.
        let gate = (width: 4224, height: 3024)
        let flat = Self.flat
        let scene = Self.sensels(sensor: gate) { _, _ in flat }
        let wanted = Self.codes(Self.flat)
        let p = try Self.develop(scene, size: .full, from: .take(.values), sensor: gate)
        #expect(p.width == 4216 && p.height == 3016)
        let worst = [p.y.map { abs($0 - wanted[0]) }.max()!, p.cb.map { abs($0 - wanted[1]) }.max()!, p.cr.map { abs($0 - wanted[2]) }.max()!]
        print("one colour, a take at the open gate's size, full size: luma, Cb, Cr at most \(worst) codes from \(wanted)")
        #expect(worst.max()! <= 1, "luma, Cb, Cr are \(worst) codes from \(wanted) somewhere")
    }

    @Test("A take's full size agrees with its half size", arguments: [MosaicChroma.values, .differences])
    func takeFullAgainstHalf(chroma: MosaicChroma) throws {
        let scene = Self.sensels(Self.smooth)
        let half = try Self.develop(scene, size: .half, from: .take(chroma))
        let full = try Self.develop(scene, size: .full, from: .take(chroma))
        let d = Self.blocksApart(full, half)
        print("a take (\(chroma.rawValue)), full size against half: luma, Cb, Cr \(d.worst) codes apart at worst, \(d.mean) on average")
        #expect(d.worst.max()! <= 4 && d.mean.max()! < 1, "\(d.worst) codes from the half size at worst")
    }

    /// The full size's 2 × 2 blocks against the half size's pixels, away from the edges. The full picture starts at
    /// sensel (4, 4): the ingest's from (1, 1), less RCD's border of three. So block (i, j) of the half size is pixels
    /// (2i − 4, 2j − 4) to (2i − 3, 2j − 3) of the full.
    static func blocksApart(_ full: Picture, _ half: Picture) -> (worst: [Double], mean: [Double]) {
        var worst = [0.0, 0.0, 0.0], sum = [0.0, 0.0, 0.0], n = 0.0
        for j in 4..<half.height - 4 {
            for i in 4..<half.width - 4 {
                for (k, (a, b)) in [(full.y, half.y), (full.cb, half.cb), (full.cr, half.cr)].enumerated() {
                    let mean = (0..<4).map { Double(a[(2 * j - 4 + $0 / 2) * full.width + 2 * i - 4 + $0 % 2]) }.reduce(0, +) / 4
                    let d = abs(mean - Double(b[j * half.width + i]))
                    worst[k] = max(worst[k], d)
                    sum[k] += d
                }
                n += 1
            }
        }
        return (worst, sum.map { ($0 / n * 1000).rounded() / 1000 })
    }

    @Test("The full size's tiles give what Tonalité's passes give")
    func tilesAreThePasses() throws {
        let scene = Self.sensels(Self.smooth)
        let passes = try Self.develop(scene, size: .full, schedule: .passes, optimisations: [])
        for f in Self.fullSizes where f.schedule == .tiles {
            let tiles = try Self.develop(scene, size: .full, schedule: f.schedule, optimisations: f.optimisations)
            let d = [Self.apart(tiles.y, passes.y), Self.apart(tiles.cb, passes.cb), Self.apart(tiles.cr, passes.cr)]
            print("\(f.name) against the passes: luma, Cb, Cr \(d.map(\.worst)) codes apart at worst, \(d.map { ($0.mean * 1000).rounded() / 1000 }) on average")
            // The passes round the developed frame to 16-bit floats before the output: a code at most.
            #expect(d.map(\.worst).max()! <= 1, "\(f.name): \(d.map(\.worst)) codes from the passes at worst")
        }
    }

    @Test("The full size agrees with the half size where no demosaic can be wrong")
    func fullAgainstHalf() throws {
        let scene = Self.sensels(Self.smooth)
        let half = try Self.develop(scene, size: .half)
        for f in Self.fullSizes {
            let full = try Self.develop(scene, size: .full, schedule: f.schedule, optimisations: f.optimisations)
            #expect(full.width == Self.sensor.width - 8 && full.height == Self.sensor.height - 8)
            let d = Self.blocksApart(full, half)
            print("full size, \(f.name), against half: luma, Cb, Cr \(d.worst) codes apart at worst, \(d.mean) on average")
            #expect(d.worst.max()! <= 4 && d.mean.max()! < 1, "\(f.name): \(d.worst) codes from the half size at worst")
        }
    }
}
#endif
