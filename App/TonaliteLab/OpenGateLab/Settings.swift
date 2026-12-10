// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité NLE, by LeoSavard on GitHub.
//
// Test 4's settings: how the take is encoded, how the frames are developed, and what is logged. They are kept between
// launches, written into each run's folder (`settings.json`), and varied one at a time by the sweeps.

import Foundation
import OpenGateKit
import SwiftUI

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
    /// The output as recorded, developed small, with its waveforms: what the GPU writes, at a cost.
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

    /// The preview the camera screen shows: the mosaic is not developed while it records, so it has the camera's own
    /// instead of ours.
    var shownPreview: PreviewMode { capture == .mosaic && preview == .developed ? .camera : preview }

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
        let d = try RawDeveloper(kernels: kernels, frame: frame, halfFloats: precision.halfFloats)
        d.schedule = tiles ? .tiles : .passes
        d.optimisations = optimisations
        return d
    }

    /// The developer of the develop stage, for a frame of a take's mosaic: always at full precision (32 bits, as
    /// Tonalité), the time it takes no longer counting against the frame rate.
    static func laterDeveloper(kernels: Kernels, frame: Btp2Frame) throws -> RawDeveloper {
        let d = try RawDeveloper(kernels: kernels, frame: frame, halfFloats: [])
        (d.schedule, d.optimisations) = (.tiles, .all)
        return d
    }

    /// One line, for the main screen and the log.
    var summary: String {
        if capture == .mosaic {
            return "\(fps) fps, \(seconds) s; mosaic, HEVC 4:2:2 \(mosaicBitsPerSecond / 1_000_000) Mbit/s; sound \(movie.audio.rawValue); "
                + "developed later as \(movie.codec.label)" + (movie.codec.isHEVC ? " \(movie.bitsPerSecond / 1_000_000) Mbit/s" : "")
        }
        var parts = ["\(fps) fps, \(seconds) s", movie.codec.label]
        if movie.codec.isHEVC {
            parts.append("\(movie.bitsPerSecond / 1_000_000) Mbit/s" + (movie.speedOverQuality ? ", speed first" : ""))
        }
        parts.append("sound \(movie.audio.rawValue)")
        parts.append(precision.rawValue)
        parts.append(tiles ? "tiles" : "passes")
        let off = RawDeveloper.Optimisations.all.subtracting(optimisations).names
        if !off.isEmpty { parts.append("off: " + off.joined(separator: ", ")) }
        return parts.joined(separator: "; ")
    }

    /// A short name for a run folder.
    var tag: String {
        if capture == .mosaic { return "\(fps)-mosaic-\(mosaicBitsPerSecond / 1_000_000)" }
        var t = "\(fps)-\(movie.codec.rawValue)"
        if movie.codec.isHEVC { t += "-\(movie.bitsPerSecond / 1_000_000)" }
        return t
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
        self = s
    }

    mutating func setAll(_ on: Bool) {
        (highlights, fusedInput, packedRCD, sharedFilters) = (on, on, on, on)
    }
}

struct SettingsView: View {
    @EnvironmentObject var store: SettingsStore

    var body: some View {
        Form {
            Section("Take") {
                Picker("Frames a second", selection: $store.record.fps) {
                    Text("24").tag(24); Text("25").tag(25); Text("30").tag(30); Text("60").tag(60)
                }
                Picker("Length", selection: $store.record.seconds) {
                    ForEach([5, 10, 30, 60, 180, 600], id: \.self) { Text("\($0) s").tag($0) }
                }
            }
            Section {
                Picker("Record", selection: $store.record.capture) {
                    Text("the mosaic, develop later").tag(CaptureStage.mosaic); Text("developed").tag(CaptureStage.developed)
                }
                if store.record.capture == .mosaic {
                    Picker("Mosaic rate", selection: $store.record.mosaicBitsPerSecond) {
                        ForEach([200, 300, 400, 600], id: \.self) { Text("\($0) Mbit/s").tag($0 * 1_000_000) }
                    }
                }
            } header: {
                Text("Capture")
            } footer: {
                Text("The mosaic: the sensor's frames packed and encoded as they come (HEVC 4:2:2), little GPU work, so the phone keeps "
                     + "up when hot; developed on the phone afterwards (Develop), into the encoding below. Developed: the picture "
                     + "developed while recording, which the phone cannot sustain hot at 30 fps.")
            }
            Section {
                Picker("Codec", selection: $store.record.movie.codec) {
                    ForEach(Codec.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                if store.record.movie.codec.isHEVC {
                    Picker("Mean rate", selection: $store.record.movie.bitsPerSecond) {
                        ForEach([50, 100, 150, 200, 300, 400], id: \.self) { Text("\($0) Mbit/s").tag($0 * 1_000_000) }
                    }
                    Toggle("Speed before quality", isOn: $store.record.movie.speedOverQuality)
                    Picker("Key frames", selection: $store.record.movie.keyFrameSeconds) {
                        Text("every 0.5 s").tag(0.5); Text("every second").tag(1.0); Text("every 2 s").tag(2.0)
                    }
                }
                Picker("Sound", selection: $store.record.movie.audio) {
                    Text("none").tag(AudioFormat.none); Text("AAC").tag(AudioFormat.aac); Text("PCM 24-bit").tag(AudioFormat.lpcm)
                }
            } header: {
                Text("Encoding")
            } footer: {
                Text("HEVC is the size the project is after. ProRes uses the phone's ProRes engine: less work, several times the data. "
                     + "HEVC 4:2:2 and ProRes 4444 XQ are tried; the log says if the phone refuses them.")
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
                Text("Develop")
            } footer: {
                Text("The four optimisations give the same pixels, to the bit; each can be switched off to measure what it saves "
                     + "on the phone. The last two apply to tiles only.")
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
            Section {
                Picker("Preview", selection: $store.record.preview) {
                    Text("developed").tag(PreviewMode.developed); Text("the camera's").tag(PreviewMode.camera)
                    Text("none").tag(PreviewMode.none)
                }
                Toggle("Waveforms", isOn: $store.record.waveforms).disabled(store.record.preview != .developed)
            } header: {
                Text("Camera screen")
            } footer: {
                Text("Developed: what is recorded, with waveforms, at a cost to the GPU. The camera's: Apple's own preview, "
                     + "nearly free, but not our develop. None: the develop alone, to measure what the preview costs. "
                     + "Recording the mosaic, the developed preview is the camera's.")
            }
            Section("Sweeps") {
                Stepper("Cool down at least \(store.record.cooldownSeconds) s", value: $store.record.cooldownSeconds, in: 0...300, step: 15)
            }
            Section {
                Button("Reset to defaults", role: .destructive) { store.record = RecordSettings() }
            }
        }
        .navigationTitle("Recording settings")
    }
}
