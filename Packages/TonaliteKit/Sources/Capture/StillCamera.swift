// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
//
// Photo mode's camera (docs/PHOTO-MODE.md): the same frames as a take, the sensor's whole mosaic as 'btp2', but one
// of them, kept as a DNG. With "three cameras", the main, ultra wide and telephoto cameras run in one multi-camera
// session and the shutter keeps the first frame each gives after it is pressed: the telephoto's is the detailed
// centre, the ultra wide's the context around it. With depth, the LiDAR scanner's map goes inside the main camera's
// DNG, taken the first way this phone allows (`DepthWay`): through the LiDAR camera itself where it gives 'btp2'
// frames, beside the cameras where the phone runs them together, or else alone, just after the frames. What could not
// be done, and why, goes in the shot's notes. The files are written by Still's ShotWriter (plain Swift, tested).

#if canImport(Metal)  // the GPU and the camera: Apple's platforms only; on Linux this compiles to nothing (docs/CI.md)
#if os(iOS)  // the camera: the iPhone only
import AVFoundation
import CoreMedia
import CoreVideo
import ImageIO
import RawIngest
import Still

public final class StillCamera: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureDepthDataOutputDelegate,
    @unchecked Sendable {
    public struct Options: Equatable, Sendable {
        /// The ultra wide and telephoto cameras too, at the same moment.
        public var threeCameras: Bool
        /// The LiDAR's depth inside the main camera's DNG.
        public var depth: Bool

        public init(threeCameras: Bool = false, depth: Bool = true) { (self.threeCameras, self.depth) = (threeCameras, depth) }
    }

    /// How the depth is taken, the first of these the phone allows.
    public enum DepthWay: String, Sendable {
        /// The LiDAR camera gives 'btp2' frames itself: frames and depth from one camera, at once.
        case throughLidarCamera
        /// The LiDAR camera runs beside the cameras in the same session.
        case beside
        /// The LiDAR camera alone, just after the frames (the cameras' session stops for it).
        case after
        case none
    }

    public let options: Options
    private let say: (String) -> Void

    // Set by `open`, then only read.
    private var session = AVCaptureSession()
    public private(set) var cameras: [CaptureCamera] = []
    public private(set) var depthWay = DepthWay.none
    public private(set) var notes: [String] = []
    /// What the camera chose when it opened (formats, rates, the session's cost), for each shot's notes.
    private var setup: [String] = []
    private var devices: [CaptureCamera: AVCaptureDevice] = [:]
    private var outputs: [ObjectIdentifier: CaptureCamera] = [:]
    private var videoOutputs: [AVCaptureVideoDataOutput] = []
    private let depthOut = AVCaptureDepthDataOutput()
    private var lidar: AVCaptureDevice?
    private var rotation: AVCaptureDevice.RotationCoordinator?
    private let frames = DispatchQueue(label: "still.frames", qos: .userInitiated)

    // Under `lock`.
    private let lock = NSLock()
    private var pending: Pending?
    private var running = false

    /// The cameras shot each alone after the main one, where the phone runs no two 'btp2' cameras together.
    private var lensesAfter: [CaptureCamera] = []

    private struct Pending {
        var after: Double
        var wantsDepth: Bool
        var frames: [CaptureCamera: ShotWriter.Frame] = [:]
        var depth: ShotWriter.Depth?
        var failures: [String] = []
    }

    public init(options: Options, say: @escaping (String) -> Void = { _ in }) {
        self.options = options
        self.say = say
    }

    private func err(_ s: String) -> NSError { NSError(domain: "Tonalite.StillCamera", code: 1, userInfo: [NSLocalizedDescriptionKey: s]) }

    private static let btp2 = fourccCode("btp2")

    private static func area(_ f: AVCaptureDevice.Format) -> Int32 {
        let d = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
        return d.width * d.height
    }

    /// The slowest frame rate a photo's preview may fall to in the dark, one camera only.
    private static let slowest = 15

    private static func holds(_ f: AVCaptureDevice.Format, _ rate: Int) -> Bool {
        f.videoSupportedFrameRateRanges.contains { $0.maxFrameRate >= Double(rate) && $0.minFrameRate <= Double(rate) }
    }

    /// The 'btp2' formats of `device`, largest first; only those that may run beside another camera with `multi`.
    private static func rawFormats(_ device: AVCaptureDevice, multi: Bool, depth: Bool = false) -> [AVCaptureDevice.Format] {
        device.formats
            .filter { CMFormatDescriptionGetMediaSubType($0.formatDescription) == btp2 }
            .filter { !multi || $0.isMultiCamSupported }
            .filter { !depth || !$0.supportedDepthDataFormats.isEmpty }
            .sorted { area($0) > area($1) }
    }

    /// The largest depth map of `format`, in 16-bit floats if it has them.
    private static func largestDepth(_ format: AVCaptureDevice.Format) -> AVCaptureDevice.Format? {
        let all = format.supportedDepthDataFormats
        let float16 = all.filter { CMFormatDescriptionGetMediaSubType($0.formatDescription) == kCVPixelFormatType_DepthFloat16 }
        return (float16.isEmpty ? all : float16).max { area($0) < area($1) }
    }

    // MARK: Opening

    /// Opens the cameras and starts them. Blocks: call it off the main thread.
    public func open() throws {
        let asked = DispatchSemaphore(value: 0)
        var allowed = false
        AVCaptureDevice.requestAccess(for: .video) { ok in
            allowed = ok
            asked.signal()
        }
        asked.wait()
        guard allowed else { throw err("camera access refused") }

        var wanted: [CaptureCamera] = [.main]
        if options.threeCameras {
            if AVCaptureMultiCamSession.isMultiCamSupported {
                wanted += [.ultraWide, .telephoto]
            } else {
                notes.append("three cameras: this phone runs one camera at a time")
            }
        }
        var found: [CaptureCamera: AVCaptureDevice] = [:]
        for c in wanted {
            if let d = AVCaptureDevice.default(c.deviceType, for: .video, position: .back) {
                found[c] = d
            } else {
                notes.append("no \(c.label) camera on this phone")
            }
        }
        guard found[.main] != nil else { throw err("no main camera on this phone") }
        wanted = wanted.filter { found[$0] != nil }
        let lidar = options.depth ? AVCaptureDevice.default(.builtInLiDARDepthCamera, for: .video, position: .back) : nil
        if options.depth, lidar == nil { notes.append("depth: no LiDAR camera on this phone") }
        self.lidar = lidar

        // The depth's way, the first the phone allows.
        let others = wanted.filter { $0 != .main }.compactMap { found[$0] }
        var way = DepthWay.none
        if let lidar {
            let multi = !others.isEmpty
            if !Self.rawFormats(lidar, multi: multi, depth: true).isEmpty, !multi || Self.runTogether([lidar] + others) {
                way = .throughLidarCamera
                found[.main] = lidar
            } else if AVCaptureMultiCamSession.isMultiCamSupported, Self.runTogether(wanted.compactMap { found[$0] } + [lidar]),
                      lidar.formats.contains(where: { $0.isMultiCamSupported && !$0.supportedDepthDataFormats.isEmpty }) {
                way = .beside
            } else {
                way = .after
            }
        }
        if !others.isEmpty, !Self.runTogether(wanted.compactMap { found[$0] }) {
            notes.append("three cameras: the phone does not run them together; the main camera alone")
            wanted = [.main]
        }
        devices = found
        // What the phone refuses, step by step: the three cameras, then the depth beside them.
        var tries: [([CaptureCamera], DepthWay)] = [(wanted, way)]
        if wanted.count > 1 { tries.append(([.main], way)) }
        if way == .beside { tries.append(([.main], .after)) }
        var lastError: Error?
        for (k, attempt) in tries.enumerated() {
            (cameras, depthWay) = attempt
            do {
                try configure(multi: cameras.count > 1 || depthWay == .beside)
                lastError = nil
                break
            } catch {
                lastError = error
                if k + 1 < tries.count {
                    notes.append("\(cameras.map(\.label).joined(separator: ", ")), depth \(depthWay.rawValue): "
                                 + (error as NSError).localizedDescription)
                }
                reset()
            }
        }
        if let lastError { throw lastError }
        // Three cameras the phone will not run together: the others each alone, right after the main camera's frame.
        lensesAfter = []
        if options.threeCameras, cameras == [.main] {
            lensesAfter = [CaptureCamera.ultraWide, .telephoto].filter { c in
                devices[c].map { !Self.rawFormats($0, multi: false).isEmpty } ?? false
            }
            if !lensesAfter.isEmpty {
                notes.append("three cameras: " + lensesAfter.map(\.label).joined(separator: " and ")
                             + " each alone just after the main camera, at its exposure")
            }
        }
        say("photo: " + cameras.map(\.label).joined(separator: ", ") + "; depth " + way.rawValue)
        let main = devices[.main]!
        rotation = AVCaptureDevice.RotationCoordinator(device: main, previewLayer: nil)
        session.startRunning()
        lock.withLock { running = true }
    }

    private static func runTogether(_ devices: [AVCaptureDevice]) -> Bool {
        let types = Array(Set(devices.map(\.deviceType)))
        return AVCaptureDevice.DiscoverySession(deviceTypes: types, mediaType: .video, position: .back)
            .supportedMultiCamDeviceSets.contains { set in devices.allSatisfy { set.contains($0) } }
    }

    /// The session: each camera's largest 'btp2' format at the highest rate up to 30 they all hold; where the phone
    /// says that costs too much, a lower rate, then smaller formats for the other cameras, then fewer cameras.
    private func configure(multi: Bool) throws {
        session = multi ? AVCaptureMultiCamSession() : AVCaptureSession()
        session.beginConfiguration()
        var committed = false
        defer { if !committed { session.commitConfiguration() } }
        if !multi { session.sessionPreset = .inputPriority }
        for c in cameras {
            let dev = devices[c]!
            let input = try AVCaptureDeviceInput(device: dev)
            guard session.canAddInput(input) else { throw err("the session refuses the \(c.label) camera") }
            if multi { session.addInputWithNoConnections(input) } else { session.addInput(input) }
            let out = AVCaptureVideoDataOutput()
            guard session.canAddOutput(out) else { throw err("the session refuses the \(c.label) camera's output") }
            if multi {
                session.addOutputWithNoConnections(out)
                guard let port = input.ports(for: .video, sourceDeviceType: dev.deviceType, sourceDevicePosition: dev.position).first else {
                    throw err("the \(c.label) camera has no video port")
                }
                let conn = AVCaptureConnection(inputPorts: [port], output: out)
                guard session.canAddConnection(conn) else { throw err("cannot connect the \(c.label) camera") }
                session.addConnection(conn)
            } else {
                session.addOutput(out)
            }
            // 'btp2' is asked for once the camera's format is set (`rawFrames`): the output offers it only then.
            out.alwaysDiscardsLateVideoFrames = true
            out.setSampleBufferDelegate(self, queue: frames)
            if let conn = out.connection(with: .video) {
                if conn.isVideoStabilizationSupported { conn.preferredVideoStabilizationMode = .off }
                if conn.isCameraIntrinsicMatrixDeliverySupported { conn.isCameraIntrinsicMatrixDeliveryEnabled = true }
            }
            outputs[ObjectIdentifier(out)] = c
            videoOutputs.append(out)
            if c == .main, depthWay == .throughLidarCamera || depthWay == .beside, let lidar {
                let lidarInput: AVCaptureDeviceInput
                if depthWay == .throughLidarCamera {
                    lidarInput = input
                } else {
                    lidarInput = try AVCaptureDeviceInput(device: lidar)
                    guard session.canAddInput(lidarInput) else { throw err("the session refuses the LiDAR camera") }
                    session.addInputWithNoConnections(lidarInput)
                }
                try addDepth(from: lidarInput, multi: multi)
            }
        }
        session.commitConfiguration()
        committed = true
        // Formats and rates, the cost read once each is set: the other cameras step down first, then the main one.
        var tried: [String] = []
        for rate in [30, 24, 15] {
            let counts = cameras.map { c in
                Self.rawFormats(devices[c]!, multi: multi, depth: c == .main && depthWay == .throughLidarCamera)
                    .filter { Self.holds($0, rate) }.count
            }
            if let k = counts.firstIndex(of: 0) {
                tried.append("\(rate) a second: no 'btp2' format for the \(cameras[k].label) camera"
                             + (multi ? " beside another" : ""))
                continue
            }
            for mainStep in 0..<counts[0] {
                var steps = [mainStep] + Array(repeating: 0, count: cameras.count - 1)
                while true {
                    guard try setFormats(rate: rate, steps: steps) else {
                        tried.append("\(rate) a second: no LiDAR format beside")
                        break
                    }
                    if withinCost() {
                        try rawFrames()
                        return note(rate: rate)
                    }
                    tried.append(attempt(rate: rate))
                    guard let k = (1..<cameras.count).reversed().first(where: { steps[$0] + 1 < counts[$0] }) else { break }
                    steps[k] += 1
                }
            }
        }
        // Too costly at any rate or size: `open` tries fewer cameras. The tries, the first and the last, say why.
        let shown = tried.count <= 6 ? tried : Array(tried.prefix(3)) + ["…"] + Array(tried.suffix(3))
        throw err("the phone cannot run " + cameras.map(\.label).joined(separator: ", ") + " together ("
                  + "\(tried.count) tries: " + shown.joined(separator: "; ") + ")")
    }

    /// One try's formats and cost, for the notes.
    private func attempt(rate: Int) -> String {
        let sizes = cameras.map { c -> String in
            let d = CMVideoFormatDescriptionGetDimensions(devices[c]!.activeFormat.formatDescription)
            return "\(d.width)×\(d.height)"
        }
        let cost = (session as? AVCaptureMultiCamSession).map {
            String(format: "hardware %.2f, pressure %.2f", $0.hardwareCost, $0.systemPressureCost)
        } ?? ""
        return "\(rate) a second, " + sizes.joined(separator: " + ") + ": " + cost
    }

    /// Back to no session, for another try.
    private func reset() {
        for out in videoOutputs { out.setSampleBufferDelegate(nil, queue: nil) }
        depthOut.setDelegate(nil, callbackQueue: nil)
        session = AVCaptureSession()
        outputs = [:]
        videoOutputs = []
    }

    private func note(rate: Int) {
        setup = ["depth: " + depthWay.rawValue]
        for c in cameras {
            let dev = devices[c]!
            let d = CMVideoFormatDescriptionGetDimensions(dev.activeFormat.formatDescription)
            let slowest = Int((1 / dev.activeVideoMaxFrameDuration.seconds).rounded())
            setup.append("\(c.label) (\(dev.localizedName)): \(d.width)×\(d.height) 'btp2' at \(rate) a second"
                         + (slowest < rate ? ", down to \(slowest) in the dark" : ""))
        }
        if depthWay == .beside, let lidar {
            let d = lidar.activeDepthDataFormat.map { CMVideoFormatDescriptionGetDimensions($0.formatDescription) }
            setup.append("LiDAR beside: depth \(d?.width ?? 0)×\(d?.height ?? 0)")
        }
        if let several = session as? AVCaptureMultiCamSession {
            setup.append(String(format: "cost: hardware %.2f, system pressure %.2f", several.hardwareCost, several.systemPressureCost))
        }
        setup.forEach(say)
    }

    /// Each output's frames as 'btp2', which it offers once its camera runs a 'btp2' format.
    private func rawFrames() throws {
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        for out in videoOutputs {
            let c = outputs[ObjectIdentifier(out)]?.label ?? "a"
            guard out.availableVideoPixelFormatTypes.contains(Self.btp2) else { throw err("'btp2' not offered for the \(c) camera") }
            out.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: Self.btp2]
        }
    }

    private func withinCost() -> Bool {
        guard let several = session as? AVCaptureMultiCamSession else { return true }
        return several.hardwareCost < 1 && several.systemPressureCost < 1
    }

    /// Sets each camera's format, `steps[i]` down from its largest, at `rate`; false if one has none there.
    private func setFormats(rate: Int, steps: [Int]) throws -> Bool {
        let multi = session is AVCaptureMultiCamSession
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        for (i, c) in cameras.enumerated() {
            let dev = devices[c]!
            let all = Self.rawFormats(dev, multi: multi, depth: c == .main && depthWay == .throughLidarCamera)
            let held = all.filter { Self.holds($0, rate) }
            guard steps[i] < held.count else { return false }
            let format = held[steps[i]]
            try dev.lockForConfiguration()
            dev.activeFormat = format
            let each = CMTime(value: 1, timescale: CMTimeScale(rate))
            dev.activeVideoMinFrameDuration = each
            // One camera: the exposure may stretch to 1/15 s in the dark rather than the ISO climbing. Several
            // cameras keep one fixed rate, so that their frames stay together.
            dev.activeVideoMaxFrameDuration = !multi && rate > Self.slowest && Self.holds(format, Self.slowest)
                ? CMTime(value: 1, timescale: CMTimeScale(Self.slowest)) : each
            if c == .main, depthWay == .throughLidarCamera, let depth = Self.largestDepth(format) { dev.activeDepthDataFormat = depth }
            dev.unlockForConfiguration()
        }
        if depthWay == .beside, let lidar {
            let formats = lidar.formats.filter { $0.isMultiCamSupported && !$0.supportedDepthDataFormats.isEmpty && Self.holds($0, rate) }
            guard let format = formats.min(by: { Self.area($0) < Self.area($1) }), let depth = Self.largestDepth(format) else { return false }
            try lidar.lockForConfiguration()
            lidar.activeFormat = format
            lidar.activeDepthDataFormat = depth
            let each = CMTime(value: 1, timescale: CMTimeScale(rate))
            lidar.activeVideoMinFrameDuration = each
            lidar.activeVideoMaxFrameDuration = each
            lidar.unlockForConfiguration()
        }
        return true
    }

    private func addDepth(from input: AVCaptureDeviceInput, multi: Bool) throws {
        guard session.canAddOutput(depthOut) else { throw err("the session refuses the depth output") }
        if multi {
            session.addOutputWithNoConnections(depthOut)
            let dev = input.device
            guard let port = input.ports(for: .depthData, sourceDeviceType: dev.deviceType, sourceDevicePosition: dev.position).first else {
                throw err("the LiDAR camera has no depth port")
            }
            let conn = AVCaptureConnection(inputPorts: [port], output: depthOut)
            guard session.canAddConnection(conn) else { throw err("the session refuses the depth connection") }
            session.addConnection(conn)
        } else {
            session.addOutput(depthOut)
        }
        depthOut.isFilteringEnabled = false
        depthOut.alwaysDiscardsLateDepthData = true
        depthOut.setDelegate(self, callbackQueue: frames)
    }

    /// The camera the screen shows, for turning its picture upright (`AVCaptureDevice.RotationCoordinator`).
    public var shownDevice: AVCaptureDevice? { devices[.main] }

    /// What the screen shows: the main camera.
    public func previewLayer() -> AVCaptureVideoPreviewLayer {
        guard session is AVCaptureMultiCamSession else { return AVCaptureVideoPreviewLayer(session: session) }
        let layer = AVCaptureVideoPreviewLayer(sessionWithNoConnection: session)
        if let cam = devices[.main], let input = session.inputs.compactMap({ $0 as? AVCaptureDeviceInput }).first(where: { $0.device == cam }),
           let port = input.ports(for: .video, sourceDeviceType: cam.deviceType, sourceDevicePosition: cam.position).first {
            let c = AVCaptureConnection(inputPort: port, videoPreviewLayer: layer)
            session.beginConfiguration()
            if session.canAddConnection(c) { session.addConnection(c) }
            session.commitConfiguration()
        }
        return layer
    }

    /// Focus and expose the main camera at `point` (0 to 1 across and down the frame as the sensor reads it).
    public func focus(at point: CGPoint) {
        guard let dev = devices[.main], (try? dev.lockForConfiguration()) != nil else { return }
        if dev.isFocusPointOfInterestSupported, dev.isFocusModeSupported(.continuousAutoFocus) {
            dev.focusPointOfInterest = point
            dev.focusMode = .continuousAutoFocus
        }
        if dev.isExposurePointOfInterestSupported, dev.isExposureModeSupported(.continuousAutoExposure) {
            dev.exposurePointOfInterest = point
            dev.exposureMode = .continuousAutoExposure
        }
        dev.unlockForConfiguration()
    }

    public func close() {
        lock.withLock { running = false; pending = nil }
        session.stopRunning()
        for out in videoOutputs { out.setSampleBufferDelegate(nil, queue: nil) }
        depthOut.setDelegate(nil, callbackQueue: nil)
    }

    // MARK: The shutter

    /// Takes a shot into `folder`: the first frame of each camera after now, the depth, and `shot.json`. Blocks for
    /// as long as it takes (a frame or two, the depth alone a second more, then the files): call it off the main thread.
    public func take(into folder: URL, date: Date = Date()) throws -> Shot {
        let now = CMTimeGetSeconds(CMClockGetTime(CMClockGetHostTimeClock()))
        let angle = rotation.map { Int($0.videoRotationAngleForHorizonLevelCapture.rounded()) } ?? 90
        let orientation = Self.tiffOrientation(rotation: angle)
        let inSession = depthWay == .throughLidarCamera || depthWay == .beside
        lock.withLock { pending = Pending(after: now, wantsDepth: inSession) }
        var got: Pending?
        for _ in 0..<100 {
            got = lock.withLock { () -> Pending? in
                guard let p = pending, p.frames.count == cameras.count, !p.wantsDepth || p.depth != nil else { return nil }
                pending = nil
                return p
            }
            if got != nil { break }
            Thread.sleep(forTimeInterval: 0.02)
        }
        var shotNotes = notes + setup
        if got == nil {
            // Two seconds: what came, and a note of what did not.
            got = lock.withLock { () -> Pending? in
                defer { pending = nil }
                return pending
            }
            guard let g = got, g.frames[.main] != nil else { throw err("no frame came from the main camera") }
            for c in cameras where g.frames[c] == nil { shotNotes.append("no frame came from the \(c.label) camera") }
            if g.wantsDepth, g.depth == nil { shotNotes.append("depth: no map came") }
        }
        var p = got!
        shotNotes += p.failures
        // The main camera's white point, which each lens takes in its own gains: one white for the three. Read before
        // the depth, whose stop and start of the session loses it; the conversion raises an exception for gains
        // outside 1…the most: checked first.
        var white: AVCaptureDevice.WhiteBalanceTemperatureAndTintValues?
        if !lensesAfter.isEmpty, let m = devices[.main] {
            // Just opened, the camera may not have found its white yet (gains 0): up to half a second for it.
            let most = m.maxWhiteBalanceGain
            func fits(_ g: AVCaptureDevice.WhiteBalanceGains) -> Bool {
                [g.redGain, g.greenGain, g.blueGain].allSatisfy { $0 >= 1 && $0 <= most }
            }
            var g = m.deviceWhiteBalanceGains
            for _ in 0..<25 where !fits(g) {
                Thread.sleep(forTimeInterval: 0.02)
                g = m.deviceWhiteBalanceGains
            }
            let usable = fits(g)
            if usable {
                white = m.temperatureAndTintValues(for: g)
                shotNotes.append(String(format: "white: the main camera's, %.0f K, tint %.0f, for the other lenses",
                                        white!.temperature, white!.tint))
            } else {
                shotNotes.append(String(format: "white: the main camera's gains %.2f, %.2f, %.2f (most %.2f) say no white point; each lens its own",
                                        g.redGain, g.greenGain, g.blueGain, most))
            }
        }
        if depthWay == .after {
            do {
                p.depth = try depthAlone()
                shotNotes.append("depth: the LiDAR camera alone, just after the frames")
            } catch {
                shotNotes.append("depth: \((error as NSError).localizedDescription)")
            }
        }
        var frames = cameras.compactMap { p.frames[$0] }
        if !lensesAfter.isEmpty, let main = frames.first {
            session.stopRunning()
            for c in lensesAfter {
                do {
                    frames.append(try lensAlone(c, exposure: main.camera, white: white))
                    if let d = devices[c] {
                        let g = d.deviceWhiteBalanceGains
                        shotNotes.append(String(format: "%@: white %@, gains %.2f, %.2f, %.2f", c.label,
                                                d.whiteBalanceMode == .locked ? "held" : "its own", g.redGain, g.greenGain, g.blueGain))
                    }
                } catch {
                    shotNotes.append("\(c.label): \((error as NSError).localizedDescription)")
                }
            }
            session.startRunning()
        }
        // Where each camera sits against the main one.
        if let main = devices[.main] {
            for i in frames.indices where frames[i].camera.name != CaptureCamera.main.rawValue {
                guard let c = CaptureCamera(rawValue: frames[i].camera.name), let dev = devices[c],
                      let data = AVCaptureDevice.extrinsicMatrix(from: main, to: dev), data.count >= MemoryLayout<matrix_float4x3>.size else { continue }
                let m = data.withUnsafeBytes { $0.loadUnaligned(as: matrix_float4x3.self) }
                let cols = [m.columns.0, m.columns.1, m.columns.2, m.columns.3]
                frames[i].camera.fromMain = (0..<3).flatMap { r in cols.map { Double($0[r]) } }
            }
        }
        let mainTime = frames.first { $0.camera.name == CaptureCamera.main.rawValue }?.camera.time ?? now
        let spread = frames.map { abs($0.camera.time - mainTime) }.max() ?? 0
        let together: Shot.Together = spread <= 0.001 ? .synchronised : .nearest
        shotNotes.append(String(format: "the main camera's frame %.0f ms after the shutter", (mainTime - now) * 1000))
        if frames.count > 1 { shotNotes.append(String(format: "frames within %.1f ms of the main camera's", spread * 1000)) }
        if let d = p.depth { shotNotes.append(String(format: "depth %.0f ms from the main camera's frame", (d.time - mainTime) * 1000)) }
        shotNotes.append("thermal state: \(Phone.thermal)")
        return try ShotWriter.write(frames, depth: p.depth, into: folder, date: date, orientation: orientation, together: together,
                                    notes: shotNotes, model: Self.model)
    }

    /// The phone's model, as the system names it ("iPhone18,1").
    static let model: String = {
        var u = utsname()
        uname(&u)
        return withUnsafeBytes(of: &u.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }()

    /// TIFF's orientation for a picture the sensor reads that must turn `rotation` degrees clockwise to stand upright.
    public static func tiffOrientation(rotation: Int) -> UInt16 {
        switch ((rotation % 360) + 360) % 360 {
        case 90: 6
        case 180: 3
        case 270: 8
        default: 1
        }
    }

    // MARK: Frames

    public func captureOutput(_ output: AVCaptureOutput, didOutput sb: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let camera = outputs[ObjectIdentifier(output)] else { return }
        let t = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sb))
        let wanted = lock.withLock { pending.map { $0.frames[camera] == nil && t >= $0.after } ?? false }
        guard wanted, let pb = CMSampleBufferGetImageBuffer(sb) else { return }
        do {
            let frame = try copyFrame(pb, sb: sb, camera: camera, time: t)
            lock.withLock { pending?.frames[camera] = frame }
        } catch {
            lock.withLock {
                pending?.failures.append("\(camera.label): \((error as NSError).localizedDescription)")
                pending?.frames[camera] = nil
            }
        }
    }

    private func copyFrame(_ pb: CVPixelBuffer, sb: CMSampleBuffer, camera: CaptureCamera, time: Double) throws -> ShotWriter.Frame {
        var attachments = (CVBufferCopyAttachments(pb, .shouldPropagate) as? [String: Any]) ?? [:]
        for (k, v) in (CVBufferCopyAttachments(pb, .shouldNotPropagate) as? [String: Any]) ?? [:] { attachments[k] = v }
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb), bpr = CVPixelBufferGetBytesPerRow(pb)
        let info = try Btp2Frame(width: w, height: h, bytesPerRow: bpr, attachments: attachments, stills: true)
        guard let pattern = ShotWriter.pattern(bayer: info.pattern) else { throw err("Bayer pattern \(info.pattern)") }
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pb) else { throw err("the frame has no bytes") }
        let packed = Data(bytes: base, count: bpr * h)
        var cam = Shot.Camera(name: camera.rawValue, file: "", width: w, height: h, time: time)
        if let dev = devices[camera] {
            cam.exposureSeconds = CMTimeGetSeconds(dev.exposureDuration)
            cam.iso = Double(dev.iso)
            cam.lensPosition = Double(dev.lensPosition)
        }
        if let exif = CMGetAttachment(sb, key: kCGImagePropertyExifDictionary, attachmentModeOut: nil) as? [String: Any] {
            cam.focalLength = (exif[kCGImagePropertyExifFocalLength as String] as? NSNumber)?.doubleValue
            cam.focalLength35 = (exif[kCGImagePropertyExifFocalLenIn35mmFilm as String] as? NSNumber)?.doubleValue
            if let e = (exif[kCGImagePropertyExifExposureTime as String] as? NSNumber)?.doubleValue { cam.exposureSeconds = e }
            if let iso = (exif[kCGImagePropertyExifISOSpeedRatings as String] as? [NSNumber])?.first?.doubleValue { cam.iso = iso }
        }
        if let d = CMGetAttachment(sb, key: kCMSampleBufferAttachmentKey_CameraIntrinsicMatrix, attachmentModeOut: nil) as? Data,
           d.count >= MemoryLayout<matrix_float3x3>.size {
            let m = d.withUnsafeBytes { $0.loadUnaligned(as: matrix_float3x3.self) }
            let cols = [m.columns.0, m.columns.1, m.columns.2]
            cam.intrinsics = (0..<3).flatMap { r in cols.map { Double($0[r]) } }
        }
        return ShotWriter.Frame(camera: cam, packed: packed, bytesPerRow: bpr, pattern: pattern, black: info.black, white: info.white,
                                cameraToXYZ: info.cameraToXYZ, gain: info.gain)
    }

    public func depthDataOutput(_ output: AVCaptureDepthDataOutput, didOutput depthData: AVDepthData, timestamp: CMTime, connection: AVCaptureConnection) {
        let t = CMTimeGetSeconds(timestamp)
        let wanted = lock.withLock { pending.map { $0.wantsDepth && $0.depth == nil && t >= $0.after } ?? false }
        guard wanted, let depth = Self.depth(depthData, time: t) else { return }
        lock.withLock { pending?.depth = depth }
    }

    /// The map in metres, rows from the top as the sensor reads them, and what places it.
    static func depth(_ data: AVDepthData, time: Double) -> ShotWriter.Depth? {
        let d = data.depthDataType == kCVPixelFormatType_DepthFloat32 ? data : data.converting(toDepthDataType: kCVPixelFormatType_DepthFloat32)
        let pb = d.depthDataMap
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pb) else { return nil }
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb), bpr = CVPixelBufferGetBytesPerRow(pb)
        var metres = [Float](repeating: 0, count: w * h)
        for y in 0..<h {
            let row = base.advanced(by: y * bpr).assumingMemoryBound(to: Float.self)
            for x in 0..<w { metres[y * w + x] = row[x].isFinite ? row[x] : 0 }
        }
        var out = ShotWriter.Depth(map: DepthMap(width: w, height: h, metres: metres), time: time)
        if let c = d.cameraCalibrationData {
            let k = c.intrinsicMatrix
            let cols = [k.columns.0, k.columns.1, k.columns.2]
            out.intrinsics = (0..<3).flatMap { r in cols.map { Double($0[r]) } }
            out.referenceWidth = Int(c.intrinsicMatrixReferenceDimensions.width)
            out.referenceHeight = Int(c.intrinsicMatrixReferenceDimensions.height)
        }
        return out
    }

    // MARK: Depth alone

    /// One map from the LiDAR camera alone: the cameras' session stops for it and starts again after.
    /// One 'btp2' frame from `camera` alone, at the main camera's exposure where it can hold it and at its white
    /// point (`white`): a lens started alone has not found its own white yet, and its frames come white-balanced.
    /// The caller has stopped the cameras' session.
    private func lensAlone(_ camera: CaptureCamera, exposure: Shot.Camera,
                           white: AVCaptureDevice.WhiteBalanceTemperatureAndTintValues?) throws -> ShotWriter.Frame {
        guard let dev = devices[camera], let format = Self.rawFormats(dev, multi: false).first(where: { Self.holds($0, 30) })
                ?? Self.rawFormats(dev, multi: false).first else { throw err("no 'btp2' format") }
        let alone = AVCaptureSession()
        let out = AVCaptureVideoDataOutput()
        let catcher = FrameCatcher()
        alone.beginConfiguration()
        alone.sessionPreset = .inputPriority
        let input = try AVCaptureDeviceInput(device: dev)
        guard alone.canAddInput(input), alone.canAddOutput(out) else {
            alone.commitConfiguration()
            throw err("the camera cannot run alone")
        }
        alone.addInput(input)
        alone.addOutput(out)
        out.alwaysDiscardsLateVideoFrames = true
        if let conn = out.connection(with: .video) {
            if conn.isVideoStabilizationSupported { conn.preferredVideoStabilizationMode = .off }
            if conn.isCameraIntrinsicMatrixDeliverySupported { conn.isCameraIntrinsicMatrixDeliveryEnabled = true }
        }
        try dev.lockForConfiguration()
        dev.activeFormat = format
        if Self.holds(format, 30) {
            dev.activeVideoMinFrameDuration = CMTime(value: 1, timescale: 30)
            dev.activeVideoMaxFrameDuration = CMTime(value: 1, timescale: CMTimeScale(Self.holds(format, Self.slowest) ? Self.slowest : 30))
        }
        dev.unlockForConfiguration()
        alone.commitConfiguration()
        guard out.availableVideoPixelFormatTypes.contains(Self.btp2) else { throw err("'btp2' not offered") }
        out.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: Self.btp2]
        catcher.copy = { [unowned self] pb, sb, t in try self.copyFrame(pb, sb: sb, camera: camera, time: t) }
        out.setSampleBufferDelegate(catcher, queue: catcher.queue)
        alone.startRunning()
        defer {
            alone.stopRunning()
            out.setSampleBufferDelegate(nil, queue: nil)
        }
        // The main camera's exposure and white, within what this one holds; the first frame made with both is kept.
        catcher.waiting = 2
        if let white, dev.isLockingWhiteBalanceWithCustomDeviceGainsSupported, dev.maxWhiteBalanceGain >= 1 {
            var g = dev.deviceWhiteBalanceGains(for: white)
            let most = dev.maxWhiteBalanceGain
            (g.redGain, g.greenGain, g.blueGain) = (min(max(g.redGain, 1), most), min(max(g.greenGain, 1), most),
                                                    min(max(g.blueGain, 1), most))
            try dev.lockForConfiguration()
            dev.setWhiteBalanceModeLocked(with: g) { sync in catcher.queue.async { catcher.set(CMTimeGetSeconds(sync)) } }
            dev.unlockForConfiguration()
        } else {
            catcher.queue.async { catcher.set(0) }
        }
        if let seconds = exposure.exposureSeconds, let iso = exposure.iso, dev.isExposureModeSupported(.custom) {
            let f = dev.activeFormat
            let duration = CMTime(seconds: min(max(seconds, f.minExposureDuration.seconds), f.maxExposureDuration.seconds),
                                  preferredTimescale: 1_000_000)
            let speed = min(max(Float(iso), f.minISO), f.maxISO)
            try dev.lockForConfiguration()
            dev.setExposureModeCustom(duration: duration, iso: speed) { sync in
                catcher.queue.async { catcher.set(CMTimeGetSeconds(sync)) }
            }
            dev.unlockForConfiguration()
        } else {
            catcher.queue.async { catcher.set(0) }
        }
        guard catcher.done.wait(timeout: .now() + 3) == .success else { throw err("no frame came alone") }
        return try catcher.queue.sync { try catcher.result!.get() }
    }

    private final class FrameCatcher: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
        let queue = DispatchQueue(label: "still.lens")
        let done = DispatchSemaphore(value: 0)
        /// The time from which a frame is kept; none until the exposure and the white are set.
        var after: Double? { didSet { since = 0 } }
        /// The settings still to apply, each with the time from which its frames have it.
        var waiting = 0
        private var latest = 0.0

        func set(_ time: Double) {
            latest = max(latest, time)
            waiting -= 1
            if waiting <= 0 { after = latest }
        }
        /// Frames since the exposure was set: the fourth is kept even if its time says otherwise (another clock).
        var since = 0
        var copy: ((CVPixelBuffer, CMSampleBuffer, Double) throws -> ShotWriter.Frame)?
        var result: Result<ShotWriter.Frame, Error>?

        func captureOutput(_ output: AVCaptureOutput, didOutput sb: CMSampleBuffer, from connection: AVCaptureConnection) {
            let t = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sb))
            guard result == nil, let after else { return }
            since += 1
            guard t >= after || since >= 4, let pb = CMSampleBufferGetImageBuffer(sb), let copy else { return }
            result = Result { try copy(pb, sb, t) }
            done.signal()
        }
    }

    private func depthAlone() throws -> ShotWriter.Depth {
        guard let lidar else { throw err("no LiDAR camera") }
        session.stopRunning()
        defer { session.startRunning() }
        let alone = AVCaptureSession()
        let out = AVCaptureDepthDataOutput()
        let catcher = DepthCatcher()
        alone.beginConfiguration()
        alone.sessionPreset = .inputPriority
        let input = try AVCaptureDeviceInput(device: lidar)
        guard alone.canAddInput(input), alone.canAddOutput(out) else {
            alone.commitConfiguration()
            throw err("the LiDAR camera cannot run alone")
        }
        alone.addInput(input)
        alone.addOutput(out)
        if let best = lidar.formats.filter({ Self.largestDepth($0) != nil }).min(by: { Self.area($0) < Self.area($1) }),
           let depth = Self.largestDepth(best) {
            try lidar.lockForConfiguration()
            lidar.activeFormat = best
            lidar.activeDepthDataFormat = depth
            lidar.unlockForConfiguration()
        }
        out.isFilteringEnabled = false
        out.alwaysDiscardsLateDepthData = true
        out.setDelegate(catcher, callbackQueue: catcher.queue)
        alone.commitConfiguration()
        alone.startRunning()
        defer {
            alone.stopRunning()
            out.setDelegate(nil, callbackQueue: nil)
        }
        // The scanner's first maps are thin: the fourth is kept.
        guard catcher.done.wait(timeout: .now() + 3) == .success, let d = catcher.queue.sync(execute: { catcher.kept }) else {
            throw err("no map came from the LiDAR camera alone")
        }
        return d
    }

    private final class DepthCatcher: NSObject, AVCaptureDepthDataOutputDelegate, @unchecked Sendable {
        let queue = DispatchQueue(label: "still.depth")
        let done = DispatchSemaphore(value: 0)
        var seen = 0
        var kept: ShotWriter.Depth?

        func depthDataOutput(_ output: AVCaptureDepthDataOutput, didOutput depthData: AVDepthData, timestamp: CMTime,
                             connection: AVCaptureConnection) {
            seen += 1
            guard seen == 4, let d = StillCamera.depth(depthData, time: CMTimeGetSeconds(timestamp)) else { return }
            kept = d
            done.signal()
        }
    }
}
#endif
#endif
