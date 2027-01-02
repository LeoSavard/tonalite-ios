// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios

import AVFAudio
import Capture
import Decode
import Develop
import Stitch
import SwiftUI

/// iOS hands over a background download's end here, when it ended while the app was away (ServerJobs.swift).
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        guard identifier == ServerJobs.sessionID else { return completionHandler() }
        ServerJobs.Downloads.backgroundCompletion = completionHandler
        ServerJobs.shared.wakeSession()
    }
}

@main
struct TonaliteApp: App {
    #if DEBUG
    // First, before a property below reads a setting: a stand-in library's settings (Storage.swift).
    private let standIn: Void = StandInLibrary.begin()
    #endif
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @Bindable private var server = YourServer.shared
    @Environment(\.scenePhase) private var phase
    /// The credits, on the first start and once after an update that changes them (CreditsView.swift), over whatever
    /// the app opens on, as the web's root layout shows /credits.
    @State private var credits = false

    init() {
        // First: the diary, and what writes into it if the app stops (Diagnostics.swift).
        Diagnostics.shared.begin()
        // The camera's choices, where the app was stopped in its own test of it (PhoneTestRun.swift); before what follows.
        PhoneTestRun.putBack()
        // The camera opens on a photo, not on the panorama it was left in, after the app starts again (the owner,
        // 2026-12-24). Turned on, Panorama stays on until then.
        UserDefaults.standard.removeObject(forKey: PanoramaOptions.onKey)
        // And with the main lens, as Apple's camera opens.
        UserDefaults.standard.removeObject(forKey: PhotoOptions.lensKey)
        // Black and white's spectra, fitted once in the background, so the first photo turned black and white
        // doesn't wait for them.
        Task.detached(priority: .utility) { Spectral.prepare() }
        // How the panoramas merged before their files said it lie around the camera, noted while their folders are
        // there (FileSurround.swift).
        let shots = Storage.shared.folders("Shots")
        Task.detached(priority: .utility) { FileSurround.noteMerges(in: shots) }
        // A film's sound plays with the ring switch on silent, as in Photos: without a word here iOS takes the app's
        // sound for a game's and the switch mutes every clip and timeline (the owner heard none, 2026-12-18). Nothing
        // sounds, and no music stops, until something plays. The camera sets its own while it records.
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        // What the develop after a take says goes with what the camera says (Camera.swift).
        DevelopQueue.shared.log = { Takes.shared.say($0) }
        // A develop under way keeps the screen on while the app is in front (the owner, 2026-12-19).
        DevelopQueue.shared.onRunning = { running in Task { @MainActor in ScreenAwake.set("develop", running) } }
        // Each take's film is there as it is made, not when the last of them is.
        DevelopQueue.shared.onTake = { _ in Task { @MainActor in await TakesModel.shared.refresh() } }
        // The cameras' entries learned from the Adobe DNGs opened on this device (docs/DESIGN.md, "A file that is
        // not a DNG"): a camera's own RAW files are then read by the phone's decode, as the server reads them.
        if let support = try? FileManager.default
            .url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true) {
            RawCameras.keepLearned(in: support.appendingPathComponent("Cameras", isDirectory: true))
        }
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                // A photo shared from another app (a file), or the editor's pairing QR code, read by the camera:
                // `tonalite://pair?server=…&code=…`.
                .onOpenURL { url in
                    if !SharedInbox.shared.take(url) { _ = server.open(url) }
                }
                .sheet(isPresented: Binding(get: { server.offered != nil }, set: { if !$0 { server.offered = nil } })) {
                    if let link = server.offered { PairSheet(link: link) }
                }
                .sheet(isPresented: $credits, onDismiss: CreditsAtStart.seen) { StartupCredits() }
                // What the paired server offers, asked as the app opens and as it comes back: the screens that
                // depend on it (Videos' From your server, the photo library, Takes' Send) waited for Settings →
                // Your server → Check again before (the owner's report, 2026-12-16).
                .task {
                    if CreditsAtStart.due { credits = true }
                    await server.refreshIfStale()
                    // Every timeline, both ways, with the server (TimelineSync.swift), then its changes as they
                    // happen, from the server's event stream while the app is in front.
                    if phase != .background {
                        TimelineSync.shared.setActive(true)
                        // The saves to server photos kept while the server couldn't be reached (EditSaveQueue.swift).
                        EditSaveQueue.shared.setActive(true)
                    }
                    await TimelineSync.shared.syncAll()
                    TimelineSync.shared.listen()
                }
                .onChange(of: phase) { _, now in
                    Diagnostics.shared.scene(active: now == .active, background: now == .background)
                    MergeLeave.app(away: now == .background)
                    MergeQueue.shared.app(now)
                    if now == .active {
                        PanoramaSender.shared.resume()
                        FolderSender.shared.resumeIfInterrupted()
                    }
                    if now == .active {
                        TimelineSync.shared.setActive(true)
                        EditSaveQueue.shared.setActive(true)
                        Task {
                            await server.refreshIfStale()
                            await TimelineSync.shared.syncAll()
                            // Only while still in front (`listen` asks).
                            TimelineSync.shared.listen()
                        }
                    } else if now == .background {
                        TimelineSync.shared.setActive(false)
                        EditSaveQueue.shared.setActive(false)
                    }
                }
        }
    }
}
