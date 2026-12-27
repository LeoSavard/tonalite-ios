// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The photo camera's settings (the owner, 2026-12-27: "a settings page accessible through the camera that exposes the
// settings specific to the photo camera, and remove those settings from the settings page the video camera uses"):
// from the gear on the photo camera's picture, and from Settings. What the screen itself sets (the flash, the lens,
// the mode) stays on the screen. No web file: the web editor has no camera.

import Capture
import SwiftUI

struct PhotoSettingsView: View {
    @AppStorage(PhotoOptions.fastFlashKey) private var fastFlash = false
    @AppStorage(HardwareButton.key) private var hardwareButton = true

    var body: some View {
        Form {
            Group {
                flash
                if HardwareButton.present { button }
            }
            .listRowBackground(Color.panel)
        }
        .scrollContentBackground(.hidden)
        .background(Color.ground)
        .navigationTitle("Photo camera")
        .navigationBarTitleDisplayMode(.inline)
    }

    /// Fast flash (docs/PHOTO-MODE.md, "Fast flash"): off unless set. Its words say what was measured, for a person to
    /// choose by (the owner, 2026-12-27: "room to add an explanation for the research we did").
    private var flash: some View {
        Section {
            Toggle("Fast flash", isOn: $fastFlash)
                .identified("photo.fastFlash")
        } header: {
            Text("Flash")
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                Hint("A light stays on your subject while the flash is ready. The photo is taken about one second after the shutter, not three.",
                     more: "Before its flash fires, the iPhone lights the scene, measures it and focuses. In the dark this takes two to three seconds. It takes about one when the camera is already in the iPhone’s own photo mode and a light lets it see the subject. Either one alone saves little.")
                Text("With the flash On, and on Auto once the room is dark, the camera stays in that mode and lights the bulb. Tap the bulb to put the light out: the photo is slower again.")
                Text("Meanwhile the picture on the screen is the iPhone’s own, without Tonalité’s colours or scope, and the shutter and ISO are the camera’s. The light uses battery and warms the phone.")
                Text("Off, the flash works as before: nothing changes on the screen, and the bulb lights only when tapped.")
            }
            .font(.footnote).foregroundStyle(Color.fg2)
        }
    }

    private var button: some View {
        Section {
            Toggle("Camera Control", isOn: $hardwareButton)
                .identified("photo.hardwareButton")
            Hint("The button on the phone’s side sets exposure and focus; pressed, it is the shutter.",
                 more: "The volume buttons are the shutter too. It is the video camera’s setting as well. A change here counts from the next time the camera opens.")
        }
    }
}
