// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité NLE, by LeoSavard on GitHub.
//
// Test 4's settings: how the take is encoded, how the frames are developed, and what is logged. They are kept between
// launches, written into each run's folder (`settings.json`), and varied one at a time by the sweeps.
//
// Two ways of working are tested with them (docs/research/OPEN-GATE.md, "Two tracks"). For a workstation to develop:
// the mosaic at a low frame rate and a low rate, with the LiDAR's depth beside it if the phone allows. For the phone
// alone: 30 or 60 frames a second developed at half size with no demosaic, while recording or after the take.

import AVFoundation
import Foundation
import NLECapture
import NLEVideo
import SwiftUI
import TonalityMetal
import TonalityRaw

/// The working images' precision (RawDeveloper.HalfFloats): which intermediates are kept in 16-bit floats.
enum Precision: String, CaseIterable, Codable, Identifiable {
    case float32 = "32-bit"
    case halfPyramid = "16-bit pyramid"
    case halfPyramidRCD = "16-bit pyramid and RCD"
    case halfAll = "16-bit all"

    var id: String { rawValue }

    var halfFloats: RawDeveloper.HalfFloats {
        switch self {
        case .float32: return []
        case .halfPyramid: return .pyramid
        case .halfPyramidRCD: return [.pyramid, .rcd]
        case .halfAll: return .all
        }
    }

    /// What the Mac measured on the takes of 2026-12-09 (docs/research/OPEN-GATE.md).
    var note: String {
        switch self {
        case .float32: return "As Tonalité develops: the reference."
        case .halfPyramid: return "About 0.01 % of the output codes move, nearly all by one."
        case .halfPyramidRCD: return "About 0.5 % of the codes move by one."
        case .halfAll: return "About 4 % of the codes move, nearly all by one (the most, 72)."
        }
    }
}

/// What the camera screen shows.
enum PreviewMode: String, CaseIterable, Codable, Identifiable {
    /// Ours: recording developed, the output as recorded, developed small, with its waveforms (NLEVideo's
    /// LivePreview), at a cost; recording the mosaic, the sensor's frame through the monitor (NLECapture's
    /// SensorMonitor), with its exposure tools.
    case developed
    /// The camera's own preview (AVCaptureVideoPreviewLayer): Apple's processing of the frame, not ours, nearly free.
    case camera
    /// Nothing: the develop's cost alone, with the screen on.
    case none

    var id: String { rawValue }
}

/// What a take records (docs/research/OPEN-GATE.md, "The mosaic, recorded").
enum CaptureStage: String, CaseIterable, Codable, Identifiable {
    /// The sensor's mosaic, packed and encoded as it comes (`mosaic.mov`), to be developed later on the phone: little
    /// GPU work, so the phone keeps up at its hottest. The default since 2026-12-10, the owner's worst case.
    case mosaic
    /// Developed live into HLG (`opengate.mov`): what the phone cannot sustain hot at 30 fps.
    case developed

    var id: String { rawValue }
}

/// Which back camera records.
enum CaptureCamera: String, CaseIterable, Codable, Identifiable {
    case main, telephoto, ultraWide

    var id: String { rawValue }

    var deviceType: AVCaptureDevice.DeviceType {
        switch self {
        case .main: return .builtInWideAngleCamera
        case .telephoto: return .builtInTelephotoCamera
        case .ultraWide: return .builtInUltraWideCamera
        }
    }

    var label: String {
        switch self {
        case .main: return "main"
        case .telephoto: return "telephoto"
        case .ultraWide: return "ultra-wide"
        }
    }
}

/// Depth recorded beside a take (NLECapture's Depth.swift).
enum DepthSource: String, CaseIterable, Codable, Identifiable {
    case none
    /// The LiDAR scanner's depth maps, from its own camera running beside the one that records, where the phone
    /// lets the two run together, which the recorder finds out and says (Record.swift, `lidarPlan`); where it does
    /// not, two seconds of them before the session opens (`depthBefore`).
    case lidar

    var id: String { rawValue }
}

/// The system's noise reduction for video in low light.
enum NoiseReduction: String, CaseIterable, Codable, Identifiable {
    /// As the system chooses.
    case system
    /// Refused, where this iOS lets an app refuse it (iOS 27 has the switch), with the low-light boost and video
    /// HDR; the run's log says what it found (Record.swift, `refuseProcessing` and `noiseReduction`).
    case off

    var id: String { rawValue }
}

struct RecordSettings: Codable, Equatable {
    var fps = 60
    var seconds = 10
    var movie = MovieFormat()
    var precision = Precision.float32
    /// RawDeveloper.Schedule: false for Tonalité's own passes.
    var tiles = true
    var highlights = true
    var fusedInput = true
    var packedRCD = true
    var sharedFilters = true
    /// Frames on the GPU at once before a new one is dropped (`gpuBusy`).
    var maxInFlight = 2
    /// Profile this setting on a frame before the take (a few seconds).
    var profileBeforeTake = true
    /// Also profile every other setting on that frame, for comparison (about a minute).
    var profileOthers = false
    /// One line for each frame's arrival, GPU work and append in `events.jsonl`.
    var frameEvents = true
    /// Between a sweep's takes: at least this many seconds, then until the phone is as cool as at the sweep's start.
    var cooldownSeconds = 30
    /// Every this many frames, the develop is timed pass by pass (each pass in a command buffer of its own), to see
    /// which passes slow down as the phone warms; 0 never.
    var passTimingEvery = 30
    /// The phone's motion and each frame's exposure, lens and Apple metadata, beside each take (`motion.csv`,
    /// `frames.csv`), for stabilisation later.
    var motion = true
    /// The camera screen's preview, and whether the developed one counts and draws its waveforms.
    var preview = PreviewMode.developed
    var waveforms = true
    /// What a take records: the mosaic, to develop later, or the developed picture.
    var capture = CaptureStage.mosaic
    /// The mosaic's HEVC 4:2:2 mean rate: the Mac's test of 2026-12-10 wants about 2.5 times the developed picture's.
    var mosaicBitsPerSecond = 400_000_000
    /// What the mosaic's chroma plane holds: red and blue, or their differences from their greens, which the Mac
    /// found cheaper for its codecs in daylight; a lab setting until the phone's HEVC has measured it (the plan "red
    /// and blue"). Each take records its own (`mosaic.json`), and Develop reads either.
    var mosaicChroma = MosaicChroma.values
    /// How the mosaic lies in its movie: its four Bayer planes in HEVC 4:2:2, or as a picture, every sensel where the
    /// sensor has it, a grey picture at the sensor's size in HEVC 4:2:0 that any player shows (MosaicCodec.swift).
    /// Either is developed the same, on the phone or a workstation.
    var mosaicArrangement = MosaicArrangement.planes
    /// Recording the mosaic: every this many frames, the frame is also kept as the camera gave it (`ref/`), for the
    /// quality check (NLECapture's MosaicQuality); 0 never. About 19 MB each.
    var referenceEvery = 0
    /// Once a take is developed, its mosaic movie is deleted (its description stays): for recording on the phone.
    var deleteMosaicAfterDevelop = false
    /// Which back camera records. Each offers the open gate as 'btp2' (test 1).
    var camera = CaptureCamera.main
    /// Depth recorded beside each take, and how: maps a second (0: as many as frames), and whether the system
    /// smooths them and fills their holes (off: as the scanner measures).
    var depth = DepthSource.none
    var depthFps = 0
    var depthFiltered = false
    /// How a frame is developed, while recording (Record: developed) and after the take (Develop): at full size, or
    /// at half with no demosaic.
    var develop = DevelopChoice()
    /// The longest exposure the camera's automatic exposure may choose, as 1/x of a second; 0 leaves it to the camera.
    /// At a low frame rate the camera would otherwise expose for most of a frame's time, and blur what moves.
    var longestExposure = 0
    /// The shutter, ISO, white balance, focus, orientation and the rate takes play at (CameraControl.swift): the camera
    /// screen starts with these and keeps what is changed there.
    var controls = CameraControls()
    var noiseReduction = NoiseReduction.system
    /// The longest the mosaic's encoder may go between frames that stand alone, in seconds. At a low frame rate a
    /// second is few frames; longer makes a smaller movie of a scene that holds still, and a frame lost costs more.
    var mosaicKeyFrameSeconds = 1.0
    /// With the mosaic: the half size developed live beside it, in the same pass, into `developed-half.mov`: the two
    /// tracks at once (docs/research/OPEN-GATE.md, "Two tracks"), the mosaic for a workstation and the picture for the
    /// phone. In `develop`'s alignment, without the highlight reconstruction, in `movie`'s codec and rate.
    var halfBesideMosaic = false

    /// The preview the camera screen shows: ours (the developed output, or the monitor of the sensor's frame while the
    /// mosaic records), the camera's own, or none.
    var shownPreview: PreviewMode { preview }

    var optimisations: RawDeveloper.Optimisations {
        var o: RawDeveloper.Optimisations = []
        if highlights { o.insert(.highlights) }
        if fusedInput { o.insert(.fusedInput) }
        if packedRCD { o.insert(.packedRCD) }
        if sharedFilters { o.insert(.sharedFilters) }
        return o
    }

    /// The developer these settings make, for a frame.
    func developer(kernels: Kernels, frame: Btp2Frame) throws -> RawDeveloper {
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
    var summary: String {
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
    var tag: String {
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
final class SettingsStore: ObservableObject {
    @Published var record: RecordSettings {
        didSet { save() }
    }

    init() {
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

/// The variations a sweep records, each from the settings as they are.
enum Sweep: String, CaseIterable, Identifiable {
    case codecs = "every codec"
    case develop = "develop settings"
    case hevcRates = "HEVC rates"

    var id: String { rawValue }

    func takes(from base: RecordSettings) -> [(String, RecordSettings)] {
        var out: [(String, RecordSettings)] = []
        func add(_ name: String, _ change: (inout RecordSettings) -> Void) {
            var s = base
            // The sweeps compare the live develop's settings.
            s.capture = .developed
            change(&s)
            out.append((name, s))
        }
        switch self {
        case .codecs:
            for codec in Codec.allCases { add(codec.rawValue) { $0.movie.codec = codec } }
        case .develop:
            for p in Precision.allCases {
                add("tiles " + p.rawValue) { s in s.precision = p; s.tiles = true; s.setAll(true) }
            }
            add("without highlights") { $0.setAll(true); $0.highlights = false }
            add("without fusedInput") { $0.setAll(true); $0.fusedInput = false }
            add("without packedRCD") { $0.setAll(true); $0.packedRCD = false }
            add("without sharedFilters") { $0.setAll(true); $0.sharedFilters = false }
            add("passes, optimised") { s in s.tiles = false; s.setAll(true) }
            add("passes, as Tonalite") { s in s.tiles = false; s.setAll(false) }
        case .hevcRates:
            for mbps in [100, 150, 200, 300] {
                for speed in [false, true] {
                    add("hevc \(mbps)\(speed ? " speed" : "")") { s in
                        s.movie.codec = .hevc
                        s.movie.bitsPerSecond = mbps * 1_000_000
                        s.movie.speedOverQuality = speed
                    }
                }
            }
        }
        return out
    }
}

extension RecordSettings {
    private enum Earlier: String, CodingKey { case manualISO, manualShutter }

    /// Settings kept by an earlier version lack the newer fields: those take their defaults.
    init(from decoder: Decoder) throws {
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

    mutating func setAll(_ on: Bool) {
        (highlights, fusedInput, packedRCD, sharedFilters) = (on, on, on, on)
    }
}

/// The settings that matter in use; the rest under "Lab settings". From the camera screen (`inCamera`), without
/// what the screen itself sets (the camera's controls, the frame rates, the picture and its waveform): those stay
/// here, outside it, for the plans and the tests.
struct SettingsView: View {
    @EnvironmentObject var store: SettingsStore
    var inCamera = false

    var body: some View {
        Form {
            Group {
            if !inCamera {
            Section {
                Picker("Picture", selection: $store.record.preview) {
                    Text("ours").tag(PreviewMode.developed); Text("the camera's").tag(PreviewMode.camera)
                    Text("none").tag(PreviewMode.none)
                }
                Toggle("Waveforms", isOn: $store.record.waveforms).disabled(store.record.preview != .developed)
            } header: {
                Text("Camera screen")
            } footer: {
                Text("Ours: recording the mosaic, the sensor's frame with the exposure tools (looks, zebras, false colour, "
                     + "waveforms in stops under the clip, an approximation of a finished picture), 3 to 5 ms of the GPU a frame on the iPhone 17 Pro; recording developed, what is "
                     + "recorded, with waveforms, at a larger cost. The camera's: Apple's own preview of the frame, nearly free, "
                     + "without the tools. None: to measure what the preview costs.")
            }
            }
            Section {
                Picker("Record", selection: $store.record.capture) {
                    Text("the mosaic, develop later").tag(CaptureStage.mosaic); Text("developed").tag(CaptureStage.developed)
                }
                Picker("Camera", selection: $store.record.camera) {
                    ForEach(CaptureCamera.allCases) { Text($0.label).tag($0) }
                }
                Picker("Depth", selection: $store.record.depth) {
                    Text("none").tag(DepthSource.none); Text("LiDAR").tag(DepthSource.lidar)
                }
                if !inCamera {
                    Picker("Frames a second", selection: $store.record.fps) {
                        ForEach(CameraControls.rates, id: \.self) { Text("\($0)").tag($0) }
                    }
                    Picker("Plays at", selection: $store.record.controls.playbackFps) {
                        Text("as recorded").tag(0)
                        ForEach(CameraControls.playbackRates, id: \.self) { Text("\($0) fps").tag($0) }
                    }
                }
                if store.record.capture == .mosaic {
                    Picker("Mosaic rate", selection: $store.record.mosaicBitsPerSecond) {
                        ForEach([10, 20, 30, 50, 75, 100, 150, 200, 250, 300, 400, 600], id: \.self) { Text("\($0) Mbit/s").tag($0 * 1_000_000) }
                    }
                    Text(String(format: "%.1f MB a frame, %.0f MB a minute", Double(store.record.mosaicBitsPerSecond) / 8e6 / Double(store.record.fps),
                                Double(store.record.mosaicBitsPerSecond) * 60 / 8e6))
                        .font(.footnote).foregroundStyle(.secondary)
                    Picker("The mosaic", selection: $store.record.mosaicArrangement) {
                        Text("four planes, 4:2:2").tag(MosaicArrangement.planes); Text("a grey picture, 4:2:0").tag(MosaicArrangement.picture)
                    }
                    Toggle("Half size beside the mosaic", isOn: $store.record.halfBesideMosaic)
                }
                Picker("Sound", selection: $store.record.movie.audio) {
                    Text("none").tag(AudioFormat.none); Text("AAC").tag(AudioFormat.aac); Text("PCM 24-bit").tag(AudioFormat.lpcm)
                }
            } header: {
                Text("Recording")
            } footer: {
                Text("The mosaic: the sensor's frames packed and encoded as they come, little work for the phone, so it keeps up "
                     + "when hot; developed afterwards (Develop, or nle-develop on a workstation). Developed: the picture made "
                     + "while recording, which a hot phone cannot sustain at full size at 30 fps; at half size it is one light "
                     + "pass. Half size beside the mosaic: both at once, the picture at half size developed in the same pass as "
                     + "the mosaic's packing, into developed-half.mov with the sound, in the developed movie's codec and rate "
                     + "(below); the mosaic stays to be developed again. The mosaic as a grey picture: every sensel where the "
                     + "sensor has it, 4224 × 3024, a black-and-white movie any player shows (the sensor's pattern in it where "
                     + "the scene has colour), developed in colour as the four planes are, on the phone or a workstation. "
                     + "400 Mbit/s is 3 GB a minute; a frame as the camera "
                     + "gives it is 19 MB. Depth: the LiDAR scanner's maps "
                     + "beside the take, if the phone lets its camera run beside the one that records (Apple says the telephoto "
                     + "and the ultra wide may; the LiDAR sees through the main camera's lens); if not, two seconds of them "
                     + "before the camera opens. The log says which.")
            }
            if !inCamera {
            Section {
                Picker("Shutter", selection: $store.record.controls.shutter) {
                    Text("automatic").tag(ShutterMode.auto); Text("angle").tag(ShutterMode.angle); Text("speed").tag(ShutterMode.speed)
                }
                if store.record.controls.shutter == .angle {
                    Picker("Angle", selection: $store.record.controls.shutterAngle) {
                        ForEach(CameraControls.angles, id: \.self) { Text(CameraControls.angleLabel($0)).tag($0) }
                    }
                } else if store.record.controls.shutter == .speed {
                    Picker("Speed", selection: $store.record.controls.shutterSpeed) {
                        ForEach(CameraControls.speeds, id: \.self) { Text("1/\($0) s").tag($0) }
                    }
                }
                Picker("ISO", selection: $store.record.controls.iso) {
                    Text("automatic").tag(0)
                    ForEach(CameraControls.isos, id: \.self) { Text("\($0)").tag($0) }
                }
                Picker("White balance", selection: $store.record.controls.whiteBalance) {
                    Text("automatic, held for each take").tag(WhiteBalanceMode.auto); Text("kelvins").tag(WhiteBalanceMode.kelvin)
                }
                if store.record.controls.whiteBalance == .kelvin {
                    Stepper("\(store.record.controls.kelvin) K", value: $store.record.controls.kelvin, in: 2000...10000, step: 100)
                    Stepper("Tint \(store.record.controls.tint)", value: $store.record.controls.tint, in: -150...150, step: 5)
                }
                Picker("Focus", selection: $store.record.controls.focus) {
                    Text("automatic").tag(FocusMode.auto); Text("by hand").tag(FocusMode.manual)
                }
                if store.record.controls.focus == .manual {
                    HStack {
                        Text("Lens")
                        Slider(value: $store.record.controls.lensPosition, in: 0...1)
                        Text(String(format: "%.2f", store.record.controls.lensPosition)).monospacedDigit()
                    }
                }
                Picker("Orientation", selection: $store.record.controls.orientation) {
                    ForEach(CameraControls.orientations, id: \.self) { Text(CameraControls.orientationLabel($0)).tag($0) }
                }
            } header: {
                Text("Camera")
            } footer: {
                Text("What the camera screen starts with; what is changed there is kept here. Shutter: an angle of the "
                     + "frame's time (180° is 1/48 s at 24 frames a second) or a speed, never longer than a frame. With the "
                     + "shutter held and the ISO automatic, the ISO follows the camera's meter, exposure compensation and all; "
                     + "with the ISO held and the shutter automatic, the shutter does. White balance: the frames come "
                     + "balanced, so it is in the mosaic too. Focus by hand: 0 is the nearest the lens focuses, 1 the "
                     + "farthest. Orientation: how a player turns the take; as held, it is read when the take begins. Plays "
                     + "at: a take recorded at fewer frames a second than it plays at is undercranked, what moves goes faster; "
                     + "at more, slower. The developed movie is then without sound; the mosaic keeps it, as recorded.")
            }
            }
            Section {
                Picker("Size", selection: $store.record.develop.size) {
                    Text("full, 4216 × 3016").tag(DevelopSize.full); Text("half, 2112 × 1512").tag(DevelopSize.half)
                    Text("grey, 4224 × 3024").tag(DevelopSize.grey); Text("combined, 4224 × 3024").tag(DevelopSize.combined)
                }
                if store.record.develop.size == .half {
                    Toggle("Reconstruct highlights", isOn: $store.record.develop.highlights)
                }
                if store.record.develop.size == .grey || store.record.develop.size == .combined {
                    Toggle("Corrected locally", isOn: $store.record.develop.local)
                }
                if store.record.develop.size == .half || store.record.develop.size == .combined {
                    Toggle("Red and blue centred", isOn: $store.record.develop.aligned)
                }
                Picker("Codec", selection: $store.record.movie.codec) {
                    ForEach(Codec.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                if store.record.movie.codec.isHEVC {
                    Picker("Mean rate", selection: $store.record.movie.bitsPerSecond) {
                        ForEach([10, 15, 25, 35, 50, 75, 100, 150, 200, 300, 400], id: \.self) { Text("\($0) Mbit/s").tag($0 * 1_000_000) }
                    }
                }
                Picker("Frames at once", selection: $store.record.develop.framesInFlight) {
                    ForEach([1, 2, 3, 4], id: \.self) { Text("\($0)").tag($0) }
                }
                Toggle("Delete the mosaic once developed", isOn: $store.record.deleteMosaicAfterDevelop)
            } header: {
                Text("The developed movie")
            } footer: {
                Text("What Develop writes (and what is recorded with Record: developed). Half: one pixel for each 2 × 2 block "
                     + "of the sensor, exactly half the open gate, nothing demosaiced, several times less work. Reconstruct "
                     + "highlights: Tonalité's, as at full size, for four more passes; off, a clipped highlight is white. "
                     + "Centred: red and blue brought to the middle of their block; off, as the sensor sites them, half a "
                     + "sensel either way. Grey: every sensel a pixel of grey, times its colour's correction (estimated from "
                     + "the subject's grey parts and kept beside the take as grey.json), nothing demosaiced; where the "
                     + "subject has colour, the sensor's 2 × 2 pattern shows. Combined: the grey given the half size's "
                     + "colour. Corrected locally: each sensel also by the colour where it lies, so that a patch of colour "
                     + "reads as grey too. Frames at once: how many frames Develop has on the GPU together, so that the "
                     + "next is decoded and the last encoded while the GPU works; fewer when the phone is hot, one at its "
                     + "hottest; the movie is the same. Deleting the mosaic saves space on the phone; the take can then "
                     + "not be developed again.")
            }
            Section {
                NavigationLink("Lab settings") { LabSettingsView() }
                Button("Reset to defaults", role: .destructive) { store.record = RecordSettings() }
            }
            }
            .listRowBackground(Color.panel)
        }
        .neutralList()
        .navigationTitle("Settings")
    }
}

/// Everything the tests vary.
struct LabSettingsView: View {
    @EnvironmentObject var store: SettingsStore

    var body: some View {
        Form {
            Group {
            Section {
                Picker("Length", selection: $store.record.seconds) {
                    ForEach([5, 10, 30, 60, 180, 600], id: \.self) { Text("\($0) s").tag($0) }
                }
                Picker("Reference frames", selection: $store.record.referenceEvery) {
                    Text("none").tag(0); Text("every second").tag(store.record.fps); Text("every 2 s").tag(2 * store.record.fps)
                    Text("every 10 s").tag(10 * store.record.fps)
                }
            } header: {
                Text("Takes")
            } footer: {
                Text("Length: test 4's take. Reference frames: recording the mosaic, frames kept as the camera gave them (19 MB "
                     + "each), for Tests' quality check of what the mosaic loses.")
            }
            Section {
                Picker("Longest exposure", selection: $store.record.longestExposure) {
                    Text("the camera's choice").tag(0)
                    ForEach([60, 125, 250, 500, 1000, 2000], id: \.self) { Text("1/\($0) s").tag($0) }
                }
                Picker("System noise reduction", selection: $store.record.noiseReduction) {
                    Text("as the system chooses").tag(NoiseReduction.system); Text("refused, if it can be").tag(NoiseReduction.off)
                }
            } header: {
                Text("Exposure")
            } footer: {
                Text("Longest exposure: a cap on the camera's own exposure, which at a low frame rate would otherwise expose "
                     + "for most of a frame's time and blur what moves (the shutter, ISO and the rest: Settings, Camera). Noise "
                     + "reduction: refused where this iOS lets an app refuse it, with the low-light boost and video HDR; the "
                     + "run's log says what it found for each.")
            }
            Section {
                Picker("Depth maps a second", selection: $store.record.depthFps) {
                    Text("as the frames").tag(0)
                    ForEach([5, 10, 15, 30], id: \.self) { Text("\($0)").tag($0) }
                }
                Toggle("Smoothed and filled by the system", isOn: $store.record.depthFiltered)
            } header: {
                Text("Depth")
            } footer: {
                Text("With Depth: LiDAR. A map is 154 kB before packing; they go beside the take as depth.bin, depth.jsonl and "
                     + "depth.json. Off, the maps are as the scanner measures, holes included.")
            }
            Section {
                Picker("Mosaic key frames", selection: $store.record.mosaicKeyFrameSeconds) {
                    Text("every 0.5 s").tag(0.5); Text("every second").tag(1.0); Text("every 2 s").tag(2.0)
                    Text("every 5 s").tag(5.0); Text("every 10 s").tag(10.0); Text("every 30 s").tag(30.0)
                }
                Picker("Red and blue", selection: $store.record.mosaicChroma) {
                    Text("as they are").tag(MosaicChroma.values); Text("differences from green").tag(MosaicChroma.differences)
                }
            } header: {
                Text("The mosaic")
            } footer: {
                Text("Key frames: the longest the mosaic's encoder goes between frames that stand alone. At a low frame rate "
                     + "a second is few frames: longer may make a smaller movie of a scene that holds still. How the mosaic "
                     + "keeps red and blue. Differences from their greens: on the Mac, 11–19 % less loss by day "
                     + "and 1–6 % more at night; to be measured with the phone's HEVC (the plan \"red and blue\"). Each take "
                     + "keeps its own; Develop reads either.")
            }
            Section("Encoding") {
                if store.record.movie.codec.isHEVC {
                    Toggle("Speed before quality", isOn: $store.record.movie.speedOverQuality)
                    Picker("Key frames", selection: $store.record.movie.keyFrameSeconds) {
                        Text("every 0.5 s").tag(0.5); Text("every second").tag(1.0); Text("every 2 s").tag(2.0)
                    }
                }
            }
            Section {
                Picker("Working images", selection: $store.record.precision) {
                    ForEach(Precision.allCases) { Text($0.rawValue).tag($0) }
                }
                Text(store.record.precision.note).font(.footnote).foregroundStyle(.secondary)
                Toggle("Tiles (off: Tonalité's passes)", isOn: $store.record.tiles)
                Toggle("Highlights merged and tiled", isOn: $store.record.highlights)
                Toggle("Input fused (unpack, normalise, halve)", isOn: $store.record.fusedInput)
                Toggle("RCD packed", isOn: $store.record.packedRCD).disabled(!store.record.tiles)
                Toggle("RCD filters shared", isOn: $store.record.sharedFilters).disabled(!store.record.tiles)
                Stepper("Frames on the GPU at once: \(store.record.maxInFlight)", value: $store.record.maxInFlight, in: 1...4)
            } header: {
                Text("The live develop")
            } footer: {
                Text("Recording developed only; Develop always works at full precision. The four optimisations give the same "
                     + "pixels, to the bit; the last two apply to tiles only. At half size without highlights none of them "
                     + "applies: it is one pass.")
            }
            Section("Logging") {
                Toggle("Every frame's events", isOn: $store.record.frameEvents)
                Toggle("Profile before the take", isOn: $store.record.profileBeforeTake)
                Toggle("Also profile the other settings", isOn: $store.record.profileOthers)
                Picker("Time each pass", selection: $store.record.passTimingEvery) {
                    Text("never").tag(0); Text("every 30 frames").tag(30); Text("every 10 frames").tag(10)
                }
                Toggle("Motion and frame metadata", isOn: $store.record.motion)
            }
            Section("Sweeps") {
                Stepper("Cool down at least \(store.record.cooldownSeconds) s", value: $store.record.cooldownSeconds, in: 0...300, step: 15)
            }
            }
            .listRowBackground(Color.panel)
        }
        .neutralList()
        .navigationTitle("Lab settings")
    }
}
