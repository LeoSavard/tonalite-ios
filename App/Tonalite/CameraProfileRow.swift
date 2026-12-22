// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// White balance's Profile (tonality-editor, web/src/lib/ui/sections/WhiteBalanceSection.svelte, its radiogroup "Camera
// profile"; its DESIGN.md §7, "Camera profiles"): the camera matrix, or the camera profile the RAW's file carries
// (`cameraProfile: "file"` in the edit), shown only where the file carries one, under the sliders, as on the web. For
// a photo on the server it is chosen and rendered as the server renders it (Develop's `CameraProfile`). A DNG opened
// on the phone is decoded by Core Image, which gives neither the camera's own RGB the profile is read over nor a way to
// put the profile in its matrix's place, so the row says so rather than offer a choice it would render wrongly.

import Develop
import SwiftUI

struct CameraProfileRow: View {
    let model: EditorModel

    var body: some View {
        if let name = model.fileProfileName, !model.isDeveloped {
            if model.canChooseCameraProfile {
                let fromFile = model.recipe.cameraProfile == EditRecipe.fileProfile
                Wrap {
                    Text("Profile").font(.subheadline).foregroundStyle(Color.fg2)
                    chip("Camera matrix", on: !fromFile, id: "profile.matrix") { model.setCameraProfile(fromFile: false) }
                    // The file's profile tapped again goes back to the camera matrix (a second tap turns it off).
                    chip("\(name) (from the file)", on: fromFile, id: "profile.file") {
                        model.setCameraProfile(fromFile: !fromFile)
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Camera profile")
                .padding(.vertical, 6)
            } else {
                Caption(text: "This file carries the camera profile “\(name)”. It renders for a photo on your server only: this iPhone’s RAW decoder doesn’t give the camera’s own colours the profile is read over.")
                    .accessibilityIdentifier("profile.unavailable")
                    .padding(.vertical, 6)
            }
        }
    }

    private func chip(_ name: String, on: Bool, id: String, choose: @escaping () -> Void) -> some View {
        Button(name, action: choose)
            .chip(pressed: on)
            .accessibilityAddTraits(on ? .isSelected : [])
            .accessibilityIdentifier(id)
    }
}
