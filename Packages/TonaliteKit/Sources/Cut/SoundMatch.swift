// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Two recordings of one moment found in each other by their sound (tonality-editor crates/video/src/sync.rs, the
// server's `tonality_video::sync`; its docs/AUDIO-SYNC.md): a camera's own sound and a recorder's, or two cameras'.
// The same method line for line, held to the server's by contract/server/sound-match.json (SoundMatchTests): a change
// here is a change there.
//
// Written from the published methods, not from any implementation: the cross-correlation of two signals by the
// Fourier transform; its phase transform (C. H. Knapp and G. C. Carter, "The generalized correlation method for
// estimation of time delay", IEEE Trans. ASSP 24(4), 1976), here with the magnitude raised to `phatPower` rather than
// divided out whole; and the median of the slopes between pairs of points as a line's slope (H. Theil, 1950;
// P. K. Sen, 1968).
//
// The sounds come in mono at `rate`, 16-bit. `a` is the picture's sound, `b` the recording; the answer says where in
// `b`, in seconds, the moment `a` begins is heard (`Match.offsetS`, before `b`'s beginning where negative), and how
// fast `b`'s clock runs against `a`'s (`Match.rate`). Coarse (each sound's onsets correlated at every lag), fine
// (windows correlated with the phase transform), drift (a line through the windows' lags), and how sure. Plain
// Swift, tested on Linux.

import Foundation

public enum SoundMatch {
    /// The rate the sounds are read at, in mono.
    public static let rate = 8000
    /// Samples from one onset to the next: a hundredth of a second.
    static let hop = 80
    /// The coarse lags looked at closely.
    static let candidates = 6
    /// A window of the fine match: 4.096 s; a shorter overlap takes the largest power of two it holds, down to
    /// `windowMin`.
    static let window = 32768
    static let windowMin = 4096
    /// The windows along an overlap, at most; a candidate is first tried on `tried` of them.
    static let windows = 32
    static let tried = 5
    /// How far, in samples, a window's lag is looked for from where it is expected.
    static let reachFirst = 2000
    static let reachNext = 400
    /// The power the cross-spectrum's magnitude is divided by: 1 is the phase transform, 0 the plain correlation.
    static let phatPower: Float = 0.8
    /// The band that counts, in Hz.
    static let band: (Float, Float) = (100, 3600)
    /// A window counts when its peak stands this many deviations above its correlation's mean.
    static let zMin: Float = 7
    /// Windows agree within this of the line through them, in seconds.
    static let agree = 0.002
    /// The windows must span this long, in seconds, for a drift to be measured, and be this many.
    static let driftSpan = 60.0
    static let driftWindows = 4
    /// A rate further than this from 1 is no clock's drift: the line is taken flat.
    static let driftMost = 0.0005
    /// Another place rivals the match where its windows' peaks stand this share of the match's.
    static let rival = 0.7
    /// The least two sounds must share to be matched, in seconds.
    static let sharedLeast = 0.5

    /// How sure a match is, in the words the review shows.
    public enum Verdict: String, Codable, Sendable {
        case sure, likely, unsure

        public var label: String {
            switch self {
            case .sure: return "Sure"
            case .likely: return "Likely"
            case .unsure: return "Unsure"
            }
        }
    }

    /// Where `a` is heard in `b`.
    public struct Match: Equatable, Sendable {
        /// The time in `b`, in seconds, at which `a`'s first sample is heard (negative: before `b` begins).
        public var offsetS: Double
        /// `b`'s seconds for one of `a`'s: 1 where no drift was measured.
        public var rate: Double
        public var verdict: Verdict
        /// From 0 to 1, for sorting; `verdict` is what is shown.
        public var confidence: Double
        /// The windows that held sound, and those of them that agree.
        public var windows: Int
        public var agreed: Int
        /// How far the agreeing windows' peaks stand above their correlations, the median, in deviations.
        public var strength: Double
        /// The windows of the next best place that agreed there.
        public var runnerUp: Int
        /// Whether the windows spanned enough for a drift to be measured.
        public var driftMeasured: Bool
        /// The stretch of `a` the two share, in `a`'s seconds.
        public var sharedFromS: Double
        public var sharedToS: Double
    }

    // MARK: The transform

    /// A radix-2 Fourier transform in place, of a power-of-two length; `inverse` leaves the sum unscaled.
    static func fft(_ re: inout [Float], _ im: inout [Float], inverse: Bool) {
        let n = re.count
        precondition(n > 0 && n & (n - 1) == 0 && im.count == n)
        if n < 2 { return }
        re.withUnsafeMutableBufferPointer { re in
            im.withUnsafeMutableBufferPointer { im in
                var j = 0
                for i in 1..<n {
                    var bit = n >> 1
                    while j & bit != 0 {
                        j ^= bit
                        bit >>= 1
                    }
                    j |= bit
                    if i < j {
                        re.swapAt(i, j)
                        im.swapAt(i, j)
                    }
                }
                let sign = inverse ? 1.0 : -1.0
                var len = 2
                var turnsR = [Float](repeating: 0, count: n / 2)
                var turnsI = [Float](repeating: 0, count: n / 2)
                while len <= n {
                    let half = len / 2
                    let step = sign * 2 * Double.pi / Double(len)
                    // The turn of each place in the block, worked out in doubles once a stage.
                    for k in 0..<half {
                        let a = step * Double(k)
                        turnsR[k] = Float(cos(a))
                        turnsI[k] = Float(sin(a))
                    }
                    var start = 0
                    while start < n {
                        for k in 0..<half {
                            let (wr, wi) = (turnsR[k], turnsI[k])
                            let (p, q) = (start + k, start + k + half)
                            let tr = re[q] * wr - im[q] * wi
                            let ti = re[q] * wi + im[q] * wr
                            re[q] = re[p] - tr
                            im[q] = im[p] - ti
                            re[p] += tr
                            im[p] += ti
                        }
                        start += len
                    }
                    len <<= 1
                }
            }
        }
    }

    static func powerOfTwo(atLeast n: Int) -> Int {
        var p = 1
        while p < n { p <<= 1 }
        return p
    }

    // MARK: Coarse

    /// A sound's onsets: the rise of its loudness (the logarithm of its energy, the lows turned down) from each
    /// `hop` samples to the next, never negative, with their mean taken off.
    static func onsets(_ sound: [Int16]) -> [Float] {
        let hops = sound.count / hop
        var out = [Float]()
        out.reserveCapacity(hops)
        var before: Float = 0
        var loudBefore: Float = 0
        sound.withUnsafeBufferPointer { sound in
            for h in 0..<hops {
                var energy: Float = 0
                for i in h * hop..<(h + 1) * hop {
                    let x = Float(sound[i]) / 32768
                    let y = x - 0.97 * before
                    before = x
                    energy += y * y
                }
                let loud = log10(1e-7 + energy / Float(hop))
                let rise = h == 0 ? 0 : max(loud - loudBefore, 0)
                loudBefore = loud
                out.append(rise)
            }
        }
        var sum: Float = 0
        for v in out { sum += v }
        let mean = sum / Float(max(out.count, 1))
        for i in out.indices { out[i] -= mean }
        return out
    }

    /// The least two sounds' onsets must share at a lag for it to be scored.
    static func sharedLeastHops(_ na: Int, _ nb: Int) -> Int {
        let short = min(na, nb)
        let least = Int(sharedLeast * Double(rate) / Double(hop))
        return min(max(least, short / 4), short)
    }

    /// The lags, in hops, at which `b`'s onsets best follow `a`'s (`b[k + lag]` against `a[k]`), the best first, each
    /// with its score: the correlation over what the two share there, divided by the root of how much that is. Lags
    /// closer than a fifth of a second to a better one are left out.
    static func coarse(_ a: [Float], _ b: [Float], most: Int) -> [(lag: Int, score: Float)] {
        let (na, nb) = (a.count, b.count)
        if na == 0 || nb == 0 { return [] }
        let n = powerOfTwo(atLeast: na + nb)
        var ar = [Float](repeating: 0, count: n), ai = [Float](repeating: 0, count: n)
        var br = [Float](repeating: 0, count: n), bi = [Float](repeating: 0, count: n)
        ar.replaceSubrange(0..<na, with: a)
        br.replaceSubrange(0..<nb, with: b)
        fft(&ar, &ai, inverse: false)
        fft(&br, &bi, inverse: false)
        for k in 0..<n {
            // conj(A) · B
            let xr = ar[k] * br[k] + ai[k] * bi[k]
            let xi = ar[k] * bi[k] - ai[k] * br[k]
            ar[k] = xr
            ai[k] = xi
        }
        fft(&ar, &ai, inverse: true)
        let least = sharedLeastHops(na, nb)
        var scored = [(lag: Int, score: Float)]()
        for lag in -(na - 1)..<nb {
            let shared = min(na, nb - lag) - max(0, -lag)
            if shared < least { continue }
            let index = ((lag % n) + n) % n
            scored.append((lag, ar[index] / Float(shared).squareRoot()))
        }
        scored.sort { x, y in x.score != y.score ? x.score > y.score : x.lag < y.lag }
        var out = [(lag: Int, score: Float)]()
        for s in scored {
            if out.count == most { break }
            if out.allSatisfy({ abs($0.lag - s.lag) > 20 }) { out.append(s) }
        }
        return out
    }

    // MARK: Fine

    /// `a` and `b`, two windows of one length (a power of two) expected to hold the same sound, correlated with the
    /// phase transform: where, within `reach` samples either way, `b` follows `a` (`shift`, in samples and a
    /// fraction), and how far the peak stands above the correlation's mean, in its deviations (`z`). Nil where
    /// either is silent.
    static func windowShift(_ a: ArraySlice<Int16>, _ b: ArraySlice<Int16>, reach: Int) -> (shift: Double, z: Float)? {
        let n = a.count
        precondition(n & (n - 1) == 0 && b.count == n)
        func quiet(_ s: ArraySlice<Int16>) -> Bool {
            var e = 0.0
            for v in s { e += Double(v) * Double(v) }
            return (e / Double(n)).squareRoot() < 8
        }
        if quiet(a) || quiet(b) { return nil }
        func load(_ s: ArraySlice<Int16>) -> [Float] {
            var re = [Float](repeating: 0, count: n)
            var i = 0
            for v in s {
                let hann = 0.5 - 0.5 * cos(2 * Double.pi * Double(i) / Double(n))
                re[i] = Float(Double(v) / 32768 * hann)
                i += 1
            }
            return re
        }
        var ar = load(a), ai = [Float](repeating: 0, count: n)
        var br = load(b), bi = [Float](repeating: 0, count: n)
        fft(&ar, &ai, inverse: false)
        fft(&br, &bi, inverse: false)
        let hz = Float(rate) / Float(n)
        let low = Int((band.0 / hz).rounded(.up)), high = Int((band.1 / hz).rounded(.down))
        var weight = [Float](repeating: 0, count: n)
        var mean = 0.0
        if low <= min(high, n / 2 - 1) {
            for k in low...min(high, n / 2 - 1) {
                let xr = ar[k] * br[k] + ai[k] * bi[k]
                let xi = ar[k] * bi[k] - ai[k] * br[k]
                let m = pow((xr * xr + xi * xi).squareRoot(), phatPower)
                weight[k] = m
                mean += Double(m)
            }
        }
        let floor = Float(mean / Double(high - low + 1) * 1e-3) + Float.leastNormalMagnitude
        for k in 0..<n {
            // The band and its mirror; the rest is left out.
            let inBand = k <= n / 2 ? k : n - k
            if inBand < low || inBand > high || inBand >= n / 2 {
                ar[k] = 0
                ai[k] = 0
                continue
            }
            let xr = ar[k] * br[k] + ai[k] * bi[k]
            let xi = ar[k] * bi[k] - ai[k] * br[k]
            let w = 1 / (weight[inBand] + floor)
            ar[k] = xr * w
            ai[k] = xi * w
        }
        fft(&ar, &ai, inverse: true)
        var sum = 0.0
        for v in ar { sum += Double(v) }
        let average = sum / Double(n)
        var squares = 0.0
        for v in ar { squares += (Double(v) - average) * (Double(v) - average) }
        let dev = (squares / Double(n)).squareRoot()
        if dev <= 0 { return nil }
        let reach = min(reach, n / 2 - 1)
        func at(_ s: Int) -> Double { Double(ar[((s % n) + n) % n]) }
        var best = 0
        for s in -reach...reach where at(s) > at(best) { best = s }
        // The peak's place between samples, by the parabola through it and its neighbours.
        let (l, c, r) = (at(best - 1), at(best), at(best + 1))
        let bend = l - 2 * c + r
        let part = bend < 0 ? min(max(0.5 * (l - r) / bend, -0.5), 0.5) : 0
        return (Double(best) + part, Float((c - average) / dev))
    }

    /// A window that counted: the middle of it in `a`'s samples, and the lag found there.
    struct Found {
        var mid: Double
        var lag: Double
        var z: Float
    }

    /// The windows of a candidate lag (in samples): `count` of them, evenly along what the two share, the middle one
    /// first and the others outward from it, each looked for from its neighbour's lag. Those that counted, and how
    /// many held sound.
    static func windowsAt(_ a: [Int16], _ b: [Int16], lag: Int, count wanted: Int) -> (found: [Found], sounded: Int) {
        let from = max(0, -lag)
        let to = min(a.count, b.count - lag)
        let shared = max(to - from, 0)
        if shared < windowMin { return ([], 0) }
        var size = window
        if shared < window {
            size = 1
            while size * 2 <= shared { size *= 2 }
        }
        let room = shared - size
        let count = max(min(wanted, room / (size / 2) + 1), 1)
        func start(_ i: Int) -> Int { from + (count == 1 ? room / 2 : room * i / (count - 1)) }
        func tryAt(_ i: Int, _ expected: Double, _ reach: Int) -> (Found?, Bool) {
            let s = start(i)
            // `b`'s window where the lag expected puts it, whole samples; what is left is the shift found.
            let whole = lag + Int(expected.rounded(.toNearestOrAwayFromZero))
            let bs = s + whole
            if bs < 0 || bs + size > b.count { return (nil, false) }
            guard let f = windowShift(a[s..<s + size], b[bs..<bs + size], reach: reach) else { return (nil, false) }
            return (f.z >= zMin ? Found(mid: Double(s + size / 2), lag: Double(whole) + f.shift, z: f.z) : nil, true)
        }
        var found = [Found]()
        var sounded = 0
        let middle = count / 2
        // The middle window, then outward on each side, each from the last one found on its side.
        var near = [0.0, 0.0]
        var reach = [reachFirst, reachFirst]
        let (first, heard) = tryAt(middle, 0, reachFirst)
        sounded += heard ? 1 : 0
        if let f = first {
            near = [f.lag - Double(lag), f.lag - Double(lag)]
            reach = [reachNext, reachNext]
            found.append(f)
        }
        if count > 1 {
            for step in 1..<count {
                let sides: [Int?] = [middle >= step ? middle - step : nil, middle + step < count ? middle + step : nil]
                for (side, i) in sides.enumerated() {
                    guard let i else { continue }
                    let (f, heard) = tryAt(i, near[side], reach[side])
                    sounded += heard ? 1 : 0
                    if let f {
                        near[side] = f.lag - Double(lag)
                        reach[side] = reachNext
                        if found.isEmpty {
                            // The first found sets both sides' expectation.
                            near = [near[side], near[side]]
                            reach = [reachNext, reachNext]
                        }
                        found.append(f)
                    }
                }
            }
        }
        return (found, sounded)
    }

    static func median(_ values: [Double]) -> Double {
        let v = values.sorted()
        let n = v.count
        if n == 0 { return 0 }
        return n % 2 == 1 ? v[n / 2] : 0.5 * (v[n / 2 - 1] + v[n / 2])
    }

    /// The line through the windows: the lag at `a`'s sample 0, the slope, which of them agree with it, and whether
    /// a drift could be measured.
    static func line(_ found: [Found]) -> (at0: Double, slope: Double, agree: [Bool], measured: Bool) {
        let rate = Double(Self.rate)
        let mids = found.map(\.mid)
        let span = (mids.max() ?? 0) - (mids.min() ?? 0)
        let measured = found.count >= driftWindows && span >= driftSpan * rate
        var slope = 0.0
        if measured {
            var slopes = [Double]()
            for (i, p) in found.enumerated() {
                for q in found[(i + 1)...] where abs(q.mid - p.mid) >= rate {
                    slopes.append((q.lag - p.lag) / (q.mid - p.mid))
                }
            }
            slope = median(slopes)
            if abs(slope) > driftMost { slope = 0 }
        }
        let at0 = median(found.map { $0.lag - slope * $0.mid })
        let agree = found.map { abs($0.lag - slope * $0.mid - at0) <= Self.agree * rate }
        return (at0, slope, agree, measured)
    }

    // MARK: The match

    /// Where `a` (the picture's sound) is heard in `b` (the recording), both mono at `rate`. Nil where they share
    /// nothing that can be told: one is silent or too short, or no place stands out.
    public static func match(_ a: [Int16], _ b: [Int16]) -> Match? {
        let rate = Double(Self.rate)
        if Double(min(a.count, b.count)) < sharedLeast * rate { return nil }
        let lags = coarse(onsets(a), onsets(b), most: candidates)
        // Each candidate tried on a few windows; the one most of whose windows agree is looked at whole.
        var tried = [(lag: Int, agreed: Int, z: Double)]()
        for c in lags {
            let lag = c.lag * hop
            let (found, _) = windowsAt(a, b, lag: lag, count: Self.tried)
            if found.isEmpty { continue }
            let l = line(found)
            let zs = zip(found, l.agree).filter { $0.1 }.map { Double($0.0.z) }
            tried.append((lag, zs.count, median(zs)))
        }
        tried.sort { x, y in
            if x.agreed != y.agreed { return x.agreed > y.agreed }
            if x.z != y.z { return x.z > y.z }
            return x.lag < y.lag
        }
        guard let best = tried.first else { return nil }
        let lag = best.lag
        let (found, sounded) = windowsAt(a, b, lag: lag, count: windows)
        if found.isEmpty { return nil }
        let l = line(found)
        let zs = zip(found, l.agree).filter { $0.1 }.map { Double($0.0.z) }
        let agreed = zs.count
        let strength = median(zs)
        // An echo of the same place is found a little way off, weaker: another place counts against this one only
        // where its peaks stand `rival` as high.
        let runnerUp = tried.dropFirst()
            .filter { abs($0.lag - lag) > reachFirst && $0.z >= rival * strength }
            .map(\.agreed).max() ?? 0
        let share = Double(agreed) / Double(max(sounded, 1))
        let rivalled = runnerUp * 2 >= min(agreed, Self.tried) && runnerUp > 0
        let verdict: Verdict
        if rivalled || agreed == 0 {
            verdict = .unsure
        } else if (agreed >= 3 && share >= 0.6 && strength >= 10) || (sounded <= 2 && agreed == sounded && strength >= 14) {
            verdict = .sure
        } else if share >= 0.3 && strength >= 8 {
            verdict = .likely
        } else {
            verdict = .unsure
        }
        let confidence = agreed == 0 ? 0 : min(max(share * min(strength / 12, 1) * (rivalled ? 0.3 : 1), 0), 1)
        let offset = l.at0 / rate
        let pace = 1 + l.slope
        // What the two share, in `a`'s seconds: where `b` has begun and not yet ended.
        let lenA = Double(a.count) / rate
        let lenB = Double(b.count) / rate
        let sharedFrom = max(-offset / pace, 0)
        let sharedTo = min((lenB - offset) / pace, lenA)
        return Match(offsetS: offset, rate: pace, verdict: verdict, confidence: confidence, windows: sounded, agreed: agreed,
                     strength: strength, runnerUp: runnerUp, driftMeasured: l.measured, sharedFromS: sharedFrom,
                     sharedToS: max(sharedTo, sharedFrom))
    }

    // MARK: The checks

    /// A timecode (`hh:mm:ss:ff`, or `;ff` for drop frame) as seconds since its midnight, at the rate its frames are
    /// counted. Drop-frame codes skip two numbers (four at 59.94) each minute but every tenth: the numbers skipped
    /// are taken back off before the frames are timed.
    public static func timecodeSeconds(_ code: String, fpsNum: Int, fpsDen: Int) -> Double? {
        if fpsNum <= 0 || fpsDen <= 0 { return nil }
        let drop = code.contains(";")
        let parts = code.split(omittingEmptySubsequences: false, whereSeparator: { $0 == ":" || $0 == ";" })
            .map { Int($0.trimmingCharacters(in: .whitespaces)) }
        guard parts.count == 4, let h = parts[0], let m = parts[1], let s = parts[2], let f = parts[3],
              h >= 0, m >= 0, s >= 0, f >= 0 else { return nil }
        let fps = Double(fpsNum) / Double(fpsDen)
        let nominal = Int(max(fps.rounded(), 1))
        if m > 59 || s > 59 || f >= nominal { return nil }
        var frames = ((h * 60 + m) * 60 + s) * nominal + f
        if drop {
            let skipped = nominal / 15 // 2 at 29.97, 4 at 59.94
            let minutes = h * 60 + m
            frames -= skipped * (minutes - minutes / 10)
        }
        return Double(frames) / fps
    }

    /// What is known of a file besides its sound, for the checks.
    public struct About: Equatable, Sendable {
        /// Its sound's length, in seconds.
        public var seconds: Double
        /// The time of day its first sample was recorded at, by its timecode, in seconds since midnight.
        public var timecodeS: Double?
        /// When it says it was made, in seconds since 1970.
        public var createdS: Double?

        public init(seconds: Double = 0, timecodeS: Double? = nil, createdS: Double? = nil) {
            (self.seconds, self.timecodeS, self.createdS) = (seconds, timecodeS, createdS)
        }
    }

    /// One check of the series, as the review lists it: `pass` is nil where the check couldn't be made. As the
    /// server writes it (`POST /api/video/sync`).
    public struct Check: Codable, Equatable, Sendable, Identifiable {
        public var id: String
        public var pass: Bool?
        public var words: String

        public init(id: String, pass: Bool?, words: String) { (self.id, self.pass, self.words) = (id, pass, words) }
    }

    public enum Method: String, Codable, Sendable {
        case waveform, timecode
    }

    /// The series of checks run on two files, and what they found: the phone's own, or the server's answer read
    /// (its `Report`, whose `match` is left unread).
    public struct Report: Codable, Equatable, Sendable {
        /// Nil: the two couldn't be matched; `checks` says why.
        public var method: Method?
        public var offsetS: Double?
        public var rate: Double
        public var verdict: Verdict?
        public var confidence: Double
        /// How far the recording has slipped by the end of what the two share, in milliseconds, where a drift was
        /// measured.
        public var driftMs: Double?
        public var checks: [Check]

        public init(method: Method?, offsetS: Double?, rate: Double, verdict: Verdict?, confidence: Double, driftMs: Double?,
                    checks: [Check]) {
            (self.method, self.offsetS, self.rate, self.verdict) = (method, offsetS, rate, verdict)
            (self.confidence, self.driftMs, self.checks) = (confidence, driftMs, checks)
        }
    }

    /// Timecodes within this of the sounds' match agree with it, in seconds: two frames at 24 a second.
    static let timecodeAgrees = 0.09
    /// Clocks within this of the sounds' match agree with it, in seconds.
    static let clockAgrees = 120.0

    static func spanWords(_ seconds: Double) -> String {
        let s = abs(seconds)
        if s < 1 { return String(format: "%.0f ms", s * 1000) }
        if s < 60 { return String(format: "%.1f s", s) }
        if s < 3600 { return "\(Int(s / 60)) min \(Int(s.truncatingRemainder(dividingBy: 60))) s" }
        return "\(Int(s / 3600)) h \(Int(s.truncatingRemainder(dividingBy: 3600) / 60)) min"
    }

    /// A day's seconds brought to within half a day of zero: two times of day compared.
    static func ofDay(_ s: Double) -> Double {
        var r = (s + 43200).truncatingRemainder(dividingBy: 86400)
        if r < 0 { r += 86400 }
        return r - 43200
    }

    /// The checks, in order, on the picture's sound `a` and the recording `b` (either nil: the file has no sound),
    /// with what is known of each: the sounds themselves, then the timecodes and the files' clocks against what the
    /// sounds found, or in its place where they found nothing. The words are the server's.
    public static func check(_ a: [Int16]?, _ aboutA: About, _ b: [Int16]?, _ aboutB: About) -> (report: Report, match: Match?) {
        var checks = [Check]()
        let hasA = !(a ?? []).isEmpty, hasB = !(b ?? []).isEmpty
        let both = hasA && hasB
        let soundWords: String
        switch (hasA, hasB) {
        case (true, true):
            soundWords = "Both have sound: \(spanWords(aboutA.seconds)) of the clip's, \(spanWords(aboutB.seconds)) of the recording's."
        case (false, true): soundWords = "The clip has no sound of its own to match."
        case (true, false): soundWords = "The recording has no sound."
        case (false, false): soundWords = "Neither has sound."
        }
        checks.append(Check(id: "sound", pass: both, words: soundWords))
        let found = both ? match(a ?? [], b ?? []) : nil
        if both {
            if let m = found {
                let rival = m.runnerUp > 0 && m.verdict == .unsure ? ", and another place matches about as well" : ""
                checks.append(Check(id: "waveform", pass: m.verdict != .unsure, words:
                    "The sounds match with the clip beginning \(spanWords(m.offsetS)) \(m.offsetS >= 0 ? "after" : "before") the recording does: \(m.agreed) of \(m.windows) stretches agree\(rival)."))
            } else {
                checks.append(Check(id: "waveform", pass: false, words: "No place was found where the two sounds are the same."))
            }
        }
        let driftMs = found.flatMap { m in m.driftMeasured ? (m.rate - 1) * (m.sharedToS - m.sharedFromS) * 1000 : nil }
        if let m = found {
            if let ms = driftMs {
                let words = abs(ms) < 1
                    ? "The two clocks keep the same time over what they share."
                    : "The recording's clock runs \(String(format: "%.0f", abs((m.rate - 1) * 1e6))) parts in a million \(m.rate > 1 ? "fast" : "slow"): \(spanWords(ms / 1000)) by the end of what they share."
                checks.append(Check(id: "drift", pass: true, words: words))
            } else {
                checks.append(Check(id: "drift", pass: nil, words: "Too short a stretch in common to measure the clocks' drift (a minute is needed)."))
            }
        }
        // The timecodes: against the sounds' answer, or as the answer where the sounds gave none.
        var byCode: Double?
        if let ta = aboutA.timecodeS, let tb = aboutB.timecodeS { byCode = ofDay(ta - tb) }
        var method: Method? = found == nil ? nil : .waveform
        var offset = found?.offsetS
        var verdict = found?.verdict
        var confidence = found?.confidence ?? 0
        if let code = byCode {
            if let m = found {
                let apart = ofDay(code - m.offsetS)
                let agrees = abs(apart) <= timecodeAgrees
                if agrees && m.verdict != .sure {
                    // Two ways that agree are surer than either.
                    verdict = .sure
                    confidence = max(confidence, 0.9)
                }
                checks.append(Check(id: "timecode", pass: agrees, words: agrees
                    ? "The timecodes agree with the sounds, to \(spanWords(apart))."
                    : "The timecodes are \(spanWords(apart)) from where the sounds match: they weren't set to one clock."))
            } else {
                // Inside what the two can share, the timecodes are the answer, to be checked by ear.
                let inside = code < aboutB.seconds && code + aboutA.seconds > 0
                if inside {
                    (method, offset, verdict, confidence) = (.timecode, code, .likely, 0.5)
                }
                checks.append(Check(id: "timecode", pass: inside, words: inside
                    ? "By their timecodes the clip begins \(spanWords(code)) \(code >= 0 ? "after" : "before") the recording does."
                    : "By their timecodes the two were not recorded at the same time."))
            }
        } else {
            let words: String
            switch (aboutA.timecodeS != nil, aboutB.timecodeS != nil) {
            case (false, false): words = "Neither file has a timecode."
            case (true, false): words = "The recording has no timecode."
            default: words = "The clip has no timecode."
            }
            checks.append(Check(id: "timecode", pass: nil, words: words))
        }
        // The files' clocks: only ever a second opinion, cameras' and recorders' clocks being set by hand.
        if let ca = aboutA.createdS, let cb = aboutB.createdS {
            if let o = offset {
                let apart = (ca - cb) - o
                // A clock set to another hour, or to none, is off by whole hours.
                let hours = (apart / 3600).rounded(.toNearestOrAwayFromZero)
                let rest = apart - hours * 3600
                let pass = abs(apart) <= clockAgrees
                let words: String
                if pass {
                    words = "The files' dates agree with the match, to \(spanWords(apart))."
                } else if hours != 0 && abs(rest) <= clockAgrees && abs(hours) <= 14 {
                    words = "The files' dates agree with the match but for \(String(format: "%.0f", abs(hours))) h: one clock is set to another time zone."
                } else {
                    words = "The files' dates are \(spanWords(apart)) from the match: one of the clocks isn't set."
                }
                checks.append(Check(id: "clock", pass: pass, words: words))
            } else {
                checks.append(Check(id: "clock", pass: nil, words: "The files' dates alone can't place one in the other."))
            }
        } else {
            checks.append(Check(id: "clock", pass: nil, words: "One of the files doesn't say when it was made."))
        }
        return (Report(method: method, offsetS: offset, rate: found?.rate ?? 1, verdict: verdict, confidence: confidence,
                       driftMs: driftMs, checks: checks), found)
    }
}
