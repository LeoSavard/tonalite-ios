// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios (from Tonalité NLE's NLEKit)
//
// What the capture stage loses, measured on the phone with its own encoder, on any scene (docs/research/OPEN-GATE.md,
// "The mosaic, recorded"). While a take records its mosaic, the recorder keeps a frame now and then as the camera
// gave it (`ref/frameNNNNN.bin` and `.json`). Afterwards each of them is developed as it is, and the same frame is
// decoded from `mosaic.mov`, unpacked and developed; the two outputs' 10-bit codes are compared, as
// `opengate-develop mosaic` compares them without the codec, and the first pair is written as HEIC stills to look at.
// The grey map at full size (GreyMaps.swift), what a program measuring the take reads, is compared too: the
// reference's and the movie's, in the camera's sensels.

#if canImport(Metal)  // the GPU and the camera: Apple's platforms only; on Linux this compiles to nothing (docs/CI.md)
import AVFoundation
import CoreVideo
import Foundation
import Metal
import Video
import MetalKernels
import RawIngest

public enum MosaicQuality {
    public static let folder = "ref"
    public static let resultName = "quality.json"

    /// A frame kept raw during a take.
    public struct Reference {
        public let n: Int
        /// Its time in the movie, as `mosaic-frames.jsonl` gives it.
        public let t: Double
        public let frame: Btp2Frame
        public let bin: URL
    }

    /// Keeps a frame as the camera gave it: its rows (`frame.bytesPerRow` each), and what describes it.
    public static func write(take: URL, n: Int, t: Double, frame: Btp2Frame, rows: Data) throws {
        let dir = take.appendingPathComponent(folder)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let name = String(format: "frame%05d", n)
        try rows.write(to: dir.appendingPathComponent(name + ".bin"))
        let d: [String: Any] = ["n": n, "t": t, "width": frame.width, "height": frame.height, "bytesPerRow": frame.bytesPerRow,
                                "pattern": frame.pattern, "black": frame.black, "white": frame.white, "gain": frame.gain,
                                "matrix": frame.cameraToXYZ]
        try JSONSerialization.data(withJSONObject: d, options: [.sortedKeys]).write(to: dir.appendingPathComponent(name + ".json"))
    }

    /// A take's references, in the order of their times.
    public static func references(_ take: URL) -> [Reference] {
        let dir = take.appendingPathComponent(folder)
        guard let items = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return [] }
        return items.filter { $0.pathExtension == "json" }.compactMap { u -> Reference? in
            guard let d = (try? JSONSerialization.jsonObject(with: Data(contentsOf: u))) as? [String: Any],
                  let n = d["n"] as? Int, let t = (d["t"] as? NSNumber)?.doubleValue,
                  let w = d["width"] as? Int, let h = d["height"] as? Int, let pattern = d["pattern"] as? Int,
                  let black = (d["black"] as? NSNumber)?.floatValue, let white = (d["white"] as? NSNumber)?.floatValue,
                  let gain = (d["gain"] as? NSNumber)?.floatValue, let m = d["matrix"] as? [NSNumber],
                  let frame = try? Btp2Frame(width: w, height: h, pattern: pattern, black: black, white: white,
                                             cameraToXYZ: m.map(\.floatValue), gain: gain) else { return nil }
            return Reference(n: n, t: t, frame: frame, bin: u.deletingPathExtension().appendingPathExtension("bin"))
        }
        .sorted { $0.t < $1.t }
    }

    /// Whether a take has references and the movie to compare them with.
    public static func canMeasure(_ take: URL) -> Bool {
        FileManager.default.fileExists(atPath: take.appendingPathComponent(MosaicLayout.movieName).path) && !references(take).isEmpty
    }

    /// Compares each reference with its frame in the movie, writes `quality.json` beside them and returns it; the
    /// first `stills` pairs also as `ref/frameNNNNN-direct.heic` and `-mosaic.heic`. `progress` is told each frame
    /// compared and stops the work by returning false. Not for the main thread.
    @discardableResult
    public static func run(kernels: Kernels, take: URL, stills: Int = 1, progress: (Int, Int) -> Bool = { _, _ in true }) throws -> [String: Any] {
        // In an autorelease pool of its own, drained when the take is done, as the develop's (MosaicDevelop.run).
        try autoreleasepool { try check(kernels: kernels, take: take, stills: stills, progress: progress) }
    }

    private static func check(kernels: Kernels, take: URL, stills: Int, progress: (Int, Int) -> Bool) throws -> [String: Any] {
        let layout = try MosaicLayout.read(take)
        let refs = references(take)
        guard let first = refs.first else { throw SetupError("no reference frames in \(take.lastPathComponent)") }
        let device = kernels.device
        let direct = try RawDeveloper(kernels: kernels, frame: first.frame)
        var scaled = first.frame
        (scaled.black, scaled.white) = (layout.black * layout.developScale, layout.white * layout.developScale)
        let viaMosaic = try RawDeveloper(kernels: kernels, frame: scaled)
        try kernels.prepare(["mosaic_unpack"] + direct.kernelNames(btp2: true, output: .c422) + viaMosaic.kernelNames(btp2: false, output: .c422))
        let (ow, oh) = (direct.outputWidth, direct.outputHeight)
        let outDirect = try HLG.makeBuffer(width: ow, height: oh, chroma: .c422)
        let outMosaic = try HLG.makeBuffer(width: ow, height: oh, chroma: .c422)
        let planesDirect = try Biplanar.planes(of: outDirect, device: device)
        let planesMosaic = try Biplanar.planes(of: outMosaic, device: device)
        let words = try texture(device, .r32Uint, first.frame.wordsPerRow, first.frame.height, private: false)
        let sensels = try texture(device, .r16Uint, viaMosaic.width, viaMosaic.height, private: true)
        let unpack = layout.params(origin: first.frame.origin, outSize: (viaMosaic.width, viaMosaic.height))
        // The grey map each way, without corrections: they would multiply both alike.
        try kernels.prepare(["btp2_grey", "mosaic_grey"])
        let greyDirect = try GreyMaps(kernels: kernels, frame: first.frame)
        let greyMosaic = try GreyMaps(kernels: kernels, frame: scaled)
        let mapDirect = try GreyMaps.texture(device, .r16Uint, first.frame.width, first.frame.height)
        let mapMosaic = try GreyMaps.texture(device, .r16Uint, first.frame.width, first.frame.height)
        let whole = layout.params()

        let asset = AVURLAsset(url: take.appendingPathComponent(MosaicLayout.movieName))
        guard let track = try awaitValue({ try await asset.loadTracks(withMediaType: .video) }).first else {
            throw SetupError("\(MosaicLayout.movieName) has no video")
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

        let half = 0.5 / Double(layout.fps)
        var next = 0, firstPts: CMTime?
        var results: [[String: Any]] = []
        var missed: [Int] = []
        while next < refs.count, let sb = out.copyNextSampleBuffer() {
            guard let pb = CMSampleBufferGetImageBuffer(sb) else { continue }
            let pts = CMSampleBufferGetPresentationTimeStamp(sb)
            if firstPts == nil { firstPts = pts }
            let t = CMTimeGetSeconds(CMTimeSubtract(pts, firstPts!))
            // References whose frame the movie does not have (or not where expected) are passed over.
            while next < refs.count, refs[next].t < t - half {
                missed.append(refs[next].n)
                next += 1
            }
            guard next < refs.count, abs(refs[next].t - t) <= half else { continue }
            let ref = refs[next]
            next += 1
            let rows = try Data(contentsOf: ref.bin)
            guard rows.count >= ref.frame.bytesPerRow * ref.frame.height else { missed.append(ref.n); continue }
            rows.withUnsafeBytes { b in
                words.replace(region: MTLRegionMake2D(0, 0, ref.frame.wordsPerRow, ref.frame.height), mipmapLevel: 0,
                              withBytes: b.baseAddress!, bytesPerRow: ref.frame.bytesPerRow)
            }
            direct.frame = ref.frame
            var f = ref.frame
            (f.black, f.white) = (scaled.black, scaled.white)
            viaMosaic.frame = f
            let src = try Biplanar.planes(of: pb, device: device)
            guard let cmd = kernels.queue.makeCommandBuffer() else { throw SetupError("no command buffer") }
            direct.encode(cmd, .btp2(words), luma: planesDirect.luma, chroma: planesDirect.chroma)
            if let enc = cmd.makeComputeCommandEncoder() {
                kernels.dispatch("mosaic_unpack", enc, uniforms: [unpack], textures: [src.luma, src.chroma, sensels], grid: layout.planeSize)
                enc.endEncoding()
            }
            viaMosaic.encode(cmd, .sensels(sensels), luma: planesMosaic.luma, chroma: planesMosaic.chroma)
            greyDirect.frame = ref.frame
            greyDirect.encodeGrey(cmd, .btp2(words), into: mapDirect)
            greyMosaic.encodeGrey(cmd, .mosaic(luma: src.luma, chroma: src.chroma, params: whole), into: mapMosaic)
            GreyMaps.synchronize(cmd, [mapDirect, mapMosaic])
            #if os(macOS)
            if let blit = cmd.makeBlitCommandEncoder() {
                for p in [planesDirect.luma, planesDirect.chroma, planesMosaic.luma, planesMosaic.chroma] { blit.synchronize(resource: p) }
                blit.endEncoding()
            }
            #endif
            cmd.commit()
            cmd.waitUntilCompleted()
            if let e = cmd.error { throw SetupError("GPU: \(e)") }
            var r = compare(outDirect, outMosaic)
            r["grey"] = compareGrey(GreyMaps.values(mapDirect, channels: 1), GreyMaps.values(mapMosaic, channels: 1), layout: layout)
            r["n"] = ref.n
            r["t"] = ref.t
            r["gain"] = ref.frame.gain
            if results.count < stills {
                let dir = take.appendingPathComponent(folder)
                let name = String(format: "frame%05d", ref.n)
                try? HLG.writeStill(outDirect, heic: dir.appendingPathComponent(name + "-direct.heic"), png: nil, rotation: layout.rotation)
                try? HLG.writeStill(outMosaic, heic: dir.appendingPathComponent(name + "-mosaic.heic"), png: nil, rotation: layout.rotation)
            }
            results.append(r)
            if !progress(results.count, refs.count) { break }
        }
        reader.cancelReading()
        missed += refs[next...].map(\.n)

        func mean(_ key: String, _ plane: String) -> Double {
            let v = results.compactMap { ($0[plane] as? [String: Any])?[key] as? Double }
            return v.isEmpty ? 0 : v.reduce(0, +) / Double(v.count)
        }
        func worst(_ key: String, _ plane: String) -> Double {
            results.compactMap { ($0[plane] as? [String: Any])?[key] as? Double }.max() ?? 0
        }
        let movie = MovieInfo.describe(take.appendingPathComponent(MosaicLayout.movieName))
        let bytes = (movie["bytes"] as? Int) ?? 0, seconds = (movie["seconds"] as? Double) ?? 0
        var summary: [String: Any] = [:]
        for plane in ["luma", "chroma"] {
            summary[plane] = ["meanAbs": mean("meanAbs", plane), "rms": mean("rms", plane), "over2Percent": mean("over2Percent", plane),
                              "over8Percent": mean("over8Percent", plane), "worstRms": worst("rms", plane), "max": worst("max", plane)]
        }
        summary["lumaMeanAbsByLevel"] = ["shadows": mean("shadows", "lumaByLevel"), "midtones": mean("midtones", "lumaByLevel"),
                                         "highlights": mean("highlights", "lumaByLevel")]
        var grey: [String: Any] = [:]
        for key in ["meanAbs", "rms", "bias", "rmsCodes", "over1CodePercent", "darkRms", "midRms", "brightRms"] { grey[key] = mean(key, "grey") }
        (grey["worstRms"], grey["max"]) = (worst("rms", "grey"), worst("max", "grey"))
        summary["grey"] = grey
        let result: [String: Any] = [
            "take": take.lastPathComponent, "compared": results.count, "references": refs.count, "missed": missed,
            "chroma": layout.chromaPacking.rawValue, "askedBitsPerSecond": layout.bitsPerSecond,
            "movieMegabitsPerSecond": seconds > 0 ? Double(bytes) * 8 / seconds / 1e6 : 0,
            "summary": summary, "frames": results,
            "note": "10-bit HLG codes of the output (4:2:2), the frame developed from the mosaic movie against the same frame "
                + "developed as the camera gave it; luma by level: direct codes below 300, 300 to 600, above 600. "
                + Self.greyNote,
        ]
        try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])
            .write(to: take.appendingPathComponent(resultName))
        return result
    }

    static let greyNote = "grey: the grey map at full size (every sensel, uncorrected), the movie's against the reference's, "
        + "in the camera's sensels (12-bit, black to white 4079 for the main camera): meanAbs, rms, bias (the movie's less the "
        + "reference's, on average), max; rmsCodes in steps of the mosaic's curve at the reference's level (876 from black to "
        + "white, the noise's size the same at every level), over1CodePercent the sensels off by more than one step; "
        + "by level of the reference: dark below 1 % of white, mid 1 to 10 %, bright above"

    /// The grey maps of the reference and of the movie (16-bit, 65535 at white), in the camera's sensels.
    static func compareGrey(_ a: [UInt16], _ b: [UInt16], layout: MosaicLayout) -> [String: Any] {
        let span = Double(layout.white - layout.black)
        let scale = span / 65535
        // A step of the curve at a level: dsensel / dcode = 2 √(v S) / 876, with v the level over the curve's zero, S
        // its span (mosaic_curve.wgsl).
        let zero = Double(layout.black - layout.zero), curve = Double(layout.fullScale - layout.zero)
        let codes = Double(layout.lumaRange[1] - layout.lumaRange[0])
        var sum = 0.0, sq = 0.0, signed = 0.0, mx = 0.0, sqCodes = 0.0, over = 0
        var levelSq = [0.0, 0.0, 0.0], levelCount = [0, 0, 0]
        for (x, y) in zip(a, b) {
            let ref = Double(x) * scale, e = (Double(y) - Double(x)) * scale
            let ae = abs(e)
            sum += ae
            sq += e * e
            signed += e
            if ae > mx { mx = ae }
            let step = 2 * ((ref + zero) * curve).squareRoot() / codes
            let ec = e / max(step, 2 * curve.squareRoot() / codes)
            sqCodes += ec * ec
            if abs(ec) > 1 { over += 1 }
            let level = ref < 0.01 * span ? 0 : ref < 0.1 * span ? 1 : 2
            levelSq[level] += e * e
            levelCount[level] += 1
        }
        let n = Double(max(a.count, 1))
        func rms(_ i: Int) -> Double { levelCount[i] == 0 ? 0 : (levelSq[i] / Double(levelCount[i])).squareRoot() }
        return ["meanAbs": sum / n, "rms": (sq / n).squareRoot(), "bias": signed / n, "max": mx, "rmsCodes": (sqCodes / n).squareRoot(),
                "over1CodePercent": Double(over) / n * 100, "darkRms": rms(0), "midRms": rms(1), "brightRms": rms(2),
                "darkPercent": Double(levelCount[0]) / n * 100, "brightPercent": Double(levelCount[2]) / n * 100]
    }

    /// The two outputs' codes, plane by plane.
    static func compare(_ a: CVPixelBuffer, _ b: CVPixelBuffer) -> [String: Any] {
        CVPixelBufferLockBaseAddress(a, .readOnly)
        CVPixelBufferLockBaseAddress(b, .readOnly)
        defer {
            CVPixelBufferUnlockBaseAddress(a, .readOnly)
            CVPixelBufferUnlockBaseAddress(b, .readOnly)
        }
        var out: [String: Any] = [:]
        var levelSum = [0, 0, 0], levelCount = [0, 0, 0]
        for (p, name) in [(0, "luma"), (1, "chroma")] {
            let pa = CVPixelBufferGetBaseAddressOfPlane(a, p)!, pb = CVPixelBufferGetBaseAddressOfPlane(b, p)!
            let sa = CVPixelBufferGetBytesPerRowOfPlane(a, p), sb = CVPixelBufferGetBytesPerRowOfPlane(b, p)
            let n = CVPixelBufferGetWidthOfPlane(a, p) * (p == 0 ? 1 : 2), h = CVPixelBufferGetHeightOfPlane(a, p)
            var sum = 0, sq = 0, over2 = 0, over8 = 0, mx = 0
            for y in 0..<h {
                let ra = (pa + y * sa).assumingMemoryBound(to: UInt16.self), rb = (pb + y * sb).assumingMemoryBound(to: UInt16.self)
                for x in 0..<n {
                    let ca = Int(ra[x] >> 6), e = abs(ca - Int(rb[x] >> 6))
                    sum += e
                    sq += e * e
                    if e > 2 { over2 += 1 }
                    if e > 8 { over8 += 1 }
                    if e > mx { mx = e }
                    if p == 0 {
                        let level = ca < 300 ? 0 : ca < 600 ? 1 : 2
                        levelSum[level] += e
                        levelCount[level] += 1
                    }
                }
            }
            let count = Double(n * h)
            out[name] = ["meanAbs": Double(sum) / count, "rms": (Double(sq) / count).squareRoot(), "over2Percent": Double(over2) / count * 100,
                         "over8Percent": Double(over8) / count * 100, "max": Double(mx)]
        }
        func level(_ i: Int) -> Double { levelCount[i] == 0 ? 0 : Double(levelSum[i]) / Double(levelCount[i]) }
        out["lumaByLevel"] = ["shadows": level(0), "midtones": level(1), "highlights": level(2),
                              "shadowsPercent": Double(levelCount[0]) / Double(max(levelCount.reduce(0, +), 1)) * 100]
        return out
    }

    private static func texture(_ device: MTLDevice, _ format: MTLPixelFormat, _ w: Int, _ h: Int, private p: Bool) throws -> MTLTexture {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: w, height: h, mipmapped: false)
        d.usage = [.shaderRead, .shaderWrite]
        #if os(macOS)
        d.storageMode = p ? .private : .managed
        #else
        d.storageMode = p ? .private : .shared
        #endif
        guard let t = device.makeTexture(descriptor: d) else { throw SetupError("no \(w)×\(h) texture") }
        return t
    }
}
#endif
