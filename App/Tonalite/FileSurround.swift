// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// How an opened panorama lies around the camera, which is what looking around in it takes (docs/PANORAMA.md, "Looking
// around" and "A panorama that does not say"). In this order: what its file says; what `merge.json` in its shot's folder
// does, for a merge of this phone's from before files said it; what was noted of that while the folder was there; what
// was worked out from the picture, or set by hand, when it was last open. Failing all of these it may still be a
// panorama, by its notes or its shape, and is worked out when it is first looked around in (EditorModel).

import CoreGraphics
import Develop
import Foundation
import Still
import Stitch

nonisolated struct FileSurround: Sendable {
    var around: Surround?
    /// Its file or its merge says so: not the person's to change.
    var isSaid = false
    var byHand = false
    /// Nothing says, and it may be one.
    var mayLie = false
    /// The pixels to a unit its lens likely gave it, at its full size.
    var focal: Double?

    /// A picture this wide for its height, whose notes say nothing, is offered as a panorama that may be one.
    private static let wide = 2.0

    private static let book = PlaceBook(
        file: URL.applicationSupportDirectory.appendingPathComponent("PanoramaPlaces.json"))

    /// Reads files: not on the main thread. `fileName`: the photo's own name, whatever its copy is called; `size`:
    /// its full size; `shots`, where this phone's shots are kept; `key`, what its edit is kept under.
    static func read(_ url: URL, fileName: String, size: CGSize, shots: [URL], key: String) -> FileSurround {
        let (w, h) = (Int(size.width.rounded()), Int(size.height.rounded()))
        guard w > 0, h > 0 else { return FileSurround() }
        func fit(_ place: PanoramaPlace?) -> Surround? {
            guard let place, let projection = Surround.Projection(rawValue: place.projection) else { return nil }
            let around = Surround(projection: projection, left: place.left, top: place.top, right: place.right, bottom: place.bottom)
            // The picture is the one it was said of: as wide for its height.
            return abs(around.width / around.height / (Double(w) / Double(h)) - 1) < 0.01 ? around : nil
        }
        var notes = ""
        if fileName.lowercased().hasSuffix(".dng") {
            notes = PanoramaPlace.description(of: url) ?? ""
            if let said = fit(PanoramaPlace(in: notes)) { return FileSurround(around: said, isSaid: true) }
            for root in shots {
                guard let place = Merge.place(of: fileName, in: root, width: w, height: h), let said = fit(place) else { continue }
                book.remember(merges: [(fileName, w, h, place)])
                return FileSurround(around: said, isSaid: true)
            }
            if let said = fit(book.merge(fileName, width: w, height: h)) { return FileSurround(around: said, isSaid: true) }
        }
        let kept = book.photo(key), mayLie = PanoramaNotes.arePanoramas(notes) || Double(w) / Double(h) >= wide
        return FileSurround(around: fit(kept?.place), byHand: kept?.byHand ?? false, mayLie: mayLie || kept != nil,
                            focal: PanoramaNotes.focal(notes, width: w, height: h))
    }

    /// Notes how every panorama merged in `shots` lies.
    static func noteMerges(in shots: [URL]) {
        for root in shots { book.remember(merges: Merge.places(in: root)) }
    }

    /// Keeps what was worked out, or set by hand, of the photo whose edit is kept under `key`.
    static func remember(_ around: Surround, byHand: Bool, of key: String) {
        guard let place = PanoramaPlace(projection: around.projection.rawValue, left: around.left, top: around.top, right: around.right,
                                        bottom: around.bottom) else { return }
        book.remember(PlaceBook.Photo(place: place, byHand: byHand), of: key)
    }
}
