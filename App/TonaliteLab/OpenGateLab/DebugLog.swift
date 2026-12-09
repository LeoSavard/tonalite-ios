// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité NLE, by LeoSavard on GitHub.
//
// The detailed logs of a run, to be worked through off the phone:
//
// - `events.jsonl`: one JSON object a line, written as the run goes (flushed every second, so a crash keeps what came
//   before it). Each has `kind` and `t`, seconds since the log began on the host clock that capture and the GPU use;
//   GPU times are on the same clock. Kinds: `say` (the log's lines), `tick` (the phone once a second), `notice` (what
//   the system announced), `frame`, `gpu`, `append`, `drop` (each frame's way through), `profile`, `compile`.
// - `device.json` and `settings.json`: the phone and the settings, written first.

import AVFoundation
import Darwin
import Foundation
import Metal
import UIKit

final class EventLog {
    let t0 = CACurrentMediaTime()
    private let queue = DispatchQueue(label: "lab.events")
    private let handle: FileHandle?
    private var buffer = Data()

    init(url: URL) {
        FileManager.default.createFile(atPath: url.path, contents: nil)
        handle = try? FileHandle(forWritingTo: url)
    }

    /// Seconds since the log began, for a host time (`CACurrentMediaTime`, `MTLCommandBuffer.gpuStartTime`).
    func time(_ host: Double) -> Double { (host - t0).rounded3 }

    func write(_ kind: String, _ fields: [String: Any] = [:]) {
        let now = CACurrentMediaTime()
        queue.async { [self] in
            var f = fields
            f["kind"] = kind
            f["t"] = time(now)
            guard let line = try? JSONSerialization.data(withJSONObject: Json.value(f), options: [.sortedKeys]) else { return }
            buffer.append(line)
            buffer.append(0x0A)
            if buffer.count > 1 << 20 { flushNow() }
        }
    }

    func flush() { queue.async { [self] in flushNow() } }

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

extension Double {
    /// Rounded to the microsecond: enough for a log, and short.
    var rounded3: Double { (self * 1e6).rounded() / 1e6 }
}

/// The phone's state, once a second, into the log; and what the system announces, as it comes.
final class Telemetry {
    private let log: EventLog
    private let folder: URL
    private let extra: () -> [String: Any]
    private let timer: DispatchSourceTimer
    private var observers: [NSObjectProtocol] = []
    private var lastCPU = Telemetry.cpuSeconds()
    private var lastTime = CACurrentMediaTime()
    // The run's extremes, for its summary.
    private let lock = NSLock()
    private var peakFootprint = 0
    private var leastAvailable = Int.max
    private var cpuSamples: [Double] = []
    private var thermalSeen: Set<String> = []
    private var leastDisk = Int.max

    /// `extra` adds the recorder's own state to each tick; `session` is watched for errors and interruptions.
    init(log: EventLog, folder: URL, session: AVCaptureSession?, extra: @escaping () -> [String: Any]) {
        (self.log, self.folder, self.extra) = (log, folder, extra)
        timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "lab.telemetry"))
        onMain { UIDevice.current.isBatteryMonitoringEnabled = true }
        let center = NotificationCenter.default
        func watch(_ name: Notification.Name, object: Any? = nil, _ fields: @escaping (Notification) -> [String: Any] = { _ in [:] }) {
            observers.append(center.addObserver(forName: name, object: object, queue: nil) { [weak self] n in
                var f = fields(n)
                f["name"] = name.rawValue
                self?.log.write("notice", f)
            })
        }
        if let session {
            watch(AVCaptureSession.runtimeErrorNotification, object: session) { n in
                let e = n.userInfo?[AVCaptureSessionErrorKey] as? NSError
                return ["error": e.map { "\($0.domain) \($0.code): \($0.localizedDescription)" } ?? "unknown"]
            }
            watch(AVCaptureSession.wasInterruptedNotification, object: session) { n in
                ["reason": (n.userInfo?[AVCaptureSessionInterruptionReasonKey] as? Int) ?? -1]
            }
            watch(AVCaptureSession.interruptionEndedNotification, object: session)
        }
        watch(ProcessInfo.thermalStateDidChangeNotification) { _ in ["thermal": Telemetry.thermal()] }
        watch(Notification.Name.NSProcessInfoPowerStateDidChange) { _ in ["lowPower": ProcessInfo.processInfo.isLowPowerModeEnabled] }
        watch(UIApplication.didReceiveMemoryWarningNotification) { _ in ["footprintMB": Telemetry.footprint() / 1_000_000] }
        watch(UIApplication.willResignActiveNotification)
        watch(UIApplication.didEnterBackgroundNotification)
        watch(UIApplication.willEnterForegroundNotification)
        watch(UIDevice.batteryStateDidChangeNotification)
        timer.schedule(deadline: .now() + 1, repeating: 1)
        timer.setEventHandler { [weak self] in self?.tick() }
        timer.resume()
    }

    func stop() {
        timer.cancel()
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        tick()
    }

    /// The run's extremes: peak memory, least memory left, mean and peak CPU, the thermal states seen, least disk.
    var summary: [String: Any] {
        lock.withLock {
            ["peakFootprintMB": peakFootprint / 1_000_000, "leastAvailableMemoryMB": leastAvailable == .max ? -1 : leastAvailable / 1_000_000,
             "cpuCoresMean": cpuSamples.isEmpty ? 0 : cpuSamples.reduce(0, +) / Double(cpuSamples.count),
             "cpuCoresMax": cpuSamples.max() ?? 0, "thermalStatesSeen": thermalSeen.sorted(),
             "leastFreeDiskGB": leastDisk == .max ? -1 : Double(leastDisk) / 1e9]
        }
    }

    private func tick() {
        let now = CACurrentMediaTime(), cpu = Telemetry.cpuSeconds()
        let cores = (cpu - lastCPU) / max(now - lastTime, 1e-3)
        (lastCPU, lastTime) = (cpu, now)
        let (battery, batteryState) = onMain { (UIDevice.current.batteryLevel, UIDevice.current.batteryState.rawValue) }
        let footprint = Telemetry.footprint(), available = os_proc_available_memory()
        let disk = Telemetry.freeDisk(folder)
        let thermal = Telemetry.thermal()
        lock.withLock {
            peakFootprint = max(peakFootprint, footprint)
            leastAvailable = min(leastAvailable, available)
            cpuSamples.append(cores)
            thermalSeen.insert(thermal)
            if disk >= 0 { leastDisk = min(leastDisk, disk) }
        }
        var f: [String: Any] = [
            "thermal": thermal, "lowPower": ProcessInfo.processInfo.isLowPowerModeEnabled,
            "footprintMB": footprint / 1_000_000, "availableMemoryMB": available / 1_000_000,
            "cpuCores": (cores * 100).rounded() / 100, "battery": battery, "batteryState": batteryState,
            "freeDiskGB": disk < 0 ? -1 : (Double(disk) / 1e7).rounded() / 100,
        ]
        for (k, v) in extra() { f[k] = v }
        log.write("tick", f)
        log.flush()
    }

    static func thermal() -> String {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: return "nominal"
        case .fair: return "fair"
        case .serious: return "serious"
        case .critical: return "critical"
        @unknown default: return "\(ProcessInfo.processInfo.thermalState.rawValue)"
        }
    }

    /// The memory the system counts against the app (what Xcode shows), in bytes.
    static func footprint() -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return kr == KERN_SUCCESS ? Int(info.phys_footprint) : -1
    }

    /// The process's CPU time so far, all threads, in seconds.
    static func cpuSeconds() -> Double {
        var u = rusage()
        getrusage(RUSAGE_SELF, &u)
        func s(_ t: timeval) -> Double { Double(t.tv_sec) + Double(t.tv_usec) / 1e6 }
        return s(u.ru_utime) + s(u.ru_stime)
    }

    /// Bytes free on the volume of `url`, or -1.
    static func freeDisk(_ url: URL) -> Int {
        let v = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        if let important = v?.volumeAvailableCapacityForImportantUsage, important > 0 { return Int(important) }
        return v?.volumeAvailableCapacity ?? -1
    }
}

enum DeviceInfo {
    /// The phone, the system and the GPU, for `device.json`.
    static func json(metal: MTLDevice?) -> [String: Any] {
        var u = utsname()
        uname(&u)
        let machine = withUnsafeBytes(of: &u.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        let p = ProcessInfo.processInfo
        var out: [String: Any] = [
            "model": machine, "system": "\(UIDevice.current.systemName) \(UIDevice.current.systemVersion)",
            "processors": p.processorCount, "activeProcessors": p.activeProcessorCount, "memoryGB": Double(p.physicalMemory) / 1e9,
            "thermal": Telemetry.thermal(), "lowPower": p.isLowPowerModeEnabled,
            "app": Bundle.main.infoDictionary?["CFBundleShortVersionString"] ?? "?",
            "build": Bundle.main.infoDictionary?["CFBundleVersion"] ?? "?",
        ]
        if let m = metal {
            out["gpu"] = m.name
            out["gpuRecommendedWorkingSetMB"] = Int(m.recommendedMaxWorkingSetSize / 1_000_000)
            out["gpuMaxThreadgroupMemory"] = m.maxThreadgroupMemoryLength
        }
        return out
    }
}

/// `body` on the main thread (UIKit's state lives there), from any thread.
func onMain<T>(_ body: () -> T) -> T {
    Thread.isMainThread ? body() : DispatchQueue.main.sync(execute: body)
}
