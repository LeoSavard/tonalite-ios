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

    var body: some View {
        Form {
            Group {
                recording
                developed
                if !inCamera { sending }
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
            Text("""
                The mosaic: the sensor's frames packed and encoded as they come, little work for the phone, so it \
                keeps up when hot; developed afterwards, in Takes or on your server. Developed: the picture made \
                while recording, which a hot phone cannot sustain at full size at 30 fps; at half size it is one \
                light pass. Half size beside the mosaic: both at once, the picture at half size beside the mosaic, \
                which stays to be developed again. The mosaic as a grey picture: every sensel where the sensor has \
                it, a black-and-white movie any player shows, developed in colour as the four planes are. 400 Mbit/s \
                is 3 GB a minute. Depth: the LiDAR scanner's maps beside the take, if the phone lets its camera run \
                beside the one that records.
                """)
        }
    }

    private var button: some View {
        Section {
            Toggle("Camera Control", isOn: $hardwareButton)
                .identified("camera.hardwareButton")
        } footer: {
            Text("The button on the phone's side sets exposure and focus; pressed, it is the shutter, as the volume buttons are. Changed, it counts from the next time the camera opens.")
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
            Text("""
                Off, takes go to your server only when you send them, from Takes. On, each take goes by itself once the \
                camera closes and whenever the app is open and the rule allows: on Wi-Fi (the default); on Wi-Fi with \
                the phone on its charger; or on any network, mobile data too. Nothing is sent until a server is paired \
                (Settings → Your server) and takes footage.
                """)
        }
    }

    private var developed: some View {
        Section {
            Picker("Develop", selection: $settings.developWhere) {
                ForEach(AppSettings.DevelopWhere.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .identified("camera.developWhere")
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
            Text("""
                What Develop writes in Takes (and what is recorded with Record: developed). Half: one pixel for each \
                2 × 2 block of the sensor, nothing demosaiced, several times less work. Reconstruct highlights: \
                Tonalité's, as at full size; off, a clipped highlight is white. Grey: every sensel a pixel of grey, \
                times its colour's correction; where the subject has colour, the sensor's pattern shows. Combined: \
                the grey given the half size's colour. Frames at once: fewer when the phone is hot; the movie is the \
                same. Deleting the mosaic saves space on the phone; the take can then not be developed again, or \
                sent to your server. Develop: on this iPhone as these settings say; on your server once it has the \
                take, full or half size as chosen here, the film brought back beside the mosaic; or asked each time.
                """)
        }
    }
}
