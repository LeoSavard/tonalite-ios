// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité NLE, by LeoSavard on GitHub.
//
// The phone's state, in the words a take's records use: how warm it is, its battery, whether it charges.

import Foundation
#if os(iOS)
import UIKit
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
    #endif
}
