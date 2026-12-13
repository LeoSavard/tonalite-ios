// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Photo mode (docs/PHOTO-MODE.md). It has no web counterpart. The shutter keeps the sensor's whole mosaic as a DNG
// (Capture's StillCamera, Still's ShotWriter): with Depth, the LiDAR's map inside it; with Three cameras, the ultra
// wide's and telephoto's frames of the same moment beside it. A shot is a folder under Documents/Shots, which the
// Files app shows; the thumbnail opens the main camera's DNG in the editor. The simulator, which has no camera, takes
// a made-up chart instead (Still's TestChart), so that dev/crawl walks photo mode to the editor.

import AVFoundation
import Capture
import ImageIO
import Still
import SwiftUI

/// Photo mode's choices, kept in the app's defaults.
enum PhotoOptions {
    static let threeCamerasKey = "photo.threeCameras"
    static let depthKey = "photo.depth"
}

@MainActor
@Observable
final class PhotoModel {
    enum State: Equatable { case starting, ready, taking, failed(String) }

    struct LastShot {
        let folder: URL
        let shot: Shot
        var main: URL { folder.appendingPathComponent(shot.cameras.first { $0.name == "main" }?.file ?? shot.cameras[0].file) }
    }

    var state = State.starting
    var layer: AVCaptureVideoPreviewLayer?
    /// What runs: the cameras and how the depth is taken.
    var summary = ""
    /// What the camera could not do, and why.
    var notes: [String] = []
    var last: LastShot?
    var thumbnail: UIImage?
    var problem: String?
    private var camera: StillCamera?
    private var rotation: AVCaptureDevice.RotationCoordinator?
    private var rotationWatch: NSKeyValueObservation?

    /// Documents/Shots: a folder a shot.
    static var root: URL {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = documents.appendingPathComponent("Shots", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static let stamp: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f
    }()

    /// A new shot's folder, named by when it is taken.
    static func newFolder(_ date: Date) -> URL {
        let base = "shot-" + stamp.string(from: date)
        var url = root.appendingPathComponent(base, isDirectory: true)
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = root.appendingPathComponent("\(base)-\(n)", isDirectory: true)
            n += 1
        }
        return url
    }

    func start(threeCameras: Bool, depth: Bool) {
        state = .starting
        notes = []
        #if targetEnvironment(simulator)
        summary = "Stand-in camera: a made-up chart" + (threeCameras ? ", three cameras" : "") + (depth ? ", with depth" : "")
        state = .ready
        #else
        // Not a closure made here: it would be the main actor's, and the camera calls it from its own queue.
        let cam = StillCamera(options: .init(threeCameras: threeCameras, depth: depth), say: PhotoModel.log)
        Task {
            do {
                try await Task.detached(priority: .userInitiated) { try cam.open() }.value
                camera = cam
                let layer = cam.previewLayer()
                layer.videoGravity = .resizeAspect
                if let device = cam.shownDevice {
                    let r = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: layer)
                    rotation = r
                    layer.connection?.videoRotationAngle = r.videoRotationAngleForHorizonLevelPreview
                    rotationWatch = r.observe(\.videoRotationAngleForHorizonLevelPreview) { [weak self] r, _ in
                        let angle = r.videoRotationAngleForHorizonLevelPreview
                        Task { @MainActor in self?.layer?.connection?.videoRotationAngle = angle }
                    }
                }
                self.layer = layer
                let names = cam.cameras.map(\.label).joined(separator: ", ")
                summary = names + (cam.depthWay == .none ? "" : ", depth " + Self.depthLabel(cam.depthWay))
                notes = cam.notes
                state = .ready
            } catch {
                state = .failed((error as NSError).localizedDescription)
            }
        }
        #endif
    }

    /// What the camera says, into the app's log; from any queue.
    nonisolated static func log(_ line: String) { Takes.shared.say(line) }

    private static func depthLabel(_ way: StillCamera.DepthWay) -> String {
        switch way {
        case .throughLidarCamera: "through the LiDAR camera"
        case .beside: "beside"
        case .after: "just after"
        case .none: "none"
        }
    }

    func stop() {
        rotationWatch = nil
        rotation = nil
        layer = nil
        guard let cam = camera else { return }
        camera = nil
        Task.detached { cam.close() }
    }

    func shutter(threeCameras: Bool, depth: Bool) {
        guard state == .ready else { return }
        state = .taking
        problem = nil
        let date = Date()
        let folder = Self.newFolder(date)
        #if targetEnvironment(simulator)
        let work: @Sendable () throws -> Shot = {
            try TestChart.shot(into: folder, date: date, threeCameras: threeCameras, depth: depth)
        }
        #else
        guard let cam = camera else { return }
        let work: @Sendable () throws -> Shot = { try cam.take(into: folder, date: date) }
        #endif
        Task {
            do {
                let shot = try await Task.detached(priority: .userInitiated, operation: work).value
                let taken = LastShot(folder: folder, shot: shot)
                last = taken
                Takes.shared.say("shot: \(folder.lastPathComponent), " + shot.cameras.map(\.name).joined(separator: ", ")
                                 + (shot.depth == nil ? "" : ", depth") + (shot.notes.isEmpty ? "" : "; " + shot.notes.joined(separator: "; ")))
                thumbnail = await Task.detached(priority: .utility) { Self.thumbnail(taken.main) }.value
            } catch {
                problem = (error as NSError).localizedDescription
                try? FileManager.default.removeItem(at: folder)
            }
            state = .ready
        }
    }

    /// The DNG's own preview, turned as the phone was held.
    nonisolated static func thumbnail(_ url: URL) -> UIImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: 240,
              ] as CFDictionary) else { return nil }
        return UIImage(cgImage: image)
    }

    func focus(atLayerPoint p: CGPoint) {
        guard let layer, let cam = camera else { return }
        let point = layer.captureDevicePointConverted(fromLayerPoint: p)
        Task.detached { cam.focus(at: point) }
    }
}

/// Photo mode, full screen.
struct PhotoModeView: View {
    @Binding var mode: CameraMode
    /// Opens a DNG in the editor (the camera closes).
    let edit: (URL) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(PhotoOptions.threeCamerasKey) private var threeCameras = false
    @AppStorage(PhotoOptions.depthKey) private var depth = true
    @State private var model = PhotoModel()

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 8) {
                Button { dismiss() } label: {
                    Label("Close the camera", systemImage: "chevron.backward").labelStyle(.iconOnly)
                        .font(.system(size: 20, weight: .semibold)).frame(width: 44, height: 44)
                }
                .accessibilityIdentifier("camera.close")
                Spacer()
                // A chip lit is on; a tap again turns it off.
                chip("Three cameras", on: threeCameras) { threeCameras.toggle() }
                    .accessibilityIdentifier("photo.threeCameras")
                chip("Depth", on: depth) { depth.toggle() }
                    .accessibilityIdentifier("photo.depth")
            }
            picture
            VStack(spacing: 4) {
                Text(model.summary).font(.footnote).foregroundStyle(Color.fg2)
                ForEach(model.notes, id: \.self) { Text($0).font(.caption).foregroundStyle(Color.muted) }
                if let problem = model.problem { Text(problem).font(.caption).foregroundStyle(Color.danger) }
            }
            .multilineTextAlignment(.center)
            Spacer(minLength: 0)
            HStack {
                lastShot
                Spacer()
                shutter
                Spacer()
                Button { mode = .video } label: {
                    Label("Video", systemImage: "video").labelStyle(.iconOnly)
                        .font(.system(size: 20, weight: .medium)).frame(width: 60, height: 60)
                }
                .accessibilityLabel("Video mode")
                .accessibilityIdentifier("camera.mode.video")
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.ground)
        .foregroundStyle(Color.fg)
        .onAppear { model.start(threeCameras: threeCameras, depth: depth) }
        .onDisappear { model.stop() }
        .onChange(of: threeCameras) { restart() }
        .onChange(of: depth) { restart() }
        .onChange(of: scenePhase) {
            if scenePhase == .background { model.stop() }
            if scenePhase == .active, model.layer == nil, model.state != .starting { restart() }
        }
    }

    private func restart() {
        model.stop()
        model.start(threeCameras: threeCameras, depth: depth)
    }

    private var picture: some View {
        ZStack {
            Color.black
            if let layer = model.layer {
                PhotoPreview(layer: layer) { model.focus(atLayerPoint: $0) }
            }
            #if targetEnvironment(simulator)
            if let thumb = model.thumbnail {
                Image(uiImage: thumb).resizable().scaledToFit().opacity(0.6)
                    .accessibilityLabel("The last shot")
            } else {
                Text("This simulator has no camera: the shutter takes a made-up chart.")
                    .font(.subheadline).foregroundStyle(Color.fg2).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true).padding(16)
            }
            #endif
            switch model.state {
            case .starting: ProgressView("Starting the camera…").tint(Color.fg).foregroundStyle(Color.fg)
            case .failed(let why): Text(why).font(.subheadline).foregroundStyle(Color.danger).multilineTextAlignment(.center).padding(16)
            case .taking: ProgressView().tint(Color.fg)
            case .ready: EmptyView()
            }
        }
        .aspectRatio(3 / 4, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous))
    }

    private var shutter: some View {
        Button { model.shutter(threeCameras: threeCameras, depth: depth) } label: {
            Circle().fill(Color.fg).frame(width: 64, height: 64)
                .overlay(Circle().stroke(Color.fg, lineWidth: 3).padding(-6))
                .opacity(model.state == .ready ? 1 : 0.4)
        }
        .disabled(model.state != .ready)
        .accessibilityLabel("Take a photo")
        .accessibilityIdentifier("camera.shutter")
    }

    @ViewBuilder private var lastShot: some View {
        if let last = model.last {
            Button { edit(last.main) } label: {
                Group {
                    if let thumb = model.thumbnail {
                        Image(uiImage: thumb).resizable().scaledToFill()
                    } else {
                        Color.raised
                    }
                }
                .frame(width: 60, height: 60)
                .clipShape(RoundedRectangle(cornerRadius: Metrics.controlRadius, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: Metrics.controlRadius, style: .continuous).stroke(Color.line))
            }
            .accessibilityLabel("Edit the last photo")
            .accessibilityIdentifier("photo.last")
        } else {
            Color.clear.frame(width: 60, height: 60)
        }
    }

    private func chip(_ title: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(title).padding(.horizontal, 10) }
            .buttonStyle(ControlButtonStyle(tone: .panel, pressed: on, chip: true)) // the app's (Capture has one too)
            .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// The camera's picture: its preview layer, a tap focusing and exposing there.
private struct PhotoPreview: UIViewRepresentable {
    let layer: AVCaptureVideoPreviewLayer
    let tap: (CGPoint) -> Void

    final class Host: UIView {
        var shown: CALayer?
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
        guard v.shown !== layer else { return }
        v.shown?.removeFromSuperlayer()
        v.layer.addSublayer(layer)
        v.shown = layer
        layer.frame = v.bounds
    }
}
