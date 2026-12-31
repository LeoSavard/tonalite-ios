// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A paper print taken with the app's own camera, guided (docs/PRINT.md, "Taking one"; the owner, 2026-12-30: "add a
// grid like the panorama mode"). It has no web counterpart. The ultra wide lens alone, which focuses from nearest,
// with no flash and no light: either would be more glare on the paper. The first photo is of the whole print. Every
// close-up after it is found on that photo by what the two show (Stitch's PrintGuide), a few times a second for the
// camera's own picture too, and the points still to take are drawn over the picture where they are on the print.
// The exposure and the white are held from the first close-up, so that the close-ups compare; the focus is each
// close-up's own, taken once the lens has stopped. The frames are the sensor's, as a panorama's are, merged at the
// end into the print seen square and flat (Stitch's PrintCapture and PrintMerge), in Shots.
//
// Opened from Merge photos, Printed photo (MergePhotos.swift); it asks nothing of that screen but the glare's choice
// and where to open the merge, so the camera's own screen could open it too.

import AVFoundation
import Capture
import Stitch
import Still
import SwiftUI

@MainActor
@Observable
final class PrintCameraModel {
    enum Stage: Equatable { case opening, whole, closeUps, merging, failed }

    private(set) var stage = Stage.opening
    /// Why the camera did not open, a photo was not taken or the merge failed.
    private(set) var problem: String?
    private(set) var layer: AVCaptureVideoPreviewLayer?
    /// The points over the first photo, once there is one.
    private(set) var guide: PrintGuide?
    /// The close-ups taken, and those of them found nowhere on the first photo (kept: the merge places them itself).
    private(set) var count = 0
    private(set) var unplaced = 0
    private(set) var taking = false
    /// Where the camera's picture is on the first photo now; nil while it is not found there.
    private(set) var seen: PrintGuide.Found?
    /// The first close-up was taken from too far for more detail than the first photo has.
    private(set) var far = false
    /// The merge's step and share while it goes on, the DNG it made, and the close-ups it left out.
    private(set) var step: String?
    private(set) var share = 0.0
    private(set) var made: URL?
    private(set) var leftOut: [String] = []

    /// The sensor's frames merged into each photo, as a panorama's direction without a survey.
    nonisolated static let burst = 4

    private var folder: URL?
    private var package: PrintCapture.Package?
    private var watch: Task<Void, Never>?
    /// How much closer the close-up the points were planned for was.
    private var planned = 0.0
    /// One use of the camera at a time: a photo's frames, or a frame for where the camera is.
    private let gate = Gate()
    #if targetEnvironment(simulator)
    /// The stand-in hand: over the place it last looked for.
    private var standInAim: PrintGuide.Place?
    #else
    private var camera: StillCamera?
    /// Counted up at each opening and closing: a camera that comes for an earlier one is let go of.
    @ObservationIgnored private var openings = 0
    private var rotation: AVCaptureDevice.RotationCoordinator?
    private var rotationWatch: NSKeyValueObservation?
    #endif

    private final class Gate: @unchecked Sendable {
        let lock = NSLock()
    }

    /// Anything taken that leaving would lose.
    var begun: Bool { folder != nil && made == nil }

    // MARK: The camera

    func open() {
        guard stage == .opening, watch == nil else { return }
        #if targetEnvironment(simulator)
        stage = .whole
        #else
        guard camera == nil else { return }
        openings += 1
        let mine = openings
        Task {
            do {
                // The ultra wide; a phone without one, its main lens.
                let cam = try await CameraCalls.run { () -> StillCamera in
                    var failure: Error?
                    for lens in [CaptureCamera.ultraWide, .main] {
                        let cam = StillCamera(options: StillCamera.Options(threeCameras: false, depth: false, lens: lens), say: PhotoModel.log)
                        do {
                            try cam.open()
                            cam.setFlash(.off)
                            cam.setLight(false)
                            return cam
                        } catch {
                            failure = failure ?? error
                        }
                    }
                    throw failure ?? CocoaError(.featureUnsupported)
                }
                // Left while it opened: nobody else would close it (PhotoCamera.swift).
                guard stage == .opening, openings == mine else {
                    PhotoModel.log("print: its screen had gone: the camera closed")
                    CameraCalls.start { cam.close() }
                    return
                }
                let layer = cam.previewLayer()
                layer.videoGravity = .resizeAspect
                if let device = cam.shownDevice {
                    let r = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: layer)
                    rotation = r
                    let turned = r.videoRotationAngleForHorizonLevelPreview
                    // Asked first: the camera's framework stops the app on an angle a connection does not take.
                    if layer.connection?.isVideoRotationAngleSupported(turned) == true { layer.connection?.videoRotationAngle = turned }
                    rotationWatch = r.observe(\.videoRotationAngleForHorizonLevelPreview) { [weak self] r, _ in
                        let angle = r.videoRotationAngleForHorizonLevelPreview
                        Task { @MainActor in
                            if let c = self?.layer?.connection, c.isVideoRotationAngleSupported(angle) { c.videoRotationAngle = angle }
                        }
                    }
                }
                camera = cam
                self.layer = layer
                stage = .whole
                PhotoModel.log("print: the camera open, \(cam.cameras.map(\.label).joined(separator: ", "))"
                               + (cam.lensNow?.nearest.map { ", focuses from \($0) cm" } ?? ""))
            } catch {
                guard openings == mine else { return }
                problem = "The camera did not open: " + (error as NSError).localizedDescription
                stage = .failed
            }
        }
        #endif
    }

    /// Closes the camera; `keep` false, what was taken and not merged is deleted (nothing else of the app shows it).
    func close(keep: Bool = false) {
        watch?.cancel()
        watch = nil
        seen = nil
        #if !targetEnvironment(simulator)
        rotationWatch = nil
        rotation = nil
        layer = nil
        openings += 1
        if let cam = camera {
            camera = nil
            let gate = gate
            CameraCalls.start {
                gate.lock.withLock {
                    cam.letGo()
                    cam.close()
                }
            }
        }
        #endif
        if !keep, made == nil, stage != .merging, let folder {
            self.folder = nil
            try? FileManager.default.removeItem(at: folder)
        }
    }

    /// A tap on the picture: the focus there, the exposure left as it is held.
    func focus(at point: CGPoint) {
        #if !targetEnvironment(simulator)
        guard let cam = camera, let layer else { return }
        let p = layer.captureDevicePointConverted(fromLayerPoint: point)
        guard (0...1).contains(p.x), (0...1).contains(p.y) else { return }
        CameraCalls.set { cam.focus(at: p, exposing: false) }
        #endif
    }

    // MARK: The photos

    private struct Taken: Sendable {
        var frame: Panorama.Frame
        var guide: PrintGuide?
        var found: PrintGuide.Found?
        var held: Panorama.Held?
    }

    /// The shutter: the whole print first, then a close-up.
    func take() {
        guard !taking, stage == .whole || stage == .closeUps else { return }
        taking = true
        problem = nil
        let date = Date()
        let first = stage == .whole
        if folder == nil {
            let url = PhotoModel.newFolder(date, kind: MergeKind.print.folder)
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            folder = url
        }
        guard let folder else {
            taking = false
            return
        }
        let index = first ? 0 : count + 1
        // The first close-up's exposure and white are the others' too.
        let holds = !first && count == 0
        let guideNow = guide
        #if targetEnvironment(simulator)
        let aim = first ? nil : (guideNow?.next.flatMap { guideNow?.spots[$0].at } ?? PrintGuide.Place(x: 0.3, y: 0.3))
        let fieldOfView = first ? PrintCapture.standInFields.whole : PrintCapture.standInFields.near
        let lens = CaptureCamera.ultraWide.rawValue, device = "iPhone"
        let grab: @Sendable () throws -> (frames: [ShotWriter.Frame], orientation: UInt16, held: Panorama.Held?) = {
            ([PrintCapture.standIn(at: aim, time: date.timeIntervalSince1970)], 1, holds ? Panorama.Held(from: "first") : nil)
        }
        #else
        guard let cam = camera else {
            taking = false
            return
        }
        let gate = gate
        let fieldOfView = cam.fieldOfView
        let lens = cam.options.lens.rawValue, device = StillCamera.model
        let grab: @Sendable () throws -> (frames: [ShotWriter.Frame], orientation: UInt16, held: Panorama.Held?) = {
            try gate.lock.withLock {
                // Focused for this place: once the lens has stopped moving.
                let until = Date().addingTimeInterval(1.5)
                Thread.sleep(forTimeInterval: 0.05)
                while Date() < until, cam.lens?.moving == true { Thread.sleep(forTimeInterval: 0.02) }
                var held: Panorama.Held?
                if holds {
                    // The white once it stands still: held wrong, every close-up would be.
                    for note in cam.holdSettled(focusing: true, waiting: 1.5) { PhotoModel.log("print: " + note) }
                    if let h = cam.held {
                        var kept = Panorama.Held(from: "first")
                        (kept.exposureSeconds, kept.iso, kept.whiteBalanceGains) = (h.seconds, h.iso, h.whiteBalanceGains)
                        held = kept
                    }
                }
                let got = try cam.burst(PrintCameraModel.burst)
                return (got.frames, got.orientation, held)
            }
        }
        #endif
        Task {
            do {
                let out = try await CameraCalls.run { () -> Taken in
                    let got = try grab()
                    guard let one = got.frames.first else { throw CocoaError(.fileReadUnknown) }
                    let written = try PanoramaCapture.write(got.frames, index: index, lens: lens, orientation: got.orientation, looking: .identity,
                                                            track: nil, fieldOfView: fieldOfView, folder: folder, date: date, model: device)
                    if first {
                        let whole = PrintCapture.picture(one, name: "whole", fieldOfView: fieldOfView, edge: 1600)
                        return Taken(frame: written, guide: PrintGuide(overview: whole), found: nil, held: nil)
                    }
                    return Taken(frame: written, guide: nil, found: guideNow?.find(PrintCapture.picture(one, fieldOfView: fieldOfView)), held: got.held)
                }
                // Left meanwhile: nothing to add it to.
                guard self.folder == folder else {
                    taking = false
                    return
                }
                if first {
                    var p = PrintCapture.Package(taken: ISO8601DateFormatter().string(from: date), lens: lens)
                    p.device = device
                    p.overview = out.frame
                    p.notes = ["each close-up of \(Self.burst) of the sensor's frames, focused on its own"]
                    package = p
                    guide = out.guide
                    stage = .closeUps
                    watchThePrint()
                } else {
                    count += 1
                    package?.frames.append(out.frame)
                    if let held = out.held { package?.held = held }
                    if let found = out.found, var g = guide {
                        // The points for close-ups like the first found; again when the hand came a quarter closer.
                        if g.spots.isEmpty || found.closer > planned * 1.25 {
                            g.plan(for: found)
                            planned = found.closer
                            far = g.spots.count < 4
                        }
                        g.took(at: found.middle)
                        guide = g
                        seen = found
                    } else {
                        unplaced += 1
                    }
                    #if targetEnvironment(simulator)
                    standInAim = nil
                    #endif
                }
                try package?.write(folder)
                PhotoModel.log("print: \(folder.lastPathComponent), " + (first ? "the whole print" : "close-up \(count)"
                               + (out.found.map { String(format: ", %.1f times closer, %d details agree", $0.closer, $0.agree) } ?? ", found nowhere on the first photo")))
            } catch {
                problem = "The photo was not taken: " + (error as NSError).localizedDescription
            }
            taking = false
        }
    }

    /// Where the camera's picture is on the first photo, looked for again and again while close-ups are taken.
    private func watchThePrint() {
        watch?.cancel()
        watch = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(180))
                guard let model = self, model.stage == .closeUps else { return }
                guard !model.taking, let guide = model.guide else { continue }
                #if targetEnvironment(simulator)
                // The stand-in hand goes to the next point, once.
                let aim = guide.next.map { guide.spots[$0].at } ?? PrintGuide.Place(x: 0.3, y: 0.3)
                guard model.standInAim != aim else { continue }
                model.standInAim = aim
                let found = await Task.detached(priority: .utility) {
                    guide.find(PrintCapture.picture(PrintCapture.standIn(at: aim), fieldOfView: PrintCapture.standInFields.near))
                }.value
                #else
                guard let cam = model.camera else { return }
                let gate = model.gate, fieldOfView = cam.fieldOfView
                let found = await CameraCalls.get { () -> PrintGuide.Found? in
                    guard let frame = gate.lock.withLock({ try? cam.grab().frame }) else { return nil }
                    return guide.find(PrintCapture.picture(frame, fieldOfView: fieldOfView))
                }
                #endif
                guard !Task.isCancelled, !model.taking else { continue }
                model.seen = found
            }
        }
    }

    // MARK: The merge

    /// Ends the capture: the camera closed, the close-ups merged into the print. `glare`: each one's own taken off.
    func merge(glare: Bool) {
        guard stage == .closeUps, count >= 2, !taking, let folder else { return }
        close(keep: true)
        stage = .merging
        step = "Developing"
        share = 0
        problem = nil
        let url = folder.appendingPathComponent(Shot.mergedName(in: folder))
        let progress = Self.progress(self)
        let taken = count
        Task {
            do {
                let out = try await Task.detached(priority: .userInitiated) {
                    let out = try PrintCapture.merge(folder, to: url, glare: glare, ingest: PanoramaIngest.make(), progress: progress)
                    // Its small picture for the library, made with it.
                    _ = ShotPreviews.shared.image(for: out.url)
                    return out
                }.value
                Takes.shared.say("print of \(taken) close-ups: \(folder.lastPathComponent); " + out.notes.joined(separator: "; "))
                leftOut = out.leftOut
                made = out.url
            } catch {
                // The close-ups stay until the screen is left: nothing else shows them.
                Takes.shared.say("print of \(taken) close-ups failed: \(Diagnostics.why(error))")
                problem = "The merge failed: " + (error as NSError).localizedDescription
                stage = .failed
            }
            step = nil
        }
    }

    nonisolated private static func progress(_ model: PrintCameraModel) -> @Sendable (String, Double) -> Void {
        { [weak model] what, share in
            Task { @MainActor in
                guard let model, model.step != nil else { return }
                (model.step, model.share) = (what, share)
            }
        }
    }
}

/// The print's camera: the picture, the points over it, the shutter, and the merge at the end.
struct PrintCameraView: View {
    /// Each close-up's glare taken off in the merge.
    let glare: Bool
    /// The merged DNG, to open in the editor.
    let open: (URL) -> Void
    @State private var model = PrintCameraModel()
    @State private var leaving = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            picture
            VStack(spacing: 12) {
                HStack(alignment: .top) {
                    closeButton
                    Spacer()
                }
                Spacer()
                status
                controls
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
        }
        .foregroundStyle(Color.fg)
        .keepsScreenOn("print camera", while: model.stage != .merging)
        .sensoryFeedback(.impact, trigger: model.count)
        .onAppear { model.open() }
        .onDisappear { model.close(keep: model.made != nil) }
        .confirmationDialog("Leave without merging?", isPresented: $leaving, titleVisibility: .visible) {
            Button("Delete the photos taken", role: .destructive) {
                model.close()
                dismiss()
            }
            .identified("print.leave")
            Button("Stay", role: .cancel) {}
        } message: {
            Text("The photos of this print are only kept merged.")
        }
        .fullScreenCover(isPresented: Binding(get: { model.stage == .merging || model.made != nil }, set: { _ in })) {
            WorkingScreen(title: "Merging \(model.count) close-ups", step: model.step, fraction: model.share, failed: nil) {
                if let url = model.made {
                    if !model.leftOut.isEmpty {
                        Text(model.leftOut.count == 1 ? "1 close-up shared nothing with the others and was left out."
                             : "\(model.leftOut.count) close-ups shared nothing with the others and were left out.")
                            .font(.footnote)
                    }
                    WorkingButton("Open the printed photo") { open(url) }
                        .identified("print.open")
                }
            }
        }
    }

    // MARK: The picture

    private var picture: some View {
        GeometryReader { geo in
            ZStack {
                #if targetEnvironment(simulator)
                Text("Stand-in camera: a made-up print").font(.footnote).foregroundStyle(Color.fg2)
                #else
                if let layer = model.layer {
                    PrintPreview(layer: layer) { model.focus(at: $0) }
                }
                #endif
                PrintPoints(guide: model.guide, seen: model.seen) { point in
                    #if targetEnvironment(simulator)
                    // The stand-in's frame, four by three, in the middle.
                    let wide = min(geo.size.width, geo.size.height * 4 / 3), high = wide * 3 / 4
                    return CGPoint(x: geo.size.width / 2 + (point.x - 0.5) * wide, y: geo.size.height / 2 + (point.y - 0.5) * high)
                    #else
                    return model.layer?.layerPointConverted(fromCaptureDevicePoint: point)
                    #endif
                }
            }
        }
        .ignoresSafeArea()
    }

    // MARK: The controls

    private var closeButton: some View {
        Button {
            if model.begun { leaving = true } else { dismiss() }
        } label: {
            Label("Close the camera", systemImage: "chevron.backward").labelStyle(.iconOnly)
                .font(.system(size: 20, weight: .semibold)).frame(width: 44, height: 44)
                .shadow(color: .black.opacity(0.6), radius: 3)
        }
        .disabled(model.taking)
        .identified("print.close")
    }

    private var status: some View {
        VStack(spacing: 4) {
            Text(words).font(.subheadline.weight(.medium).monospacedDigit()).multilineTextAlignment(.center)
            if let problem = model.problem {
                Text(problem).font(.footnote).foregroundStyle(Color.warning).multilineTextAlignment(.center)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .background(Color.ground.opacity(0.7), in: RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous))
        .accessibilityElement(children: .combine)
        .identified("print.status")
    }

    /// What to do next, and how far along.
    private var words: String {
        switch model.stage {
        case .opening: return "Opening the camera"
        case .failed: return "The camera is closed"
        case .merging: return "Merging"
        case .whole: return "Lay the print flat, away from a lamp's reflection. Take the whole print first."
        case .closeUps:
            guard let guide = model.guide, !guide.spots.isEmpty else {
                return model.count == 0 ? "Now come close: about a third of the print across the picture, held level over it. Take the first close-up."
                    : "That close-up was not found on the first photo. Take another, over a part with detail."
            }
            let taken = guide.spots.filter(\.taken).count
            var out = "\(taken) of \(guide.spots.count)"
            if guide.next == nil {
                out += " · all taken: merge"
            } else if model.seen == nil {
                out += " · looking for the print"
            } else {
                out += " · bring the blue point into the ring"
            }
            if model.far { out += "\nCloser would keep more of the print's detail." }
            if model.unplaced > 0 { out += "\n\(model.unplaced) not found on the first photo, kept" }
            return out
        }
    }

    private var controls: some View {
        HStack {
            Color.clear.frame(width: 84, height: 60)
            Spacer()
            Button { model.take() } label: {
                Circle().fill(Color.fg).frame(width: 64, height: 64)
                    .overlay(Circle().stroke(Color.fg, lineWidth: 3).padding(-6))
                    .shadow(color: .black.opacity(0.35), radius: 4)
                    .opacity(ready ? 1 : 0.4)
            }
            .disabled(!ready)
            .accessibilityLabel(model.stage == .whole ? "Take the whole print" : "Take a close-up")
            .identified("print.shutter")
            Spacer()
            Button("Merge") { model.merge(glare: glare) }
                .buttonStyle(ControlButtonStyle(tone: .overPhoto, pressed: model.guide?.next == nil && model.count >= 2, chip: true))
                .frame(minWidth: 84, minHeight: 60)
                .accessibilityLabel("End, and merge the close-ups")
                .disabled(model.stage != .closeUps || model.count < 2 || model.taking)
                .opacity(model.stage == .closeUps && model.count >= 2 ? 1 : 0)
                .identified("print.merge")
        }
        .frame(height: 76)
    }

    private var ready: Bool { (model.stage == .whole || model.stage == .closeUps) && !model.taking }
}

/// Over the camera's picture, the print's points where they are on the print: a ring for each still to take (the next
/// one filled, to bring into the ring in the middle; in yellow, one left out between points taken) and a small dot for
/// each taken. They are where the camera's picture was last found on the first photo, a few times a second: nothing
/// is drawn while it is not found. `place` turns a point of the frame as the sensor reads it (0 to 1 across and down)
/// into the view's own.
private struct PrintPoints: View {
    let guide: PrintGuide?
    let seen: PrintGuide.Found?
    let place: (CGPoint) -> CGPoint?

    var body: some View {
        Canvas { context, size in
            guard let guide, let seen, !guide.spots.isEmpty else { return }
            let next = guide.next, holes = Set(guide.holes)
            let all = CGRect(origin: .zero, size: size)
            func point(_ k: Int) -> CGPoint? {
                guard let p = seen.inPicture(guide.spots[k].at) else { return nil }
                return place(CGPoint(x: p.x, y: p.y))
            }
            for k in guide.spots.indices where k != next {
                guard let p = point(k), all.contains(p) else { continue }
                if guide.spots[k].taken {
                    context.fill(Path(ellipseIn: around(p, 8)), with: .color(Color.fg.opacity(0.7)))
                } else {
                    ring(context, around(p, 18), holes.contains(k) ? Color.warning : Color.fg.opacity(0.85), width: 1.5)
                }
            }
            if let middle = place(CGPoint(x: 0.5, y: 0.5)) {
                ring(context, around(middle, 44), Color.pick, width: 3.5)
            }
            if let next, let p = point(next) {
                // Off the picture: at its edge, on the way there.
                let inside = all.insetBy(dx: 20, dy: 20)
                let shown = CGPoint(x: min(max(p.x, inside.minX), inside.maxX), y: min(max(p.y, inside.minY), inside.maxY))
                let colour = holes.contains(next) ? Color.warning : Color.pick
                context.fill(Path(ellipseIn: around(shown, 22)), with: .color(.black.opacity(0.35)))
                context.fill(Path(ellipseIn: around(shown, all.contains(p) ? 18 : 12)), with: .color(colour))
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func around(_ middle: CGPoint, _ size: CGFloat) -> CGRect {
        CGRect(x: middle.x - size / 2, y: middle.y - size / 2, width: size, height: size)
    }

    /// A ring that shows over light and dark: black under the colour.
    private func ring(_ context: GraphicsContext, _ box: CGRect, _ colour: Color, width: CGFloat) {
        context.stroke(Path(ellipseIn: box), with: .color(.black.opacity(0.35)), lineWidth: width + 2)
        context.stroke(Path(ellipseIn: box), with: .color(colour), lineWidth: width)
    }
}

#if !targetEnvironment(simulator)
/// The camera's picture: its preview layer, a tap focusing there.
private struct PrintPreview: UIViewRepresentable {
    let layer: AVCaptureVideoPreviewLayer
    let tap: (CGPoint) -> Void

    final class Host: UIView {
        var shown: AVCaptureVideoPreviewLayer?
        var tap: ((CGPoint) -> Void)?

        override func layoutSubviews() {
            super.layoutSubviews()
            shown?.frame = bounds
        }

        @objc func tapped(_ g: UITapGestureRecognizer) { tap?(g.location(in: self)) }
    }

    func makeUIView(context: Context) -> Host {
        let v = Host()
        v.backgroundColor = .black
        v.addGestureRecognizer(UITapGestureRecognizer(target: v, action: #selector(Host.tapped(_:))))
        return v
    }

    func updateUIView(_ v: Host, context: Context) {
        v.tap = tap
        if v.shown !== layer {
            v.shown?.removeFromSuperlayer()
            v.layer.insertSublayer(layer, at: 0)
            v.shown = layer
            layer.frame = v.bounds
        }
        v.setNeedsLayout()
    }
}
#endif
