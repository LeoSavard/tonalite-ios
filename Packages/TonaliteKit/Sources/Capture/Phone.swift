// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios (from Tonalité NLE's NLEKit)
//
// The phone's state, in the words a take's records use: how warm it is, its battery, whether it charges.

#if canImport(Metal)  // the GPU and the camera: Apple's platforms only; on Linux this compiles to nothing (docs/CI.md)
import Foundation
#if os(iOS)
import UIKit
import os
#endif

public enum Phone {
    /// The thermal state, in a word: nominal, fair, serious or critical.
    public static var thermal: String {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: return "nominal"
        case .fair: return "fair"
        case .serious: return "serious"
        case .critical: return "critical"
        @unknown default: return "\(ProcessInfo.processInfo.thermalState.rawValue)"
        }
    }

    #if os(iOS)
    /// The phone's state now, for a record: the time, the thermal state, the battery (0 to 1, -1 unknown: the app
    /// turns battery monitoring on), whether it charges, and the seconds since it started.
    public static func state() -> [String: Any] {
        let read = { (UIDevice.current.batteryLevel, UIDevice.current.batteryState) }
        let (battery, state) = Thread.isMainThread ? read() : DispatchQueue.main.sync(execute: read)
        return ["time": Date().description, "thermal": thermal, "battery": battery,
                "charging": state == .charging || state == .full, "uptime": ProcessInfo.processInfo.systemUptime]
    }

    /// The memory the system counts against the app (what Xcode shows), in MB; -1 if it cannot be read.
    public static var footprintMB: Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return kr == KERN_SUCCESS ? Int(info.phys_footprint / 1_000_000) : -1
    }

    /// The memory the app may still take before iOS ends it, in MB.
    public static var memoryLeftMB: Int { Int(os_proc_available_memory() / 1_000_000) }
    #endif
}

/// A four-character code as text, and text as one.
public func fourcc(_ v: OSType) -> String {
    let b = [24, 16, 8, 0].map { UInt8((v >> UInt32($0)) & 0xff) }
    return b.allSatisfy({ $0 >= 32 && $0 < 127 }) ? String(bytes: b, encoding: .ascii)! : String(v)
}

public func fourccCode(_ s: String) -> OSType { s.utf8.reduce(0) { ($0 << 8) | OSType($1) } }
#endif
