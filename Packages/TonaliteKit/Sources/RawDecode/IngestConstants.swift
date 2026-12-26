// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The constants of the ingest's passes (IngestPasses.swift), named in one place: the twins of the server's
// `tonality_color::ingest` (tonality-editor, crates/color/src/ingest.rs), which names each shader's literal so the
// contract (`contract/server/pipeline.json`, `ingest`) reads them from the code. PipelineContractTests holds these to
// that file; the passes read them from here and nowhere else. Single precision, as the shaders hold them.

public enum IngestConstants {
    /// Highlight reconstruction never draws a value more than this many times the clip level (`common.wgsl`).
    public static let hiliteHeadroom: Float = 16
    /// The binomial kernel the highlight pyramid reduces and assembles with (`hilite_reduce.wgsl`,
    /// `hilite_assemble.wgsl`), summing to 1.
    public static let hilitePyramidWeights: [Float] = [1.0 / 16.0, 4.0 / 16.0, 6.0 / 16.0, 4.0 / 16.0, 1.0 / 16.0]
    /// How far the estimate of what clipped is drawn toward neutral (`IngestParams::desat`, read by
    /// `hilite_reduce.wgsl` as `P.desat`).
    public static let desaturation: Float = 0.3
    /// Below this share of the clip level a sample is measured, not clipped, when the pyramid is doubled back
    /// (`hilite_doub.wgsl`).
    public static let softWhite: Float = 0.97
    /// The reduce's desaturation rises with a tap's brightness over the clip level, between these shares of it, and
    /// with its saturation, between these; its strength is `reduceGain × desat⁴` (`hilite_reduce.wgsl`).
    public static let reduceLumaEdges: (Float, Float) = (0.2, 1.0)
    public static let reduceSaturationEdges: (Float, Float) = (0.15, 0.9)
    public static let reduceGain: Float = 5.0
    /// How fast the fine level takes over from the upsampled coarse one as its alpha rises (`hilite_assemble.wgsl`).
    public static let assembleAlphaGain: Float = 4.0
    /// RCD's guard against a zero gradient or variance (`rcd_green.wgsl`, `rcd_rb_green.wgsl`, `rcd_rb_diag.wgsl`,
    /// `rcd_conv.wgsl`), and the low-pass's floor (`rcd_conv.wgsl`).
    public static let rcdEpsilon: Float = 1e-5
    public static let rcdLowPassEpsilon: Float = 1e-6
    /// The ceilings RCD's green estimate and its red and blue are held under, in the sensor's 16-bit units.
    public static let rcdClamp: (green: Float, redBlue: Float) = (65534.0, 65535.0)
    /// A Bayer sample more than this many times its four same-colour neighbours' largest, above this level and under
    /// the clip, is a hot pixel and takes their mean (`normalize.wgsl`).
    public static let hotPixelRatio: Float = 4.0
    public static let hotPixelFloor: Float = 0.05
}
