// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios (from Tonalité NLE's NLEKit)
//
// What a finished movie holds, read back from the file for a run's log: each track's codec, size, frame rate, data
// rate and format extensions (colour, chroma, bit depth), and the length.

#if canImport(Metal)  // the GPU and the camera: Apple's platforms only; on Linux this compiles to nothing (docs/CI.md)
import AVFoundation
import Foundation

public enum MovieInfo {
    private final class Box: @unchecked Sendable { var value: [String: Any] = [:] }

    /// The movie at `url` as an asset. A take's mosaic (`.mosaic`) is a QuickTime movie under a name of our own, which
    /// AVFoundation is told, since it knows a file's type by its extension.
    public static func asset(_ url: URL) -> AVURLAsset {
        url.pathExtension.lowercased() == "mosaic"
            ? AVURLAsset(url: url, options: [AVURLAssetOverrideMIMETypeKey: "video/quicktime"])
            : AVURLAsset(url: url)
    }

    /// The movie at `url`, as JSON-ready values. Waits for AVFoundation; not for the main thread.
    public static func describe(_ url: URL) -> [String: Any] {
        let box = Box()
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            var out: [String: Any] = [:]
            do {
                let asset = asset(url)
                out["seconds"] = try await asset.load(.duration).seconds
                out["bytes"] = ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int) ?? 0
                var tracks: [[String: Any]] = []
                for t in try await asset.load(.tracks) {
                    let (rate, fps, size, formats) = try await t.load(.estimatedDataRate, .nominalFrameRate, .naturalSize, .formatDescriptions)
                    var d: [String: Any] = ["mediaType": t.mediaType.rawValue, "megabitsPerSecond": Double(rate) / 1e6]
                    if t.mediaType == .video {
                        d["nominalFrameRate"] = Double(fps)
                        d["size"] = [Double(size.width), Double(size.height)]
                        let transform = try await t.load(.preferredTransform)
                        d["transform"] = [transform.a, transform.b, transform.c, transform.d, transform.tx, transform.ty].map(Double.init)
                    }
                    d["formats"] = formats.map { f -> [String: Any] in
                        var e: [String: Any] = ["codec": fourcc(CMFormatDescriptionGetMediaSubType(f))]
                        if t.mediaType == .video {
                            let dims = CMVideoFormatDescriptionGetDimensions(f)
                            e["dimensions"] = [Int(dims.width), Int(dims.height)]
                        }
                        if let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(f)?.pointee {
                            e["sampleRate"] = asbd.mSampleRate
                            e["channels"] = Int(asbd.mChannelsPerFrame)
                            e["bitsPerChannel"] = Int(asbd.mBitsPerChannel)
                        }
                        if let ext = CMFormatDescriptionGetExtensions(f) as? [String: Any] { e["extensions"] = plain(ext) }
                        return e
                    }
                    tracks.append(d)
                }
                out["tracks"] = tracks
            } catch {
                out["error"] = "\(error)"
            }
            box.value = out
            done.signal()
        }
        done.wait()
        return box.value
    }

    /// Values JSON can hold: binary atoms by their size.
    static func plain(_ v: Any) -> Any {
        switch v {
        case let d as Data: return ["bytes": d.count]
        case let n as NSNumber: return n
        case let s as String: return s
        case let a as [Any]: return a.map(plain)
        case let d as [String: Any]: return d.mapValues(plain)
        default: return "\(v)"
        }
    }

    static func fourcc(_ v: FourCharCode) -> String {
        let b = [24, 16, 8, 0].map { UInt8((v >> UInt32($0)) & 0xff) }
        return b.allSatisfy({ $0 >= 32 && $0 < 127 }) ? String(decoding: b, as: UTF8.self) : String(v)
    }
}
#endif
