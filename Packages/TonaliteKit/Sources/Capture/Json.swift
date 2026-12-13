// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios (from Tonalité NLE's NLEKit)
//
// A take's records as JSON (stats.json, develop.json), from what Foundation's types hold: data as hex, and a number
// that is not finite as null.

#if canImport(Metal)  // the GPU and the camera: Apple's platforms only; on Linux this compiles to nothing (docs/CI.md)
import Foundation

/// Values as JSONSerialization takes them, and files of them.
public enum Json {
    public static func value(_ v: Any) -> Any {
        switch v {
        case let d as Data:
            return d.count <= 4096 ? ["hex": d.map { String(format: "%02x", $0) }.joined()] : ["bytes": d.count]
        // JSONSerialization raises an Objective-C exception on NaN or infinity, which no `try?` catches: the
        // first codec sweep of 2026-12-09 died of one in its event log. Write them as null.
        case let n as NSNumber: return n.doubleValue.isFinite ? n : NSNull()
        case let s as String: return s
        case let a as [Any]: return a.map(value)
        case let d as [String: Any]: return d.mapValues(value)
        case let d as NSDictionary:
            var out: [String: Any] = [:]
            for (k, x) in d { out["\(k)"] = value(x) }
            return out
        default: return "\(v)"
        }
    }

    /// A `Codable` value as JSON values.
    public static func encodable<T: Encodable>(_ v: T) -> Any {
        (try? JSONEncoder().encode(v)).flatMap { try? JSONSerialization.jsonObject(with: $0) } ?? "\(v)"
    }

    public static func write(_ obj: Any, to url: URL) throws {
        let data = try JSONSerialization.data(withJSONObject: value(obj), options: [.prettyPrinted, .sortedKeys])
        try data.write(to: url)
    }
}

extension Double {
    /// Rounded to the microsecond: enough for a record, and short.
    public var rounded3: Double { (self * 1e6).rounded() / 1e6 }
}
#endif
