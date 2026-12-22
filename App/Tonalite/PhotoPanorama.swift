// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Photo mode's guided panorama (docs/PANORAMA.md, "Taking one"). It has no web counterpart. One lens (ultra wide,
// main or telephoto) alone; the phone's motion (CoreMotion) says where it looks; each frame a mosaic DNG in the
// panorama's folder under Documents/Shots with `panorama.json` (Still's Panorama); a map shows the frames taken as
// thumbnails where they looked, the camera's view now, and the targets next to them (Still's PanoramaGuide), and the
// picture a dot to bring into its ring. Held, the exposure, white and focus stay as the first frame had them. With
// Auto, a frame is taken when the camera is on a target and steady. The simulator, which has neither camera nor
// motion, takes a made-up world (Still's TestWorld), each frame turned a step to the left.

import Capture
import CoreMotion
import Still
import SwiftUI

/// The panorama's choices, kept in the app's defaults.
enum PanoramaOptions {
    static let onKey = "photo.panorama"
    static let lensKey = "photo.panorama.lens"
    static let holdKey = "photo.panorama.hold"
    static let autoKey = "photo.panorama.auto"
}

@MainActor
@Observable
final class PanoramaModel {
    struct Taken: Identifiable {
        let id: Int
        let rotation: Rotation
        let image: UIImage?
        /// How far the frame turns clockwise to stand upright (radians).
        let roll: Double
    }

    var frames: [Taken] = []
    /// Where the camera looks now; nil before the motion's first reading.
    var looking: Rotation?
    var guide: PanoramaGuide?
    var target: PanoramaGuide.Target?
    var taking = false
    var problem: String?
    /// The lens's fields of view along the sensor's rows and columns (radians), and its frames' size.
    var rows = 65 * Double.pi / 180
    var columns = 50 * Double.pi / 180
    var size = (width: 4224, height: 3024)
    private(set) var folder: URL?
    private var pano: Panorama?
    private var lens = CaptureCamera.main
    private let motion = CMMotionManager()
    private var steadySince: Date?
    private var aimedSince: Date?
    /// The simulator's stand-in phone: where it looks.
    private var standInYaw = 0.0

    var isEmpty: Bool { frames.isEmpty }

    /// How much neighbouring frames share, by lens. The phone turns about itself, not about the lens, so what is near
    /// moves against what is far from one frame to the next (parallax); a narrow lens on a near subject moved most
    /// against what its frames shared, and the telephoto's frames were too far apart to stitch (the owner,
    /// 2026-12-19). Half of each frame shared for the telephoto, a little over a third for the main lens, as before
    /// (30 %) for the ultra wide.
    static func overlap(_ lens: CaptureCamera) -> Double {
        switch lens {
        case .telephoto: 0.5
        case .main: 0.35
        case .ultraWide: 0.3
        }
    }

    /// The lens's intrinsics, from its field of view.
    var intrinsics: Intrinsics { Intrinsics(fieldOfView: rows * 180 / .pi, width: size.width, height: size.height) }

    func open(lens: CaptureCamera, fieldOfView degrees: Double, size: (width: Int, height: Int)) {
        self.lens = lens
        self.size = size
        rows = degrees * .pi / 180
        columns = 2 * atan(tan(rows / 2) * Double(size.height) / Double(size.width))
        #if targetEnvironment(simulator)
        looking = Self.standIn(yaw: standInYaw)
        #else
        guard motion.isDeviceMotionAvailable, !motion.isDeviceMotionActive else { return }
        motion.deviceMotionUpdateInterval = 1.0 / 30
        // On the main queue: the handler is the main actor's.
        motion.startDeviceMotionUpdates(using: .xArbitraryCorrectedZVertical, to: .main) { [weak self] m, _ in
            guard let self, let m else { return }
            MainActor.assumeIsolated { self.moved(m) }
        }
        #endif
    }

    func close() {
        motion.stopDeviceMotionUpdates()
        looking = nil
    }

    private func moved(_ m: CMDeviceMotion) {
        let a = m.attitude.rotationMatrix
        let phone = PanoramaGuide.worldToPhone(attitude: [a.m11, a.m12, a.m13, a.m21, a.m22, a.m23, a.m31, a.m32, a.m33],
                                               gravity: (m.gravity.x, m.gravity.y, m.gravity.z))
        let now = PanoramaGuide.camera(worldToPhone: phone)
        looking = now
        let r = m.rotationRate
        let still = (r.x * r.x + r.y * r.y + r.z * r.z).squareRoot() < 0.06
        steadySince = still ? (steadySince ?? Date()) : nil
        updateTarget()
    }

    private func updateTarget() {
        guard let guide, let looking else { target = nil; return }
        target = guide.next(looking: looking, frames: frames.map(\.rotation))
        if let t = target, guide.aimed(looking, at: t, share: 0.05) {
            aimedSince = aimedSince ?? Date()
        } else {
            aimedSince = nil
        }
    }

    /// True when Auto should take a frame now: on a target, steady, for a third of a second.
    var shouldTakeByItself: Bool {
        guard !taking, !frames.isEmpty, let a = aimedSince, let s = steadySince else { return false }
        return Date().timeIntervalSince(a) > 0.3 && Date().timeIntervalSince(s) > 0.3
    }

    /// Takes a frame: the first makes the panorama's folder and, held, holds the exposure.
    func take(camera: StillCamera?, hold: Bool, newFolder: (Date) -> URL) {
        guard !taking else { return }
        guard let rotation = looking else { problem = "The phone's motion is not read yet."; return }
        taking = true
        problem = nil
        let date = Date()
        if folder == nil {
            let url = newFolder(date)
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            folder = url
            pano = Panorama(taken: ISO8601DateFormatter().string(from: date), lens: lens.rawValue, exposureHeld: hold)
        }
        guard let folder, var pano else { taking = false; return }
        let index = pano.frames.count + 1
        let name = Panorama.fileName(index, lens: lens.rawValue)
        let url = folder.appendingPathComponent(name)
        let fieldOfView = rows * 180 / .pi
        #if targetEnvironment(simulator)
        let k = intrinsics
        let work: @Sendable () throws -> (Panorama.Frame, Data, Int, Int) = {
            let f = TestWorld.frame(name: "main", rotation: rotation, camera: k, width: Int(k.cx * 2), height: Int(k.cy * 2),
                                    exposure: 0.8, vignette: 0.25, time: date.timeIntervalSince1970)
            return try Self.write(f, orientation: 6, rotation: rotation, fieldOfView: fieldOfView, name: name, url: url, date: date)
        }
        #else
        guard let camera else { taking = false; return }
        let holdFirst = hold && pano.frames.isEmpty
        let work: @Sendable () throws -> (Panorama.Frame, Data, Int, Int) = {
            // The first frame held as it is taken: the exposure, white and focus it has, the others' too.
            if holdFirst { camera.hold(true) }
            let (f, orientation) = try camera.grab()
            return try Self.write(f, orientation: orientation, rotation: rotation, fieldOfView: fieldOfView, name: name, url: url, date: date)
        }
        #endif
        Task {
            do {
                let (frame, rgb, w, h) = try await Task.detached(priority: .userInitiated, operation: work).value
                pano.frames.append(frame)
                pano.notes = ["the frames' rotations from the phone's motion (CoreMotion), refined by the merge"]
                try? pano.write(folder)
                self.pano = pano
                let image = PhotoModel.picture(width: w, height: h, rgb: rgb).map { UIImage(cgImage: $0) }
                frames.append(Taken(id: index, rotation: rotation, image: image, roll: PanoramaGuide.roll(rotation)))
                if guide == nil { guide = PanoramaGuide(first: rotation, rows: rows, columns: columns, overlap: Self.overlap(lens)) }
                #if targetEnvironment(simulator)
                // The stand-in phone turns to the next target, as a hand would.
                standInYaw += (guide?.across ?? 0.8) * 0.7
                looking = Self.standIn(yaw: standInYaw)
                #endif
                aimedSince = nil
                updateTarget()
                PhotoModel.log("panorama: \(name), yaw \(String(format: "%.1f", frame.yaw))°, pitch \(String(format: "%.1f", frame.pitch))°")
            } catch {
                problem = (error as NSError).localizedDescription
            }
            taking = false
        }
    }

    /// The frame into its DNG and the panorama's record of it; the DNG's small picture for the map.
    nonisolated private static func write(_ f: ShotWriter.Frame, orientation: UInt16, rotation: Rotation, fieldOfView: Double,
                                          name: String, url: URL, date: Date) throws -> (Panorama.Frame, Data, Int, Int) {
        let dng = ShotWriter.dng(f, orientation: orientation, date: date, model: StillCamera.model)
        try dng.write(to: url)
        var frame = Panorama.Frame(file: name, width: f.camera.width, height: f.camera.height, time: f.camera.time, rotation: rotation)
        frame.exposureSeconds = f.camera.exposureSeconds
        frame.iso = f.camera.iso
        frame.focalLength35 = f.camera.focalLength35
        frame.intrinsics = f.camera.intrinsics
        frame.fieldOfView = fieldOfView
        let t = dng.thumbnail(edge: 200)
        return (frame, t.rgb, t.width, t.height)
    }

    /// Ends the panorama: the exposure let go; its folder, if it has two frames or more, else nil (one frame is kept
    /// as it is).
    func finish(camera: StillCamera?) -> URL? {
        if let camera, pano?.exposureHeld == true { Task.detached { camera.hold(false) } }
        defer {
            frames = []
            guide = nil
            target = nil
            folder = nil
            pano = nil
            #if targetEnvironment(simulator)
            standInYaw = 0
            looking = Self.standIn(yaw: 0)
            #endif
        }
        return (pano?.frames.count ?? 0) >= 1 ? folder : nil
    }

    #if targetEnvironment(simulator)
    /// The stand-in phone, upright, turned `yaw` to the left.
    private static func standIn(yaw: Double) -> Rotation {
        let facingX = Rotation([0, -1, 0, 0, 0, 1, -1, 0, 0])
        let turn = Rotation([cos(yaw), -sin(yaw), 0, sin(yaw), cos(yaw), 0, 0, 0, 1])
        return PanoramaGuide.camera(worldToPhone: facingX * turn.transposed)
    }
    #endif
}

/// The panorama's map: the frames taken where they looked (yaw across, growing to the left as the phone turns left;
/// pitch up), the camera's view now, and the targets beside them, the next one lit.
struct PanoramaMap: View {
    let model: PanoramaModel

    private struct Window {
        var minX: Double, maxX: Double, minY: Double, maxY: Double
        var start: Double
    }

    /// Degrees across the map from the first frame (to the left positive), and up.
    private func place(_ r: Rotation, start: Double) -> (Double, Double) {
        let yp = r.yawPitch
        return (remainder(yp.yaw - start, 2 * .pi) * 180 / .pi, yp.pitch * 180 / .pi)
    }

    private func window() -> Window {
        let start = model.guide?.start.yaw ?? model.looking?.yawPitch.yaw ?? 0
        let across = model.guide?.across ?? model.columns
        let up = model.guide?.up ?? model.rows
        let half = (max(model.rows, model.columns) * 180 / .pi) / 2
        var xs: [Double] = [], ys: [Double] = []
        for r in model.frames.map(\.rotation) + (model.looking.map { [$0] } ?? []) {
            let p = place(r, start: start)
            xs += [p.0 - half, p.0 + half]
            ys += [p.1 - half, p.1 + half]
        }
        if xs.isEmpty { xs = [-half, half]; ys = [-half, half] }
        var w = Window(minX: xs.min()!, maxX: xs.max()!, minY: ys.min()!, maxY: ys.max()!, start: start)
        // At least three frames across and two up, at most the whole way round.
        let wantX = 3 * across * 180 / .pi, wantY = 2 * up * 180 / .pi
        if w.maxX - w.minX < wantX { let c = (w.maxX + w.minX) / 2; (w.minX, w.maxX) = (c - wantX / 2, c + wantX / 2) }
        if w.maxY - w.minY < wantY { let c = (w.maxY + w.minY) / 2; (w.minY, w.maxY) = (c - wantY / 2, c + wantY / 2) }
        w.minX = max(w.minX, -190); w.maxX = min(w.maxX, 190)
        w.minY = max(w.minY, -95); w.maxY = min(w.maxY, 95)
        return w
    }

    var body: some View {
        GeometryReader { geo in
            let w = window()
            let scale = min(geo.size.width / (w.maxX - w.minX), geo.size.height / (w.maxY - w.minY))
            let middle = CGPoint(x: geo.size.width / 2, y: geo.size.height / 2)
            let cx = (w.maxX + w.minX) / 2, cy = (w.maxY + w.minY) / 2
            // Left is positive yaw: the map's x grows the other way.
            let at: (Double, Double) -> CGPoint = { x, y in
                CGPoint(x: middle.x - (x - cx) * scale, y: middle.y - (y - cy) * scale)
            }
            let rowsDeg = model.rows * 180 / .pi, columnsDeg = model.columns * 180 / .pi
            ZStack {
                ForEach(model.frames) { f in
                    let p = place(f.rotation, start: w.start)
                    Group {
                        if let image = f.image {
                            Image(uiImage: image).resizable()
                        } else {
                            Color.raised
                        }
                    }
                    .frame(width: rowsDeg * scale, height: columnsDeg * scale)
                    .overlay(Rectangle().stroke(Color.line, lineWidth: 0.5))
                    .rotationEffect(.radians(f.roll))
                    .position(at(p.0, p.1))
                    .accessibilityHidden(true)
                }
                if let guide = model.guide {
                    let taken = model.frames.map(\.rotation)
                    ForEach(guide.targets(), id: \.self) { t in
                        let x = remainder(t.yaw - w.start, 2 * .pi) * 180 / .pi, y = t.pitch * 180 / .pi
                        if x > w.minX, x < w.maxX, y > w.minY, y < w.maxY, !guide.taken(t, by: taken) {
                            Circle().stroke(t == model.target ? Color.fg : Color.muted, lineWidth: t == model.target ? 2 : 1)
                                .frame(width: 10, height: 10)
                                .position(at(x, y))
                        }
                    }
                }
                if let now = model.looking {
                    let p = place(now, start: w.start)
                    Rectangle().stroke(Color.fg, lineWidth: 1.5)
                        .frame(width: rowsDeg * scale, height: columnsDeg * scale)
                        .rotationEffect(.radians(PanoramaGuide.roll(now)))
                        .position(at(p.0, p.1))
                }
            }
        }
        .clipped()
        .background(Color.panel, in: RoundedRectangle(cornerRadius: Metrics.controlRadius, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("The panorama's map")
        .accessibilityValue(model.frames.isEmpty ? "No frame yet" : "\(model.frames.count) frames")
        .accessibilityIdentifier("panorama.map")
    }
}
