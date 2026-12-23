// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Sync audio's method (Cut/SoundMatch.swift) held to the server's (tonality-editor crates/video/src/sync.rs): the
// sounds the server's tests make from the numbers in contract/server/sound-match.json are made again here, and must
// be found where the server found them (offsets to half a millisecond, rates to five parts in a million, the same
// verdicts and the same words in the report). The server's own tests, ported, follow.

import Foundation
@testable import Cut
import Testing

/// Numbers that look random and are the same everywhere (the server's `Rand`).
private struct Rand {
    var state: UInt64
    mutating func next() -> Double {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return Double(state >> 33) / Double(UInt64(1) << 31) * 2 - 1
    }
}

/// Something like speech, `seconds` long: noise through a slow, uneven envelope, with silences.
private func scene(_ seed: UInt64, _ seconds: Double) -> [Double] {
    let n = Int(seconds * Double(SoundMatch.rate))
    var r = Rand(state: seed)
    var out = [Double]()
    out.reserveCapacity(n)
    var (level, target, low) = (0.0, 0.0, 0.0)
    for i in 0..<n {
        if i % 1200 == 0 {
            let v = r.next()
            target = v < -0.3 ? 0 : 0.2 + 0.8 * abs(v)
        }
        level += (target - level) * 0.01
        low += (r.next() - low) * 0.35
        out.append(level * low)
    }
    return out
}

private func pcm(_ v: ArraySlice<Double>, _ gain: Double = 1) -> [Int16] {
    v.map { Int16(min(max($0 * gain * 20000, -32767), 32767)) }
}

/// `v` as another microphone hears it: an echo, its own noise, another level.
private func otherMic(_ v: [Double], _ seed: UInt64, _ noise: Double) -> [Double] {
    var r = Rand(state: seed)
    return v.indices.map { i in
        let echo = (i >= 437 ? 0.4 * v[i - 437] : 0) + (i >= 1291 ? 0.2 * v[i - 1291] : 0)
        return 0.6 * (v[i] + echo) + noise * r.next()
    }
}

/// `v` read at `rate` of its own pace, from `from` samples in, `n` samples of it: a clock that drifts.
private func resampled(_ v: [Double], from: Double, rate: Double, _ n: Int) -> [Double] {
    (0..<n).map { i in
        let x = from + Double(i) * rate
        let k = Int(x.rounded(.down))
        let f = x - Double(k)
        return k + 1 < v.count ? v[k] * (1 - f) + v[k + 1] * f : 0
    }
}

private let contract = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .appendingPathComponent("../../../../contract/server/sound-match.json").standardizedFileURL

private func sounds(of c: [String: Any]) -> ([Int16], [Int16]) {
    func f(_ k: String) -> Double { (c[k] as! NSNumber).doubleValue }
    let rate = Double(SoundMatch.rate)
    let room = scene((c["seed"] as! NSNumber).uint64Value, f("seconds"))
    let from = Int(f("a_from") * rate)
    let a = pcm(room[from..<from + Int(f("a_seconds") * rate)])
    let heard = resampled(room, from: f("b_from") * rate, rate: 1 / f("b_rate"), Int(f("b_seconds") * rate))
    let b = pcm(otherMic(heard, (c["mic"] as! NSNumber).uint64Value, f("noise"))[...])
    return (a, b)
}

@Test func theServersCasesAreFoundWhereTheServerFoundThem() throws {
    let kept = try JSONSerialization.jsonObject(with: Data(contentsOf: contract)) as! [String: Any]
    #expect((kept["rate"] as! NSNumber).intValue == SoundMatch.rate)
    let cases = kept["cases"] as! [[String: Any]]
    #expect(cases.count >= 5)
    for entry in cases {
        let c = entry["case"] as! [String: Any]
        let want = entry["match"] as! [String: Any]
        func w(_ k: String) -> Double { (want[k] as! NSNumber).doubleValue }
        let name = c["name"] as! String
        let (a, b) = sounds(of: c)
        let m = try #require(SoundMatch.match(a, b), "\(name)")
        #expect(abs(m.offsetS - w("offsetS")) <= 5e-4, "\(name): \(m.offsetS)")
        #expect(abs(m.rate - w("rate")) <= 5e-6, "\(name): \(m.rate)")
        #expect(m.verdict.rawValue == want["verdict"] as! String, "\(name)")
        #expect(m.windows == Int(w("windows")) && m.agreed == Int(w("agreed")) && m.runnerUp == Int(w("runnerUp")), "\(name): \(m)")
        #expect(m.driftMeasured == (want["driftMeasured"] as! Bool), "\(name)")
        #expect(abs(m.sharedFromS - w("sharedFromS")) <= 5e-4 && abs(m.sharedToS - w("sharedToS")) <= 5e-4, "\(name)")
    }
    // The whole report of one case, with a timecode and a date on each file: the same checks, in the same words.
    let report = kept["report"] as! [String: Any]
    func about(_ k: String) -> SoundMatch.About {
        let o = report[k] as! [String: Any]
        return SoundMatch.About(seconds: (o["seconds"] as! NSNumber).doubleValue, timecodeS: (o["timecode_s"] as? NSNumber)?.doubleValue,
                                createdS: (o["created_s"] as? NSNumber)?.doubleValue)
    }
    let (a, b) = sounds(of: cases[(report["of"] as! NSNumber).intValue]["case"] as! [String: Any])
    let mine = SoundMatch.check(a, about("a"), b, about("b")).report
    // What the server wrote is what the phone reads from `POST /api/video/sync`.
    let theirs = try JSONDecoder().decode(SoundMatch.Report.self, from: JSONSerialization.data(withJSONObject: report["is"]!))
    #expect(mine.checks == theirs.checks)
    #expect(mine.method == theirs.method && mine.verdict == theirs.verdict && mine.driftMs == theirs.driftMs)
    #expect(abs((mine.offsetS ?? .nan) - (theirs.offsetS ?? .nan)) <= 5e-4 && abs(mine.rate - theirs.rate) <= 5e-6)
}

@Test func theTransformAndItsInverseGiveTheSignalBack() {
    var r = Rand(state: 1)
    let orig = (0..<1024).map { _ in Float(r.next()) }
    var re = orig, im = [Float](repeating: 0, count: 1024)
    SoundMatch.fft(&re, &im, inverse: false)
    SoundMatch.fft(&re, &im, inverse: true)
    #expect(zip(re, orig).allSatisfy { abs($0 / 1024 - $1) < 1e-4 })
}

@Test func anotherRecordingIsNotMatchedSurely() {
    let a = pcm(scene(100, 30)[...])
    let b = pcm(scene(200, 120)[...])
    let m = SoundMatch.match(a, b)
    #expect(m == nil || m?.verdict == .unsure)
}

@Test func silenceMatchesNothing() {
    #expect(SoundMatch.match([Int16](repeating: 0, count: 80000), pcm(scene(4, 30)[...])) == nil)
}

@Test func aStretchOneMicrophoneMissedLeavesTheMatch() throws {
    let room = scene(31, 200)
    var heard = otherMic(room, 2, 0.02)
    for i in 60 * 8000..<90 * 8000 { heard[i] = 0 }
    let m = try #require(SoundMatch.match(pcm(room[20 * 8000..<160 * 8000]), pcm(heard[...])))
    #expect(abs(m.offsetS - 20) < 0.0005)
    #expect(m.verdict != .unsure)
}

@Test func timecodesAreReadAsSeconds() {
    #expect(SoundMatch.timecodeSeconds("01:00:00:00", fpsNum: 24, fpsDen: 1) == 3600)
    #expect(SoundMatch.timecodeSeconds("00:00:01:12", fpsNum: 24, fpsDen: 1) == 1.5)
    // Counted at 30, played at 29.97: an hour of numbers is 3.6 s more.
    #expect(abs(SoundMatch.timecodeSeconds("01:00:00:00", fpsNum: 30000, fpsDen: 1001)! - 3603.6) < 1e-9)
    // Drop frame keeps the clock: an hour is an hour, to a frame.
    #expect(abs(SoundMatch.timecodeSeconds("01:00:00;00", fpsNum: 30000, fpsDen: 1001)! - 3600) < 0.04)
    #expect(abs(SoundMatch.timecodeSeconds("00:10:00;00", fpsNum: 60000, fpsDen: 1001)! - 600) < 0.02)
    #expect(SoundMatch.timecodeSeconds("00:00:00:30", fpsNum: 30, fpsDen: 1) == nil)
    #expect(SoundMatch.timecodeSeconds("nonsense", fpsNum: 30, fpsDen: 1) == nil)
}

@Test func timecodesPlaceAClipWhoseSoundSaysNothing() {
    let b = pcm(scene(4, 60)[...])
    let a = [Int16](repeating: 0, count: 10 * 8000)
    var r = SoundMatch.check(a, .init(seconds: 10, timecodeS: 120), b, .init(seconds: 60, timecodeS: 100)).report
    #expect(r.method == .timecode && r.verdict == .likely && r.offsetS == 20)
    // Timecodes that put them apart place nothing.
    r = SoundMatch.check(a, .init(seconds: 10, timecodeS: 5000), b, .init(seconds: 60, timecodeS: 100)).report
    #expect(r.method == nil && r.offsetS == nil)
    // No sound at all in the clip, and no timecodes: nothing.
    r = SoundMatch.check(nil, .init(), b, .init(seconds: 60)).report
    #expect(r.method == nil && r.checks[0].pass == false)
    #expect(r.checks.map(\.id) == ["sound", "timecode", "clock"])
}
