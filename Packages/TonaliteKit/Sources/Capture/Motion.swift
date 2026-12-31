// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios (from Tonalité NLE's NLEKit)
//
// What a take needs for stabilisation later, in the NLE, at no cost to the recording: the phone's motion as Core
// Motion gives it (`motion.csv`), and each frame's time, fate, exposure and lens (`frames.csv`), with the metadata
// Apple attaches to every RAW frame for its own stabilisation and lens correction, kept as it comes. Nothing is
// computed from them on the phone. Both files are beside the take's movie and share the frames' clock. Core Motion's
// manager is the iPhone's alone: on a Mac (`opengate-develop`) there is no `MotionLog`.

#if canImport(Metal)  // the GPU and the camera: Apple's platforms only; on Linux this compiles to nothing (docs/CI.md)
import AVFoundation
#if os(iOS)
import CoreMotion
#endif
import Foundation
import Still

/// A CSV file written on a queue of its own, in blocks.
final class CSVFile {
    private let queue: DispatchQueue
    private let handle: FileHandle?
    private var buffer = Data()
    private(set) var rows = 0

    init(url: URL, header: [String], columns: [String]) {
        queue = DispatchQueue(label: "csv.\(url.lastPathComponent)")
        FileManager.default.createFile(atPath: url.path, contents: nil)
        handle = try? FileHandle(forWritingTo: url)
        var head = header.map { "# " + $0 }
        head.append(columns.joined(separator: ","))
        buffer.append(Data((head.joined(separator: "\n") + "\n").utf8))
    }

    func write(_ line: String) {
        queue.async { [self] in
            buffer.append(Data(line.utf8))
            buffer.append(0x0A)
            rows += 1
            if buffer.count > 256 << 10 { flushNow() }
        }
    }

    func close() {
        queue.sync {
            flushNow()
            try? handle?.close()
        }
    }

    private func flushNow() {
        guard !buffer.isEmpty else { return }
        try? handle?.write(contentsOf: buffer)
        buffer.removeAll(keepingCapacity: true)
    }
}

#if os(iOS)
/// The phone's motion, from the recorder's opening to its closing; written to a take's `motion.csv` while it records,
/// with the second before it.
public final class MotionLog {
    /// Core Motion's fastest on an iPhone is 100 a second (the batched sensors that go faster are the Watch's); asked
    /// for more, it gives what it can, and the take's stats say what it gave.
    public static let askedRate = 200.0
    static let columns = ["t", "qw", "qx", "qy", "qz", "roll", "pitch", "yaw", "rot_x", "rot_y", "rot_z",
                          "grav_x", "grav_y", "grav_z", "acc_x", "acc_y", "acc_z"]
    static let header = [
        "Tonalité NLE, motion: Core Motion's device motion (reference frame xArbitraryZVertical), as fast as it comes.",
        "t: seconds on the host clock, the frames' clock (frames.csv's t); a frame at movie time m is at t = movie start + m",
        "  (stats.json, sidecars.movieStart).",
        "q: the phone's attitude, a unit quaternion; roll, pitch, yaw: the same in radians (Core Motion's).",
        "rot: rotation rate, radians a second, about the phone's own axes, the gyroscope's bias removed.",
        "grav: gravity, in g, along the phone's axes; acc: the acceleration the user gives it (gravity removed), in g.",
        "The phone's axes: x towards the right of the screen, y towards its top, z out of the screen (held upright).",
        "Position is not measured: acceleration integrated twice drifts within seconds.",
    ]

    private let manager = CMMotionManager()
    private let queue: OperationQueue = {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 1
        q.qualityOfService = .userInitiated
        q.name = "motion"
        // Of its own: on the shared workers the readings stopped when those were all taken, and `stop` waited for ever
        // (the owner's report, 2026-12-30).
        q.underlyingQueue = DispatchQueue(label: "motion", qos: .userInitiated)
        return q
    }()
    private let lock = NSLock()
    private var file: CSVFile?
    /// What follows the motion as it comes (a panorama's guide and its frames' rotations): every sample's time,
    /// attitude, gravity and rotation rate, on the log's own queue.
    public typealias Watcher = @Sendable (_ time: Double, _ quaternion: (w: Double, x: Double, y: Double, z: Double),
                                          _ gravity: (Double, Double, Double), _ rate: (Double, Double, Double)) -> Void
    private var watcher: Watcher?
    /// The last second or so of rows, for the start of a take.
    private var recent: [(Double, String)] = []
    /// The last ten seconds of rotation rates, for what reads the hand as it shoots (the low light mode).
    private var turned: [Shake.Sample] = []
    // The take's, under `lock`.
    private var samples = 0
    private var first = 0.0, last = 0.0
    private var latencies: [Double] = []
    private var gaps = 0

    public init() {}

    public var available: Bool { manager.isDeviceMotionAvailable }

    public func start() {
        guard manager.isDeviceMotionAvailable, !manager.isDeviceMotionActive else { return }
        manager.deviceMotionUpdateInterval = 1 / MotionLog.askedRate
        manager.startDeviceMotionUpdates(using: .xArbitraryZVertical, to: queue) { [weak self] m, _ in
            guard let self, let m else { return }
            self.add(m, received: CACurrentMediaTime())
        }
    }

    public func stop() {
        manager.stopDeviceMotionUpdates()
        // The readings under way, for a moment: a camera is not to stay open for them.
        let done = DispatchSemaphore(value: 0)
        queue.addOperation { done.signal() }
        _ = done.wait(timeout: .now() + 0.5)
        _ = end()
    }

    /// Sets what follows the motion as it comes; nil takes it away.
    public func watch(_ body: Watcher?) { lock.withLock { watcher = body } }

    private func add(_ m: CMDeviceMotion, received: Double) {
        let q = m.attitude.quaternion, r = m.rotationRate, g = m.gravity, a = m.userAcceleration
        let v = [m.timestamp, q.w, q.x, q.y, q.z, m.attitude.roll, m.attitude.pitch, m.attitude.yaw, r.x, r.y, r.z,
                 g.x, g.y, g.z, a.x, a.y, a.z]
        let line = String(format: "%.6f", v[0]) + v.dropFirst().map { String(format: ",%.6g", $0) }.joined()
        let (f, follows) = lock.withLock { () -> (CSVFile?, Watcher?) in
            recent.append((m.timestamp, line))
            turned.append(Shake.Sample(t: m.timestamp, x: r.x, y: r.y))
            if turned.count > 4096, let i = turned.firstIndex(where: { m.timestamp - $0.t <= 10 }), i > 0 { turned.removeFirst(i) }
            if let t = recent.first?.0, m.timestamp - t > 1.5 { recent.removeFirst() }
            guard file != nil else { return (nil, watcher) }
            if samples == 0 { first = m.timestamp } else if m.timestamp - last > 0.025 { gaps += 1 }
            samples += 1
            last = m.timestamp
            // How long Core Motion took to hand the sample over, on the host clock: small and positive if the
            // timestamps are on the frames' clock, as Apple's documentation implies.
            if samples % 10 == 0 { latencies.append((received - m.timestamp) * 1000) }
            return (file, watcher)
        }
        f?.write(line)
        follows?(m.timestamp, (q.w, q.x, q.y, q.z), (g.x, g.y, g.z), (r.x, r.y, r.z))
    }

    /// Starts writing `motion.csv` in `folder`, with the second before.
    public func begin(in folder: URL) {
        let f = CSVFile(url: folder.appendingPathComponent("motion.csv"), header: MotionLog.header, columns: MotionLog.columns)
        lock.withLock {
            (samples, first, last, latencies, gaps) = (0, 0, 0, [], 0)
            for (_, line) in recent { f.write(line) }
            file = f
        }
    }

    public var running: Bool { manager.isDeviceMotionActive }

    /// The rotation rates since `time` on the frames' clock, as far back as ten seconds.
    public func rates(since time: Double) -> [Shake.Sample] {
        lock.withLock { Array(turned[(turned.firstIndex { $0.t >= time } ?? turned.count)...]) }
    }

    /// Stops writing; what was written, for the take's stats.
    @discardableResult
    public func end() -> [String: Any] {
        let (f, out) = lock.withLock { () -> (CSVFile?, [String: Any]) in
            defer { file = nil }
            let seconds = last - first
            let sorted = latencies.sorted()
            func q(_ p: Double) -> Double { sorted.isEmpty ? 0 : sorted[min(sorted.count - 1, Int(p * Double(sorted.count)))] }
            return (file, ["samples": samples, "seconds": seconds, "rate": seconds > 0 ? Double(samples - 1) / seconds : 0,
                           "askedRate": MotionLog.askedRate, "gapsOver25ms": gaps, "first": first, "last": last,
                           "latencyMs": ["min": sorted.first ?? 0, "p50": q(0.5), "p95": q(0.95), "max": sorted.last ?? 0]])
        }
        f?.close()
        return f == nil ? [:] : out
    }
}
#endif

/// Each frame of a take: when it was captured, what became of it, how it was exposed and focused, and Apple's own
/// metadata for it.
public final class FrameLog {
    static let columns = ["n", "t", "movie", "status", "exposure_ms", "agc", "lux", "lens", "fx", "fy", "cx", "cy", "apple"]
    static let header = [
        "Tonalité NLE, frames: every frame the camera delivered while the take recorded, in the order each was settled.",
        "n: the frame's number in the take (empty for a frame the camera dropped); t: its capture time, seconds on the",
        "  host clock (motion.csv's t); movie: its time in the movie, for a frame written.",
        "status: written, refused (by the writer), or why it was dropped (gpuBusy, encoderBusy, capture:<reason>, ...).",
        "exposure_ms, agc, lux: the frame's own (its MetadataDictionary); lens: the lens position when it arrived (0 to 1).",
        "fx, fy, cx, cy: the camera's intrinsic matrix for the frame, in pixels, when the camera gives it.",
        "apple: the frame's ProRes RAW metadata extension (kCVPixelBufferProResRAWKey_MetadataExtension), hex: Apple's",
        "  stabilisation and distortion metadata for RAW frames, kept as it comes; its payload is not documented.",
    ]

    /// What is known of a frame when it arrives.
    public struct Info {
        var n: Int?
        var t: Double
        var exposureMs: Double?
        var agc: Double?
        var lux: Double?
        var lens: Float?
        var intrinsics: (Float, Float, Float, Float)?
        var apple: Data?

        public init(n: Int?, t: Double, attachments: [String: Any], lens: Float?, intrinsics: (Float, Float, Float, Float)?) {
            (self.n, self.t, self.lens, self.intrinsics) = (n, t, lens, intrinsics)
            let meta = attachments["MetadataDictionary"] as? [String: Any]
            exposureMs = (meta?["ExposureTime"] as? NSNumber).map { $0.doubleValue * 1000 }
            agc = (meta?["AGC"] as? NSNumber)?.doubleValue
            lux = (meta?["LuxLevel"] as? NSNumber)?.doubleValue
            apple = attachments[kCVPixelBufferProResRAWKey_MetadataExtension as String] as? Data
        }
    }

    private let file: CSVFile
    private let lock = NSLock()
    private var counts: [String: Int] = [:]
    private var withApple = 0, withIntrinsics = 0

    public init(folder: URL) {
        file = CSVFile(url: folder.appendingPathComponent("frames.csv"), header: FrameLog.header, columns: FrameLog.columns)
    }

    public func write(_ f: Info, status: String, movie: Double? = nil) {
        func num(_ v: Double?, _ format: String = "%.6g") -> String { v.map { String(format: format, $0) } ?? "" }
        var cols = [f.n.map(String.init) ?? "", String(format: "%.6f", f.t), num(movie, "%.6f"), status,
                    num(f.exposureMs), num(f.agc), num(f.lux), num(f.lens.map(Double.init))]
        if let k = f.intrinsics {
            cols += [k.0, k.1, k.2, k.3].map { String(format: "%.3f", $0) }
        } else {
            cols += ["", "", "", ""]
        }
        cols.append(f.apple.map { $0.map { String(format: "%02x", $0) }.joined() } ?? "")
        lock.withLock {
            counts[status, default: 0] += 1
            if f.apple != nil { withApple += 1 }
            if f.intrinsics != nil { withIntrinsics += 1 }
        }
        file.write(cols.joined(separator: ","))
    }

    public func close() -> [String: Any] {
        file.close()
        return lock.withLock { ["rows": file.rows, "status": counts, "withAppleMetadata": withApple, "withIntrinsics": withIntrinsics] }
    }

    /// The intrinsic matrix a sample buffer carries, as fx, fy, cx, cy (in pixels).
    public static func intrinsics(of sb: CMSampleBuffer) -> (Float, Float, Float, Float)? {
        guard let d = CMGetAttachment(sb, key: kCMSampleBufferAttachmentKey_CameraIntrinsicMatrix, attachmentModeOut: nil) as? Data,
              d.count >= MemoryLayout<matrix_float3x3>.size else { return nil }
        let m = d.withUnsafeBytes { $0.loadUnaligned(as: matrix_float3x3.self) }
        return (m.columns.0.x, m.columns.1.y, m.columns.2.x, m.columns.2.y)
    }
}
#endif
