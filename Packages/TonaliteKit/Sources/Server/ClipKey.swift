// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A film's key, as the server's video library gives it (tonality-editor crates/video/src/media.rs `key`): SHA-1 of the
// file's size (a little-endian u64), its first 4 MiB, and, past 4 MiB, the bytes from max(size − 4 MiB, 4 MiB) to the
// end, in lowercase hex. Content, not path: computed on the phone, it says which film the server holds is this one,
// with no request (docs/TIMELINES-ON-SERVER.md, step 1). And a file's whole SHA-1, which Immich checks for a duplicate
// (its `bulk-upload-check`). CryptoKit where Apple's platforms have it; elsewhere SHA-1 as FIPS 180-4 states it.

import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif

public enum ClipKey {
    /// The span read at each end.
    public static let span: Int64 = 4 << 20

    /// The key of the film at `url`, reading at most 8 MiB of it.
    public static func of(file url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let size = Int64(try handle.seekToEnd())
        try handle.seek(toOffset: 0)
        var h = SHA1Hasher()
        withUnsafeBytes(of: UInt64(size).littleEndian) { h.update(Data($0)) }
        h.update(try handle.read(upToCount: Int(min(span, size))) ?? Data())
        if size > span {
            try handle.seek(toOffset: UInt64(max(size - span, span)))
            h.update(try handle.readToEnd() ?? Data())
        }
        return h.hex()
    }

    /// Whether `s` is a key: 40 lowercase hex digits.
    public static func isKey(_ s: String) -> Bool {
        s.utf8.count == 40 && s.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }
    }
}

public struct SHA1Hasher: Sendable {
    #if canImport(CryptoKit)
    private var hash = Insecure.SHA1()
    #else
    private var plain = PlainSHA1()
    #endif

    public init() {}

    public mutating func update(_ data: Data) {
        #if canImport(CryptoKit)
        hash.update(data: data)
        #else
        plain.update(data)
        #endif
    }

    /// The digest in lowercase hex.
    public consuming func hex() -> String {
        #if canImport(CryptoKit)
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
        #else
        return plain.finish().map { String(format: "%02x", $0) }.joined()
        #endif
    }

    /// A whole file's SHA-1, read 8 MB at a time (Immich's checksum of an upload).
    public static func hex(file url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var h = SHA1Hasher()
        while true {
            let chunk = try handle.read(upToCount: 8 << 20) ?? Data()
            if chunk.isEmpty { break }
            h.update(chunk)
        }
        return h.hex()
    }
}

/// SHA-1 from FIPS 180-4, for platforms without CryptoKit (and its tests everywhere).
struct PlainSHA1: Sendable {
    private var state: [UInt32] = [0x67452301, 0xEFCDAB89, 0x98BADCFE, 0x10325476, 0xC3D2E1F0]
    private var pending: [UInt8] = []
    private var length: UInt64 = 0

    mutating func update(_ data: Data) {
        length += UInt64(data.count)
        pending.append(contentsOf: data)
        var offset = 0
        while pending.count - offset >= 64 {
            block(pending[offset ..< offset + 64])
            offset += 64
        }
        pending.removeFirst(offset)
    }

    mutating func finish() -> [UInt8] {
        let bits = length * 8
        var tail = pending + [0x80]
        while tail.count % 64 != 56 { tail.append(0) }
        for i in (0..<8).reversed() { tail.append(UInt8((bits >> (UInt64(i) * 8)) & 0xff)) }
        for start in stride(from: 0, to: tail.count, by: 64) { block(tail[start ..< start + 64]) }
        return state.flatMap { w in (0..<4).reversed().map { UInt8((w >> (UInt32($0) * 8)) & 0xff) } }
    }

    private mutating func block(_ bytes: ArraySlice<UInt8>) {
        var w = [UInt32](repeating: 0, count: 80)
        let b = Array(bytes)
        for i in 0..<16 {
            w[i] = UInt32(b[4 * i]) << 24 | UInt32(b[4 * i + 1]) << 16 | UInt32(b[4 * i + 2]) << 8 | UInt32(b[4 * i + 3])
        }
        for i in 16..<80 {
            let x = w[i - 3] ^ w[i - 8] ^ w[i - 14] ^ w[i - 16]
            w[i] = x << 1 | x >> 31
        }
        var (a, bb, c, d, e) = (state[0], state[1], state[2], state[3], state[4])
        for i in 0..<80 {
            let (f, k): (UInt32, UInt32) = switch i {
            case 0..<20: ((bb & c) | (~bb & d), 0x5A827999)
            case 20..<40: (bb ^ c ^ d, 0x6ED9EBA1)
            case 40..<60: ((bb & c) | (bb & d) | (c & d), 0x8F1BBCDC)
            default: (bb ^ c ^ d, 0xCA62C1D6)
            }
            let t = (a << 5 | a >> 27) &+ f &+ e &+ k &+ w[i]
            e = d
            d = c
            c = bb << 30 | bb >> 2
            bb = a
            a = t
        }
        state[0] &+= a
        state[1] &+= bb
        state[2] &+= c
        state[3] &+= d
        state[4] &+= e
    }
}
