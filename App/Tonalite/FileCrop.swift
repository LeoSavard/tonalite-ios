// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The crop a photo's file asks an editor to start with (the web reads it from the server's meta, `info.userCrop`;
// editor.svelte.ts and edit-session.svelte.ts, `begin`): DNG's DefaultUserCrop, which a merge's file says where its
// picture is whole (docs/PANORAMA.md, "Write"). The editor opens such a photo cropped to it, and the crop tool's
// Reset shows the rest (EditorModel's `fileCrop`).
//
// The platform's part: a file on this phone is read here (Still's `LinearDNGWriter.userCrop`); a server photo's
// crop comes with its meta.

import CoreGraphics
import Develop
import Foundation
import Still

enum FileCrop {
    /// The crop `url`'s file asks for, while the picture decoded from it (`decoded`, its full size) is all of the
    /// file's. Were a decoder to apply the crop itself the picture would be smaller than the file says, and
    /// nothing is cropped twice.
    static func asked(by url: URL, decoded: CGSize) -> Crop? {
        guard let asked = LinearDNGWriter.userCrop(url) else { return nil }
        let (w, h) = (Int(decoded.width.rounded()), Int(decoded.height.rounded()))
        guard (asked.width == w && asked.height == h) || (asked.width == h && asked.height == w) else { return nil }
        // Plain `Crop`: in the app `Develop.Crop` would name a member of the enum `Develop`, not the module's type.
        return Crop(left: asked.left, top: asked.top, right: asked.right, bottom: asked.bottom)
    }
}
