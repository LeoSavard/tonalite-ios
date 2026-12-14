// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios (from Tonalité NLE's NLEKit)
//
// The recorder's depth side (Recorder.swift is the frames'): the LiDAR scanner's camera planned beside the one that
// records and added to the session, its maps written beside each take (Depth.swift), and, where the phone will not
// run the two together, two seconds of the LiDAR's depth on its own before the session opens (DepthPass.swift). The
// recorder calls `planDepth` and `startDepth` as it opens, `openDepthLog` as a take begins, `closeDepthLog` as it ends,
// `stopDepth` as it releases the camera, and `depthStats` for the take's `stats.json`; the delegate methods are the
// depth output's.

#if canImport(Metal)  // the GPU and the camera: Apple's platforms only; on Linux this compiles to nothing (docs/CI.md)
#if os(iOS)  // the camera: the iPhone only (the package also builds for the Mac, for opengate-develop)
import AVFoundation

extension Recorder: AVCaptureDepthDataOutputDelegate {
    /// The LiDAR camera as it will run beside the one that records.
    struct LidarPlan {
        let device: AVCaptureDevice
        let format: AVCaptureDevice.Format
        let depth: AVCaptureDevice.Format
        let fps: Int
    }

    /// Depth beside the frames, if the settings ask and the phone lets the LiDAR camera run beside `cam`'s 'btp2'
    /// formats `raw`; if it does not, says why, records the depth before the frames instead, and returns nil.
    func planDepth(beside cam: AVCaptureDevice, raw: [AVCaptureDevice.Format]) -> LidarPlan? {
        guard settings.depth == .lidar else { return nil }
        do {
            return try lidarPlan(beside: cam, raw: raw)
        } catch {
            depthNote = (error as NSError).localizedDescription
            say("depth: \(depthNote ?? ""); not beside the frames, so before them")
            events.write("depth", ["asked": "lidar", "recording": false, "why": depthNote ?? ""])
            depthBefore()
            return nil
        }
    }

    /// Adds the planned LiDAR camera to the session being configured and says what it records; on a refusal, says
    /// why and records without it.
    func startDepth(_ lidar: LidarPlan) {
        do {
            try addLidar(lidar)
            depthActive = true
            let d = CMVideoFormatDescriptionGetDimensions(lidar.depth.formatDescription)
            let v = CMVideoFormatDescriptionGetDimensions(lidar.format.formatDescription)
            events.write("depth", ["asked": "lidar", "recording": true, "width": d.width, "height": d.height, "perSecond": lidar.fps,
                                   "type": fourcc(CMFormatDescriptionGetMediaSubType(lidar.depth.formatDescription)),
                                   "cameraFormat": [v.width, v.height], "filtered": settings.depthFiltered])
            say("depth: LiDAR, \(d.width)×\(d.height) maps, \(lidar.fps) a second" + (settings.depthFiltered ? ", filtered" : ""))
        } catch {
            depthNote = (error as NSError).localizedDescription
            say("depth: \(depthNote ?? ""); recording without it")
            events.write("depth", ["asked": "lidar", "recording": false, "why": depthNote ?? ""])
        }
    }

    /// A take begins in `dir`: its depth log, where depth records.
    func openDepthLog(in dir: URL) {
        let depth = depthActive ? DepthLog(folder: dir) : nil
        lock.withLock { depthLog = depth }
    }

    /// A take ends: its log closed, on the queue that writes it, after the map it may be writing; what it wrote,
    /// for the take's `stats.json`, or nil where no depth recorded.
    func closeDepthLog() -> [String: Any]? {
        guard let depth = lock.withLock({ () -> DepthLog? in
            defer { depthLog = nil }
            return depthLog
        }) else { return nil }
        return depthQueue.sync { depth.close() }
    }

    /// The session ends: no more maps, and no log to write them to.
    func stopDepth() {
        depthOut.setDelegate(nil, callbackQueue: nil)
        lock.withLock { depthLog = nil }
    }

    /// For the take's `stats.json`; read under `lock`, as the counts are.
    var depthStats: [String: Any] {
        ["asked": settings.depth.rawValue, "recording": depthActive, "why": depthNote ?? "",
         "mapsInSession": depthReceived, "droppedInSession": depthDropped, "mapsBefore": depthBeforeMaps]
    }

    /// What recording the LiDAR scanner's depth beside `cam`'s frames takes, or why this phone cannot.
    func lidarPlan(beside cam: AVCaptureDevice, raw: [AVCaptureDevice.Format]) throws -> LidarPlan {
        guard AVCaptureMultiCamSession.isMultiCamSupported else { throw err("this phone runs one camera at a time") }
        guard let lidar = AVCaptureDevice.default(.builtInLiDARDepthCamera, for: .video, position: .back) else {
            throw err("no LiDAR camera on this phone")
        }
        guard raw.contains(where: \.isMultiCamSupported) else {
            throw err("no 'btp2' format of the \(settings.camera.label) camera may run beside another camera")
        }
        let sets = AVCaptureDevice.DiscoverySession(deviceTypes: [cam.deviceType, .builtInLiDARDepthCamera], mediaType: .video, position: .back)
            .supportedMultiCamDeviceSets
        guard sets.contains(where: { $0.contains(cam) && $0.contains(lidar) }) else {
            throw err("the \(settings.camera.label) camera and the LiDAR camera do not run together on this phone "
                      + "(the LiDAR camera sees through the main camera's lens: try another camera)")
        }
        let rate = settings.depthFps > 0 ? settings.depthFps : settings.fps
        func area(_ f: AVCaptureDevice.Format) -> Int32 {
            let d = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
            return d.width * d.height
        }
        func holds(_ f: AVCaptureDevice.Format, _ rate: Int) -> Bool {
            f.videoSupportedFrameRateRanges.contains { $0.maxFrameRate >= Double(rate) && $0.minFrameRate <= Double(rate) }
        }
        // The camera's smallest picture that comes with depth: only the depth is kept.
        let formats = lidar.formats.filter { $0.isMultiCamSupported && !$0.supportedDepthDataFormats.isEmpty && holds($0, rate) }
        guard let format = formats.min(by: { area($0) < area($1) }) else {
            throw err("no format of the LiDAR camera gives depth \(rate) times a second beside another camera")
        }
        // Its largest map, in 16-bit floats if it has them (any other type is converted as it is written).
        let depths = format.supportedDepthDataFormats
        let float16 = depths.filter { CMFormatDescriptionGetMediaSubType($0.formatDescription) == kCVPixelFormatType_DepthFloat16 }
        guard let depth = (float16.isEmpty ? depths : float16).max(by: { area($0) < area($1) }) else { throw err("the LiDAR camera's format has no depth") }
        return LidarPlan(device: lidar, format: format, depth: depth, fps: rate)
    }

    /// Adds the LiDAR camera and its depth output to the session being configured; on any refusal, takes them out
    /// again and says why.
    func addLidar(_ plan: LidarPlan) throws {
        let input = try AVCaptureDeviceInput(device: plan.device)
        guard session.canAddInput(input) else { throw err("the session refuses the LiDAR camera") }
        session.addInputWithNoConnections(input)
        do {
            guard session.canAddOutput(depthOut) else { throw err("the session refuses the depth output") }
            session.addOutputWithNoConnections(depthOut)
            guard let port = input.ports(for: .depthData, sourceDeviceType: plan.device.deviceType, sourceDevicePosition: plan.device.position).first else {
                throw err("the LiDAR camera has no depth port")
            }
            let c = AVCaptureConnection(inputPorts: [port], output: depthOut)
            guard session.canAddConnection(c) else { throw err("the session refuses the depth connection") }
            session.addConnection(c)
            try plan.device.lockForConfiguration()
            plan.device.activeFormat = plan.format
            plan.device.activeDepthDataFormat = plan.depth
            let each = CMTime(value: 1, timescale: CMTimeScale(plan.fps))
            plan.device.activeVideoMinFrameDuration = each
            plan.device.activeVideoMaxFrameDuration = each
            if plan.depth.videoSupportedFrameRateRanges.contains(where: { $0.minFrameRate <= Double(plan.fps) && Double(plan.fps) <= $0.maxFrameRate }) {
                plan.device.activeDepthDataMinFrameDuration = each
            }
            plan.device.unlockForConfiguration()
            depthOut.isFilteringEnabled = settings.depthFiltered
            depthOut.alwaysDiscardsLateDepthData = true
            depthOut.setDelegate(self, callbackQueue: depthQueue)
        } catch {
            if session.outputs.contains(depthOut) { session.removeOutput(depthOut) }
            session.removeInput(input)
            throw error
        }
    }

    public func depthDataOutput(_ output: AVCaptureDepthDataOutput, didOutput depthData: AVDepthData, timestamp: CMTime, connection: AVCaptureConnection) {
        let log = lock.withLock { () -> DepthLog? in
            depthReceived += 1
            return recording && !finished ? depthLog : nil
        }
        log?.write(depthData, t: CMTimeGetSeconds(timestamp))
    }

    public func depthDataOutput(_ output: AVCaptureDepthDataOutput, didDrop depthData: AVDepthData, timestamp: CMTime, connection: AVCaptureConnection,
                         reason: AVCaptureOutput.DataDroppedReason) {
        lock.withLock { depthDropped += 1 }
    }

    /// The LiDAR's depth before the frames, where it cannot be recorded beside them: two seconds of the LiDAR camera
    /// alone (DepthPass.swift), in the run's `depth-before/`, before the session opens.
    func depthBefore() {
        let folder = dir.appendingPathComponent("depth-before")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let stats = try DepthPass.run(to: folder, seconds: 2, filtered: settings.depthFiltered, say: say)
            depthBeforeMaps = (stats["maps"] as? Int) ?? 0
            events.write("depthBefore", stats)
        } catch {
            say("depth before the frames: \((error as NSError).localizedDescription)")
            events.write("depthBefore", ["failed": (error as NSError).localizedDescription])
        }
    }
}
#endif
#endif
