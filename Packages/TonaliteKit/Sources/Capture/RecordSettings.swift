// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios (from Tonalité NLE's NLEKit)
//
// The recorder's settings: what is recorded and how it is encoded, how the frames are developed, and what is logged.
// They are kept between launches (`SettingsStore`), written into each run's folder (`settings.json`), and varied one at
// a time by the lab's sweeps. The screens that set them are the app's.
//
// Two ways of working are tested with them (docs/research/OPEN-GATE.md, "Two tracks"). For a workstation to develop:
// the mosaic at a low frame rate and a low rate, with the LiDAR's depth beside it if the phone allows. For the phone
// alone: 30 or 60 frames a second developed at half size with no demosaic, while recording or after the take.

#if canImport(Metal)  // the GPU and the camera: Apple's platforms only; on Linux this compiles to nothing (docs/CI.md)
#if os(iOS)  // the camera: the iPhone only (the package also builds for the Mac, for opengate-develop)
import AVFoundation
import Foundation
import Video
import SwiftUI
import MetalKernels
import RawIngest

/// The working images' precision (RawDeveloper.HalfFloats): which intermediates are kept in 16-bit floats.
public enum Precision: String, CaseIterable, Codable, Identifiable {
    case float32 = "32-bit"
    case halfPyramid = "16-bit pyramid"
    case halfPyramidRCD = "16-bit pyramid and RCD"
    case halfAll = "16-bit all"

    public var id: String { rawValue }

    public var halfFloats: RawDeveloper.HalfFloats {
        switch self {
        case .float32: return []
        case .halfPyramid: return .pyramid
        case .halfPyramidRCD: return [.pyramid, .rcd]
        case .halfAll: return .all
        }
    }

    /// What the Mac measured on the takes of 2026-12-09 (docs/research/OPEN-GATE.md).
    public var note: String {
        switch self {
        case .float32: return "As Tonalité develops: the reference."
        case .halfPyramid: return "About 0.01 % of the output codes move, nearly all by one."
        case .halfPyramidRCD: return "About 0.5 % of the codes move by one."
        case .halfAll: return "About 4 % of the codes move, nearly all by one (the most, 72)."
        }
    }
}

/// What the camera screen shows.
public enum PreviewMode: String, CaseIterable, Codable, Identifiable {
    /// Ours: recording developed, the output as recorded, developed small, with its waveforms (NLEVideo's
    /// LivePreview), at a cost; recording the mosaic, the sensor's frame through the monitor (NLECapture's
    /// SensorMonitor), with its exposure tools.
    case developed
    /// The camera's own preview (AVCaptureVideoPreviewLayer): Apple's processing of the frame, not ours, nearly free.
    case camera
    /// Nothing: the develop's cost alone, with the screen on.
    case none

    public var id: String { rawValue }
}

/// What a take records (docs/research/OPEN-GATE.md, "The mosaic, recorded").
public enum CaptureStage: String, CaseIterable, Codable, Identifiable {
    /// The sensor's mosaic, packed and encoded as it comes (`mosaic.mov`), to be developed later on the phone: little
    /// GPU work, so the phone keeps up at its hottest. The default since 2026-12-10, the owner's worst case.
    case mosaic
    /// Developed live into HLG (`opengate.mov`): what the phone cannot sustain hot at 30 fps.
    case developed

    public var id: String { rawValue }
}

/// Which back camera records.
public enum CaptureCamera: String, CaseIterable, Codable, Identifiable, Sendable {
    case main, telephoto, ultraWide
    /// The camera on the screen's side: the ultra wide one behind the square sensor, the one that gives the sensor's
    /// own frames ('btp2': 4224 × 3024 lying, 3024 × 4224 standing, at 30 and 60 frames a second on an iPhone 17 Pro;
    /// docs/SENSORS.md). No LiDAR, no light, no flash on that side.
    case front

    public var id: String { rawValue }

    public var position: AVCaptureDevice.Position { self == .front ? .front : .back }

    /// The camera itself, if this phone has it.
    public var device: AVCaptureDevice? { AVCaptureDevice.default(deviceType, for: .video, position: position) }

    public var deviceType: AVCaptureDevice.DeviceType {
        switch self {
        case .main: return .builtInWideAngleCamera
        case .telephoto: return .builtInTelephotoCamera
        case .ultraWide, .front: return .builtInUltraWideCamera
        }
    }

    public var label: String {
        switch self {
        case .main: return "main"
        case .telephoto: return "telephoto"
        case .ultraWide: return "ultra-wide"
        case .front: return "front"
        }
    }

    /// Its whole name, under the lit lens's factor.
    public var name: String {
        switch self {
        case .main: return "Main"
        case .telephoto: return "Telephoto"
        case .ultraWide: return "Ultra wide"
        case .front: return "Front"
        }
    }

    /// As the cameras' screens list them, widest first as Apple's camera does, the front one last: those this phone has.
    public static var shown: [CaptureCamera] {
        #if targetEnvironment(simulator)  // which has no camera: all of them, as photo mode shows there
        [.ultraWide, .main, .telephoto, .front]
        #else
        [.ultraWide, .main, .telephoto, .front].filter { $0 == .main || $0.device != nil }
        #endif
    }

    /// The back ones alone: a panorama's.
    public static var shownBehind: [CaptureCamera] { shown.filter { $0 != .front } }

    /// Each lens's factor against the main lens, as Apple's camera writes it ("0.5×", "1×", "4×"): from this phone's
    /// triple camera (its switch-over zoom factors, which StillCamera zooms by, times the factor the system shows the
    /// ultra wide's as), else the iPhone 17 Pro's (13, 24 and 100 mm), as in the simulator. Photo and video show the same.
    public static let factors: [CaptureCamera: String] = {
        var factors: [CaptureCamera: Double] = [.ultraWide: 0.5, .main: 1, .telephoto: 4]
        #if os(iOS)
        if let triple = AVCaptureDevice.default(.builtInTripleCamera, for: .video, position: .back) {
            let switches = triple.virtualDeviceSwitchOverVideoZoomFactors.map(\.doubleValue)
            let shown = Double(triple.displayVideoZoomFactorMultiplier)
            if switches.count >= 2, shown > 0 {
                factors = [.ultraWide: shown, .main: switches[0] * shown, .telephoto: switches[switches.count - 1] * shown]
            }
        }
        #endif
        return factors.mapValues { value in
            let tenths = (value * 10).rounded() / 10
            return (tenths == tenths.rounded() ? String(Int(tenths)) : String(format: "%.1f", tenths)) + "×"
        }
    }()
}

/// Depth recorded beside a take (NLECapture's Depth.swift).
public enum DepthSource: String, CaseIterable, Codable, Identifiable {
    case none
    /// The LiDAR scanner's depth maps, from its own camera running beside the one that records, where the phone
    /// lets the two run together, which the recorder finds out and says (Recorder.swift, `lidarPlan`); where it does
    /// not, two seconds of them before the session opens (`depthBefore`).
    case lidar

    public var id: String { rawValue }
}

/// The system's noise reduction for video in low light.
public enum NoiseReduction: String, CaseIterable, Codable, Identifiable {
    /// As the system chooses.
    case system
    /// Refused, where this iOS lets an app refuse it (iOS 27 has the switch), with the low-light boost and video
    /// HDR; the run's log says what it found (Recorder.swift, `refuseProcessing` and `noiseReduction`).
    case off

    public var id: String { rawValue }
}

public struct RecordSettings: Codable, Equatable {
    public init() {}
    public var fps = 60
    public var seconds = 10
    public var movie = MovieFormat()
    public var precision = Precision.float32
    /// RawDeveloper.Schedule: false for Tonalité's own passes.
    public var tiles = true
    public var highlights = true
    public var fusedInput = true
    public var packedRCD = true
    public var sharedFilters = true
    /// Frames on the GPU at once before a new one is dropped (`gpuBusy`).
    public var maxInFlight = 2
    /// Profile this setting on a frame before the take (a few seconds).
    public var profileBeforeTake = true
    /// Also profile every other setting on that frame, for comparison (about a minute).
    public var profileOthers = false
    /// One line for each frame's arrival, GPU work and append in `events.jsonl`.
    public var frameEvents = true
    /// Between a sweep's takes: at least this many seconds, then until the phone is as cool as at the sweep's start.
    public var cooldownSeconds = 30
    /// Every this many frames, the develop is timed pass by pass (each pass in a command buffer of its own), to see
    /// which passes slow down as the phone warms; 0 never.
    public var passTimingEvery = 30
    /// The phone's motion and each frame's exposure, lens and Apple metadata, beside each take (`motion.csv`,
    /// `frames.csv`), for stabilisation later.
    public var motion = true
    /// The camera screen's preview, and whether the developed one counts and draws its waveforms.
    public var preview = PreviewMode.developed
    public var waveforms = true
    /// What a take records: the mosaic, to develop later, or the developed picture.
    public var capture = CaptureStage.mosaic
    /// The mosaic's HEVC 4:2:2 mean rate: the Mac's test of 2026-12-10 wants about 2.5 times the developed picture's.
    public var mosaicBitsPerSecond = 400_000_000
    /// What the mosaic's chroma plane holds: red and blue, or their differences from their greens, which the Mac
    /// found cheaper for its codecs in daylight; a lab setting until the phone's HEVC has measured it (the plan "red
    /// and blue"). Each take records its own (`mosaic.json`), and Develop reads either.
    public var mosaicChroma = MosaicChroma.values
    /// How the mosaic lies in its movie: its four Bayer planes in HEVC 4:2:2, or as a picture, every sensel where the
    /// sensor has it, a grey picture at the sensor's size in HEVC 4:2:0 that any player shows (MosaicCodec.swift).
    /// Either is developed the same, on the phone or a workstation.
    public var mosaicArrangement = MosaicArrangement.planes
    /// Recording the mosaic: every this many frames, the frame is also kept as the camera gave it (`ref/`), for the
    /// quality check (NLECapture's MosaicQuality); 0 never. About 19 MB each.
    public var referenceEvery = 0
    /// Once a take is developed, its mosaic movie is deleted (its description stays): for recording on the phone.
    public var deleteMosaicAfterDevelop = false
    /// Which back camera records. Each offers the open gate as 'btp2' (test 1).
    public var camera = CaptureCamera.main
    /// Depth recorded beside each take, and how: maps a second (0: as many as frames), and whether the system
    /// smooths them and fills their holes (off: as the scanner measures).
    public var depth = DepthSource.none
    public var depthFps = 0
    public var depthFiltered = false
    /// How a frame is developed, while recording (Recorder: developed) and after the take (Develop): at full size, or
    /// at half with no demosaic.
    public var develop = DevelopChoice()
    /// The longest exposure the camera's automatic exposure may choose, as 1/x of a second; 0 leaves it to the camera.
    /// At a low frame rate the camera would otherwise expose for most of a frame's time, and blur what moves.
    public var longestExposure = 0
    /// The shutter, ISO, white balance, focus, orientation and the rate takes play at (CameraControl.swift): the camera
    /// screen starts with these and keeps what is changed there.
    public var controls = CameraControls()
    public var noiseReduction = NoiseReduction.system
    /// The longest the mosaic's encoder may go between frames that stand alone, in seconds. At a low frame rate a
    /// second is few frames; longer makes a smaller movie of a scene that holds still, and a frame lost costs more.
    public var mosaicKeyFrameSeconds = 1.0
    /// With the mosaic: the half size developed live beside it, in the same pass, into `developed-half.mov`: the two
    /// tracks at once (docs/research/OPEN-GATE.md, "Two tracks"), the mosaic for a workstation and the picture for the
    /// phone. In `develop`'s alignment, without the highlight reconstruction, in `movie`'s codec and rate.
    public var halfBesideMosaic = false

    /// The preview the camera screen shows: ours (the developed output, or the monitor of the sensor's frame while the
    /// mosaic records), the camera's own, or none.
    public var shownPreview: PreviewMode { preview }

    public var optimisations: RawDeveloper.Optimisations {
        var o: RawDeveloper.Optimisations = []
        if highlights { o.insert(.highlights) }
        if fusedInput { o.insert(.fusedInput) }
        if packedRCD { o.insert(.packedRCD) }
        if sharedFilters { o.insert(.sharedFilters) }
        return o
    }

    /// The developer these settings make, for a frame.
    public func developer(kernels: Kernels, frame: Btp2Frame) throws -> RawDeveloper {
        let d = try develop.developer(kernels: kernels, frame: frame, halfFloats: precision.halfFloats)
        d.schedule = tiles ? .tiles : .passes
        d.optimisations = optimisations
        return d
    }

    /// The camera, the depth and the exposure, where they are not the defaults.
    private var cameraSummary: String {
        var parts: [String] = []
        if camera != .main { parts.append("\(camera.label) camera") }
        if depth == .lidar { parts.append("LiDAR depth" + (depthFps > 0 ? " \(depthFps) a second" : "")) }
        if controls.shutter == .auto, longestExposure > 0 { parts.append("exposure 1/\(longestExposure) s at most") }
        parts += controls.summary(fps: fps)
        if noiseReduction == .off { parts.append("noise reduction refused") }
        return parts.isEmpty ? "" : "; " + parts.joined(separator: ", ")
    }

    /// One line, for the main screen and the log.
    public var summary: String {
        if capture == .mosaic {
            return "\(fps) fps, \(seconds) s; mosaic, "
                + (mosaicArrangement == .picture ? "as a picture, HEVC 4:2:0" : "HEVC 4:2:2") + " \(mosaicBitsPerSecond / 1_000_000) Mbit/s"
                + (mosaicChroma == .differences && mosaicArrangement == .planes ? ", red and blue as differences" : "") + "; sound \(movie.audio.rawValue); "
                + "developed later at \(develop.label) as \(movie.codec.label)" + (movie.codec.isHEVC ? " \(movie.bitsPerSecond / 1_000_000) Mbit/s" : "")
                + cameraSummary
        }
        var parts = ["\(fps) fps, \(seconds) s", develop.label, movie.codec.label]
        if movie.codec.isHEVC {
            parts.append("\(movie.bitsPerSecond / 1_000_000) Mbit/s" + (movie.speedOverQuality ? ", speed first" : ""))
        }
        parts.append("sound \(movie.audio.rawValue)")
        parts.append(precision.rawValue)
        parts.append(tiles ? "tiles" : "passes")
        let off = RawDeveloper.Optimisations.all.subtracting(optimisations).names
        if !off.isEmpty { parts.append("off: " + off.joined(separator: ", ")) }
        return parts.joined(separator: "; ") + cameraSummary
    }

    /// The frame rate, and the one it plays at if not the same: "6-at-24".
    private var rate: String { controls.playsAt(fps) == fps ? "\(fps)" : "\(fps)-at-\(controls.playsAt(fps))" }

    /// A short name for a run folder.
    public var tag: String {
        let also = (camera == .main ? "" : "-\(camera.rawValue)") + (depth == .lidar ? "-lidar" : "")
        if capture == .mosaic {
            return "\(rate)-mosaic-\(mosaicBitsPerSecond / 1_000_000)"
                + (mosaicArrangement == .picture ? "-picture" : mosaicChroma == .differences ? "-diff" : "")
                + (halfBesideMosaic ? "-and-half" : "") + also
        }
        var t = "\(rate)-\(movie.codec.rawValue)"
        if movie.codec.isHEVC { t += "-\(movie.bitsPerSecond / 1_000_000)" }
        if develop.size != .full { t += "-\(develop.size.rawValue)" + (!develop.local && develop.size != .half ? "-global" : "") }
        return t + also
    }
}

/// The settings, kept in the app's defaults as JSON.
public final class SettingsStore: ObservableObject {
    @Published public var record: RecordSettings {
        didSet { save() }
    }

    public init() {
        if let data = UserDefaults.standard.data(forKey: "recordSettings"),
           let s = try? JSONDecoder().decode(RecordSettings.self, from: data) {
            record = s
        } else {
            record = RecordSettings()
        }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(record) { UserDefaults.standard.set(data, forKey: "recordSettings") }
    }
}

extension RecordSettings {
    private enum Earlier: String, CodingKey { case manualISO, manualShutter }

    /// Settings kept by an earlier version lack the newer fields: those take their defaults.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        var s = RecordSettings()
        func get<T: Decodable>(_ key: CodingKeys, _ value: inout T) throws {
            if let v = try c.decodeIfPresent(T.self, forKey: key) { value = v }
        }
        try get(.fps, &s.fps)
        try get(.seconds, &s.seconds)
        try get(.movie, &s.movie)
        try get(.precision, &s.precision)
        try get(.tiles, &s.tiles)
        try get(.highlights, &s.highlights)
        try get(.fusedInput, &s.fusedInput)
        try get(.packedRCD, &s.packedRCD)
        try get(.sharedFilters, &s.sharedFilters)
        try get(.maxInFlight, &s.maxInFlight)
        try get(.profileBeforeTake, &s.profileBeforeTake)
        try get(.profileOthers, &s.profileOthers)
        try get(.frameEvents, &s.frameEvents)
        try get(.cooldownSeconds, &s.cooldownSeconds)
        try get(.passTimingEvery, &s.passTimingEvery)
        try get(.motion, &s.motion)
        try get(.preview, &s.preview)
        try get(.waveforms, &s.waveforms)
        try get(.capture, &s.capture)
        try get(.mosaicBitsPerSecond, &s.mosaicBitsPerSecond)
        try get(.mosaicChroma, &s.mosaicChroma)
        try get(.mosaicArrangement, &s.mosaicArrangement)
        try get(.referenceEvery, &s.referenceEvery)
        try get(.deleteMosaicAfterDevelop, &s.deleteMosaicAfterDevelop)
        try get(.camera, &s.camera)
        try get(.depth, &s.depth)
        try get(.depthFps, &s.depthFps)
        try get(.depthFiltered, &s.depthFiltered)
        try get(.develop, &s.develop)
        try get(.longestExposure, &s.longestExposure)
        try get(.controls, &s.controls)
        // Exposure by hand, as an earlier version kept it: an ISO and a shutter speed.
        let old = try decoder.container(keyedBy: Earlier.self)
        if let iso = try old.decodeIfPresent(Int.self, forKey: .manualISO), let speed = try old.decodeIfPresent(Int.self, forKey: .manualShutter),
           iso > 0, speed > 0, !c.contains(.controls) {
            (s.controls.iso, s.controls.shutter, s.controls.shutterSpeed) = (iso, .speed, speed)
        }
        try get(.noiseReduction, &s.noiseReduction)
        try get(.mosaicKeyFrameSeconds, &s.mosaicKeyFrameSeconds)
        try get(.halfBesideMosaic, &s.halfBesideMosaic)
        self = s
    }

    public mutating func setAll(_ on: Bool) {
        (highlights, fusedInput, packedRCD, sharedFilters) = (on, on, on, on)
    }
}
#endif
#endif
