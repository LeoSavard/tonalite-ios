// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Focus peaking's measure, translated from Tonalité's (tonality-editor, crates/engine/src/focus.rs `focus_energy`,
// crates/engine/src/lib.rs `Mono::max_pooled` and `area_weights`; web/src/lib/modules/masks/peaking.ts `IN_FOCUS` and
// `weighByMask`; shaders/client/view.wgsl `PEAK_COLOUR`): how sharp the photo is at each pixel of the file at full
// resolution, high-frequency energy over local contrast, so a crisp edge outscores a blurred one of the same
// amplitude. Measured on the luminance as decoded, before any develop setting, so it never changes when a slider
// moves; then max-pooled to the size of the screen's picture, so one sharp pixel survives where an average would lose
// it. A mask value at or above `inFocus` is drawn in `colour`.
//
// The plain-Swift reference: Focus.metal's `focus_energy` and `focus_pool` are the same arithmetic (Evidence
// "focus.*"); keep the two identical.

/// The focus measure and its mask.
public enum FocusMeasure {
    /// The luminance's weights, on the linear picture as decoded (the web's `LUMA`).
    public static let luma = SIMD3<Double>(0.2126, 0.7152, 0.0722)
    /// The local-contrast window, one edge: `window` × `window` samples.
    public static let window = 4
    /// The box blur's radius before the Laplacian. A bare adjacent-pixel Laplacian responds fully to single-pixel
    /// sensor noise, whose Laplacian and local deviation both scale with its own amplitude: their ratio would sit near
    /// a real edge's at any exposure. The blur averages noise that doesn't hold from pixel to pixel and barely touches
    /// real edges and texture, which occupy more than one pixel after the optics and the demosaic.
    public static let blurRadius = 2
    /// How far around a pixel the measure reads: what a tile of a larger picture needs decoded around it.
    public static let reach = blurRadius + 1
    /// A mask value at or above this is in focus (the web's `IN_FOCUS`, view.wgsl's `peak_t`).
    public static let inFocus = 0.5
    /// What is in focus is drawn in this colour, as encoded for the display (view.wgsl's `PEAK_COLOUR`).
    public static let colour = SIMD3<Double>(0.98, 0.86, 0.15)

    /// The measure at each pixel of a picture (`rgb`: linear RGB triples, row by row), 0…1: the Laplacian of the
    /// lightly blurred luminance over the standard deviation of the unblurred luminance in a small window, then
    /// raw / (raw + 1). A soft high-contrast edge has a large gradient but a large deviation too, and scores low;
    /// crisp fine texture has its gradient against a locally flat surround, and scores high. Windows are cut at the
    /// picture's edges.
    public static func energy(rgb: [Float], width w: Int, height h: Int) -> [Float] {
        precondition(rgb.count == w * h * 3, "a triple a pixel")
        var lum = [Double](repeating: 0, count: w * h)
        for i in 0..<(w * h) {
            lum[i] = luma.x * Double(rgb[3 * i]) + luma.y * Double(rgb[3 * i + 1]) + luma.z * Double(rgb[3 * i + 2])
        }
        // Padded (w + 1) × (h + 1) sums of the values and their squares from the first pixel, for a window's mean and
        // variance in four reads.
        let stride = w + 1
        var sum = [Double](repeating: 0, count: stride * (h + 1))
        var sumSq = [Double](repeating: 0, count: stride * (h + 1))
        for y in 0..<h {
            for x in 0..<w {
                let v = lum[y * w + x]
                sum[(y + 1) * stride + x + 1] = v + sum[y * stride + x + 1] + sum[(y + 1) * stride + x] - sum[y * stride + x]
                sumSq[(y + 1) * stride + x + 1] =
                    v * v + sumSq[y * stride + x + 1] + sumSq[(y + 1) * stride + x] - sumSq[y * stride + x]
            }
        }
        func rect(_ table: [Double], _ x0: Int, _ y0: Int, _ x1: Int, _ y1: Int) -> Double {
            table[y1 * stride + x1] - table[y0 * stride + x1] - table[y1 * stride + x0] + table[y0 * stride + x0]
        }
        func blurred(_ x: Int, _ y: Int) -> Double {
            let x0 = min(max(x - blurRadius, 0), w), y0 = min(max(y - blurRadius, 0), h)
            let x1 = min(max(x + blurRadius + 1, 0), w), y1 = min(max(y + blurRadius + 1, 0), h)
            return rect(sum, x0, y0, x1, y1) / Double(max((x1 - x0) * (y1 - y0), 1))
        }
        func variance(_ x: Int, _ y: Int) -> Double {
            let half = window / 2
            let x0 = min(max(x - half, 0), w), y0 = min(max(y - half, 0), h)
            let x1 = min(max(x - half + window, 0), w), y1 = min(max(y - half + window, 0), h)
            let n = Double(max((x1 - x0) * (y1 - y0), 1))
            let mean = rect(sum, x0, y0, x1, y1) / n
            return rect(sumSq, x0, y0, x1, y1) / n - mean * mean
        }
        var out = [Float](repeating: 0, count: w * h)
        for y in 0..<h {
            for x in 0..<w {
                let laplacian = abs(4 * blurred(x, y) - blurred(x - 1, y) - blurred(x + 1, y) - blurred(x, y - 1) - blurred(x, y + 1))
                let raw = laplacian / (max(variance(x, y), 0).squareRoot() + 1e-3)
                out[y * w + x] = Float(raw / (raw + 1))  // (0, ∞) to (0, 1)
            }
        }
        return out
    }

    /// The size a `width` × `height` measure is pooled to for a picture `longEdge` on its long side (never larger
    /// than the measure).
    public static func pooledSize(width: Int, height: Int, longEdge: Int) -> (width: Int, height: Int) {
        let scale = min(Double(longEdge) / Double(max(width, height)), 1)
        guard scale < 1 else { return (width, height) }
        return (max(Int((Double(width) * scale).rounded()), 1), max(Int((Double(height) * scale).rounded()), 1))
    }

    /// The source pixels each pooled pixel covers along one edge (the web's `area_weights`, the indices alone): every
    /// source pixel that overlaps the pooled pixel's share of the edge.
    public static func spans(source: Int, pooled: Int) -> [Range<Int>] {
        let scale = Double(source) / Double(pooled)
        return (0..<pooled).map { d in
            let a = Double(d) * scale, b = (Double(d) + 1) * scale
            let first = min(Int(a.rounded(.down)), source)
            var s = first, end = first
            while Double(s) < b, s < source {
                if min(b, Double(s) + 1) - max(a, Double(s)) > 0 { end = s + 1 }
                s += 1
            }
            return first..<end
        }
    }

    /// `values` (`width` × `height`) pooled to `toWidth` × `toHeight` (neither larger than the source's): each pooled
    /// pixel the largest value among the source pixels it covers.
    public static func maxPooled(_ values: [Float], width: Int, height: Int, toWidth: Int, toHeight: Int) -> [Float] {
        precondition(values.count == width * height && toWidth <= width && toHeight <= height, "pooling never enlarges")
        let xs = spans(source: width, pooled: toWidth), ys = spans(source: height, pooled: toHeight)
        var out = [Float](repeating: -.infinity, count: toWidth * toHeight)
        for (y, rows) in ys.enumerated() {
            for (x, columns) in xs.enumerated() {
                var m = -Float.infinity
                for sy in rows {
                    for sx in columns { m = max(m, values[sy * width + sx]) }
                }
                out[y * toWidth + x] = m
            }
        }
        return out
    }

    /// `values` pooled so that the long edge is at most `longEdge` (the web's `max_pooled`): never enlarged.
    public static func maxPooled(_ values: [Float], width: Int, height: Int, longEdge: Int) -> (values: [Float], width: Int, height: Int) {
        let size = pooledSize(width: width, height: height, longEdge: longEdge)
        if size == (width, height) { return (values, width, height) }
        return (maxPooled(values, width: width, height: height, toWidth: size.width, toHeight: size.height), size.width, size.height)
    }

    /// The pooled measure as the mask the view reads, a byte a pixel (the web's focus PNG).
    public static func mask(_ values: [Float], width: Int, height: Int) -> ModelMask {
        ModelMask(width: width, height: height, values: values.map { UInt8((min(max(Double($0), 0), 1) * 255).rounded()) })
    }

    /// `focus` × `subject`, at the focus mask's size, the subject's mask read at its nearest pixel (the web's
    /// `weighByMask`): peaking that answers "is the subject sharp?" rather than "where is anything sharp?".
    public static func weighByMask(_ focus: ModelMask, subject: ModelMask) -> ModelMask {
        var out = [UInt8](repeating: 0, count: focus.values.count)
        for y in 0..<focus.height {
            let sy = min(subject.height - 1, Int((Double(y) + 0.5) * Double(subject.height) / Double(focus.height)))
            for x in 0..<focus.width {
                let sx = min(subject.width - 1, Int((Double(x) + 0.5) * Double(subject.width) / Double(focus.width)))
                let i = y * focus.width + x
                out[i] = UInt8((Double(focus.values[i]) * Double(subject.values[sy * subject.width + sx]) / 255).rounded())
            }
        }
        return ModelMask(width: focus.width, height: focus.height, values: out)
    }
}
