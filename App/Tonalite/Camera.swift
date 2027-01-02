// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The camera (docs/ONE-APP.md, step 6). It has no web counterpart: its screens are native, built by the rules the owner
// gave OpenGateLab (designed for the worst case: the phone hot, on its charger, a long take). The button at the bottom
// right of Recent opens it in the mode last used; holding the button chooses Photo or Video. Video mode is Capture's
// camera screen (from Tonalité NLE's OpenGateLab): it records the sensor's mosaic into a take under Documents/Takes,
// which the Files app shows (On My iPhone, Tonalité), and Takes develops and sends. Photo mode keeps the sensor's
// mosaic of one moment as a DNG, the LiDAR's depth inside it (PhotoCamera.swift, docs/PHOTO-MODE.md).

import AVKit
import Capture
import QuartzCore
import SwiftUI
import Video

enum CameraMode: String, CaseIterable, Identifiable {
    case photo, video

    var id: String { rawValue }
    var label: String { self == .photo ? "Photo" : "Video" }
    var systemImage: String { self == .photo ? "camera" : "video" }
    static let key = "camera.mode"
}

extension Diagnostics {
    /// For the diary's lines of the app coming and going: the cameras not let go of, "" where there is none.
    static var openCameras: String {
        let open = CameraHandover.open
        return open == 0 ? "" : "; \(open == 1 ? "a camera is" : "\(open) cameras are") open"
    }
}

/// Where the camera's takes go, and what it says while it runs: Capture's `CameraHost`, kept by the app. A camera
/// session's part of what was said goes into its folder as `log.txt`, as OpenGateLab keeps it.
final class Takes: CameraHost, @unchecked Sendable {
    static let shared = Takes()

    /// Takes, a run folder for each time the camera opens, a take folder for each take in it: on the drive while it is
    /// there, else on the phone (Storage.swift).
    var root: URL { Storage.shared.folder("Takes") }
    /// Every Takes folder, the drive's first; and those other than the one written to.
    var roots: [URL] { Storage.shared.folders("Takes") }
    var others: [URL] { roots.filter { $0.standardizedFileURL != root.standardizedFileURL } }
    private let lock = NSLock()
    private var log = ""

    private init() {}

    /// Where the queue of takes to send keeps its place (FootageQueue): beside the app's other state, not in Files.
    static var queueState: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        return support.appendingPathComponent("footage-queue.json")
    }

    private static let stamp: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f
    }()

    func say(_ s: String) {
        let line = String(format: "%.3f", CACurrentMediaTime().truncatingRemainder(dividingBy: 1000)) + " " + s + "\n"
        #if DEBUG
        print(line, terminator: "")
        #endif
        lock.withLock { log += line }
        // And into the app's diary, kept whatever happens next (Diagnostics.swift).
        Diagnostics.note(s)
    }

    func runFolder(_ what: String, in parent: URL?) throws -> URL {
        let name = String(what.map { $0.isLetter || $0.isNumber || $0 == "-" ? $0 : "-" })
        let dir = (parent ?? root).appendingPathComponent("run-\(Self.stamp.string(from: Date()))-\(name)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// The app came back, or went: a develop stopped in the background goes on from its checkpoint (Capture's
    /// Develop.swift). Here so that the app's other files need not import Capture, whose style has names of its own.
    @MainActor static func scene(active: Bool) {
        DevelopQueue.shared.scene(active: active)
        guard active else { return }
        Storage.shared.refresh()
        DevelopQueue.shared.resume(in: shared.root)
        // Takes go by themselves, if the person turned it on (Settings → Camera) and the rule allows.
        _ = Conditions.shared
        Task { await TakesModel.shared.sendIfAllowed() }
    }

    /// The paths of the takes being developed, or asked for.
    @MainActor static var developing: Set<String> { Set((DevelopQueue.shared.asked + [DevelopQueue.shared.current].compactMap { $0 }).map(\.standardizedFileURL.path)) }

    /// The names of what the phone develops of a take (Capture's `MosaicDevelop.filmNames`): the video editor's
    /// footage. Here so that the editor need not import Capture.
    static var filmNames: [String] { MosaicDevelop.filmNames }

    /// One camera session at a time: what was said before it is let go.
    func beginSession() -> Int {
        lock.withLock { log = "" }
        return 0
    }

    func endSession(log folder: URL?, from mark: Int) {
        if let folder { writeLog(to: folder, from: mark) }
    }

    func writeLog(to folder: URL, from mark: Int) {
        let text = lock.withLock { String(decoding: log.utf8.dropFirst(mark), as: UTF8.self) }
        try? text.write(to: folder.appendingPathComponent("log.txt"), atomically: true, encoding: .utf8)
    }
}

/// The camera's settings (Settings → Camera), one store for the app, kept in its defaults.
@MainActor
enum CameraSettings {
    static let store = SettingsStore()
}

/// The camera, full screen, in the mode chosen.
struct CameraCover: View {
    @Binding var mode: CameraMode
    /// Opens a photo just taken in the editor.
    let edit: (URL) -> Void

    var body: some View {
        // In one place whichever the camera is: the phone's own test stands over both (PhoneTestView.swift).
        ZStack { camera }.phoneTestHost("camera")
            // What merges behind it, or not until it is closed (MergeQueue.swift).
            .onAppear { MergeQueue.shared.camera(open: true) }
            .onDisappear { MergeQueue.shared.camera(open: false) }
    }

    @ViewBuilder private var camera: some View {
        switch mode {
        case .video:
            #if targetEnvironment(simulator)
            if ProcessInfo.processInfo.arguments.contains("-TonaliteVideoScreen") {
                // The real screen, with no camera behind it: its layout, for a test.
                CameraView(lab: Takes.shared, controlsOnLeft: AppSettings.shared.hand == .left, onPhoto: { mode = .photo }, settingsSheet: { AnyView(CameraSettingsView(inCamera: true)) })
                    .environmentObject(CameraSettings.store)
            } else {
                StandInCamera(onPhoto: { mode = .photo })
            }
            #else
            CameraView(lab: Takes.shared, controlsOnLeft: AppSettings.shared.hand == .left, onPhoto: { mode = .photo }, settingsSheet: { AnyView(CameraSettingsView(inCamera: true)) })
                .environmentObject(CameraSettings.store)
            #endif
        case .photo:
            PhotoModeView(mode: $mode, edit: edit)
        }
    }
}

/// The camera button, at the bottom right of Recent: a tap opens the camera in the mode last used, holding it chooses.
struct CameraButton: View {
    @Binding var mode: CameraMode
    let open: () -> Void

    var body: some View {
        Menu {
            ForEach(CameraMode.allCases) { m in
                Button { mode = m; open() } label: { Label(m.label, systemImage: m.systemImage) }
                    .identified("camera.mode.\(m.rawValue)")
            }
        } label: {
            Image(systemName: mode.systemImage)
                .font(.title2.weight(.medium))
                .foregroundStyle(Color.ground)
                .frame(width: 60, height: 60)
                .background(Color.fg, in: Circle())
                .shadow(color: .black.opacity(0.3), radius: 6, y: 2)
        } primaryAction: {
            open()
        }
        .accessibilityLabel("Camera, \(mode.label.lowercased())")
        .accessibilityHint("Opens the camera. Hold to choose photo or video.")
        .identified("camera.open")
    }
}

#if targetEnvironment(simulator)
/// The simulator's camera, which has none: it plays a recorded take, and Record puts a copy of it where the camera puts
/// a take, as if just recorded, so that Takes, the develop and sending can be walked (dev/crawl; docs/CRAWL.md). The
/// take is given with `-TonaliteStandInTake <take folder>`; dev/crawl makes one (take-develop's `synthetic`, with a
/// tone for its sound: `mosaic-take --sound`). The copy is the whole folder, its movie's sound with it, as the
/// camera's take has the microphone's: the develop keeps it in the clip (the timeline's meter, the clip's waveform).
private struct StandInCamera: View {
    let onPhoto: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var player: AVPlayer?
    @State private var run: URL?
    @State private var recorded: [String] = []
    @State private var problem: String?
    @State private var mark = 0

    private var source: URL? {
        let arguments = ProcessInfo.processInfo.arguments
        return arguments.firstIndex(of: "-TonaliteStandInTake").flatMap {
            $0 + 1 < arguments.count ? URL(fileURLWithPath: arguments[$0 + 1], isDirectory: true) : nil
        }
    }

    var body: some View {
        VStack(spacing: 12) {
            ZStack {
                Color.black
                if let player {
                    VideoPlayer(player: player).disabled(true)
                } else {
                    Text(source == nil ? "This simulator has no camera. dev/crawl gives it a recorded take to play." : "The recorded take can’t be played.")
                        .font(.subheadline).foregroundStyle(Color.fg2).multilineTextAlignment(.center).padding(16)
                }
            }
            .aspectRatio(4 / 3, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous))
            Text("Stand-in camera").font(.caption).foregroundStyle(Color.fg2)
            if let problem { Text(problem).font(.caption).foregroundStyle(Color.danger) }
            if let last = recorded.last {
                Text("Recorded \(last)").font(.subheadline).foregroundStyle(Color.fg)
                    .identified("camera.recorded")
            }
            Spacer()
            HStack {
                Color.clear.frame(width: 44, height: 44)
                Spacer()
                Button { record() } label: {
                    Circle().fill(Color.danger).frame(width: 64, height: 64)
                        .overlay(Circle().stroke(Color.fg, lineWidth: 3).padding(-6))
                }
                .accessibilityLabel("Record")
                .identified("camera.record")
                .disabled(source == nil)
                Spacer()
                Button {
                    Takes.shared.endSession(log: run, from: mark)
                    onPhoto()
                } label: {
                    Label("Photo", systemImage: "camera").labelStyle(.iconOnly).font(.system(size: 20, weight: .medium)).frame(width: 44, height: 44)
                }
                .accessibilityLabel("Photo mode")
                .identified("camera.mode.photo")
            }
        }
        .padding(16)
        .padding(.top, 32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .topLeading) {
            Button { close() } label: {
                Label("Close the camera", systemImage: "chevron.backward").labelStyle(.iconOnly)
                    .font(.system(size: 20, weight: .semibold)).frame(width: 44, height: 44)
            }
            .padding(.leading, 16)
        }
        .background(Color.ground)
        .foregroundStyle(Color.fg)
        .onAppear {
            mark = Takes.shared.beginSession()
            guard let source else { return }
            let movie = MosaicLayout.movieURL(source)
            guard FileManager.default.fileExists(atPath: movie.path) else { return }
            let p = AVPlayer(playerItem: AVPlayerItem(asset: MovieInfo.asset(movie)))
            p.isMuted = true
            p.play()
            player = p
        }
        .onDisappear { player?.pause() }
    }

    /// A copy of the recorded take, as the camera writes one: `run-…/take-NN`, its movie named by now.
    private func record() {
        guard let source else { return }
        do {
            let dir = try run ?? Takes.shared.runFolder("camera-stand-in", in: nil)
            run = dir
            let take = dir.appendingPathComponent(String(format: "take-%02d", recorded.count + 1), isDirectory: true)
            try FileManager.default.copyItem(at: source, to: take)
            var layout = try MosaicLayout.read(take)
            let old = layout.movieURL(take)
            layout.movie = MosaicLayout.movieName(recordedAt: Date())
            try FileManager.default.moveItem(at: old, to: layout.movieURL(take))
            try layout.write(take)
            Takes.shared.say("stand-in: \(source.lastPathComponent) → \(dir.lastPathComponent)/\(take.lastPathComponent)")
            recorded.append(take.lastPathComponent)
        } catch {
            problem = "\(error)"
        }
    }

    private func close() {
        Takes.shared.endSession(log: run, from: mark)
        dismiss()
    }
}
#endif
