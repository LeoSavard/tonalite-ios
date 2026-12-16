// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Film stocks as data (tonality-editor, crates/color/src/stock.rs; its DESIGN.md §7, "Stocks", and docs/STOCKS.md),
// translated: the stock file — what a maker's datasheet says, read into numbers — its validation, with the web's
// refusals in the web's words, and what the renderer derives from it. `StockCurve.print` is shaders/develop/stock.wgsl;
// Shaders/Develop.metal's `stockPrint` is the same arithmetic on the GPU. `StockLibrary` is crates/api/src/stocks.rs.
//
// A stock file carries the sheet's own data and nothing derived from it: the spectral sensitivity sampled at
// `Spectral.samples` wavelengths, the characteristic curve as the points read off its graph, and which sheet,
// developer and time they came from. Tonalité ships no stock: a file is imported and stays where it was imported.
//
// A characteristic curve is density over log exposure: fog, a toe, a straight line and, for some stocks, a shoulder.
// It is fitted here as D = fog + G·(w·sp((E − e₀)/w) − c·v·sp((E − e₁)/v)), sp(u) = ln(1 + eᵘ): a toe that becomes
// the straight line, then a shoulder taking `c` of its gradient away. Middle grey sits 1.2 log E (Zone V four stops
// over Zone I) above the speed point at fog + 0.1. Tonalité keeps the curve's shape, not its gradient, which is the
// print's to set (Contrast): the curve in stops from grey, scaled to slope 1 at grey.
//
// A colour stock (reversal) is read and checked as the web's is, but not rendered here: its chain is the web's
// crates/color/src/slide.rs, measured through two standards the repository can't carry (docs/PORT.md).

import Foundation

/// Why a stock file was refused: the quantity, and what about it.
public struct StockRefusal: Error, Equatable, Sendable, CustomStringConvertible, LocalizedError {
    public var quantity: String
    public var problem: String

    public init(quantity: String, problem: String) { (self.quantity, self.problem) = (quantity, problem) }

    public var description: String { quantity.isEmpty ? problem : "\(quantity): \(problem)" }
    public var errorDescription: String? { description }
}

/// A number as the web's messages write it (Rust's `{}`): a whole number without a decimal point.
private func shown(_ v: Double) -> String {
    v.isFinite && v == v.rounded() && abs(v) < 1e15 ? String(Int64(v)) : "\(v)"
}

private func fixed(_ v: Double, _ places: Int) -> String { String(format: "%.\(places)f", v) }

/// One stock, as its file holds it (docs/STOCKS.md, field by field).
public struct StockFile: Sendable, Equatable {
    /// What a stock file's `format` says.
    public static let format = "tonality-stock"
    /// What a stock file said before Tonalité (2026-11-21): still read, so imported stocks keep working.
    public static let formatBefore = "sidecar-stock"
    /// The format version this build reads. A file of another version is refused, never guessed at.
    public static let formatVersion = 1
    /// The first wavelength sampled, in nm; the others follow every `stepNM`.
    public static let firstNM = 380.0
    public static let stepNM = 10.0
    /// The last wavelength sampled.
    public static let lastNM = firstNM + Double(Spectral.samples - 1) * stepNM
    /// The largest a stock file may be, in bytes.
    public static let fileLimit = 256 * 1024
    /// Middle grey above the speed point (fog + 0.1), in log exposure: Zone V four stops over Zone I.
    public static let greyAboveSpeedPoint = 1.2
    /// The worst a fit may miss one of its curve's points by, in density, before the file is refused: past it the
    /// points are not a toe, a straight line and a shoulder, or were read wrongly.
    public static let fitTolerance = 0.05
    /// The print's white at the default tone, in stops over middle grey (the web's `DEFAULT_WHITE_EV`): a curve
    /// must reach it.
    public static let defaultWhiteEV = 3.63
    /// How far a traced curve may wander, in density, and still be flat or falling: a tracing's noise.
    static let traceNoise = 0.02
    /// The stretch of log H at each end over which a colour layer's curve must be flat.
    static let flatEnd = 0.2

    /// Always `"tonality-stock"`.
    public var format: String
    public var version: Int
    /// What edits name it by (`Monochrome.film`): lowercase letters, digits and dashes.
    public var id: String
    /// The stock's name as its maker writes it.
    public var name: String
    public var maker: String
    /// The datasheet every number was read from.
    public var sheet: Sheet
    /// A black-and-white stock's data.
    public var blackAndWhite: BlackAndWhite?
    /// A colour stock's data.
    public var colour: Colour?
    /// How the sheet was read: tools, calibration, corrections made by eye.
    public var notes: String?

    public struct Sheet: Codable, Sendable, Hashable {
        public var title: String
        /// The maker's publication number, as F-4017.
        public var publication: String?
        /// As the sheet dates itself: `2018-11`, `2016-02`.
        public var date: String
        public var url: String?

        public init(title: String, publication: String? = nil, date: String, url: String? = nil) {
            (self.title, self.publication, self.date, self.url) = (title, publication, date, url)
        }
    }

    public struct BlackAndWhite: Sendable, Equatable {
        public var sensitivity: Spectrum
        public var curve: CharacteristicCurve
        /// The sheet's ISO speed.
        public var iso: Double?
    }

    public struct Colour: Sendable, Equatable {
        /// The three emulsion layers, by the light each records.
        public var red: Layer
        public var green: Layer
        public var blue: Layer
        /// Each dye's spectral density, as the sheet draws it.
        public var cyan: Spectrum
        public var magenta: Spectrum
        public var yellow: Spectrum
        /// The sheet's ISO speed: the exposure a metered middle grey gets (ISO 2720).
        public var iso: Double
    }

    public struct Layer: Sendable, Equatable {
        public var sensitivity: Spectrum
        public var curve: CharacteristicCurve
    }

    public enum SpectrumUnit: String, Sendable, CaseIterable {
        /// Relative, in whatever scale the sheet draws: only the shape is used.
        case relative
        /// log₁₀ of a sensitivity (Kodak's "log sensitivity"); 10^value is taken, then only the shape.
        case log10
        /// Spectral density (a dye's), in the sheet's own scale.
        case density
    }

    /// A spectral quantity sampled from `firstNM` to `lastNM` every `stepNM`, as read off a graph.
    public struct Spectrum: Sendable, Equatable {
        /// Where on the sheet: page and graph.
        public var graph: String?
        public var unit: SpectrumUnit
        /// The wavelengths the sheet's graph shows, in nm: its axis, not where its trace happens to stop.
        public var covers: SIMD2<Double>
        /// The graph's floor, where `unit` has one that is not zero: a log scale's bottom. Inside `covers`, a
        /// wavelength whose value is nil is below it — the film sees nothing there that the sheet shows.
        public var floor: Double?
        /// `Spectral.samples` values, the first at `firstNM`. Nil outside `covers`, and inside it below `floor`.
        public var values: [Double?]

        public init(graph: String? = nil, unit: SpectrumUnit, covers: SIMD2<Double>, floor: Double? = nil, values: [Double?]) {
            (self.graph, self.unit, self.covers, self.floor, self.values) = (graph, unit, covers, floor, values)
        }
    }

    public enum ExposureUnit: String, Sendable, CaseIterable {
        /// log₁₀ of lux·seconds: the speed point can be checked against the sheet's ISO.
        case luxSeconds = "lux-seconds"
        /// Relative log exposure, as many sheets draw it.
        case relative
    }

    /// A characteristic curve: density over log exposure, as the points read off the sheet's graph.
    public struct CharacteristicCurve: Sendable, Equatable {
        public var graph: String?
        /// The developer the curve was made in, as the sheet names it.
        public var developer: String
        /// Its time and temperature, as the sheet gives them: `8 min, 20 °C`.
        public var development: String
        public var exposure: ExposureUnit
        /// (log₁₀ exposure, density), log exposure increasing.
        public var points: [SIMD2<Double>]
    }

    /// The wavelength of sample `i`.
    public static func nm(_ i: Int) -> Double { firstNM + Double(i) * stepNM }

    /// What an id may be: what an edit stores, a file's name, a path segment of a URL.
    public static func validID(_ id: String) -> Bool {
        let bytes = Array(id.utf8)
        let lower = UInt8(ascii: "a")...UInt8(ascii: "z"), digit = UInt8(ascii: "0")...UInt8(ascii: "9")
        let dash = UInt8(ascii: "-")
        return (1...48).contains(bytes.count)
            && bytes.allSatisfy { lower.contains($0) || digit.contains($0) || $0 == dash }
            && bytes.first != dash
    }

    /// `black-and-white` or `colour`, as the web's list says it.
    public var kind: String { colour != nil ? "colour" : "black-and-white" }

    /// What the list shows of it.
    public var info: StockInfo { StockInfo(id: id, name: name, maker: maker, kind: kind, sheet: sheet) }
}

/// One stop in log₁₀ exposure.
private let stop = 0.301029995663981195213738894724493027

private func softplus(_ u: Double) -> Double { u > 0 ? u + log1p(exp(-u)) : log1p(exp(u)) }
private func sigmoid(_ u: Double) -> Double { 1 / (1 + exp(-u)) }

extension StockFile.Spectrum {
    /// The values the model reads: nil — below the floor, or past a graph's end where its trace had reached zero —
    /// is none, everything else as written. Only after `check`, which refuses a nil the sheet doesn't account for.
    func linear() -> [Double] {
        values.map { v in
            guard let v else { return 0 }
            return unit == .log10 ? pow(10, v) : v
        }
    }

    /// The shape, largest 1: what black and white's table takes.
    public func normalised() -> [Double] {
        let s = linear()
        let largest = s.reduce(0, max)
        return s.map { $0 / largest }
    }

    /// Whether the sheet shows the film seeing nothing at sample `i`: 0 on a linear scale, below the floor on a log
    /// one.
    func isNothing(_ i: Int) -> Bool {
        unit == .log10 ? values[i] == nil && floor != nil : values[i] == 0
    }

    /// Refuses a spectrum that doesn't cover what the model needs (`quantity` names it in the refusal).
    public func check(_ quantity: String) throws {
        func refuse(_ problem: String) -> StockRefusal { StockRefusal(quantity: quantity, problem: problem) }
        let samples = Spectral.samples
        let (first, last, step) = (shown(StockFile.firstNM), shown(StockFile.lastNM), shown(StockFile.stepNM))
        func nm(_ i: Int) -> String { shown(StockFile.nm(i)) }
        if values.count != samples {
            throw refuse("\(values.count) values; the format samples \(samples), \(first)–\(last) nm every \(step) nm")
        }
        let (from, to) = (covers.x, covers.y)
        if !(from.isFinite && to.isFinite && from < to) {
            throw refuse("covers must be two wavelengths, the first lower")
        }
        // The model weighs every wavelength from the first to the last. A sheet that shows less is not completed —
        // except by nothing: where the trace has reached zero inside the graph, it is zero past the graph's end.
        func inside(_ i: Int) -> Bool { (from...to).contains(StockFile.nm(i)) }
        guard let firstInside = (0..<samples).first(where: inside) else {
            throw refuse("the sheet covers \(shown(from))–\(shown(to)) nm, none of what the model samples")
        }
        let lastInside = (0..<samples).last(where: inside) ?? firstInside
        for (edge, short) in [(firstInside, from > StockFile.firstNM), (lastInside, to < StockFile.lastNM)]
        where short && !isNothing(edge) {
            throw refuse(
                "the sheet covers \(shown(from))–\(shown(to)) nm; the model needs \(first)–\(last) nm, and the trace has "
                    + "not reached zero by \(nm(edge)) nm: a spectrum is never extended past what its sheet shows")
        }
        if let i = (0..<samples).first(where: { !inside($0) && values[$0] != nil }) {
            throw refuse("a value at \(nm(i)) nm, outside the \(shown(from))–\(shown(to)) nm the sheet covers")
        }
        for i in 0..<samples where inside(i) {
            if let v = values[i] {
                if !v.isFinite { throw refuse("the value at \(nm(i)) nm is not a number") }
                if v < 0, unit != .log10 { throw refuse("the value at \(nm(i)) nm is negative") }
                if let f = floor, v < f { throw refuse("the value at \(nm(i)) nm is below the graph's floor") }
            } else if unit == .log10 {
                if floor == nil {
                    throw refuse("no value at \(nm(i)) nm, and no floor to say the film sees nothing there")
                }
            } else {
                throw refuse("no value at \(nm(i)) nm: on a linear scale the film's nothing is 0, written as 0")
            }
        }
        if !linear().contains(where: { $0 > 0 }) { throw refuse("nothing above zero") }
    }
}

/// A curve fitted to a sheet's points: D = fog + G·(w·sp((E − e₀)/w) − c·v·sp((E − e₁)/v)).
public struct StockFit: Sendable, Equatable {
    public var fog: Double
    public var gradient: Double
    public var e0: Double
    public var w: Double
    public var e1: Double
    public var v: Double
    public var c: Double

    public init(fog: Double, gradient: Double, e0: Double, w: Double, e1: Double, v: Double, c: Double) {
        (self.fog, self.gradient, self.e0, self.w, self.e1, self.v, self.c) = (fog, gradient, e0, w, e1, v, c)
    }

    public func density(_ e: Double) -> Double {
        fog + gradient * (w * softplus((e - e0) / w) - c * v * softplus((e - e1) / v))
    }

    /// The fit's seven numbers, in the order of its fields: a simplex's corner.
    private static let n = 7

    /// Nelder–Mead on `f` from `x0`, the simplex's other corners `steps` away along each axis. On plain memory, with
    /// plain loops: this runs half a million times a fit, and an unoptimised build would otherwise take a minute.
    private static func nelderMead(
        _ f: (UnsafePointer<Double>) -> Double, _ x0: [Double], _ steps: [Double], iterations: Int
    ) -> ([Double], Double) {
        let n = Self.n
        // The corners, one after the other, then the centroid, the reflected corner and one more to try.
        let memory = UnsafeMutablePointer<Double>.allocate(capacity: (n + 4) * n)
        let vals = UnsafeMutablePointer<Double>.allocate(capacity: n + 1)
        defer {
            memory.deallocate()
            vals.deallocate()
        }
        func corner(_ k: Int) -> UnsafeMutablePointer<Double> { memory + k * n }
        let (centroid, reflected, other) = (corner(n + 1), corner(n + 2), corner(n + 3))
        var k = 0
        while k <= n {
            var j = 0
            while j < n {
                corner(k)[j] = x0[j] + (j == k - 1 ? steps[j] : 0)
                j += 1
            }
            vals[k] = f(corner(k))
            k += 1
        }
        func copy(_ from: UnsafeMutablePointer<Double>, to: UnsafeMutablePointer<Double>) {
            var j = 0
            while j < n {
                to[j] = from[j]
                j += 1
            }
        }
        let worst = corner(n)
        func towards(_ t: Double, _ out: UnsafeMutablePointer<Double>) {
            var j = 0
            while j < n {
                out[j] = centroid[j] + t * (centroid[j] - worst[j])
                j += 1
            }
        }
        var iteration = 0
        while iteration < iterations {
            iteration += 1
            // Best first; equal values keep their order, as the web's stable sort leaves them.
            var i = 1
            while i <= n {
                var k = i
                while k > 0, vals[k] < vals[k - 1] {
                    let (a, b) = (corner(k), corner(k - 1))
                    var j = 0
                    while j < n {
                        (a[j], b[j]) = (b[j], a[j])
                        j += 1
                    }
                    (vals[k], vals[k - 1]) = (vals[k - 1], vals[k])
                    k -= 1
                }
                i += 1
            }
            var j = 0
            while j < n {
                var sum = 0.0
                var k = 0
                while k < n {
                    sum += corner(k)[j]
                    k += 1
                }
                centroid[j] = sum / Double(n)
                j += 1
            }
            towards(1, reflected)
            let fr = f(reflected)
            if fr < vals[0] {
                towards(2, other)
                let fe = f(other)
                copy(fe < fr ? other : reflected, to: worst)
                vals[n] = fe < fr ? fe : fr
            } else if fr < vals[n - 1] {
                copy(reflected, to: worst)
                vals[n] = fr
            } else {
                towards(-0.5, other)
                let fc = f(other)
                if fc < vals[n] {
                    copy(other, to: worst)
                    vals[n] = fc
                } else {
                    let best = corner(0)
                    var k = 1
                    while k <= n {
                        let p = corner(k)
                        var j = 0
                        while j < n {
                            p[j] = best[j] + 0.5 * (p[j] - best[j])
                            j += 1
                        }
                        vals[k] = f(p)
                        k += 1
                    }
                }
            }
        }
        var i = 0
        k = 1
        while k <= n {
            if vals[k] < vals[i] { i = k }
            k += 1
        }
        return (Array(UnsafeBufferPointer(start: corner(i), count: n)), vals[i])
    }

    /// The fit of a sheet's points, by Nelder–Mead on the squared density error from nine starts (the shoulder none,
    /// some or much, near the end of the data or past it): the web's `Fit::of`, step for step, so a curve fits here
    /// as it does there.
    public static func of(_ points: [SIMD2<Double>]) -> StockFit {
        let count = points.count
        let es = UnsafeMutablePointer<Double>.allocate(capacity: count)
        let ds = UnsafeMutablePointer<Double>.allocate(capacity: count)
        defer {
            es.deallocate()
            ds.deallocate()
        }
        for (i, q) in points.enumerated() { (es[i], ds[i]) = (q.x, q.y) }
        func error(_ p: UnsafePointer<Double>) -> Double {
            let (fog, g, e0, w, e1, v, c) = (p[0], p[1], p[2], p[3], p[4], p[5], p[6])
            if w < 0.05 || v < 0.05 || !(c >= 0 && c <= 1) || g <= 0 { return 1e9 }
            var sum = 0.0
            var i = 0
            while i < count {
                let d = fog + g * (w * softplus((es[i] - e0) / w) - c * v * softplus((es[i] - e1) / v)) - ds[i]
                sum += d * d
                i += 1
            }
            return sum
        }
        let (first, last) = (points[0].x, points[count - 1].x)
        let low = points.reduce(Double.infinity) { min($0, $1.y) }
        var best: ([Double], Double)?
        for c0 in [0.0, 0.3, 0.6] {
            for e1 in [last - 0.8, last - 0.3, last + 0.3] {
                let x0 = [low, 0.6, first + 0.3 * (last - first), 0.25, e1, 0.3, c0]
                let found = nelderMead(error, x0, [0.02, 0.1, 0.2, 0.1, 0.3, 0.1, 0.2], iterations: 6000)
                if best == nil || found.1 < best!.1 { best = found }
            }
        }
        let p = best!.0
        return StockFit(fog: p[0], gradient: p[1], e0: p[2], w: p[3], e1: p[4], v: p[5], c: p[6])
    }

    /// The worst miss over `points`, in density, and where.
    public func worst(_ points: [SIMD2<Double>]) -> (miss: Double, at: Double) {
        var out = (miss: 0.0, at: 0.0)
        for q in points {
            let miss = abs(density(q.x) - q.y)
            if miss > out.miss { out = (miss, q.x) }
        }
        return out
    }

    public func rms(_ points: [SIMD2<Double>]) -> Double {
        var sum = 0.0
        for q in points {
            let d = density(q.x) - q.y
            sum += d * d
        }
        return (sum / Double(points.count)).squareRoot()
    }

    /// The log exposure where density is fog + 0.1.
    public func speedPoint() -> Double {
        var (lo, hi) = (e0 - 5, e1 + 5)
        for _ in 0..<100 {
            let mid = (lo + hi) / 2
            if density(mid) < fog + 0.1 { lo = mid } else { hi = mid }
        }
        return lo
    }

    /// Middle grey's log exposure.
    public func grey() -> Double { speedPoint() + StockFile.greyAboveSpeedPoint }

    public func curve() -> StockCurve {
        let grey = grey()
        return StockCurve(
            toeAt: (e0 - grey) / stop, toeWidth: w / stop, shoulderAt: (e1 - grey) / stop, shoulderWidth: v / stop,
            shoulder: c)
    }
}

/// A stock's curve in stops from middle grey: its toe, and its shoulder taking `shoulder` of the gradient away. In
/// JSON as the web's `Curve`.
public struct StockCurve: Codable, Sendable, Hashable {
    public var toeAt: Double
    public var toeWidth: Double
    public var shoulderAt: Double
    public var shoulderWidth: Double
    public var shoulder: Double

    public init(toeAt: Double, toeWidth: Double, shoulderAt: Double, shoulderWidth: Double, shoulder: Double) {
        (self.toeAt, self.toeWidth, self.shoulderAt, self.shoulderWidth, self.shoulder) =
            (toeAt, toeWidth, shoulderAt, shoulderWidth, shoulder)
    }

    /// The curve's shape in stops: the toe's softplus less the shoulder's.
    func shape(_ x: Double) -> Double {
        toeWidth * softplus((x - toeAt) / toeWidth) - shoulder * shoulderWidth * softplus((x - shoulderAt) / shoulderWidth)
    }

    func slope(_ x: Double) -> Double {
        sigmoid((x - toeAt) / toeWidth) - shoulder * sigmoid((x - shoulderAt) / shoulderWidth)
    }

    /// The stops from middle grey a print gives exposure `x` (stops from grey): through grey with slope 1, bent into
    /// fog below the toe and over above the shoulder.
    public func printStops(_ x: Double) -> Double { (shape(x) - shape(0)) / slope(0) }

    /// Where the deepest shadows end up, in stops from grey: the fog they flatten into.
    public var floor: Double { -shape(0) / slope(0) }

    /// The curve on the film's exposure `e` (linear, grey at 0.18), after grain, before the tone map: the web's
    /// `stock_print` (shaders/develop/stock.wgsl), and `stockPrint` in Develop.metal.
    public func print(_ e: Double) -> Double {
        0.18 * exp2(printStops(log2(max(e, 1e-10) / 0.18)))
    }
}

/// What the renderer takes from a black-and-white stock: derived from its file, never stored in it. In JSON as the
/// web's `StockModel` (what its `GET /api/stocks/{id}` gives as `model`).
public struct StockModel: Codable, Sendable, Hashable {
    public var id: String
    public var name: String
    /// The spectral sensitivity's shape, largest 1, at `Spectral.samples` wavelengths from 380 nm.
    public var sensitivity: [Double]
    public var curve: StockCurve

    public init(id: String, name: String, sensitivity: [Double], curve: StockCurve) {
        (self.id, self.name, self.sensitivity, self.curve) = (id, name, sensitivity, curve)
    }
}

/// What the list shows of a stock: the web's `StockInfo`.
public struct StockInfo: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var name: String
    public var maker: String
    /// `black-and-white` or `colour`.
    public var kind: String
    public var sheet: StockFile.Sheet

    public init(id: String, name: String, maker: String, kind: String, sheet: StockFile.Sheet) {
        (self.id, self.name, self.maker, self.kind, self.sheet) = (id, name, maker, kind, sheet)
    }
}

// MARK: Checking

extension StockFile {
    /// A colour layer's curve as the slide model reads it: Status A density over log H in lux·s, falling with
    /// exposure (reversal), and flat at both ends — the sheet showing its D-max and its D-min — since the model holds
    /// the curve past them.
    static func checkColourCurve(_ quantity: String, _ c: CharacteristicCurve) throws {
        func refuse(_ problem: String) -> StockRefusal { StockRefusal(quantity: quantity, problem: problem) }
        let p = c.points
        if p.count < 8 { throw refuse("\(p.count) points; at least 8 are needed") }
        if p.contains(where: { !$0.x.isFinite || !$0.y.isFinite }) { throw refuse("a point is not a number") }
        if zip(p, p.dropFirst()).contains(where: { $1.x <= $0.x }) {
            throw refuse("log exposure must increase from point to point")
        }
        if c.exposure != .luxSeconds {
            throw refuse("its exposure is relative; a colour stock's layers are placed by their curves' lux·seconds")
        }
        let (first, last) = (p[0], p[p.count - 1])
        if first.y <= last.y {
            throw refuse("density rises with exposure: a colour negative, and Tonalité renders reversal stocks only")
        }
        if let w = zip(p, p.dropFirst()).first(where: { $1.y > $0.y + traceNoise }) {
            throw refuse("density rises again at log H \(shown(w.1.x)): not a reversal curve")
        }
        let ends = [
            (first, "D-max", Array(p.prefix { $0.x <= first.x + flatEnd })),
            (last, "D-min", Array(p.drop { $0.x < last.x - flatEnd })),
        ]
        for (end, name, flat) in ends where flat.count < 2 || flat.contains(where: { abs($0.y - end.y) > traceNoise }) {
            throw refuse(
                "the curve is not flat over its last \(shown(flatEnd)) log H at log H \(shown(end.x)): the sheet does not "
                    + "show its \(name), and the model needs it to")
        }
    }

    /// A characteristic curve's points, checked and fitted, with what the model needs of their range.
    static func checkCurve(_ quantity: String, _ c: CharacteristicCurve) throws -> StockFit {
        func refuse(_ problem: String) -> StockRefusal { StockRefusal(quantity: quantity, problem: problem) }
        let p = c.points
        if p.count < 8 {
            throw refuse("\(p.count) points; at least 8 are needed to fit a toe, a straight line and a shoulder")
        }
        if p.contains(where: { !$0.x.isFinite || !$0.y.isFinite }) { throw refuse("a point is not a number") }
        if let w = zip(p, p.dropFirst()).first(where: { $1.x <= $0.x }) {
            throw refuse("log exposure must increase: \(shown(w.1.x)) comes after \(shown(w.0.x))")
        }
        if let q = p.first(where: { $0.y < 0 }) { throw refuse("a negative density at log E \(shown(q.x))") }
        let fit = StockFit.of(p)
        let (worst, at) = fit.worst(p)
        if worst > fitTolerance {
            throw refuse(
                "the points are not a toe, a straight line and a shoulder: the fit misses log E \(fixed(at, 2)) by "
                    + "\(fixed(worst, 3)) density (at most \(shown(fitTolerance)))")
        }
        let (first, last) = (p[0].x, p[p.count - 1].x)
        let speed = fit.speedPoint()
        // The toe down to fog: where the speed point (and so grey) is read.
        if first > speed - 0.1 {
            throw refuse(
                "it starts at log E \(fixed(first, 2)), but its speed point (fog + 0.1) is at \(fixed(speed, 2)): the "
                    + "sheet must show the toe down to fog, from at least \(fixed(speed - 0.1, 2))")
        }
        // Up to the print's white at the default tone: past it the fit would be the only thing the render stood on.
        let white = fit.grey() + defaultWhiteEV * stop
        if last < white {
            throw refuse(
                "it ends at log E \(fixed(last, 2)); the model needs it to \(fixed(white, 2)), white at "
                    + "\(shown(defaultWhiteEV)) stops over middle grey")
        }
        return fit
    }

    /// Everything the model needs is there and covers what it must. Returns a black-and-white stock's fit.
    @discardableResult
    func checked() throws -> StockFit? {
        func refuse(_ quantity: String, _ problem: String) -> StockRefusal {
            StockRefusal(quantity: quantity, problem: problem)
        }
        func blank(_ s: String) -> Bool { s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        if !Self.validID(id) {
            throw refuse("id", "lowercase letters, digits and dashes, at most 48, not starting with a dash")
        }
        if blank(name) { throw refuse("name", "empty") }
        if blank(maker) { throw refuse("maker", "empty") }
        if blank(sheet.title) || blank(sheet.date) {
            throw refuse("sheet", "a title and a date are needed: every number is read from a sheet")
        }
        switch (blackAndWhite, colour) {
        case (nil, nil):
            throw refuse("", "neither blackAndWhite nor colour data")
        case (.some, .some):
            throw refuse("", "both blackAndWhite and colour data: one stock is one or the other")
        case (let bw?, nil):
            try bw.sensitivity.check("spectral sensitivity")
            let fit = try Self.checkCurve("characteristic curve", bw.curve)
            if let iso = bw.iso, !(iso.isFinite && iso > 0) { throw refuse("iso", "must be a positive number") }
            return fit
        case (nil, let c?):
            for (name, l) in [("red", c.red), ("green", c.green), ("blue", c.blue)] {
                try l.sensitivity.check("\(name) layer's spectral sensitivity")
                try Self.checkColourCurve("\(name) layer's characteristic curve", l.curve)
            }
            for (name, d) in [("cyan", c.cyan), ("magenta", c.magenta), ("yellow", c.yellow)] {
                try d.check("\(name) dye's spectral density")
            }
            if !(c.iso.isFinite && c.iso > 0) { throw refuse("iso", "must be a positive number") }
            return nil
        }
    }

    /// Everything the model needs is there and covers what it must (docs/STOCKS.md, "What is refused"); throws the
    /// `StockRefusal` otherwise.
    public func check() throws { try checked() }

    /// The fit of a black-and-white stock's curve; nil for a colour stock.
    public func fit() -> StockFit? { blackAndWhite.map { StockFit.of($0.curve.points) } }

    /// What the renderer takes from a black-and-white stock; nil for a colour stock. Fits the curve: a few tenths
    /// of a second, so away from the main thread.
    public func model() -> StockModel? { fit().flatMap(model(fit:)) }

    func model(fit: StockFit) -> StockModel? {
        blackAndWhite.map {
            StockModel(id: id, name: name, sensitivity: $0.sensitivity.normalised(), curve: fit.curve())
        }
    }
}

// MARK: Reading

/// JSON as it is read, before a stock file is made of it.
private indirect enum StockJSON: Decodable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([StockJSON])
    case object([String: StockJSON])

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() {
            self = .null
        } else if let v = try? c.decode(Bool.self) {
            self = .bool(v)
        } else if let v = try? c.decode(Double.self) {
            self = .number(v)
        } else if let v = try? c.decode(String.self) {
            self = .string(v)
        } else if let v = try? c.decode([StockJSON].self) {
            self = .array(v)
        } else {
            self = .object(try c.decode([String: StockJSON].self))
        }
    }

    subscript(key: String) -> StockJSON? {
        if case .object(let o) = self { return o[key] }
        return nil
    }

    /// What it is, as the web's refusals say it (serde's words).
    var said: String {
        switch self {
        case .null: "null"
        case .bool(let b): "boolean `\(b)`"
        case .number(let n): n == n.rounded() && abs(n) < 1e15 ? "integer `\(Int64(n))`" : "floating point `\(n)`"
        case .string(let s): "string \"\(s)\""
        case .array: "sequence"
        case .object: "map"
        }
    }
}

/// Reads a stock file's JSON into its structures, refusing what the web's reader refuses (unknown fields, missing
/// ones, a value of the wrong kind), in its words (serde's).
private enum StockReader {
    static func refuse(_ problem: String) -> StockRefusal { StockRefusal(quantity: "", problem: problem) }
    static func wrong(_ v: StockJSON, _ expected: String) -> StockRefusal {
        refuse("invalid type: \(v.said), expected \(expected)")
    }

    static func oneOf(_ names: [String]) -> String {
        let quoted = names.map { "`\($0)`" }
        switch quoted.count {
        case 1: return quoted[0]
        case 2: return "\(quoted[0]) or \(quoted[1])"
        default: return "one of " + quoted.joined(separator: ", ")
        }
    }

    /// A structure's fields, in the order the web's reader meets them (by name), each handed to `each`; a field the
    /// structure doesn't have is refused.
    static func fields(
        _ v: StockJSON, _ name: String, _ known: [String], _ each: (String, StockJSON) throws -> Void
    ) throws {
        guard case .object(let o) = v else { throw wrong(v, "struct \(name)") }
        for key in o.keys.sorted() {
            guard known.contains(key) else { throw refuse("unknown field `\(key)`, expected \(oneOf(known))") }
            try each(key, o[key]!)
        }
    }

    static func need<T>(_ v: T?, _ field: String) throws -> T {
        guard let v else { throw refuse("missing field `\(field)`") }
        return v
    }

    static func number(_ v: StockJSON) throws -> Double {
        guard case .number(let n) = v else { throw wrong(v, "f64") }
        return n
    }

    static func string(_ v: StockJSON) throws -> String {
        guard case .string(let s) = v else { throw wrong(v, "a string") }
        return s
    }

    static func optional<T>(_ v: StockJSON, _ read: (StockJSON) throws -> T) throws -> T? {
        if case .null = v { return nil }
        return try read(v)
    }

    static func pair(_ v: StockJSON) throws -> SIMD2<Double> {
        guard case .array(let a) = v else { throw wrong(v, "an array of length 2") }
        guard a.count == 2 else { throw refuse("invalid length \(a.count), expected an array of length 2") }
        return SIMD2(try number(a[0]), try number(a[1]))
    }

    static func list<T>(_ v: StockJSON, _ read: (StockJSON) throws -> T) throws -> [T] {
        guard case .array(let a) = v else { throw wrong(v, "a sequence") }
        return try a.map(read)
    }

    static func variant<E: RawRepresentable & CaseIterable>(_ v: StockJSON, _: E.Type) throws -> E
    where E.RawValue == String {
        guard case .string(let s) = v else { throw wrong(v, "string or map") }
        guard let e = E(rawValue: s) else {
            throw refuse("unknown variant `\(s)`, expected \(oneOf(E.allCases.map(\.rawValue)))")
        }
        return e
    }

    static func sheet(_ v: StockJSON) throws -> StockFile.Sheet {
        var title: String?, publication: String?, date: String?, url: String?
        try fields(v, "Sheet", ["title", "publication", "date", "url"]) { key, value in
            switch key {
            case "title": title = try string(value)
            case "publication": publication = try optional(value, string)
            case "date": date = try string(value)
            default: url = try optional(value, string)
            }
        }
        return StockFile.Sheet(
            title: try need(title, "title"), publication: publication, date: try need(date, "date"), url: url)
    }

    static func spectrum(_ v: StockJSON) throws -> StockFile.Spectrum {
        var graph: String?, unit: StockFile.SpectrumUnit?, covers: SIMD2<Double>?, floor: Double?, values: [Double?]?
        try fields(v, "Spectrum", ["graph", "unit", "covers", "floor", "values"]) { key, value in
            switch key {
            case "graph": graph = try optional(value, string)
            case "unit": unit = try variant(value, StockFile.SpectrumUnit.self)
            case "covers": covers = try pair(value)
            case "floor": floor = try optional(value, number)
            default: values = try list(value) { try optional($0, number) }
            }
        }
        return StockFile.Spectrum(
            graph: graph, unit: try need(unit, "unit"), covers: try need(covers, "covers"), floor: floor,
            values: try need(values, "values"))
    }

    static func curve(_ v: StockJSON) throws -> StockFile.CharacteristicCurve {
        var graph: String?, developer: String?, development: String?, exposure: StockFile.ExposureUnit?
        var points: [SIMD2<Double>]?
        let known = ["graph", "developer", "development", "exposure", "points"]
        try fields(v, "CharacteristicCurve", known) { key, value in
            switch key {
            case "graph": graph = try optional(value, string)
            case "developer": developer = try string(value)
            case "development": development = try string(value)
            case "exposure": exposure = try variant(value, StockFile.ExposureUnit.self)
            default: points = try list(value, pair)
            }
        }
        return StockFile.CharacteristicCurve(
            graph: graph, developer: try need(developer, "developer"),
            development: try need(development, "development"), exposure: try need(exposure, "exposure"),
            points: try need(points, "points"))
    }

    static func blackAndWhite(_ v: StockJSON) throws -> StockFile.BlackAndWhite {
        var sensitivity: StockFile.Spectrum?, c: StockFile.CharacteristicCurve?, iso: Double?
        try fields(v, "BlackAndWhite", ["sensitivity", "curve", "iso"]) { key, value in
            switch key {
            case "sensitivity": sensitivity = try spectrum(value)
            case "curve": c = try curve(value)
            default: iso = try optional(value, number)
            }
        }
        return StockFile.BlackAndWhite(
            sensitivity: try need(sensitivity, "sensitivity"), curve: try need(c, "curve"), iso: iso)
    }

    static func layer(_ v: StockJSON) throws -> StockFile.Layer {
        var sensitivity: StockFile.Spectrum?, c: StockFile.CharacteristicCurve?
        try fields(v, "Layer", ["sensitivity", "curve"]) { key, value in
            if key == "sensitivity" { sensitivity = try spectrum(value) } else { c = try curve(value) }
        }
        return StockFile.Layer(sensitivity: try need(sensitivity, "sensitivity"), curve: try need(c, "curve"))
    }

    static func colour(_ v: StockJSON) throws -> StockFile.Colour {
        var layers: [String: StockFile.Layer] = [:], dyes: [String: StockFile.Spectrum] = [:], iso: Double?
        let known = ["red", "green", "blue", "cyan", "magenta", "yellow", "iso"]
        try fields(v, "Colour", known) { key, value in
            switch key {
            case "red", "green", "blue": layers[key] = try layer(value)
            case "iso": iso = try number(value)
            default: dyes[key] = try spectrum(value)
            }
        }
        return StockFile.Colour(
            red: try need(layers["red"], "red"), green: try need(layers["green"], "green"),
            blue: try need(layers["blue"], "blue"), cyan: try need(dyes["cyan"], "cyan"),
            magenta: try need(dyes["magenta"], "magenta"), yellow: try need(dyes["yellow"], "yellow"),
            iso: try need(iso, "iso"))
    }

    static func file(_ v: StockJSON) throws -> StockFile {
        var format: String?, version: Int?, id: String?, name: String?, maker: String?, sheet: StockFile.Sheet?
        var bw: StockFile.BlackAndWhite?, c: StockFile.Colour?, notes: String?
        let known = ["format", "version", "id", "name", "maker", "sheet", "blackAndWhite", "colour", "notes"]
        try fields(v, "StockFile", known) { key, value in
            switch key {
            case "format": format = try string(value)
            case "version":
                guard case .number(let n) = value, n >= 0, n == n.rounded(), n <= Double(UInt32.max) else {
                    throw wrong(value, "u32")
                }
                version = Int(n)
            case "id": id = try string(value)
            case "name": name = try string(value)
            case "maker": maker = try string(value)
            case "sheet": sheet = try Self.sheet(value)
            case "blackAndWhite": bw = try optional(value, blackAndWhite)
            case "colour": c = try optional(value, colour)
            default: notes = try optional(value, string)
            }
        }
        return StockFile(
            format: try need(format, "format"), version: try need(version, "version"), id: try need(id, "id"),
            name: try need(name, "name"), maker: try need(maker, "maker"), sheet: try need(sheet, "sheet"),
            blackAndWhite: bw, colour: c, notes: notes)
    }
}

extension StockFile {
    /// Reads a file's JSON without checking what it holds, as a file checked when it was imported is read again:
    /// the format and version first, so a file from a later Tonalité says so rather than failing on a field.
    static func read(_ bytes: Data) throws -> StockFile {
        func refuse(_ quantity: String, _ problem: String) -> StockRefusal {
            StockRefusal(quantity: quantity, problem: problem)
        }
        if bytes.count > fileLimit { throw refuse("", "larger than \(fileLimit / 1024) KB: not a stock file") }
        let head: StockJSON
        do {
            head = try JSONDecoder().decode(StockJSON.self, from: bytes)
        } catch let DecodingError.dataCorrupted(context) {
            throw refuse("", "not JSON: \(context.underlyingError.map { "\($0)" } ?? context.debugDescription)")
        } catch {
            throw refuse("", "not JSON: \(error)")
        }
        guard case .string(let f)? = head["format"], f == format || f == formatBefore else {
            throw refuse("format", "not a stock file (format must be \"\(format)\")")
        }
        guard case .number(let v)? = head["version"], v >= 0, v == v.rounded(), v < 1.8e19 else {
            throw refuse("version", "missing")
        }
        if v != Double(formatVersion) {
            throw refuse("version", "format version \(shown(v)); this Tonalité reads version \(formatVersion)")
        }
        return try StockReader.file(head)
    }

    /// Reads a file: JSON, then `check`. Throws the `StockRefusal`: the quantity, and what about it.
    public static func parse(_ bytes: Data) throws -> StockFile { try parsed(bytes).file }

    /// `parse`, with a black-and-white stock's model from the fit the check made (the fit is the slow part).
    public static func parsed(_ bytes: Data) throws -> (file: StockFile, model: StockModel?) {
        let file = try read(bytes)
        let fit = try file.checked()
        return (file, fit.flatMap(file.model(fit:)))
    }
}

// MARK: The stocks kept

/// The stock files brought in (tonality-editor, crates/api/src/stocks.rs and web/src/lib/modules/film/stocks.ts): each
/// kept in a folder as `<id>.json`, exactly as it came, so it can be handed back as it was; what the renderer needs
/// is derived from it. A file with the id of one already there replaces it: a corrected reading of the same sheet.
public final class StockLibrary: @unchecked Sendable {
    /// Why a stock file was not stored, as the web answers it: "Not a usable stock file." and the refusal, or what
    /// went wrong writing it.
    public struct NotStored: Error, Equatable, CustomStringConvertible, LocalizedError {
        public var description: String
        public var errorDescription: String? { description }
    }

    public let directory: URL
    private let lock = NSLock()
    private var models: [String: StockModel] = [:]

    public init(directory: URL) { self.directory = directory }

    private func url(_ id: String) -> URL { directory.appendingPathComponent("\(id).json") }

    /// Checks a stock file and keeps it; its info, as the list shows it. Throws `NotStored` with the refusal's words.
    /// The check fits the curve: a few tenths of a second, so away from the main thread.
    @discardableResult
    public func store(_ bytes: Data) throws -> StockInfo {
        let read: (file: StockFile, model: StockModel?)
        do {
            read = try StockFile.parsed(bytes)
        } catch {
            throw NotStored(description: "Not a usable stock file. \(error)")
        }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try bytes.write(to: url(read.file.id), options: .atomic)
        } catch {
            throw NotStored(description: error.localizedDescription)
        }
        lock.withLock { models[read.file.id] = read.model }
        return read.file.info
    }

    /// Every stock kept, by maker then name. The files were checked when they were imported: they are only read
    /// here.
    public func list() -> [StockInfo] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }
            .compactMap { try? StockFile.read(Data(contentsOf: $0)).info }
            .sorted { ($0.maker.lowercased(), $0.name.lowercased()) < ($1.maker.lowercased(), $1.name.lowercased()) }
    }

    /// The file exactly as it was imported; nil when it isn't here.
    public func file(_ id: String) -> Data? {
        StockFile.validID(id) ? try? Data(contentsOf: url(id)) : nil
    }

    /// What the list shows of stock `id`; nil when it isn't here.
    public func info(_ id: String) -> StockInfo? {
        file(id).flatMap { try? StockFile.read($0).info }
    }

    /// Whether there is no such stock here: an edit made where it was, opened where it isn't.
    public func isMissing(_ id: String) -> Bool { file(id) == nil }

    /// What the renderer takes from black-and-white stock `id` (`PhotoRenderer.setStock`, `Exporter`'s `stock:`),
    /// derived once and kept; nil for a stock that isn't here, and for a colour stock. The first call for a stock
    /// fits its curve: a few tenths of a second, so away from the main thread.
    public func model(_ id: String) -> StockModel? {
        if let m = lock.withLock({ models[id] }) { return m }
        guard let bytes = file(id), let model = try? StockFile.read(bytes).model() else { return nil }
        lock.withLock { models[id] = model }
        return model
    }

    /// Forgets stock `id` and its file.
    public func remove(_ id: String) {
        guard StockFile.validID(id) else { return }
        lock.withLock { models[id] = nil }
        try? FileManager.default.removeItem(at: url(id))
    }
}
