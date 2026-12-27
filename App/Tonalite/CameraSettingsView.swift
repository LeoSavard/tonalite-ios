// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Settings → Camera: what a person sets for the camera, from Tonalité NLE's OpenGateLab (its Settings.swift, the part
// shown from the camera screen), in its words. The lab's settings stay with the test app (docs/ONE-APP.md). From the
// camera screen (`inCamera`) the same page, without what the screen itself sets; the screen gives it its Done.

import Capture
import RawIngest
import SwiftUI
import Video

struct CameraSettingsView: View {
    @ObservedObject private var store = CameraSettings.store
    @Bindable private var settings = AppSettings.shared
    var inCamera = false
    @State private var rules = SendRules.saved
    @AppStorage(HardwareButton.key) private var hardwareButton = true
    @AppStorage(PhotoOptions.fastFlashKey) private var fastFlash = false

    var body: some View {
        Form {
            Group {
                recording
                developed
                if !inCamera { sending }
                flashSection
                if HardwareButton.present { button }
                Section {
                    Button("Reset to defaults", role: .destructive) { (store.record, hardwareButton) = (RecordSettings(), true) }
                        .identified("camera.reset")
                }
            }
            .listRowBackground(Color.panel)
        }
        .scrollContentBackground(.hidden)
        .background(Color.ground)
        .navigationTitle("Camera")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: rules) { _, new in SendRules.saved = new }
    }

    private var recording: some View {
        Section {
            Picker("Record", selection: $store.record.capture) {
                Text("the mosaic").tag(CaptureStage.mosaic); Text("developed").tag(CaptureStage.developed)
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
            }
            if store.record.capture == .mosaic {
                Picker("Mosaic rate", selection: $store.record.mosaicBitsPerSecond) {
                    ForEach([10, 20, 30, 50, 75, 100, 150, 200, 250, 300, 400, 600], id: \.self) { Text("\($0) Mbit/s").tag($0 * 1_000_000) }
                }
                Text(String(format: "%.1f MB a frame, %.0f MB a minute",
                            Double(store.record.mosaicBitsPerSecond) / 8e6 / Double(store.record.fps),
                            Double(store.record.mosaicBitsPerSecond) * 60 / 8e6))
                    .font(.footnote).foregroundStyle(Color.fg2)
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
            // What explains what is chosen (docs/UX-REVIEW.md, "Words"); the rest behind the glyph.
            VStack(alignment: .leading, spacing: 6) {
                if store.record.capture == .mosaic {
                    Hint("The mosaic: the sensor’s frames as they come, developed afterwards.",
                         more: "Little work for the phone, so it keeps up when hot. Develop it in Takes or on your server. As a grey picture, any player shows it, in black and white. Half size beside it: a developed picture at once, too.")
                } else {
                    Hint("Developed: the picture is made while recording. A hot phone may not keep up.",
                         more: "At full size, a hot phone cannot sustain 30 frames a second. Half size is one light pass.")
                }
                if store.record.depth == .lidar {
                    Text("LiDAR: depth maps beside the take, if the phone runs that camera with yours.")
                }
            }
            .font(.footnote).foregroundStyle(Color.fg2)
        }
    }

    /// Fast flash (docs/PHOTO-MODE.md, "Fast flash"): off unless set (the owner, 2026-12-27).
    private var flashSection: some View {
        Section {
            Toggle("Fast flash", isOn: $fastFlash)
                .identified("camera.fastFlash")
            Hint("With the flash on, the photo is taken sooner after the shutter.",
                 more: "The camera is kept ready for the flash while it is on. The picture on the screen is then the iPhone’s own, without Tonalité’s colours or scope, and the shutter and ISO are the camera’s. On Auto, only once the room is dark enough for the flash.")
        }
    }

    private var button: some View {
        Section {
            Toggle("Camera Control", isOn: $hardwareButton)
                .identified("camera.hardwareButton")
            Hint("The button on the phone’s side sets exposure and focus; pressed, it is the shutter.",
                 more: "The volume buttons are the shutter too. A change here counts from the next time the camera opens.")
        }
    }

    private var sending: some View {
        Section {
            Toggle("Send by itself", isOn: $rules.automatic)
                .identified("camera.send.automatic")
            if rules.automatic {
                Picker("When", selection: $rules.when) {
                    ForEach(SendRules.When.allCases) { Text($0.label).tag($0) }
                }
            }
        } header: {
            Text("Sending to your server")
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                if rules.automatic {
                    Hint("Each take goes by itself once the camera closes, as the rule allows.",
                         more: "It goes whenever the app is open, too. The rule is on Wi-Fi, on Wi-Fi with the phone on its charger, or on any network, mobile data too.")
                } else {
                    Hint("Takes go to your server only when you send them, from Takes.",
                         more: "On, each take goes by itself once the camera closes and whenever the app is open: on Wi-Fi, unless you choose otherwise.")
                }
                Text("Nothing is sent until a server that takes footage is paired (Settings → Your server).")
            }
            .font(.footnote).foregroundStyle(Color.fg2)
        }
    }

    /// What Develop asks each time, too (DevelopSheet.swift).
    private var developed: some View {
        Section {
            Picker("Develop", selection: $settings.developWhere) {
                ForEach(AppSettings.DevelopWhere.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .identified("camera.developWhere")
            DevelopOptions()
        } header: {
            Text("Developing")
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                Text("A take is recorded, then developed into a film. Develop shows these too.")
                if settings.developWhere == .server {
                    Text("Your server develops a take once it has it, and sends the film back.")
                }
            }
            .font(.footnote).foregroundStyle(Color.fg2)
        }
    }
}
