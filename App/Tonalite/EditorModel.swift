// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The editor's state: the open photo, its edit (the recipe), the edit's history, and exporting it to Photos.
// Edits live in the app (EditStore) and save themselves at the web editor's pace: a draft half a second after a change,
// a checkpoint in the history four seconds after a gesture ends, a save when the app leaves the screen. Photos gets
// the edit when the person exports it (Save to Photos).

import ColorScience
import Decode
import Develop
import Export
import Foundation
import History
import ImageIO
import Library
import Match
import Metal
import Observation
import PhotosUI
import Render
import Server
import SwiftUI

@MainActor
@Observable
final class EditorModel {
    enum Phase: Equatable {
        case empty
        case loading
        case showing
        case saving
        case failed(String)
    }

    struct PhotoInfo: Equatable {
        var isRAW: Bool
        /// For a RAW opened from a file: which decode made its picture (Decode's MosaicDecode). Nil otherwise.
        var rawDecode: RawDecodeKind?
        var pixelWidth: Int
        var pixelHeight: Int
        /// Width over height, upright, as shown.
        var aspect: Double
    }

    static let format = EditFormat(
        identifier: EditRecipe.formatIdentifier, version: EditRecipe.formatVersion,
        readableVersions: [EditRecipe.formatVersion])

    private(set) var phase: Phase = .empty {
        didSet { if phase != .loading { firstOpenNote = false } }
    }
    /// Whether the open under way shows the note on the first RAW opened with this build (Decode's FirstOpenNote:
    /// its kernels are being compiled), under "Opening the photo".
    private(set) var firstOpenNote = false
    private(set) var info: PhotoInfo?
    /// The photo's file name, as it came into the library.
    private(set) var filename: String?
    /// Something to tell the user once (a failed save, an edit we can't continue).
    var notice: String?

    /// The edit being made. Every change redraws, and is kept: a draft soon, a checkpoint after the gesture.
    var recipe = EditRecipe() {
        didSet {
            guard recipe != oldValue else { return }
            if let i = spotSelected, i >= recipe.spots.count { spotSelected = nil }
            if let i = maskSelected, i >= recipe.masks.count { maskSelected = nil }
            // A photo on your server: an edit with a layer on a model's mask (opened, undone to, a version) asks for
            // the server's. The iPhone's own photo: a version whose masks are another's (the iPhone's or your
            // server's, `masksFrom`) has its own read.
            if serverPhoto != nil {
                // Your server's masks and its depth, where the edit uses either: lens blur and haze on a photo on
                // the server read the server's depth (2026-12-19).
                if modelMaskState == .notAsked, usesModelMasks || usesDepth { askModelMasks() }
            } else if recipe.masksFrom != oldValue.masksFrom, !maskSourceLoaded.isEmpty {
                // The server's depth goes with the server's masks, whatever the iPhone's own masks then make.
                if maskSource == "phone", case .read(source: "server") = depthState { dropServerDepth() }
                serverMasksMissing = nil
                if modelMaskState != .making { askModelMasks() }
            }
            // A frame says how the panorama lies: after an undo of that being set, as it was.
            if !aroundIsSaid, let lies = recipe.geometry?.pane?.around, lies != around {
                lie(as: lies, byHand: true)
                keepLying()
            }
            // An edit with lens blur or haze by distance reads the photo's depth map.
            if depthState == .notRead, usesDepth { readDepth() }
            if recipe.lut?.id != oldValue.lut?.id { loadLookTable() }
            if recipe.monochrome?.stock != oldValue.monochrome?.stock { Task { await loadStock() } }
            // An edit that renders with the file's camera profile (opened, undone to, a version) asks the server for it.
            if recipe.cameraProfile == EditRecipe.fileProfile, fileProfile == .notAsked { askCameraProfile() }
            // An edit whose film names a colour stock (opened, undone to, a version) asks the server for its model.
            if let id = recipe.film?.stock, !id.isEmpty, id != oldValue.film?.stock { askFilmStock() }
            showRecipes()
            // The tone map is part of the decode: turned over by its switch, Undo or a version, the photo is decoded again.
            if carriesToneMap, recipe.cameraToneMap != decodedToneMap { redecode() }
            changed()
        }
    }
    /// The edit as Photos has it: what Save to Photos would replace.
    private(set) var savedRecipe = EditRecipe()
    /// The camera's white, as temperature and tint: what the white balance controls show until moved.
    private(set) var asShot = WhiteBalance(WhitePoint.d65)
    /// Whether the photo is a RAW whose camera is known, so that the channels' tool can reach its photosites.
    private(set) var knowsPhotosites = false

    /// A developed file (JPEG, HEIC…), not a RAW: the tone pad doesn't apply, exposure has less room.
    var isDeveloped: Bool { !(info?.isRAW ?? true) }
    /// Photos doesn't have this edit yet.
    var hasUnsavedChanges: Bool { recipe != savedRecipe }
    var canRevert: Bool { session?.isEdited ?? false }

    /// Whether the edit is saved, in words, for the line under the photo's name, as Tonalité's status line says it:
    /// Unsaved while a change waits for its checkpoint (the draft is kept all along), then Saved.
    var status: (text: String, kind: StatusKind) {
        switch phase {
        case .saving: ("Saving to Photos…", .working)
        case .loading: ("Opening…", .working)
        default:
            if let edit, recipe != edit.history.headNode.recipe { ("Unsaved", .unsaved) }
            else if edit?.history.head == History.original { ("Original", .saved) }
            else { ("Saved", .saved) }
        }
    }

    enum StatusKind { case saved, unsaved, working }

    // MARK: Histogram and clipping

    /// The developed photo's tones, as the screen shows them; nil while hidden.
    private(set) var histogram: HistogramData?
    var showHistogram = UserDefaults.standard.object(forKey: "showHistogram") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(showHistogram, forKey: "showHistogram")
            connectHistogram()
        }
    }
    /// Mark pixels at the screen's white in red, and at black in blue.
    var clipHigh = false { didSet { renderer?.showClipping.high = clipHigh } }
    var clipLow = false { didSet { renderer?.showClipping.low = clipLow } }

    private func connectHistogram() {
        if showHistogram {
            renderer?.onHistogram = { [weak self] data in self?.histogram = data }
        } else {
            renderer?.onHistogram = nil
            histogram = nil
        }
    }

    // MARK: Zoom

    /// Zoom and pan of the photo (Tonalité's viewport): pinch, a finger while zoomed, double tap. Fit for each photo.
    var viewport = Viewport.fit {
        didSet {
            renderer?.viewport = viewport
            cameraRenderer?.viewport = viewport
        }
    }
    /// What is shown, in pixels (the crop's output, or the whole photo): what zoom and the loupe's mark are measured
    /// against.
    var shownSize: CGSize? {
        // Looking around, the view the person has turned to: asked of it, so that what is drawn over it follows.
        if let size = pictureSize, let pane = lookPane {
            let s = pane.pixels(size)
            return CGSize(width: s.x, height: s.y)
        }
        return renderer?.shownSize
    }

    // MARK: Looking around a panorama (docs/PANORAMA.md, "Looking around"; the math is Develop's Pane)

    /// How the open photo lies around the camera; nil for one that isn't a panorama, or doesn't say and hasn't been
    /// worked out.
    private(set) var around: Surround?
    /// Whether its file, or its merge, says so. Otherwise it is worked out from the picture when first looked around
    /// in, and the person can set it (CropPanel).
    private(set) var aroundIsSaid = false
    /// How much of it is known when it is not said: worked out with enough straight lines to go by, too few, or set.
    enum Lying { case found, unsure, byHand }
    private(set) var lying = Lying.found
    /// It doesn't say, and may be a panorama: its notes say so, or its shape does.
    private(set) var mayLie = false
    @ObservationIgnored private var likelyFocal: Double?
    /// Working it out (the crop panel says so).
    private(set) var workingOut = false
    /// Whether looking around is offered: a cylinder or a sphere, or a flat picture wide enough to look about in; and
    /// one that may be any of these.
    var canLook: Bool { mayLie || (around.map { $0.projection != .flat || $0.degreesAcross > 100 } ?? false) }

    /// Looks around, or stops: how the photo lies is worked out first where nothing says.
    func lookAround(_ on: Bool, atFrame: Bool = false) {
        guard on, around == nil else {
            looking = on
            if on, atFrame { faceFrame() }
            return
        }
        guard mayLie, !workingOut, let read = renderer?.luminance(edge: 1600), let size = info.map({ $0.pixelWidth }), size > 0 else { return }
        workingOut = true
        let key = photoKey, focal = likelyFocal.map { $0 * Double(read.width) / Double(size) }
        Task {
            let found = await Task.detached(priority: .userInitiated) {
                SurroundFinder.find(read.lum, width: read.width, height: read.height, focal: focal)
            }.value
            workingOut = false
            guard key == photoKey, around == nil else { return }
            guard let found else {
                notice = "This photo couldn’t be read as a panorama."
                return
            }
            lie(as: found.around, byHand: false)
            lying = found.isSure ? .found : .unsure
            keepLying()
            looking = true
        }
    }

    /// How the photo lies, where nothing says.
    private func lie(as next: Surround, byHand: Bool) {
        around = next
        if byHand { lying = .byHand }
        gaze = gaze.kept(next)
    }

    /// Keeps it for the next time the photo is opened.
    func keepLying() {
        guard !aroundIsSaid, let around, let photoKey else { return }
        FileSurround.remember(around, byHand: lying == .byHand, of: photoKey)
    }

    /// Set by hand: another projection, width or level; the frame goes with it, narrower where it would not fit.
    /// Ignored where there would be no room for the frame at all.
    func setLying(_ projection: Surround.Projection? = nil, degrees: Double? = nil, level: Double? = nil) {
        guard !aroundIsSaid, let around else { return }
        let next = around.changed(projection: projection, degrees: degrees, level: level)
        guard next != around else { return }
        if let g = recipe.geometry, let pane = g.pane {
            guard let moved = (committed.geometry?.pane ?? pane).before(next, ratio: g.paneRatio) else { return }
            lie(as: next, byHand: true)
            setPane(moved)
        } else {
            lie(as: next, byHand: true)
        }
        if looking { renderer?.geometry = shownGeometry }
    }
    /// The canvas shows the panorama from where it was taken, the way the person has turned to: a drag looks around
    /// and a pinch closer. A way of seeing it, no part of the edit.
    var looking = false {
        didSet {
            guard looking != oldValue else { return }
            viewport = .fit
            if looking, !looked {
                looked = true
                // At the frame, or the middle of the picture.
                if recipe.geometry?.pane != nil { faceFrame() } else if let around { gaze = Gaze().kept(around) }
            }
            showRecipes()
            refine()
        }
    }
    /// It has been looked around in since it was opened: looking again goes on from where that left off.
    @ObservationIgnored private var looked = false
    var gaze = Gaze() { didSet { if looking, gaze != oldValue { renderer?.geometry = shownGeometry } } }
    /// The canvas's width over its height, which the view fills.
    var lookAspect = 1.0 { didSet { if looking, lookAspect != oldValue { renderer?.geometry = shownGeometry } } }
    /// The view, as a pane; nil when not looking around.
    var lookPane: Pane? {
        guard looking, let around else { return nil }
        return gaze.pane(around, aspect: lookAspect)
    }

    /// Turns to the frame.
    func faceFrame() {
        guard let around, let pane = recipe.geometry?.pane else { return }
        gaze = Gaze(yaw: pane.yaw, pitch: pane.middle, field: gaze.field).kept(around)
    }

    /// The frame the panorama is cropped with, placed in the view, as wide as three quarters of what is seen.
    func placeFrame() {
        guard let view = lookPane else { return }
        let g = recipe.geometry ?? Geometry()
        guard let pane = Pane.placed(in: view, ratio: g.paneRatio, whole: fileCrop) else { return }
        setPane(pane)
        commit()
    }

    /// The frame as dragged, or none: the crop the file asks for is then the photo's again.
    func setPane(_ pane: Pane?) {
        let g = recipe.geometry ?? Geometry()
        recipe.geometry = Geometry.kept(g.with(pane: pane, whole: fileCrop), fileAsksForACrop: fileCrop != nil)
    }

    func removeFrame() {
        setPane(nil)
        commit()
    }

    /// The frame's curve: from the frame as it was before the slider moved, so that sliding back gives back what a
    /// flatter one had no room for.
    func setArc(_ arc: Double?) {
        guard let g = recipe.geometry, let pane = g.pane else { return }
        setPane((committed.geometry?.pane ?? pane).curved(arc, ratio: g.paneRatio))
    }

    /// The frame flat, which keeps every straight line straight, or curved, which keeps the panorama's own look (the
    /// owner, 2026-12-24: "both should make it into the editor since they can both be a desired behaviour"); nil lets
    /// its width say.
    func shapeFrame(flat: Bool?) {
        guard let g = recipe.geometry, let pane = g.pane else { return }
        setPane(flat == true ? pane.flattened(ratio: g.paneRatio) : pane.curved(flat == nil ? nil : 100, ratio: g.paneRatio))
        commit()
    }

    /// The panorama decoded larger for looking around in it, or for what a frame keeps of it: the screen's own size
    /// is all of it, and only a part is seen. As many pixels as fill the screen with a usual view, as far as this
    /// phone's memory goes (a picture 8192 across is some 250 MB in each texture it goes through). It stays so until
    /// the photo is closed.
    private func refine() {
        guard let around, looking || recipe.geometry?.pane != nil, shownLongEdge > 0, sourceURL != nil else { return }
        let memory = ProcessInfo.processInfo.physicalMemory
        let most = memory > 11_000_000_000 ? 8192 : memory > 7_000_000_000 ? 6144 : 4096
        let wanted = min(Int(Double(openedAt) * max(1, around.degreesAcross / 75)), most)
        guard wanted > shownLongEdge else { return }
        shownLongEdge = wanted
        redecode()
    }
    /// The long edge the photo was opened at: the screen's.
    @ObservationIgnored private var openedAt = 0

    // MARK: Crop and straighten (Tonalité's editor.svelte.ts, "geometry"; the math is Develop's Geometry)

    /// The crop tool is open: the canvas shows everything the straightened picture covers, with the crop drawn on it
    /// (`CropOverlay`), at fit.
    var cropping = false {
        didSet {
            guard cropping != oldValue else { return }
            if cropping { viewport = .fit }
            showRecipes()
        }
    }

    /// The picture's size: the decoded photo's, before any crop.
    var pictureSize: SIMD2<Int>? {
        guard let s = renderer?.imageSize else { return nil }
        return SIMD2(Int(s.width), Int(s.height))
    }

    /// The picture's outline in crop coordinates. Not `Geometry.frame`, whose auto crop is a search of thousands of
    /// steps: a crop drag asks for this up to twenty times a touch (the owner, 2026-12-15: a corner stuttered).
    private func quad(of g: Geometry) -> [SIMD2<Double>]? {
        pictureSize.map { g.quad(g.seenAspect($0)) }
    }

    /// What the crop tool shows: everything the straightened picture covers, and the crop with it.
    private func cropView(_ g: Geometry) -> Geometry {
        guard let b = quad(of: g).map(Geometry.bounds) else { return g }
        var shown = g
        shown.crop = Crop(
            left: min(b.left, g.crop.left), top: min(b.top, g.crop.top), right: max(b.right, g.crop.right),
            bottom: max(b.bottom, g.crop.bottom))
        return shown
    }

    /// The geometry the canvas shows for an edit: the edit's, or in the crop tool the whole picture around its crop.
    private func displayedGeometry(_ recipe: EditRecipe) -> Geometry? {
        if let view = lookPane {
            var g = Geometry()
            g.pane = view
            return g
        }
        let g = recipe.geometry ?? Geometry()
        if cropping && !holding && comparing == nil { return cropView(g) }
        return g.isIdentity ? nil : g
    }

    /// The geometry the canvas has: the view's while looking around, else what the renderer was last given.
    private var shownGeometry: Geometry? { looking ? displayedGeometry(recipe) : renderer?.geometry }

    /// The crop tool's frame on the screen, in the shown output's coordinates (left, top, right, bottom, 0…1).
    var cropOnScreen: [Double]? {
        guard pictureSize != nil else { return nil }
        let g = recipe.geometry ?? Geometry()
        let all = cropView(g).crop
        let c = g.crop
        func pre(_ x: Double, _ y: Double) -> SIMD2<Double> { SIMD2((x - all.left) / all.width, (y - all.top) / all.height) }
        let corners = [g.twist(pre(c.left, c.top)), g.twist(pre(c.right, c.bottom))]
        return [min(corners[0].x, corners[1].x), min(corners[0].y, corners[1].y), max(corners[0].x, corners[1].x), max(corners[0].y, corners[1].y)]
    }

    /// A crop drawn on the screen (the shown output's coordinates) back in crop coordinates.
    private func cropFromScreen(_ r: [Double]) -> Crop {
        let g = recipe.geometry ?? Geometry()
        let all = cropView(g).crop
        func back(_ s: Double, _ t: Double) -> SIMD2<Double> {
            let p = g.untwist(SIMD2(s, t))
            return SIMD2(all.left + p.x * all.width, all.top + p.y * all.height)
        }
        let (a, b) = (back(r[0], r[1]), back(r[2], r[3]))
        return Crop(left: min(a.x, b.x), top: min(a.y, b.y), right: max(a.x, b.x), bottom: max(a.y, b.y))
    }

    /// Whether a crop drawn on the screen lies inside the convex outline the picture makes after straightening and
    /// keystone.
    func cropFits(_ r: [Double]) -> Bool {
        guard let quad = quad(of: recipe.geometry ?? Geometry()) else { return false }
        return cropFromScreen(r).corners.allSatisfy { Geometry.inside(quad, $0) }
    }

    /// The crop the open photo's file asks for (a merged panorama's: where its picture is whole; the web's
    /// `info.userCrop`), nil for any other photo. The photo opened cropped to it (`beginEdit`); from then on all of
    /// its picture is kept said outright in the recipe (`Geometry.kept`), so that a server doesn't take the photo
    /// for never edited and crop it again.
    private(set) var fileCrop: Crop?

    /// Changes the geometry, fitting the crop to it, and drops it altogether once it does nothing (but for a photo
    /// whose file asks for a crop: `fileCrop`).
    func setGeometry(_ change: (inout Geometry) -> Void) {
        guard let size = pictureSize else { return }
        let was = recipe.geometry ?? Geometry()
        var next = was
        change(&next)
        // Proportions chosen are the frame's, in the scene: what it keeps of it changes, not the crop within it.
        if let pane = next.pane, next.paneRatio > 0, abs(pane.aspect - next.paneRatio) > 1e-6 { next.pane = pane.shaped(next.paneRatio) }
        next = next.fitted(from: was, next.seenAspect(size))
        recipe.geometry = Geometry.kept(next, fileAsksForACrop: fileCrop != nil)
    }

    /// The crop as drawn on the screen.
    func setCrop(_ r: [Double]) {
        var g = recipe.geometry ?? Geometry()
        g.crop = cropFromScreen(r)
        recipe.geometry = g
    }

    func turn(by: Int) {
        let g = recipe.geometry ?? Geometry()
        setGeometry { $0.rotate = ((g.rotate + by) % 4 + 4) % 4; $0.ratio = g.ratio > 0 ? 1 / g.ratio : 0 }
        commit()
    }

    /// The photo's own proportions in the output's orientation.
    var originalRatio: Double {
        let size = pictureSize ?? SIMD2(3, 2)
        return (recipe.geometry?.rotate ?? 0) % 2 != 0 ? Double(size.y) / Double(size.x) : Double(size.x) / Double(size.y)
    }

    /// Upright: the picture as developed, its lines found and the geometry solved so they stand true (`Upright`).
    /// The lens's 35 mm focal length, in picture diagonals, sets Aspect when the photo gives it. False when the
    /// photo hasn't the lines for the mode.
    func upright(_ mode: Upright.Mode) async -> Bool {
        guard let renderer, let size = pictureSize, !uprighting else { return false }
        uprighting = true
        defer { uprighting = false }
        let url = sourceURL
        let was = recipe.geometry ?? Geometry()
        let aspect = Double(size.x) / Double(max(1, size.y))
        guard let read = renderer.luminance(edge: 800) else { return false }
        let next = await Task.detached(priority: .userInitiated) {
            let f35 = url.map { ImageDecoder.taken($0).focalLength35 } ?? nil
            let focal = f35.flatMap { $0 > 0 ? $0 / 43.27 : nil }
            let segments = Upright.segments(read.lum, width: read.width, height: read.height)
            return Upright.solve(was, aspect: aspect, segments: segments, mode: mode, focal: focal)
        }.value
        guard let next, url == sourceURL else { return false }
        recipe.geometry = next
        commit()
        return true
    }
    /// Whether Upright is finding lines (the panel shows it and waits).
    private(set) var uprighting = false

    /// All of the picture again, nothing turned or straightened (the web's `resetGeometry`).
    func resetGeometry() {
        recipe.geometry = Geometry.kept(nil, fileAsksForACrop: fileCrop != nil)
        commit()
    }

    /// A point of what is shown (0…1) in the picture's own frame, so the loupe holds through a crop, a turn and the
    /// mirror (the web keeps its probe in the picture's frame); and, with `lens`, through the edit's lens correction
    /// to the photo as decoded, where strokes, gradients, spots and the eyedroppers' points are (the web's
    /// `screenToSource`). The loupe's centre is in the corrected picture: `lens: false`.
    /// Unclamped, a point off the picture stays off it (a gradient's handle may go past the edge).
    func picturePoint(_ shown: CGPoint, clamped: Bool = true, lens: Bool = true) -> CGPoint {
        var p = SIMD2(Double(shown.x), Double(shown.y))
        if let size = pictureSize, let g = shownGeometry, !g.isIdentity {
            // Behind a panorama there is nothing: off the picture.
            p = g.picturePoint(p, size) ?? SIMD2(-1, -1)
        }
        if lens, let renderer { p = renderer.beforeLens(p) }
        return clamped ? CGPoint(x: min(max(p.x, 0), 1), y: min(max(p.y, 0), 1)) : CGPoint(x: p.x, y: p.y)
    }

    /// A point of the photo as decoded (0…1) on what is shown (0…1): `picturePoint` the other way, through the lens
    /// correction (the web's `sourceToScreen`), for marks drawn over the photo (the retouch spots, the gradients'
    /// handles). A point the correction doesn't reach stays where it is before the crop. `lens: false`: a point of the
    /// corrected picture, as the loupe's centre is.
    func shownPoint(_ picture: CGPoint, lens: Bool = true) -> CGPoint {
        var p = SIMD2(Double(picture.x), Double(picture.y))
        if lens, let renderer, let q = renderer.afterLens(p) { p = q }
        guard let size = pictureSize, let g = shownGeometry, !g.isIdentity else { return CGPoint(x: p.x, y: p.y) }
        // What a view does not face is far off it.
        p = g.shownPoint(p, size) ?? SIMD2(-100, -100)
        return CGPoint(x: p.x, y: p.y)
    }

    // MARK: Retouch

    /// What a new spot gets: its radius as a share of the long edge, its feather and opacity (the web's
    /// `SpotSettings`).
    struct SpotSettings: Equatable {
        var radius = 0.02
        var feather = 0.0
        var opacity = 100.0
    }

    /// The retouch tool armed: a tap on the photo adds a spot of this kind. Nil, taps move the loupe as usual.
    var retouchTool: SpotKind?
    /// The spot selected in the list: the sliders set it, and its marks are drawn stronger.
    var spotSelected: Int?
    var spotSettings = SpotSettings()
    /// The Retouch tool is open: the spots show on the photo. Closed, the tool is disarmed.
    var retouching = false {
        didSet { if !retouching { retouchTool = nil; spotSelected = nil } }
    }

    /// What the Size, Feather and Opacity sliders show: the selected spot's, else the next spot's.
    var shownSpotSettings: SpotSettings {
        guard let i = spotSelected, recipe.spots.indices.contains(i) else { return spotSettings }
        let s = recipe.spots[i]
        return SpotSettings(radius: s.radius, feather: s.feather, opacity: s.opacity)
    }

    /// A slider sets the selected spot, and what the next one gets (the web's `set`).
    func setSpotSettings(radius: Double? = nil, feather: Double? = nil, opacity: Double? = nil) {
        if let radius { spotSettings.radius = radius }
        if let feather { spotSettings.feather = feather }
        if let opacity { spotSettings.opacity = opacity }
        guard let i = spotSelected, recipe.spots.indices.contains(i) else { return }
        if let radius { recipe.spots[i].radius = radius }
        if let feather { recipe.spots[i].feather = feather }
        if let opacity { recipe.spots[i].opacity = opacity }
    }

    /// A tap with a retouch tool armed: a spot at `p` (0…1 of the picture), selected. Heal and clone take from
    /// where the surroundings look most alike (`RetouchFilter.chooseSource`, on the picture's luminance at 512).
    func addSpot(at p: CGPoint) {
        guard let kind = retouchTool, p.x >= 0, p.x <= 1, p.y >= 0, p.y <= 1 else { return }
        let at = [Double(p.x), Double(p.y)]
        var from = at
        if kind != .redEye, let lum = renderer?.sourceLuminance(edge: 512) {
            let q = RetouchFilter.chooseSource(lum: lum.lum, width: lum.width, height: lum.height, at: SIMD2(at[0], at[1]), radius: spotSettings.radius)
            from = [min(max(q.x, 0), 1), min(max(q.y, 0), 1)]
        }
        recipe.spots.append(Spot(kind: kind, at: at, from: from, radius: spotSettings.radius, feather: spotSettings.feather, opacity: spotSettings.opacity))
        spotSelected = recipe.spots.count - 1
        commit()
    }

    /// A drag of a spot's centre, or of its source, to `p` (0…1 of the picture); the overlay commits when it ends.
    func moveSpot(_ i: Int, source: Bool, to p: CGPoint) {
        guard recipe.spots.indices.contains(i) else { return }
        let q = [min(max(Double(p.x), 0), 1), min(max(Double(p.y), 0), 1)]
        if source { recipe.spots[i].from = q } else { recipe.spots[i].at = q }
        spotSelected = i
    }

    func removeSpot(_ i: Int) {
        guard recipe.spots.indices.contains(i) else { return }
        recipe.spots.remove(at: i)
        spotSelected = nil
        commit()
    }

    // MARK: Masks (the web's MasksPanel and the editor's mask state: `maskSelected`, `maskShown`, `brush`)

    /// The brush as the panel sets it (the web's `BrushSettings`): what a stroke lays down, sliders 0…100.
    struct BrushSettings: Equatable {
        /// Painting or erasing: one finger on the photo lays a stroke down. Nil: the brush is off.
        var erase: Bool?
        var size = 50.0
        var feather = 50.0
        var flow = 100.0
    }

    /// The layer whose controls show: the sliders set it, and Show draws its mask.
    var maskSelected: Int? { didSet { if maskSelected != oldValue { brush.erase = nil; showRecipes() } } }
    /// The selected layer's mask drawn over the photo: what it leaves out goes grey and dim.
    var maskShown = false { didSet { showRecipes() } }
    var brush = BrushSettings()
    /// The Masks tool is open: a gradient's handles show on the photo, and the brush paints. Closed, the brush is off
    /// and no mask is drawn.
    var masking = false {
        didSet {
            guard masking != oldValue else { return }
            if !masking { brush.erase = nil }
            showRecipes()
        }
    }

    /// The brush paints: the Masks tool is open on a layer, with Paint or Erase on. Strokes go over any layer's mask,
    /// as on the web: a brush layer is its strokes alone.
    var painting: Bool {
        guard masking, brush.erase != nil, let i = maskSelected else { return false }
        return recipe.masks.indices.contains(i)
    }

    /// A new layer of `kind`, selected and shown (the web's `addMask`); a brush layer starts painting.
    func addMask(_ kind: MaskLayer.NewKind) {
        guard recipe.masks.count < MaskLayer.maxLayers else { return }
        recipe.masks.append(.new(kind))
        maskSelected = recipe.masks.count - 1
        maskShown = true
        brush.erase = kind == .brush ? false : nil
        commit()
    }

    func removeMask(_ i: Int) {
        guard recipe.masks.indices.contains(i) else { return }
        recipe.masks.remove(at: i)
        maskSelected = nil
        brush.erase = nil
        commit()
    }

    /// Changes the selected layer; the caller commits when its gesture ends.
    func setMask(_ i: Int, _ change: (inout MaskLayer) -> Void) {
        guard recipe.masks.indices.contains(i) else { return }
        change(&recipe.masks[i])
    }

    // MARK: Model masks (the web's `masks` module: `MaskSet`, `askMaskSet`, its Notice)

    /// The photo's masks from models: none asked for yet (nothing runs before the person asks, the owner's rule on
    /// the web, 2026-12-01, unless the edit has a layer on one), being made, made (the names, and which made each),
    /// or why they couldn't be.
    enum ModelMaskState: Equatable {
        case notAsked
        case making
        case made(names: [String], madeBy: [String: String])
        case failed(String)
    }

    private(set) var modelMaskState = ModelMaskState.notAsked
    /// The masks themselves, for the exports (the renderers hold them as textures).
    private var modelMasks: [String: ModelMask] = [:]
    private var modelMaskTask: Task<Void, Never>?

    /// The edit has a layer on a model's mask, or a colour range kept to one (depth is the photo's own map: `usesDepth`).
    var usesModelMasks: Bool { recipe.masks.contains { $0.modelMask != nil } }

    /// Each mask read with the model that made it, as the server's set credits them; each person's (`person-1`…)
    /// under `person`, once (the server's S-26), as the web's Notice credits "each person".
    static func credits(_ names: some Collection<String>, _ madeBy: [String: String]) -> [String: String] {
        var out = Dictionary(uniqueKeysWithValues: names.map { ($0, madeBy[$0] ?? (MaskLayer.person($0) != nil ? madeBy["person"] : nil) ?? "Your server") })
        if names.contains(where: { MaskLayer.person($0) != nil }) { out["person"] = madeBy["person"] ?? "Your server" }
        return out
    }

    /// The names the Add row offers, in the web's order.
    var modelMaskNames: [String] {
        var names: Set<String> = hasDepth ? ["depth"] : []
        if case .made(let made, _) = modelMaskState { names.formUnion(made) }
        return MaskLayer.ordered(names)
    }

    /// The photo's masks from models: for the iPhone's own photo, Vision's subject and the sky, skin and hair the
    /// iPhone marked (`ImageDecoder.modelMasks`), made when the photo opens, or your server's where the version uses
    /// them (`masksFrom`, `readOwnPhotoServerMasks`); for a photo on your server, the server's own (`askServerMasks`).
    /// A film's frame has none of them, nor depth: they would be this frame's, and the film's next is another picture.
    func askModelMasks() {
        guard grading == nil else { return }
        if serverPhoto != nil { return askServerMasks() }
        if maskSource == "server" { return readOwnPhotoServerMasks(branching: false) }
        guard let decoder, let url = sourceURL, modelMaskState != .making else { return }
        // The photo's own depth map is one of its masks too (a depth layer's).
        readDepth()
        modelMaskState = .making
        let toneMap = decodedToneMap
        modelMaskTask = Task {
            let made = await Task.detached(priority: .userInitiated) { () -> Result<PhotoModelMasks, Error> in
                Result { try decoder.modelMasks(url, toneMap: toneMap) }
            }.value
            guard !Task.isCancelled, url == sourceURL else { return }
            // A version on your server's masks was opened meanwhile: those, then.
            guard maskSource == "phone" else {
                modelMaskState = .notAsked
                return askModelMasks()
            }
            switch made {
            case .success(let set):
                takeOwnMasks(set)
            case .failure(let error):
                modelMaskState = .failed(error.localizedDescription)
            }
        }
    }

    /// The iPhone's own masks made: they are the photo's now.
    private func takeOwnMasks(_ set: PhotoModelMasks) {
        maskSourceLoaded = "phone"
        // Back on the iPhone's masks: the server's depth goes with the server's masks.
        if case .read(source: "server") = depthState { dropServerDepth() }
        // The depth map's mask stays: it is read apart from the models (`readDepth`).
        let depth = modelMasks["depth"]
        modelMasks = set.masks
        modelMasks["depth"] = depth
        var textures: [String: MTLTexture] = renderer?.modelMasks.filter { $0.key == "depth" } ?? [:]
        if let device = renderer?.gpu.device {
            for (name, mask) in set.masks { textures[name] = mask.texture(on: device, label: "model mask, \(name)") }
        }
        renderer?.modelMasks = textures
        modelMaskState = .made(names: Array(set.masks.keys), madeBy: set.madeBy)
        // Peaking on the subject alone waited for the subject's mask.
        if peakSubject { applyPeaking() }
        // The loupe's tile reads the whole photo's masks: developed again with them.
        if loupeOn { refreshLoupe() }
    }

    /// A photo on your server: its masks made by the server's models, as the web editor shows them for the same photo
    /// (library mode's `…/assets/{key}/masks`, the owner's ask of 2026-12-16), each read at its own model's size. The
    /// phone has no file of the photo to give Vision, so a server without models says so.
    private func askServerMasks() {
        guard let photo = serverPhoto, modelMaskState != .making else { return }
        guard let (server, token) = YourServer.shared.credentials else {
            modelMaskState = .failed("This iPhone is no longer paired with the server.")
            return
        }
        modelMaskState = .making
        let key = photo.key
        let client = client
        modelMaskTask = Task {
            do {
                let set = try await client.masks(server: server, token: token, key: key)
                guard set.available else {
                    throw ServerMaskError("Your server has no models to make masks with. Its Settings → Models installs them.")
                }
                let wanted = set.names.filter { MaskLayer.isModelMask($0) }
                let made = try await ServerMaskFetch.fetch(wanted) {
                    try await client.mask(server: server, token: token, key: key, name: $0, refined: set.refined)
                }
                guard !Task.isCancelled, serverPhoto?.key == key else { return }
                serverMaskSet = set
                modelMasks = made
                var textures: [String: MTLTexture] = [:]
                if let device = renderer?.gpu.device {
                    for (name, mask) in made { textures[name] = mask.texture(on: device, label: "model mask, \(name)") }
                }
                renderer?.modelMasks = textures
                // The credits as the web gives them: the model that made each, by the name the server gives it.
                let madeBy = Self.credits(made.keys, set.madeBy)
                modelMaskState = .made(names: Array(made.keys), madeBy: madeBy)
                // The photo's depth is the server's model's, as the web editor's is: Lens blur and haze read it.
                if let depth = made["depth"] { takeServerDepth(depth, madeBy: set.madeBy["depth"]) }
                if peakSubject { applyPeaking() }
                if loupeOn { refreshLoupe() }
            } catch is CancellationError {
            } catch let error as ServerError {
                guard serverPhoto?.key == key else { return }
                if case .refused(403, _) = error {
                    modelMaskState = .failed("Your server doesn’t let this iPhone have its masks. Turn on Library for it in the server’s Settings → Devices.")
                } else {
                    modelMaskState = .failed(error.description)
                }
            } catch {
                guard serverPhoto?.key == key else { return }
                modelMaskState = .failed(error.localizedDescription)
            }
        }
    }

    // MARK: Your server's masks for the iPhone's own photo (the owner, 2026-12-18; docs/PARITY.md, row 9)

    /// Whose masks the open version reads: "phone" or "server".
    private var maskSource: String { recipe.masksFrom == "server" ? "server" : "phone" }
    /// Whose masks `modelMasks` holds: "phone", "server", or "" before any.
    private var maskSourceLoaded = ""

    /// "Server-assisted masks", asked by the person: the photo held by the server (claimed by its SHA-1, sent only
    /// where the server hasn't it), its masks made there, then a new branch of History from the original.
    enum ServerMaskAsk: Equatable {
        case idle
        case sending
        case making
        case failed(String)
    }
    private(set) var serverMaskAsk = ServerMaskAsk.idle
    /// Why a version on your server's masks shows the iPhone's own instead: the server couldn't give them (not paired,
    /// not reachable, the photo forgotten and the server unable to take it again).
    private(set) var serverMasksMissing: String?

    /// Reads your server's masks again for a version that uses them, after they couldn't be read.
    func retryServerMasks() {
        guard usesServerMasks, modelMaskState != .making else { return }
        serverMasksMissing = nil
        // Asked again by the person: the photo may go to the server again.
        readOwnPhotoServerMasks(branching: false, upload: true)
    }

    /// The server's set for the open photo, as last read (whether its subject's edge can be refined), and its key.
    private(set) var serverMaskSet: ServerMaskSet?
    private var serverMaskKey: String?
    /// Refine edges is under way, or why it failed.
    private(set) var refining = false
    private(set) var refineFailed: String?

    /// "Refine edges" is offered: the masks shown are your server's, and it can refine the subject's edge.
    var offersRefine: Bool {
        guard let set = serverMaskSet, set.refinable, !set.refined, case .made = modelMaskState else { return false }
        return serverPhoto != nil || maskSourceLoaded == "server"
    }

    /// "Refine edges" (the web's Notice): the subject's edge refined by your server's matting model, then the
    /// subject read again. The server keeps the refined one: every version on its masks reads it from then on.
    func refineServerMasks() {
        guard offersRefine, !refining, let (server, token) = YourServer.shared.credentials else { return }
        let library = serverPhoto?.key
        guard let key = library ?? serverMaskKey else { return }
        refining = true
        refineFailed = nil
        let client = client, url = sourceURL
        Task {
            defer { refining = false }
            do {
                let set = library != nil
                    ? try await client.refineMasks(server: server, token: token, key: key)
                    : try await client.refineDeviceMasks(server: server, token: token, key: key)
                let made = try await ServerMaskFetch.fetch(["subject"]) {
                    library != nil
                        ? try await client.mask(server: server, token: token, key: key, name: $0, refined: set.refined)
                        : try await client.deviceMask(server: server, token: token, key: key, name: $0, refined: set.refined)
                }
                guard serverPhoto?.key == library, sourceURL == url, let subject = made["subject"] else { return }
                serverMaskSet = set
                modelMasks["subject"] = subject
                if let device = renderer?.gpu.device { renderer?.modelMasks["subject"] = subject.texture(on: device, label: "model mask, subject") }
                if case .made(let names, var madeBy) = modelMaskState {
                    madeBy["subject"] = set.madeBy["subject"] ?? madeBy["subject"]
                    modelMaskState = .made(names: names, madeBy: madeBy)
                }
                if peakSubject { applyPeaking() }
                if loupeOn { refreshLoupe() }
                showRecipes()
            } catch {
                refineFailed = ServerMaskFetch.why(error)
            }
        }
    }

    /// Your server keeps the open photo for its masks (sent or claimed by this iPhone).
    var heldOnServer: Bool { serverPhoto == nil && serverMaskKey != nil }

    /// The server forgets the open photo now rather than a week after its last use. The masks shown stay until the
    /// photo is opened again; a version on them then asks to send it again.
    func forgetOnServer() {
        guard let key = serverMaskKey, let (server, token) = YourServer.shared.credentials else { return }
        let client = client
        Task {
            do {
                try await client.forgetAsset(server: server, token: token, key: key)
                serverMaskKey = nil
                notice = "Your server no longer keeps this photo. Its masks stay until you open the photo again."
            } catch {
                notice = "Your server couldn't forget this photo: \(ServerMaskFetch.why(error))"
            }
        }
    }

    /// The button is offered: the iPhone's own photo, on the iPhone's masks, a server paired that makes masks for it.
    var offersServerMasks: Bool {
        serverPhoto == nil && grading == nil && sourceURL != nil && maskSource == "phone" && YourServer.shared.masksForOwnPhotos
    }

    /// The open version reads your server's masks.
    var usesServerMasks: Bool { serverPhoto == nil && maskSource == "server" }

    func askServerAssistedMasks() {
        guard serverMaskAsk != .sending, serverMaskAsk != .making else { return }
        readOwnPhotoServerMasks(branching: true)
    }

    /// Your server's masks for the open photo. `branching`: asked by the person, they become a new branch of History
    /// (`History.branch`) once they are here, and the iPhone's own stay until then; else they are read for a version
    /// that already uses them.
    private func readOwnPhotoServerMasks(branching: Bool, upload: Bool? = nil) {
        // A version that uses them reads them again without sending the photo: where the server has forgotten it
        // (a week after its last use), Try again sends it, the person asking again.
        let upload = upload ?? branching
        guard let url = sourceURL else { return }
        guard let (server, token) = YourServer.shared.credentials else {
            let why = "This iPhone is no longer paired with a server: Settings → Your server."
            if branching { serverMaskAsk = .failed(why) } else { showOwnMasksInstead(why) }
            return
        }
        if branching { serverMaskAsk = .making } else { modelMaskState = .making }
        let name = filename ?? url.lastPathComponent
        let client = client
        readDepth()
        let ownDepth = depthTask
        let task = Task {
            do {
                // The photo's own depth (LiDAR, Portrait), read first: it is kept, the server's being a guess from
                // the picture.
                await ownDepth?.value
                let keepDepth = hasOwnDepth
                let read = try await ServerMaskFetch.own(
                    client: client, server: server, token: token, file: url, name: name, upload: upload, keepDepth: keepDepth
                ) {
                    Task { @MainActor [weak self] in if branching { self?.serverMaskAsk = .sending } }
                }
                let set = read.set
                var made = read.masks
                guard !Task.isCancelled, url == sourceURL else { return }
                serverMaskSet = set
                serverMaskKey = read.key
                if !branching, maskSource != "server" {
                    modelMaskState = .notAsked
                    return askModelMasks()
                }
                var madeBy = Self.credits(made.keys, set.madeBy)
                var textures: [String: MTLTexture] = [:]
                if let device = renderer?.gpu.device {
                    for (name, mask) in made { textures[name] = mask.texture(on: device, label: "model mask, \(name)") }
                }
                if keepDepth {
                    if let depth = modelMasks["depth"] { made["depth"] = depth }
                    textures["depth"] = renderer?.modelMasks["depth"]
                    madeBy["depth"] = nil
                }
                modelMasks = made
                renderer?.modelMasks = textures
                modelMaskState = .made(names: Array(made.keys), madeBy: madeBy)
                maskSourceLoaded = "server"
                // A photo without its own depth: the server's, for Lens blur and haze by distance too.
                if !keepDepth, let depth = made["depth"] { takeServerDepth(depth, madeBy: set.madeBy["depth"]) }
                if branching {
                    serverMaskAsk = .idle
                    branchOnServerMasks()
                }
                if peakSubject { applyPeaking() }
                if loupeOn { refreshLoupe() }
            } catch is CancellationError {
            } catch {
                guard url == sourceURL else { return }
                let why = ServerMaskFetch.why(error)
                if branching { serverMaskAsk = .failed(why) } else { showOwnMasksInstead(why) }
            }
        }
        if !branching { modelMaskTask = task }
    }

    /// A version on your server's masks whose masks couldn't be read: the iPhone's own shown meanwhile, and why.
    private func showOwnMasksInstead(_ why: String) {
        serverMasksMissing = why
        guard let decoder, let url = sourceURL else { modelMaskState = .failed(why); return }
        readDepth()
        modelMaskState = .making
        let toneMap = decodedToneMap
        modelMaskTask = Task {
            let made = await Task.detached(priority: .userInitiated) { () -> Result<PhotoModelMasks, Error> in
                Result { try decoder.modelMasks(url, toneMap: toneMap) }
            }.value
            guard !Task.isCancelled, url == sourceURL else { return }
            switch made {
            case .success(let set): takeOwnMasks(set)
            case .failure(let error): modelMaskState = .failed(error.localizedDescription)
            }
        }
    }

    /// The edit as it is kept, then a branch from the original: your server's masks, then each step of the version
    /// open now made again on them. The branch they were asked from stays as it was, on the iPhone's masks.
    private func branchOnServerMasks() {
        record(checkpoint: false)
        guard var edit else { return }
        let made = edit.history.branch(from: edit.history.head, label: "Your server's masks") {
            var r = $0
            r.masksFrom = "server"
            return r
        }
        guard made != nil else { return }
        edit.draft = nil
        self.edit = edit
        stopComparing()
        recipe = edit.history.headNode.recipe
        if recipe != committed {
            undoStack.append(committed)
            redoStack.removeAll()
            committed = recipe
        }
        persist()
    }


    /// A new photo: its masks are its own.
    private func forgetModelMasks() {
        modelMaskTask?.cancel()
        modelMaskTask = nil
        modelMasks = [:]
        renderer?.modelMasks = [:]
        modelMaskState = .notAsked
        maskSourceLoaded = ""
        serverMaskAsk = .idle
        serverMasksMissing = nil
        serverMaskSet = nil
        serverMaskKey = nil
        refining = false
        refineFailed = nil
        if peakSubject { applyPeaking() }
    }

    // MARK: Focus peaking (the web's View: `peaking`, `peakSubject`, `applyPeaking`; the mask is the worker's `focus`)

    /// What is in focus drawn over the photo in the peaking colour. The focus mask is the photo's own, whatever the
    /// edit: measured at full resolution the first time this is turned on, off the main thread, and kept while the
    /// photo is open, so turning it off and on again measures nothing.
    var peaking = false {
        didSet {
            guard peaking != oldValue else { return }
            renderer?.showPeaking = peaking
            if peaking { measureFocus() }
        }
    }
    /// Peak only on the subject (the web's Subject: "is the subject sharp?"), where the subject's mask has been made.
    var peakSubject = false { didSet { if peakSubject != oldValue { applyPeaking() } } }
    /// The subject's mask has been made: View offers Subject beside Focus peaking.
    var hasSubjectMask: Bool { modelMasks["subject"] != nil }
    /// The focus is being measured: peaking shows once it is.
    private(set) var focusMeasuring = false
    /// The measure reads the photo's picture at full resolution, as the loupe does (`loupeSource`): a server photo's
    /// from its mosaic, or from its original once brought.
    var hasPeaking: Bool { hasLoupe }
    /// The photo's focus mask, at the size of the screen's picture.
    private var focusMask: ModelMask?
    private var focusTask: Task<Void, Never>?
    private var focusKernel: FocusKernel?

    /// Measures the open photo's focus, once: tile by tile at full resolution (`ImageDecoder.focusMask`), pooled to
    /// the size of the screen's picture.
    private func measureFocus() {
        guard focusMask == nil, focusTask == nil, let decoder, let gpu = renderer?.gpu, let size = renderer?.imageSize
        else { return }
        guard let source = loupeSource else { return bringOriginal() }
        if focusKernel == nil { focusKernel = try? FocusKernel(gpu: gpu) }
        guard let kernel = focusKernel else { return }
        let (width, height) = (Int(size.width), Int(size.height))
        focusMeasuring = true
        focusTask = Task {
            let work = Task.detached(priority: .userInitiated) {
                try? decoder.focusMask(source, kernel: kernel, width: width, height: height) { Task.isCancelled }
            }
            let mask = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            guard !Task.isCancelled, source.id == loupeSource?.id else { return }
            focusTask = nil
            focusMeasuring = false
            focusMask = mask
            applyPeaking()
        }
    }

    /// The mask the view peaks with: the photo's, weighted by the subject's mask when Subject is on and there is one
    /// (the web's `applyPeaking`).
    private func applyPeaking() {
        guard let focusMask, let device = renderer?.gpu.device else {
            renderer?.focusMask = nil
            return
        }
        var shown = focusMask
        if peakSubject, let subject = modelMasks["subject"] { shown = FocusMeasure.weighByMask(focusMask, subject: subject) }
        renderer?.focusMask = shown.texture(on: device, label: "focus mask")
    }

    /// A new photo: its focus is its own, and peaking starts off.
    private func forgetFocus() {
        focusTask?.cancel()
        focusTask = nil
        focusMeasuring = false
        focusMask = nil
        peaking = false
        peakSubject = false
        renderer?.focusMask = nil
    }

    // MARK: Depth (the web's `depth` module: DepthSection.svelte, the editor's `pickFocus`)

    /// The photo's own depth map (a Portrait's, or the LiDAR's that Tonalité's camera puts in its DNG): not read yet
    /// (it is read when the Depth tool opens or the edit asks for it), being read, none, or read (where it came from:
    /// "portrait" or "lidar"). The web's comes from the server's model; a phone's photo has its own or none.
    enum DepthState: Equatable {
        case notRead
        case reading
        case none
        case read(source: String)
    }

    private(set) var depthState = DepthState.notRead
    /// The map itself, for tap to focus and the exports (the renderer holds it too).
    private var depthMap: DepthMap?
    private var depthTask: Task<Void, Never>?
    /// Tap to focus is waiting for a tap on the photo.
    var pickingFocus = false

    /// The edit has a lens blur or haze by distance, or a depth layer among its masks.
    var usesDepth: Bool { recipe.lensBlur != nil || recipe.haze != 0 || recipe.masks.contains { $0.mask == "depth" } }

    var hasDepth: Bool { if case .read = depthState { true } else { false } }
    /// The photo's own depth (a Portrait's, the LiDAR's), not your server's.
    var hasOwnDepth: Bool { if case .read(let source) = depthState { source != "server" } else { false } }
    /// The model your server made the depth with, where the depth is your server's: its name as the server gives it.
    private(set) var serverDepthMaker: String?

    /// Where the depth came from, as the Depth and Masks panels say it.
    var depthCredit: String? {
        guard case .read(let source) = depthState else { return nil }
        switch source {
        case "lidar": return "Depth from the LiDAR scanner."
        case "portrait": return "Depth from the Portrait."
        default: return "Depth from your server" + (serverDepthMaker.map { "'s \($0)" } ?? "") + "."
        }
    }

    /// Your server's depth mask as the photo's depth map, for a photo without its own (the owner, 2026-12-19): the
    /// mask is nearness at eight bits, 255 the nearest (`ModelMask(depth:)`), so it is the map the effects read,
    /// eight bits deep. Lens blur, haze by distance, tap to focus and the exports read it as they read a Portrait's.
    private func takeServerDepth(_ mask: ModelMask, madeBy: String?) {
        guard !hasOwnDepth else { return }
        depthTask?.cancel()
        let map = mask.depth
        depthMap = map
        renderer?.depth = map
        serverDepthMaker = madeBy
        depthState = .read(source: "server")
        if loupeOn { refreshLoupe() }
    }

    /// The server's depth let go (a version on the iPhone's masks): the photo has no depth of its own.
    private func dropServerDepth() {
        depthMap = nil
        renderer?.depth = nil
        modelMasks["depth"] = nil
        renderer?.modelMasks["depth"] = nil
        serverDepthMaker = nil
        depthState = .none
    }

    /// Reads the photo's depth map off the main thread, once a photo.
    func readDepth() {
        guard depthState == .notRead, let url = sourceURL else { return }
        depthState = .reading
        depthTask = Task {
            let read = await Task.detached(priority: .userInitiated) { () -> (DepthMap, String)? in
                guard let d = ImageDecoder.photoDepth(url),
                      let map = DepthMap(width: d.width, height: d.height, disparity: d.disparity)
                else { return nil }
                return (map, d.source)
            }.value
            guard !Task.isCancelled, url == sourceURL, depthState == .reading else { return }
            if let read {
                depthMap = read.0
                renderer?.depth = read.0
                // A depth layer's mask: the map at eight bits, as the server's depth mask.
                let mask = ModelMask(depth: read.0)
                modelMasks["depth"] = mask
                if let device = renderer?.gpu.device { renderer?.modelMasks["depth"] = mask.texture(on: device, label: "model mask, depth") }
                depthState = .read(source: read.1)
                if loupeOn { refreshLoupe() }
            } else {
                depthState = .none
            }
        }
    }

    /// A new photo: its depth is its own.
    private func forgetDepth() {
        depthTask?.cancel()
        depthTask = nil
        depthMap = nil
        renderer?.depth = nil
        modelMasks["depth"] = nil
        renderer?.modelMasks["depth"] = nil
        depthState = .notRead
        serverDepthMaker = nil
        pickingFocus = false
    }

    /// What an export reads for the edit's depth effects: the map, and the light the haze tends to as the screen
    /// read it, so both haze toward the same; nil when the edit has none or the photo no map.
    private func depthForExport(_ recipe: EditRecipe) -> (map: DepthMap, airlight: SIMD3<Double>?)? {
        guard recipe.lensBlur != nil || recipe.haze != 0, let depthMap else { return nil }
        return (depthMap, recipe.haze != 0 ? renderer?.depthAirlight() : nil)
    }

    /// Tap to focus (the web's `pickFocus`): the depth around `point` (0…1 of the picture, upright, before the lens
    /// correction, as the map is) becomes the lens blur's focus distance; a blur starts at 50 if there was none.
    func pickFocus(at point: CGPoint) {
        pickingFocus = false
        guard let map = depthMap, (0...1).contains(point.x), (0...1).contains(point.y) else { return }
        let cx = Int((point.x * Double(map.width - 1)).rounded()), cy = Int((point.y * Double(map.height - 1)).rounded())
        var sum = 0.0, n = 0.0
        for y in max(0, cy - 2)...min(map.height - 1, cy + 2) {
            for x in max(0, cx - 2)...min(map.width - 1, cx + 2) {
                sum += Double(map.nearness[y * map.width + x])
                n += 1
            }
        }
        let focus = (sum / max(n, 1) * 100).rounded()
        var blur = recipe.lensBlur ?? LensBlur(amount: 50, focus: focus, range: 10)
        blur.focus = focus
        recipe.lensBlur = blur
        commit()
    }

    // MARK: The white balance eyedropper (the web's `pickWhite`; Develop's WhitePick)

    /// The eyedropper is waiting for a tap on something grey in the photo.
    var pickingWhite = false { didSet { whiteTrouble = nil } }
    /// Why the last tap set nothing: said where the hint is, the eyedropper still waiting for a better spot.
    private(set) var whiteTrouble: String?
    /// Where the photo's sensor clipped, at the decoded picture's size (`DecodedImage.clipped`).
    @ObservationIgnored private var clippedPixels: ClipMask?

    /// The photo's colour around `point` (0…1 of the picture as decoded) made grey by the temperature and the tint: one
    /// change, one undo step, and the eyedropper is put away. `pixelsPerPoint`: the photo's pixels under a point of the screen.
    func pickWhite(at point: CGPoint, pixelsPerPoint: Double) {
        guard (0...1).contains(point.x), (0...1).contains(point.y), let renderer, let image = renderer.image else { return }
        let (w, h) = (image.width, image.height)
        let (x, y) = WhitePick.patch(at: SIMD2(point.x, point.y), width: w, height: h, pixelsPerPoint: pixelsPerPoint)
        guard let patch = renderer.sourcePatch(x: x, y: y) else { return }
        let mask = clippedPixels.flatMap { $0.width == w && $0.height == h ? $0 : nil }
        let seen = patch.enumerated().filter { i, c in
            if let mask, mask.contains(x: x.lowerBound + i % x.count, y: y.lowerBound + i / x.count) { return false }
            return !isDeveloped || !WhitePick.isAtWhite(c)
        }.map(\.element)
        switch WhitePick.outcome(seen, negative: recipe.negative, asShot: renderer.asShot, camera: renderer.balance) {
        case .white(let white):
            pickingWhite = false
            recipe.whiteBalance = white
            commit()
        case .clipped: whiteTrouble = "That spot is clipped. Tap a grey that isn’t."
        case .dark: whiteTrouble = "Too dark there. Tap a grey with some light in it."
        }
    }

    // MARK: A film negative (the web's film module: `setNegative`, `pickBase`)

    /// The film-base eyedropper is waiting for a tap on the photo.
    var pickingBase = false

    /// Turns a film negative on or off. On, it starts from the clearest film in the frame as its base and a white
    /// balance that makes the inverted picture's mean grey (`Negative.start`); off, the white balance goes back to
    /// as shot, as the web's.
    func setNegative(_ on: Bool) {
        pickingBase = false
        guard on else {
            recipe.negative = nil
            recipe.whiteBalance = nil
            commit()
            return
        }
        guard let pixels = renderer?.sourcePixels(edge: 256), let shot = renderer?.asShot else { return }
        let (negative, mean) = Negative.start(pixels.rgb)
        // Picked by the model that renders it (`DevelopParameters.whiteBalance`): the camera's where it made the image.
        let white = WhiteBalance(DevelopParameters.white(neutralising: mean, asShot: shot, camera: renderer?.balance))
        recipe.negative = negative
        recipe.whiteBalance = WhiteBalance(
            temperature: min(max(white.temperature.rounded(), 2000), 12000), tint: min(max(white.tint.rounded(), -150), 150))
        commit()
    }

    /// The film-base eyedropper: the photo's colour around `point` (0…1 of the picture) becomes the negative's base.
    func pickBase(at point: CGPoint) {
        pickingBase = false
        guard recipe.negative != nil, (0...1).contains(point.x), (0...1).contains(point.y),
              let pixels = renderer?.sourcePixels(edge: 1024)
        else { return }
        let cx = Int(point.x * Double(pixels.width)), cy = Int(point.y * Double(pixels.height))
        var sum = SIMD3<Double>(repeating: 0), n = 0.0
        for y in max(cy - 1, 0)...min(cy + 1, pixels.height - 1) {
            for x in max(cx - 1, 0)...min(cx + 1, pixels.width - 1) {
                sum += pixels.rgb[y * pixels.width + x]
                n += 1
            }
        }
        let rgb = sum / max(n, 1)
        guard rgb.x > 0, rgb.y > 0, rgb.z > 0 else { return }
        recipe.negative?.base = [rgb.x, rgb.y, rgb.z]
        commit()
    }

    // MARK: The incomplete edit (the web's `IncompleteEdit.svelte`, `EditParams::needs`)

    /// One thing the edit needs that the phone doesn't have: a part of a server's edit the phone can't render
    /// (`ServerEdit.missing`'s words), or a LUT whose file isn't on this iPhone.
    enum Need: Hashable {
        case server(String)
        /// The camera profile the photo's file carries, which the server sends: being read (nil), or why it couldn't be.
        case profile(String?)
        /// A colour stock the edit's film names (`film.stock`), which the server sends: being read (nil), or why it
        /// couldn't be.
        case slide(id: String, failure: String?)
        case lut(id: String, name: String)
        case stock(id: String)
    }

    /// What the edit shown needs and the phone lacks: the photo isn't shown until it is loaded, or the edit goes on
    /// without it (the web's rule: a photo is never shown as something it isn't).
    var incomplete: [Need] {
        var out: [Need] = []
        if let photo = serverPhoto, let head = edit?.history.head, let tree = photo.trees[head] {
            // A black-and-white stock is judged by its file below, as a LUT is.
            // The server's masks, once read, render layers on its sky, skin, hair or clothes; its depth, lens blur
            // and haze (`askServerMasks`, asked by itself where the edit uses them).
            var loaded: Set<String> = []
            if case .made(let names, _) = modelMaskState { loaded = Set(names) }
            let lenses: Set<String> = lensProfile.map { [$0.id] } ?? []
            // The file's camera profile is the server's to send: until it is read the edit is held back, with its own
            // words, and no longer once the phone has it or knows the file carries none.
            let failure: String? = if case .failed(let why) = fileProfile { why } else { nil }
            // A colour stock likewise: held back until its model and profile are read, or the server said it can't
            // profile the stock and renders the film's per-channel curves, as the phone then does.
            var slides: Set<String> = []
            var slideFailure: String?
            switch filmStock {
            case .known(let id): slides = [id]
            case .failed(_, let why): slideFailure = why
            default: break
            }
            // Being read while the photo is already shown: the picture as it was stays, without the panel (the
            // web's IncompleteEdit shows what is missing, not what is on its way); at the opening it says so.
            let reading = lastComplete != nil
            out += tree.missing(
                raw: !isDeveloped, stocks: tree.stock.map { [$0] }, depth: hasDepth, masks: loaded, lenses: lenses,
                cameraProfile: fileProfile == .known, slides: slides
            ).compactMap { label -> Need? in
                if label == ServerEdit.cameraProfileLabel, tree.asksFileProfile {
                    return reading && fileProfile == .asking ? nil : Need.profile(failure)
                }
                if label == ServerEdit.filmStockLabel, let id = tree.colourStockID {
                    if reading, filmStock == .asking(id) { return nil }
                    return Need.slide(id: id, failure: slideFailure)
                }
                return Need.server(label)
            }
            // What the server says the edit uses that this phone doesn't know (an older phone than the server).
            out += (serverRender?.unknownNeeds ?? []).map(Need.server)
        }
        // A RAW opened on the phone whose film names a colour stock: the picture as it was stays while the stock is on
        // its way (`showRecipes`), and the edit is held back once the server couldn't send it (the web's `isMissing`),
        // or no server is paired to.
        if serverPhoto == nil, info?.isRAW == true, recipe.monochrome == nil, let id = recipe.film?.stock, !id.isEmpty,
           case .failed(id, let why) = filmStock {
            out.append(.slide(id: id, failure: why))
        }
        if let l = recipe.lut, LutLibrary.shared.isMissing(l.id) { out.append(.lut(id: l.id, name: l.name)) }
        if let id = recipe.monochrome?.stock, StockShelf.shared.isMissing(id) { out.append(.stock(id: id)) }
        return out
    }

    /// "Edit without them": the parts taken out and the rest kept, as a new version; the one with them stays in
    /// History (`EditParams::without`).
    func editWithout() {
        let needs = incomplete
        if needs.contains(where: { if case .lut = $0 { true } else { false } }) { recipe.lut = nil }
        // Without its stock, black and white goes back to the class the film type section offers first.
        if needs.contains(where: { if case .stock = $0 { true } else { false } }) { recipe.monochrome?.film = "panchromatic" }
        // A photo of the phone's own: without its colour stock the film goes back to its per-channel curves.
        if serverPhoto == nil, needs.contains(where: { if case .slide = $0 { true } else { false } }) { recipe.film?.stock = "" }
        let labels = Set(needs.compactMap { need -> String? in
            switch need {
            case .server(let l): l
            case .profile: ServerEdit.cameraProfileLabel
            case .slide: ServerEdit.filmStockLabel
            default: nil
            }
        })
        if !labels.isEmpty, var photo = serverPhoto, let head = edit?.history.head, let tree = photo.trees[head] {
            photo.trees[head] = tree.without(labels, depth: hasDepth)
            serverPhoto = photo
            // Out of the recipe too, or the save writes them back (ServerEdit.recipe(_:without:)).
            recipe = ServerEdit.recipe(recipe, without: labels, depth: hasDepth)
            commit()
            saveToServer(checkpoint: false)
        } else {
            commit()
        }
    }

    // MARK: LUTs (the web's `luts` module)

    /// The table of the LUT the edit names, on the renderer, when this iPhone has its file: after the edit names
    /// another, or the file was brought in (`LutPanel`). The loupe's tile reads its whole photo's.
    func loadLookTable() {
        guard let id = recipe.lut?.id, renderer?.lookTables[id] == nil, let table = LutLibrary.shared.table(id) else { return }
        try? renderer?.setLookTable(table, id: id)
        if loupeOn { refreshLoupe() }
    }

    /// Drops a removed LUT's table from the renderer, so the photo shows what this iPhone can now render.
    func forgetLookTable(_ id: String) {
        try? renderer?.setLookTable(nil, id: id)
        if loupeOn { refreshLoupe() }
    }

    // MARK: Stocks (the web's `film` module's stocks)

    /// The model of the stock the edit's black and white names, on the renderer, when this iPhone has its file:
    /// after the edit names another, or the file was brought in (`StockSection`).
    func loadStock() async {
        guard let id = recipe.monochrome?.stock, renderer?.stocks[id] == nil, let m = await StockShelf.shared.model(id) else { return }
        renderer?.setStock(m, id: id)
        if loupeOn { refreshLoupe() }
    }

    /// The model of the stock `recipe` names, for an export; nil when there is none or this iPhone hasn't its file.
    func stockModel(for recipe: EditRecipe) async -> StockModel? {
        guard let id = recipe.monochrome?.stock else { return nil }
        return await StockShelf.shared.model(id)
    }

    /// The colour stock `recipe`'s film names, as the screen renders it, for an export: the renderer's, or asked of
    /// the server when it is still on its way; nil when it names none or the server can't send it (the screen then
    /// shows the edit held back, or without it once Edit without it was chosen).
    func slideStock(for recipe: EditRecipe) async -> SlideStock? {
        guard let id = recipe.film?.stock, !id.isEmpty, recipe.monochrome == nil else { return nil }
        if let s = renderer?.slideStock, s.id == id { return s }
        return try? await ColourStocks.shared.stock(id)
    }

    /// The table of the LUT `recipe` names, for an export; nil when there is none or this iPhone hasn't its file.
    func lookTable(for recipe: EditRecipe) -> CubeLut? { recipe.lut.flatMap { LutLibrary.shared.table($0.id) } }

    /// A layer on the model's mask `name`, as `addMask` adds one.
    func addModelMask(_ name: String) {
        guard recipe.masks.count < MaskLayer.maxLayers else { return }
        recipe.masks.append(MaskLayer(mask: name))
        maskSelected = recipe.masks.count - 1
        maskShown = true
        brush.erase = nil
        commit()
    }

    /// The stroke being painted, live in the recipe as its layer's last; `startStroke` adds it, `endStroke` keeps it
    /// simplified (the web's `startStroke`, `extendStroke`, `endStroke`).
    private var stroking: (layer: Int, points: [SIMD2<Double>])?

    /// A finger down on the photo with the brush on, at `p` (0…1 of the picture).
    func startStroke(at p: CGPoint) {
        guard painting, let i = maskSelected, let erase = brush.erase else { return }
        let q = SIMD2(Double(p.x), Double(p.y))
        var stroke = Stroke(erase: erase, size: brush.size, feather: brush.feather, flow: brush.flow)
        stroke.points = [[q.x, q.y]]
        recipe.masks[i].strokes.append(stroke)
        stroking = (i, [q])
    }

    /// The finger moved: a point when it has gone a fraction of the radius (smooth curves without a point a pixel).
    func extendStroke(to p: CGPoint) {
        guard var s = stroking, recipe.masks.indices.contains(s.layer), let size = pictureSize,
              let stroke = recipe.masks[s.layer].strokes.last, let last = s.points.last else { return }
        let (w, h) = (Double(size.x), Double(size.y))
        let q = SIMD2(Double(p.x), Double(p.y))
        let spacing = max(1, 0.15 * stroke.radius * max(w, h))
        guard ((q.x - last.x) * w * (q.x - last.x) * w + (q.y - last.y) * h * (q.y - last.y) * h).squareRoot() >= spacing else { return }
        s.points.append(q)
        stroking = s
        recipe.masks[s.layer].strokes[recipe.masks[s.layer].strokes.count - 1].points.append([q.x, q.y])
    }

    /// The finger lifted: the stroke kept, simplified and rounded, as one step to undo.
    func endStroke() {
        guard let s = stroking else { return }
        stroking = nil
        guard recipe.masks.indices.contains(s.layer), let stroke = recipe.masks[s.layer].strokes.last, let size = pictureSize else { return }
        recipe.masks[s.layer].strokes[recipe.masks[s.layer].strokes.count - 1] = stroke.saved(width: size.x, height: size.y)
        commit()
    }

    /// A second finger came: that was a pinch, not a stroke.
    func cancelStroke() {
        guard let s = stroking else { return }
        stroking = nil
        if recipe.masks.indices.contains(s.layer), !recipe.masks[s.layer].strokes.isEmpty { recipe.masks[s.layer].strokes.removeLast() }
    }

    // MARK: Loupe

    /// The detail at full resolution, around a point of the photo: Tonalité's loupe, on the device.
    let loupeRenderer: PhotoRenderer?
    var loupeOn = false { didSet { refreshLoupe() } }
    /// Where the loupe looks: 0…1 across and down the photo.
    var loupeCenter = CGPoint(x: 0.5, y: 0.5) { didSet { refreshLoupe() } }
    /// 1, 1.5 or 2: one image pixel is this many screen pixels.
    var loupeScale = UserDefaults.standard.object(forKey: "loupeScale") as? Double ?? 1 {
        didSet {
            UserDefaults.standard.set(loupeScale, forKey: "loupeScale")
            refreshLoupe()
        }
    }
    static let loupeScales = [1.0, 1.5, 2.0]
    /// The loupe's side on the screen, in pixels: set by its view.
    var loupePixels = 0 { didSet { if loupePixels != oldValue { refreshLoupe() } } }
    private(set) var loupeLoading = false
    /// The open photo's file, when it has one on the phone (a server photo has none, its original brought for the
    /// loupe aside): what the model masks, the depth map, Match the camera and the camera's rendering read.
    private var sourceURL: URL?
    /// Where the loupe's full-resolution tiles come from, and the focus measure's: the photo's file; a server photo's
    /// mosaic, the one its picture was developed from; or its original, brought when first asked for
    /// (`bringOriginal`). Nil until then (docs/DESIGN.md, "Inspecting").
    private var loupeSource: PhotoSource?
    /// A server photo's original, being brought or refused.
    private var originalTask: Task<Void, Never>?
    private var originalRefused = false
    private var loupeTask: Task<Void, Never>?
    /// The loupe's decode under way, if one is: the next waits for it.
    private var loupeDecoding: Task<Void, Never>?
    /// The photo's noise at full size, measured once per photo on its centre when noise reduction first asks for it
    /// while the loupe is open: what the loupe's tile is denoised with (the screen's picture measures its own proxy,
    /// as the web does).
    private var fullNoise: DetailNoise?
    private var fullNoiseTask: Task<Void, Never>?
    /// The lens correction the loupe's tile was decoded for: a change re-decodes it, with the margin the new one reads.
    private var loupeLens: Lens?
    /// The loupe decodes from the photo's file or the server's mosaic; a server photo without one has its original
    /// brought where the server sends it.
    var hasLoupe: Bool {
        loupeSource != nil || (serverPhoto != nil && !originalRefused && YourServer.shared.sendsOriginals)
    }

    #if DEBUG
    /// The decoded tile's pixels, digested (`-TonaliteLoupeDigest`): the crawl compares a server photo's loupe with the
    /// same file's opened on the phone (ServerPhotoCrawl's loupe tests).
    private(set) var loupeDigest: String?

    private static func digest(_ texture: MTLTexture, gpu: GPU) -> String? {
        let d = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: texture.pixelFormat, width: texture.width, height: texture.height, mipmapped: false)
        d.storageMode = .shared
        guard texture.pixelFormat == .rgba16Float, let shared = gpu.device.makeTexture(descriptor: d),
              let commands = gpu.queue.makeCommandBuffer(), let blit = commands.makeBlitCommandEncoder()
        else { return nil }
        blit.copy(from: texture, to: shared)
        blit.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        var bytes = [UInt8](repeating: 0, count: texture.width * texture.height * 8)
        shared.getBytes(&bytes, bytesPerRow: texture.width * 8, from: MTLRegionMake2D(0, 0, texture.width, texture.height), mipmapLevel: 0)
        var h = SHA256Hasher()
        h.update(Data(bytes))
        return "\(texture.width)x\(texture.height) " + String(h.hex().prefix(16))
    }
    #endif

    func nextLoupeScale() {
        let i = Self.loupeScales.firstIndex(of: loupeScale) ?? 0
        loupeScale = Self.loupeScales[(i + 1) % Self.loupeScales.count]
    }

    /// A new tile 250 ms after the last move: decoded at full resolution, developed with the edit as it is then.
    private func refreshLoupe() {
        loupeTask?.cancel()
        guard loupeOn, let decoder, loupePixels > 0 else { return }
        guard let source = loupeSource else { return bringOriginal() }
        let center = loupeCenter
        let size = min(2048, Int((Double(loupePixels) / loupeScale).rounded()))
        // As the screen's picture was decoded, not as the switch says: a server photo's picture is its proxy, which
        // has no tone map of the file's own (a server of process 12 applies none), whatever the edit's recipe says
        // (IMG_3574.dng's moon was 2.8 stops darker in the loupe, 2026-12-21). A file's follows its switch, as the
        // picture is decoded again when it turns (`redecode`).
        let toneMap = decodedToneMap
        // A lens correction reads around the tile: the tile is decoded with that margin (`LensModel.sourceBounds`).
        let lens = loupeRenderer?.recipe.lens ?? recipe.lens
        loupeLens = lens
        let reading = Self.lensReading(profile: lensProfile, lens: lens)
        // One tile at a time (the web's b14e24d): a decode isn't stopped by a newer move, so moves made while one is
        // under way wait for it, and only the latest is decoded then.
        let before = loupeDecoding
        loupeTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            await before?.value
            guard !Task.isCancelled, let me = self else { return }
            me.loupeLoading = true
            let decode = Task.detached(priority: .userInitiated) {
                try? decoder.decodeRegion(source, center: center, size: size, toneMap: toneMap, reading: reading)
            }
            me.loupeDecoding = Task { _ = await decode.value }
            let tile = await decode.value
            guard let self, !Task.isCancelled else { return }
            self.loupeLoading = false
            if let tile, source.id == self.loupeSource?.id {
                // As the tile was decoded: for a server photo's original, the phone's decode of it, not the proxy's.
                self.loupeRenderer?.isRAW = tile.isRAW
                self.loupeRenderer?.asShot = tile.asShot
                // Highlights by region reads the whole photo's map, the one the screen's picture was made with.
                // The tile sits at its own origin in the frame; with a margin, the texture starts before it.
                let shown = tile.shown?.origin ?? .zero
                if let renderer = self.renderer, let (origin, frame) = tile.placement {
                    self.loupeRenderer?.partOf = (
                        renderer, SIMD2(Float(origin.x + shown.x), Float(origin.y + shown.y)),
                        SIMD2(Float(frame.width), Float(frame.height)))
                }
                self.loupeRenderer?.output = tile.shown.map {
                    (SIMD2(Int($0.origin.x.rounded()), Int($0.origin.y.rounded())), SIMD2(Int($0.size.width.rounded()), Int($0.size.height.rounded())))
                }
                self.loupeRenderer?.image = tile.texture
                self.measureFullNoise()
                #if DEBUG
                if ProcessInfo.processInfo.arguments.contains("-TonaliteLoupeDigest"), let gpu = self.renderer?.gpu {
                    self.loupeDigest = Self.digest(tile.texture, gpu: gpu)
                }
                #endif
            }
        }
    }

    /// The rectangle of the photo (upright, pixels) a lens correction of `tile` reads from, with the remap's taps
    /// around it: what the loupe decodes for the tile.
    nonisolated static func lensReadRect(_ tile: CGRect, frame: CGSize, profile: LensProfile, lens: Lens) -> CGRect {
        let e = LensModel.effective(profile, lens, aspect: frame.width / max(frame.height, 1))
        guard e.flags != 0 else { return tile }
        let p = LensModel.Params(e, center: profile.center, frame: SIMD2(Int(frame.width), Int(frame.height)))
        let b = p.sourceBounds(x: tile.minX, y: tile.minY, width: tile.width, height: tile.height)
        return CGRect(x: b.x0 - 3, y: b.y0 - 3, width: b.x1 - b.x0 + 6, height: b.y1 - b.y0 + 6).integral
    }

    /// What the loupe's decode reads for a tile: `lensReadRect`, while the edit corrects the lens of a file with a
    /// profile; nil otherwise, and the tile itself is decoded.
    nonisolated static func lensReading(profile: LensProfile?, lens: Lens?) -> (@Sendable (CGRect, CGSize) -> CGRect)? {
        guard let profile, let lens else { return nil }
        return { tile, frame in lensReadRect(tile, frame: frame, profile: profile, lens: lens) }
    }

    // MARK: The file's lens profile

    /// The lens corrections the open photo's file carries (a DNG's own opcodes), read once per photo off the main
    /// thread; nil for a file without them, or until read.
    private(set) var lensProfile: LensProfile?
    private var lensProfileTask: Task<Void, Never>?

    private func readLensProfile(_ url: URL?) {
        lensProfileTask?.cancel()
        lensProfileTask = nil
        lensProfile = nil
        renderer?.lensProfile = nil
        loupeRenderer?.lensProfile = nil
        guard let url else { return }
        lensProfileTask = Task { [weak self] in
            let profile = await Task.detached(priority: .userInitiated) { ImageDecoder.lensProfile(url: url) }.value
            guard let self, !Task.isCancelled, self.sourceURL == url else { return }
            self.lensProfileTask = nil
            self.lensProfile = profile
            self.renderer?.lensProfile = profile
            self.loupeRenderer?.lensProfile = profile
            if profile != nil, self.recipe.lens != nil { self.refreshLoupe() }
        }
    }

    /// Lens correction on (from the file's profile) or off, as the Lens tool's chips ask.
    func setLens(_ on: Bool) {
        guard (recipe.lens != nil) != on else { return }
        recipe.lens = on ? Lens(profile: lensProfile?.id ?? "dng") : nil
        commit()
    }

    /// Measures the whole photo's noise at full size, once, for the loupe's tile; nothing until the edit asks for
    /// noise reduction.
    private func measureFullNoise() {
        guard recipe.detail?.denoises == true, fullNoise == nil, fullNoiseTask == nil, loupeOn,
              let decoder, let source = loupeSource, let loupe = loupeRenderer
        else { return }
        let toneMap = decodedToneMap
        fullNoiseTask = Task { [weak self] in
            let centre = try? await Task.detached(priority: .userInitiated) {
                try decoder.decodeRegion(source, center: CGPoint(x: 0.5, y: 0.5), size: DetailFilter.measureSide, toneMap: toneMap)
            }.value
            var noise: DetailNoise?
            if let centre { noise = await loupe.measureNoise(from: centre.texture) }
            guard let self else { return }
            self.fullNoiseTask = nil
            if let noise, self.loupeSource?.id == source.id {
                self.fullNoise = noise
                self.loupeRenderer?.noise = noise
            }
        }
    }

    /// The loupe develops as the photo does.
    private func prepareLoupe(isRAW: Bool, asShot: Chromaticity, source: PhotoSource) {
        loupeRenderer?.image = nil
        fullNoiseTask?.cancel()
        fullNoiseTask = nil
        fullNoise = nil
        loupeRenderer?.noise = nil
        loupeRenderer?.isRAW = isRAW
        loupeRenderer?.asShot = asShot
        loupeRenderer?.sensor = renderer?.sensor
        loupeRenderer?.balance = renderer?.balance
        loupeRenderer?.recipe = recipe
        loupeSource = source
        refreshLoupe()
        if peaking { measureFocus() }
    }

    /// A server photo without a mosaic (a ProRAW, a linear DNG, a JPEG or HEIC: the server's `422`): its own file,
    /// brought from the server (`…/original`, kept in the caches folder by its ETag) when the loupe or the focus
    /// measure first asks, and read as the same file opened on the phone is.
    private func bringOriginal() {
        guard loupeSource == nil, originalTask == nil, !originalRefused, let photo = serverPhoto,
              YourServer.shared.sendsOriginals, let (server, token) = YourServer.shared.credentials
        else { return }
        let key = photo.key, client = client
        loupeLoading = true
        focusMeasuring = peaking
        originalTask = Task { [weak self] in
            let file: Result<URL, Error>
            do { file = .success(try await client.originalFile(server: server, token: token, key: key)) } catch { file = .failure(error) }
            guard let self, !Task.isCancelled, self.serverPhoto?.key == key else { return }
            self.originalTask = nil
            self.loupeLoading = false
            self.focusMeasuring = false
            switch file {
            case .success(let url):
                self.prepareLoupe(isRAW: self.renderer?.isRAW ?? false, asShot: self.renderer?.asShot ?? WhitePoint.d65, source: .file(url))
            case .failure(let error):
                self.originalRefused = true
                self.loupeOn = false
                self.peaking = false
                self.notice = "Couldn’t bring the photo’s file from your server for the loupe: \(error)"
            }
        }
    }

    // MARK: The camera's tone map

    /// Apple's ProRAW carries a local tone map (DNG's ProfileGainTableMap) that Photos applies. On, it is applied in
    /// the linear light before the develop; off, the photo is Tonalité's rendering alone. Saved with each photo, on
    /// for a new one (the owner's choice, 2026-12-08), as Tonalité's server does.
    var cameraToneMap: Bool { recipe.cameraToneMap }

    /// The look: colour, colour film or black and white (Tonalité's `setLook`). Black and white keeps a colour film's
    /// settings for the way back, as Tonalité does; Colour drops both; Colour film starts with a new film's numbers (the
    /// web's `startColourFilm`), or the one kept. One change, one undo step.
    func setLook(_ look: Look) {
        guard look != self.look else { return }
        applyLook(look)
        commit()
    }

    private func applyLook(_ look: Look) {
        guard look != self.look else { return }
        switch look {
        case .mono:
            recipe.monochrome = Monochrome()
        case .colour:
            recipe.monochrome = nil
            recipe.film = nil
        case .film:
            recipe.monochrome = nil
            if recipe.film == nil { recipe.film = Film() }
        }
    }

    var look: Look { recipe.monochrome != nil ? .mono : recipe.film != nil ? .film : .colour }

    /// B&W and film's one menu (the owner, 2026-12-21): No film, Colour film, Black & white, or Film negative. A
    /// negative (`negative`) is apart from the look in the edit, so a negative keeps its look (colour, colour film or
    /// black and white), chosen under it.
    var filmType: FilmType {
        if recipe.negative != nil { return .negative }
        return switch look {
        case .colour: .none
        case .film: .film
        case .mono: .mono
        }
    }

    /// One of the Film type menu's options: one change, one undo step. Film negative starts a negative over the look
    /// as it is; the others take the negative off (its white balance back to as shot, as `setNegative`) and set the
    /// look. The chosen option chosen again stays: No film is one of them.
    func setFilmType(_ type: FilmType) {
        guard type != filmType else { return }
        if type == .negative { return setNegative(true) }
        pickingBase = false
        if recipe.negative != nil {
            recipe.negative = nil
            recipe.whiteBalance = nil
        }
        let look: Look = switch type {
        case .none, .negative: .colour
        case .film: .film
        case .mono: .mono
        }
        applyLook(look)
        commit()
    }

    /// One of black and white's choices (film type, filter, light, developer, print): one change, one undo step.
    func setMonochrome(_ change: (inout Monochrome) -> Void) {
        guard var m = recipe.monochrome else { return }
        change(&m)
        guard m != recipe.monochrome else { return }
        recipe.monochrome = m
        commit()
    }

    /// The switch in Light: one change, one undo step.
    func setCameraToneMap(_ on: Bool) {
        guard recipe.cameraToneMap != on else { return }
        recipe.cameraToneMap = on
        commit()
    }

    /// The open photo carries its own tone map: Light offers the switch.
    private(set) var carriesToneMap = false
    /// Whether the photo on screen was decoded with it: what the loupe's tiles are decoded with too.
    private var decodedToneMap = true
    /// The long edge the open photo was decoded at.
    private var shownLongEdge = 0
    private var redecoding: Task<Void, Never>?

    /// The open photo decoded again, as the tone map now says; the edit, zoom and loupe stay.
    private func redecode() {
        guard let decoder, let url = sourceURL, shownLongEdge > 0 else { return }
        let longEdge = shownLongEdge, toneMap = cameraToneMap
        decodedToneMap = toneMap
        redecoding?.cancel()
        redecoding = Task {
            guard let decoded = try? await Task.detached(priority: .userInitiated, operation: {
                try decoder.decode(url, maxDimension: longEdge, toneMap: toneMap)
            }).value, !Task.isCancelled, url == sourceURL else { return }
            renderer?.image = decoded.texture
            clippedPixels = decoded.clipped
            refreshLoupe()
        }
    }

    // MARK: Match the camera

    /// What Match the camera is doing, while it works; what it did, after.
    private(set) var matchStatus: String?
    private(set) var matching = false

    /// Fits the look to the camera's own rendering of this RAW (Tonalité's Match the camera), as one change.
    func matchCamera() {
        guard let decoder, let gpu = renderer?.gpu, let url = sourceURL, !matching, !isDeveloped else { return }
        matching = true
        matchStatus = "Comparing with the camera…"
        let start = recipe
        Task {
            do {
                let outcome = try await Task.detached(priority: .userInitiated) {
                    try await CameraMatch.run(url: url, start: start, gpu: gpu, decoder: decoder) { step in
                        Task { @MainActor [weak self] in self?.matchStatus = step }
                    }
                }.value
                let fit = outcome.fit
                if fit.after < fit.before {
                    recipe = fit.recipe
                    commit()
                }
                let from = outcome.from == .embeddedPreview ? "the camera's preview" : "Apple's rendering"
                matchStatus = fit.after < fit.before
                    ? String(format: "Matched to %@: difference %.1f → %.1f.", from, fit.before, fit.after)
                    : "Already as close to \(from) as these controls get."
            } catch {
                matchStatus = "Couldn't match the camera: \(error)"
            }
            matching = false
        }
    }

    // MARK: Undo

    /// The recipe as of the last finished gesture, and the ones before and after it.
    private var committed = EditRecipe()
    private(set) var undoStack: [EditRecipe] = []
    private(set) var redoStack: [EditRecipe] = []
    var canUndo: Bool { !undoStack.isEmpty && phase == .showing }
    var canRedo: Bool { !redoStack.isEmpty && phase == .showing }

    /// A gesture ended: what the recipe is now is a step undo can go back from, and, after a pause, a checkpoint.
    /// A copied look's sections taken into the edit, one step (Paste beside Undo, the web's 818c544).
    func paste(_ look: LookClipboard) {
        EditSection.take(look.sections, from: look.edit, into: &recipe)
        commit()
    }

    func commit() {
        if recipe != committed {
            UsageLog.shared.step("edit", Setting.summary(from: committed, to: recipe))
            undoStack.append(committed)
            redoStack.removeAll()
            committed = recipe
        }
        scheduleCheckpoint()
    }

    func undo() {
        guard let previous = undoStack.popLast() else { return }
        UsageLog.shared.step("undo", Setting.summary(from: previous, to: recipe))
        redoStack.append(recipe)
        recipe = previous
        committed = previous
        scheduleCheckpoint()
    }

    func redo() {
        guard let next = redoStack.popLast() else { return }
        UsageLog.shared.step("redo", Setting.summary(from: recipe, to: next))
        undoStack.append(recipe)
        recipe = next
        committed = next
        scheduleCheckpoint()
    }

    // MARK: Saving in the app, and the history

    /// A pause after a gesture saves a checkpoint; a change waits this long before it is kept as a draft.
    static let checkpointDelay = Duration.seconds(4)
    static let draftDelay = Duration.milliseconds(500)

    /// The open photo's history and draft, as stored.
    private(set) var edit: PhotoEdit?
    /// Where the open photo's edit is kept: its library identifier.
    private var editKey: String?
    private let store = try? EditStore.standard()
    /// This opening of the photo: its own checkpoints fold together.
    private var editSession = UUID().uuidString
    private var draftTask: Task<Void, Never>?
    private var checkpointTask: Task<Void, Never>?
    /// A version shown while a finger holds its row in History, instead of the edit.
    private(set) var comparing: String?

    var history: History? { edit?.history }

    /// Continuous change: keep a draft soon; a checkpoint waits for the gesture to end.
    private func changed() {
        checkpointTask?.cancel()
        draftTask?.cancel()
        guard edit != nil, serverPhoto == nil else { return }
        draftTask = Task { [weak self] in
            try? await Task.sleep(for: Self.draftDelay)
            guard !Task.isCancelled, let self, var edit = self.edit else { return }
            edit.draft = self.recipe == edit.history.headNode.recipe
                ? nil : PhotoEdit.Draft(recipe: self.recipe, base: edit.history.head, saved: Date())
            self.edit = edit
            self.persist()
        }
    }

    private func scheduleCheckpoint() {
        checkpointTask?.cancel()
        guard edit != nil else { return }
        checkpointTask = Task { [weak self] in
            try? await Task.sleep(for: Self.checkpointDelay)
            guard !Task.isCancelled else { return }
            self?.record(checkpoint: true)
        }
    }

    /// Records the edit as it is now in the history: a checkpoint, or a save (leaving the app, exporting).
    private func record(checkpoint: Bool) {
        checkpointTask?.cancel()
        draftTask?.cancel()
        if serverPhoto != nil {
            saveToServer(checkpoint: checkpoint)
            return
        }
        guard var edit else { return }
        edit.history.commit(recipe, base: edit.history.head, checkpoint: checkpoint, session: editSession)
        edit.draft = nil
        self.edit = edit
        persist()
    }

    /// The app is leaving the screen: whatever is in progress is saved now.
    func saveNow() {
        guard edit != nil else { return }
        record(checkpoint: false)
    }

    private func persist() {
        guard let store, let edit, let editKey, serverPhoto == nil else { return }
        do {
            try store.save(edit, for: editKey)
        } catch {
            notice = "Couldn't keep this edit: \(error.localizedDescription)"
        }
    }

    /// Opens a version: it becomes the edit (one undo step), and the next change builds on it, branching if it has
    /// later versions.
    func open(version id: String) {
        // A photo on your server: the version made current there (a checkout), so that edits from it branch on the
        // server too. Opened on the phone alone, each save from it was merged into the server's latest as though
        // another device had made it (the owner, 2026-12-19: "Merged with a save made elsewhere" at each change).
        if serverPhoto != nil {
            return onServer("open this version", adopt: true) { c, s, t, k in try await c.checkoutVersion(server: s, token: t, key: k, node: id) }
        }
        guard var edit, let r = edit.history.checkout(id) else { return }
        checkpointTask?.cancel()
        edit.draft = nil
        self.edit = edit
        stopComparing()
        recipe = r
        draftTask?.cancel()
        if recipe != committed {
            undoStack.append(committed)
            redoStack.removeAll()
            committed = recipe
        }
        persist()
    }

    /// While a finger holds a version: show it instead of the edit.
    func compare(_ id: String?) {
        comparing = id
        showRecipes()
    }

    func stopComparing() { compare(nil) }

    // MARK: Comparing (Tonalité's View: hold the photo, the split, the camera's rendering)

    /// The version the edit is compared with: what holding the photo shows, and what is left of the split's line.
    /// `nil` is the photo as shot (as saved, for a developed file), as in Tonalité until a version is chosen.
    var comparedWith: String? { didSet { showRecipes() } }
    /// A finger holds the photo: the compared version is shown instead of the edit.
    var holding = false { didSet { if holding != oldValue { showRecipes() } } }
    /// The compared version left of a line, the edit right of it.
    var split = false {
        didSet {
            if split { showCamera = false }
            showRecipes()
        }
    }
    /// Where the split's line is, as a share of the photo's width.
    var splitAt = 0.5 { didSet { showRecipes() } }

    /// What the compared version is called on the photo.
    var comparedName: String {
        if let id = comparedWith, let history, let node = history.node(id) {
            if let label = node.label { return label }
            if id == History.original { return isDeveloped ? "As saved" : "As shot" }
            return "Version, \(node.updated.formatted(date: .omitted, time: .shortened))"
        }
        return isDeveloped ? "As saved" : "As shot"
    }

    /// The compared version's recipe. As shot is a new photo's edit, with the tone map as decoded (it is part of the
    /// decode, so the comparison is of the edit alone).
    private var comparedRecipe: EditRecipe {
        if let id = comparedWith, let r = history?.node(id)?.recipe { return r }
        var r = EditRecipe()
        r.cameraToneMap = recipe.cameraToneMap
        return r
    }

    /// What the renderers show: a version held in History, the compared one while the photo is held, else the edit;
    /// and the split.
    private func showRecipes() {
        var shown = comparing.flatMap { history?.node($0)?.recipe } ?? (holding ? comparedRecipe : recipe)
        // Waiting for what the edit needs from the server (a colour stock or the file's camera profile, just chosen
        // or undone to): the picture as it was stays until it lands, as the web draws nothing new while an edit's
        // needs aren't in hand (editor.svelte.ts's `blocked`); at the opening there is no picture yet, and the
        // incomplete edit says what is being read.
        if waits(for: shown), let last = lastComplete { shown = last } else if !waits(for: shown) { lastComplete = shown }
        renderer?.recipe = shown
        renderer?.geometry = displayedGeometry(shown)
        loupeRenderer?.recipe = shown
        measureFullNoise()
        // The lens correction sets what the loupe's tile reads around itself: changed, the tile is decoded again.
        if shown.lens != loupeLens, lensProfile != nil { refreshLoupe() }
        renderer?.split = split && comparing == nil && !holding ? (comparedRecipe, splitAt) : nil
        let mask = masking && maskShown && comparing == nil && !holding ? maskSelected : nil
        renderer?.shownMask = mask
        loupeRenderer?.shownMask = mask
    }

    /// The last recipe shown with all it needs in hand: what stays on screen while a new need is read.
    private var lastComplete: EditRecipe?

    /// Whether `r` needs something from the server that is being read: its colour stock, or its file's camera profile.
    private func waits(for r: EditRecipe) -> Bool {
        if let id = r.film?.stock, !id.isEmpty, r.monochrome == nil, filmStock == .asking(id) { return true }
        return r.cameraProfile == EditRecipe.fileProfile && serverPhoto != nil && fileProfile == .asking
    }

    /// The camera's own rendering beside the edit, at its zoom: a RAW's embedded JPEG, or Apple's rendering.
    var showCamera = false {
        didSet {
            guard showCamera != oldValue else { return }
            if showCamera {
                split = false
                loadCamera()
            }
        }
    }
    let cameraRenderer: PhotoRenderer?
    private(set) var cameraLoading = false
    /// Where the rendering beside the edit came from.
    private(set) var cameraFrom: ImageDecoder.CameraRendering?
    private var cameraTask: Task<Void, Never>?
    private var cameraFor: (URL, Int, Int)?

    /// The camera's rendering at the size the photo is shown, made once per photo.
    private func loadCamera() {
        guard let decoder, let url = sourceURL, let size = renderer?.imageSize, !isDeveloped else {
            showCamera = false
            return
        }
        let w = Int(size.width), h = Int(size.height)
        if let cameraFor, cameraFor.0 == url, cameraFor.1 == w, cameraFor.2 == h, cameraRenderer?.image != nil { return }
        cameraTask?.cancel()
        cameraLoading = true
        cameraTask = Task { [weak self] in
            let made = try? await Task.detached(priority: .userInitiated) {
                try decoder.cameraTexture(url, width: w, height: h)
            }.value
            guard let self, !Task.isCancelled else { return }
            self.cameraLoading = false
            guard let made else {
                self.notice = "This photo has no rendering of the camera's own to show."
                self.showCamera = false
                return
            }
            self.cameraRenderer?.image = made.texture
            self.cameraFrom = made.from
            self.cameraFor = (url, w, h)
        }
    }

    /// A snapshot (Tonalité's SnapshotsBar): the edit saved now as a version, and named, so it is never folded into a
    /// later step.
    func takeSnapshot(_ name: String) async {
        guard edit != nil else { return }
        record(checkpoint: false)
        if serverPhoto != nil { await serverSaves?.value }
        guard let head = edit?.history.head else { return }
        setLabel(head, name)
    }

    func setLabel(_ id: String, _ label: String?) {
        // A photo on your server: named there, where its history is (saved only on the phone, it was lost).
        if serverPhoto != nil { return onServer("name this version") { c, s, t, k in try await c.labelVersion(server: s, token: t, key: k, node: id, label: label) } }
        edit?.history.setLabel(id, label)
        persist()
    }

    /// Deletes every version after `id` and opens it. It can't be undone.
    func deleteAfter(_ id: String) {
        guard edit != nil else { return }
        if serverPhoto != nil {
            return onServer("delete these versions", adopt: true) { c, s, t, k in try await c.deleteVersions(server: s, token: t, key: k, after: id) }
        }
        checkpointTask?.cancel()
        draftTask?.cancel()
        edit?.history.deleteAfter(id)
        edit?.draft = nil
        let r = edit?.history.headNode.recipe ?? EditRecipe()
        recipe = r
        draftTask?.cancel()
        startHistory(at: r)
        persist()
    }

    /// A change to a server photo's versions, made on the server once the saves under way have come back, then its
    /// edit and history read again. `adopt`: the edit it leaves current becomes the one shown (one undo step).
    /// A server without the route for devices (docs/PEER.md P-16) says so, and nothing changes on either side.
    private func onServer(_ what: String, adopt: Bool = false,
                          _ change: @escaping @Sendable (ServerClient, URL, String, String) async throws -> Void) {
        guard let photo = serverPhoto, let (server, token) = YourServer.shared.credentials else { return }
        checkpointTask?.cancel()
        let key = photo.key, client = client, previous = serverSaves
        serverWrites += 1
        serverSaves = Task { [weak self] in
            defer { self?.serverWrites -= 1 }
            await previous?.value
            do {
                try await change(client, server, token, key)
                async let state = client.edit(server: server, token: token, key: key)
                async let history = client.history(server: server, token: token, key: key)
                let (st, h) = try await (state, history)
                guard let self, self.serverPhoto?.key == key else { return }
                self.took(st, history: h)
                guard adopt, let r = self.edit?.history.headNode.recipe else { return }
                self.adoptServerHead(r)
            } catch {
                guard let self, self.serverPhoto?.key == key else { return }
                if case ServerError.notTonalite = error {
                    self.notice = "Your server doesn’t let this iPhone \(what) yet: nothing was changed. Its browser editor can."
                } else {
                    self.notice = "Couldn’t \(what) on your server: \(error)"
                }
            }
        }
    }

    /// Shows `r`, the head the server left current (a version opened or cut after from here, an edit made elsewhere
    /// heard on the stream): one undo step back to what was shown, as a version opened from History is.
    private func adoptServerHead(_ r: EditRecipe) {
        stopComparing()
        recipe = r
        if recipe != committed {
            undoStack.append(committed)
            redoStack.removeAll()
            committed = recipe
        }
    }

    /// Takes one section of another version into the edit: its light, its colour, its tone rendering.
    func use(_ section: EditSection, from id: String) {
        guard let other = edit?.history.node(id)?.recipe else { return }
        section.take(from: other, into: &recipe)
        commit()
    }

    /// Starts keeping `key`'s edit: its stored history, or a new one from what Photos holds. An edit Photos holds that
    /// the history doesn't (made on another device) becomes the current version. `crop`: the crop the photo's file
    /// asks for (`fileCrop`); a photo never edited opens cropped to it, as its first version here
    /// (`PhotoEdit.start`), and on a server shown so and saved with the edit's first save (`PhotoEdit.opening`).
    private func beginEdit(key: String, photos: EditRecipe, crop: Crop? = nil, look: Preset? = nil) -> (EditRecipe, before: EditRecipe?) {
        editKey = key
        photoKey = key
        copy = nil
        defer { copies = edit?.copies ?? [] }
        editSession = UUID().uuidString
        if let pending = pendingServerHistory {
            pendingServerHistory = nil
            let stored = PhotoEdit(history: History(server: pending))
            edit = stored
            return (stored.opening(cropped: crop), nil)
        }
        var stored: PhotoEdit, first = false
        do {
            let kept = try store?.load(key)
            first = kept == nil
            stored = kept ?? PhotoEdit(history: History(current: photos))
        } catch {
            notice = "This photo's saved history couldn't be read; it starts again from the edit Photos holds."
            stored = PhotoEdit(history: History(current: photos))
        }
        if !stored.history.nodes.contains(where: { $0.recipe == photos }) {
            stored.history.commit(photos, base: History.original, checkpoint: false, session: nil)
            stored.history.markExported()
            stored.draft = nil
        }
        stored.start(cropped: crop, session: editSession)
        var before: EditRecipe?
        if first, let look {
            let plain = stored.current
            var seen = plain
            look.apply(to: &seen)
            if stored.start(look: seen, named: "Look: \(look.name)", session: editSession) { before = plain }
        }
        edit = stored
        persist()
        return (stored.current, before)
    }

    // MARK: Virtual copies (the web's module `copies`, VirtualCopies.svelte and edit-session's `newCopy`)

    /// The photo's own key, while it or one of its copies is open (`editKey` is the copy's then).
    private(set) var photoKey: String?
    /// The copy open, or nil for the photo itself.
    private(set) var copy: PhotoEdit.VirtualCopy?
    /// The photo's copies, as its own edit lists them.
    private(set) var copies: [PhotoEdit.VirtualCopy] = []
    /// Copies are kept on this iPhone: not for a photo on your server, whose edit is the server's, nor for a film's grade,
    /// which is one edit.
    var offersCopies: Bool { photoKey != nil && serverPhoto == nil && grading == nil && store != nil }

    /// The photo's list of copies changed, in its own edit, whichever is open.
    private func changeCopies(_ change: (inout [PhotoEdit.VirtualCopy]) -> Void) {
        guard let photoKey, let store else { return }
        if copy == nil, var main = edit {
            change(&main.copies)
            edit = main
            persist()
            copies = main.copies
        } else if var main = (try? store.load(photoKey)) ?? nil {
            change(&main.copies)
            try? store.save(main, for: photoKey)
            copies = main.copies
        }
    }

    /// A new virtual copy named `name`, starting from the edit on screen or from another version's (`from`, History's
    /// version menu), saved first so nothing is left behind, and opened.
    func newCopy(_ name: String, from version: EditRecipe? = nil) {
        guard offersCopies, let photoKey, let store else { return }
        saveNow()
        let c = PhotoEdit.VirtualCopy(name: name)
        do {
            try store.save(PhotoEdit(history: History(current: version ?? recipe)), for: PhotoEdit.copyKey(photoKey, c.id))
        } catch {
            notice = "Couldn't make the copy: \(error.localizedDescription)"
            return
        }
        changeCopies { $0.append(c) }
        open(copy: c)
    }

    /// Opens copy `c`, or the photo's own edit for nil: the same photo, another edit and history.
    func open(copy c: PhotoEdit.VirtualCopy?) {
        guard offersCopies, let photoKey, let store, c != copy else { return }
        saveNow()
        let key = c.map { PhotoEdit.copyKey(photoKey, $0.id) } ?? photoKey
        guard let next = (try? store.load(key)) ?? nil else {
            notice = "That copy's edit couldn't be read."
            return
        }
        checkpointTask?.cancel()
        draftTask?.cancel()
        comparedWith = nil
        split = false
        editKey = key
        editSession = UUID().uuidString
        copy = c
        edit = next
        let r = next.current
        recipe = r
        startHistory(at: r)
    }

    func renameCopy(_ id: String, _ name: String) {
        changeCopies { list in
            if let i = list.firstIndex(where: { $0.id == id }) { list[i].name = name }
        }
        if copy?.id == id { copy = copies.first { $0.id == id } }
    }

    /// Takes copy `id` away, with its edit; not the copy open.
    func removeCopy(_ id: String) {
        guard copy?.id != id, let photoKey else { return }
        changeCopies { $0.removeAll { $0.id == id } }
        try? store?.remove(PhotoEdit.copyKey(photoKey, id))
    }

    private func startHistory(at recipe: EditRecipe) {
        undoStack.removeAll()
        redoStack.removeAll()
        committed = recipe
    }

    let renderer: PhotoRenderer?
    private let decoder: ImageDecoder?
    private let exporter: Exporter?
    private var loading: Task<Void, Never>?

    /// The open photo: its library identifier, its original file (kept for the full-size render when saving), and
    /// its Photos editing session.
    private var photoID: String?
    private var original: PhotoLibrary.Original?
    private var session: PhotoEditSession?
    /// What Recent lists the open photo under: its library identifier, or a shared photo's key.
    private var recentKey: String?

    /// The open photo is in the library, so its edit can be saved into it; a photo shared from another app isn't.
    var inLibrary: Bool { photoID != nil }

    init() {
        do {
            let gpu = try GPU()
            let renderer = try PhotoRenderer(gpu: gpu)
            let exporter = try Exporter(gpu: gpu)
            let loupe = try PhotoRenderer(gpu: gpu)
            loupe.pixelated = true
            loupe.measuresNoise = false
            let camera = try PhotoRenderer(gpu: gpu)
            camera.develops = false
            loupeRenderer = loupe
            cameraRenderer = camera
            self.renderer = renderer
            self.exporter = exporter
            decoder = ImageDecoder(gpu: gpu)
            connectHistogram()
        } catch {
            renderer = nil
            loupeRenderer = nil
            cameraRenderer = nil
            decoder = nil
            exporter = nil
            phase = .failed("The GPU couldn't start: \(error)")
        }
        Self.current = self
    }

    /// Opens a photo chosen in the picker, decoded to fit `longEdge` pixels (the screen's long side), and continues
    /// its edit if Tonalité made it.
    func open(_ item: PhotosPickerItem, longEdge: Int) {
        guard let id = item.itemIdentifier else {
            phase = .failed("That photo isn't in your library.")
            return
        }
        open(localIdentifier: id, longEdge: longEdge)
    }

    func open(localIdentifier id: String, longEdge: Int) {
        guard let decoder else { return }
        loading?.cancel()
        phase = .loading
        loading = Task {
            let status = await PhotoLibrary.requestAccess()
            guard status == .authorized || status == .limited else {
                phase = .failed(PhotoLibraryError.notAuthorized.description)
                return
            }
            do {
                let session = try await PhotoLibrary.beginEditing(localIdentifier: id, format: Self.format)
                let original = try await PhotoLibrary.original(localIdentifier: id)
                let photos = storedRecipe(session, key: id)
                let toneMap = toneMapToOpen(key: id, photos: photos)
                noteFirstOpen(raw: ImageDecoder.isRAW(original.url))
                let shots = Storage.shared.folders("Shots")
                let (decoded, around) = try await Task.detached(priority: .userInitiated) {
                    let decoded = try decoder.decode(original.url, maxDimension: longEdge, toneMap: toneMap)
                    return (decoded, FileSurround.read(original.url, fileName: original.filename, size: decoded.fullSize, shots: shots, key: id))
                }.value
                if Task.isCancelled {
                    try? FileManager.default.removeItem(at: original.url)
                    return
                }
                close()
                photoID = id
                recentKey = id
                self.original = original
                self.session = session
                show(decoded, key: id, photos: photos, fileName: original.filename, source: original.url,
                     longEdge: longEdge, toneMap: toneMap, crop: FileCrop.asked(by: original.url, decoded: decoded.fullSize),
                     around: around)
                RecentStore.shared.opened(id, fileName: original.filename)
            } catch is CancellationError {
                // A newer choice replaced this one.
            } catch {
                phase = .failed("\(error)")
            }
        }
    }

    /// Opens what Home lists: a photo in the library, or one shared from another app (while it is kept).
    /// The list the photo was opened from (Recent, as it was shown), for the previous and next photo (the web's
    /// 5980102); empty for a photo opened otherwise.
    private(set) var openedFrom: [String] = []
    @ObservationIgnored private var openedKey: String?
    @ObservationIgnored private var openedLongEdge = 0

    /// The photo before (-1) or after (1) this one in the list it was opened from, if there is one.
    func neighbour(_ by: Int) -> String? {
        guard let key = openedKey, let i = openedFrom.firstIndex(of: key), openedFrom.indices.contains(i + by) else { return nil }
        return openedFrom[i + by]
    }

    /// The previous or next photo opened in place of this one, its edit saved first as on leaving; Back still goes to
    /// the list.
    func step(_ by: Int) {
        guard let key = neighbour(by) else { return }
        let list = openedFrom
        closePhoto()
        openRecent(key, longEdge: openedLongEdge, list: list)
    }

    /// A photo opened otherwise than from a list: no previous or next.
    func forgetList() {
        openedFrom = []
        openedKey = nil
    }

    func openRecent(_ key: String, longEdge: Int, list: [String]? = nil) {
        if let list { openedFrom = list }
        openedKey = key
        openedLongEdge = longEdge
        if key.hasPrefix(ServerPhoto.recentPrefix) {
            let name = RecentStore.shared.entries.first { $0.key == key }?.fileName
            openServer(key: String(key.dropFirst(ServerPhoto.recentPrefix.count)), fileName: name, longEdge: longEdge)
            return
        }
        guard key.hasPrefix(ReceivedFiles.keyPrefix) else {
            open(localIdentifier: key, longEdge: longEdge)
            return
        }
        let recent = RecentStore.shared
        guard decoder != nil else { return }
        guard let directory = recent.sharedDirectory, let url = ReceivedFiles.stored(key, in: directory) else {
            recent.forget(key)
            notice = "That photo, shared from another app, is no longer kept in Tonalité. Share it again to continue its edit."
            return
        }
        let name = recent.entries.first { $0.key == key }?.fileName ?? url.lastPathComponent
        loading?.cancel()
        phase = .loading
        loading = Task {
            do {
                try await openFile(url, key: key, fileName: name, longEdge: longEdge)
            } catch is CancellationError {
            } catch {
                phase = .failed("\(error)")
            }
        }
    }

    /// A photo another app shared (Immich's share menu, Files): kept under its content's hash, read by what it holds
    /// whatever its name says, and opened, continuing its edit if it was shared before. It isn't in the library, so
    /// Export is how its result leaves Tonalité.
    /// A `.cube` file shared from another app (the web's LUT upload, `luts.ts`): kept with the LUTs, and said where
    /// to choose it. An open edit that names it, which this iPhone hadn't, shows its look now.
    func receiveLut(_ url: URL) {
        defer { SharedInbox.discard(url) }
        do {
            let info = try LutLibrary.shared.add(fileAt: url)
            if recipe.lut?.id == info.id {
                loadLookTable()
                notice = "“\(info.name)” is in your LUTs, and this photo’s look shows again."
            } else {
                notice = "“\(info.name)” is in your LUTs: choose it in Colour, LUT."
            }
        } catch {
            notice = "That .cube file couldn’t be used: \(error)"
        }
    }

    func receive(_ url: URL, longEdge: Int) {
        guard decoder != nil, let directory = RecentStore.shared.sharedDirectory else { return }
        loading?.cancel()
        phase = .loading
        loading = Task {
            do {
                let (received, look) = try await Task.detached(priority: .userInitiated) {
                    defer { SharedInbox.discard(url) }
                    // A shot of this phone's camera: with the look its screen had.
                    let received = try ReceivedFiles.receive(url, into: directory)
                    ShotPreviews.shared.opened(url, as: received.key)
                    return (received, PhotoLook.kept(beside: url))
                }.value
                try await openFile(received.url, key: received.key, fileName: received.fileName, longEdge: longEdge, look: look)
            } catch is CancellationError {
            } catch {
                phase = .failed("\(error)")
            }
        }
    }

    /// The history of the grade whose frame is open (GradeDesk.swift), or being opened; nil for a photo.
    private(set) var grading: String?

    /// A film's frame opened for its grade: the edit is the grade's own, whichever frame it is, and the frame has no place
    /// among the photos of Recent (the owner, 2026-12-18).
    func grade(_ frame: GradeFrame, longEdge: Int) {
        guard decoder != nil else { return }
        loading?.cancel()
        phase = .loading
        // Known at once: until this lets go of it, the desk keeps the frame and takes no settings (`GradeDesk.close`).
        grading = frame.history
        Self.current = self
        loading = Task {
            do {
                try await openFile(frame.picture, key: frame.history, fileName: frame.name, longEdge: longEdge, recent: false, grading: frame.history)
            } catch is CancellationError {
            } catch {
                phase = .failed("\(error)")
            }
        }
    }

    /// Opens a file kept in the app, and continues the edit kept under `key`; opened for the first time, it begins with
    /// `look`, the preset it was taken with.
    private func openFile(_ url: URL, key: String, fileName: String, longEdge: Int, recent: Bool = true, grading: String? = nil,
                          look: Preset? = nil) async throws {
        guard let decoder else { return }
        let toneMap = toneMapToOpen(key: key, photos: EditRecipe())
        noteFirstOpen(raw: ImageDecoder.isRAW(url))
        let shots = Storage.shared.folders("Shots")
        let (decoded, around) = try await Task.detached(priority: .userInitiated) {
            let decoded = try decoder.decode(url, maxDimension: longEdge, toneMap: toneMap)
            return (decoded, FileSurround.read(url, fileName: fileName, size: decoded.fullSize, shots: shots, key: key))
        }.value
        try Task.checkCancellation()
        close()
        recentKey = recent ? key : nil
        self.grading = grading
        show(decoded, key: key, photos: EditRecipe(), fileName: fileName, source: url, longEdge: longEdge, toneMap: toneMap,
             crop: FileCrop.asked(by: url, decoded: decoded.fullSize), around: around, look: look)
        if recent { RecentStore.shared.opened(key, fileName: fileName) }
    }

    /// Whether to decode `key`'s photo with its own tone map: as the edit `beginEdit` will continue says, read
    /// before the file is decoded so the photo is decoded once.
    private func toneMapToOpen(key: String, photos: EditRecipe) -> Bool {
        guard let stored = try? store?.load(key),
              stored.history.nodes.contains(where: { $0.recipe == photos })
        else { return photos.cameraToneMap }
        return stored.current.cameraToneMap
    }

    /// Shows a decoded photo and continues the edit kept under `key`; `photos` is the edit Photos holds (none for a
    /// file). `toneMap`: whether it was decoded with its own tone map.
    private func show(
        _ decoded: DecodedImage, key: String, photos: EditRecipe, fileName: String, source: URL?, longEdge: Int,
        toneMap: Bool, loupe: PhotoSource? = nil, crop: Crop? = nil, around: FileSurround? = nil, look: Preset? = nil
    ) {
        renderer?.asShot = decoded.asShot
        renderer?.sensor = decoded.camera
        renderer?.balance = decoded.balance
        clippedPixels = decoded.clipped
        pickingWhite = false
        knowsPhotosites = decoded.isRAW && decoded.camera != nil
        renderer?.isRAW = decoded.isRAW
        viewport = .fit
        renderer?.image = decoded.texture
        shownLongEdge = longEdge
        openedAt = longEdge
        self.around = around?.around
        aroundIsSaid = around?.isSaid ?? true
        lying = around?.byHand == true ? .byHand : .found
        mayLie = around?.mayLie ?? false
        likelyFocal = around?.focal
        carriesToneMap = decoded.carriesToneMap
        decodedToneMap = toneMap
        // Before the edit is set: should it differ from the decode after all, the photo is decoded again from here.
        sourceURL = source
        forgetModelMasks()
        forgetDepth()
        forgetFocus()
        readLensProfile(source)
        asShot = WhiteBalance(decoded.asShot)
        savedRecipe = photos
        fileCrop = crop
        let (current, before) = beginEdit(key: key, photos: photos, crop: crop, look: look)
        recipe = current
        renderer?.recipe = current
        startHistory(at: current)
        // The look it was taken with, one Undo away from the photo as it was.
        if let before { undoStack = [before] }
        filename = fileName
        // The iPhone's own photo: its masks made at once, Vision's subject among them, so that Subject is offered
        // only where one was found (the owner, 2026-12-18); a version on your server's masks reads those.
        if serverPhoto == nil, source != nil { askModelMasks() }
        clipHigh = AppSettings.shared.clipHighlights
        clipLow = AppSettings.shared.clipShadows
        originalTask?.cancel()
        originalTask = nil
        originalRefused = false
        if let loupe = loupe ?? source.map(PhotoSource.file) {
            prepareLoupe(isRAW: decoded.isRAW, asShot: decoded.asShot, source: loupe)
        } else {
            // A server photo with no mosaic: its original is brought when the loupe is opened again.
            loupeSource = nil
            loupeRenderer?.image = nil
            loupeOn = false
        }
        info = PhotoInfo(
            isRAW: decoded.isRAW, rawDecode: decoded.rawDecode, pixelWidth: Int(decoded.fullSize.width),
            pixelHeight: Int(decoded.fullSize.height),
            aspect: Double(decoded.texture.width) / Double(max(decoded.texture.height, 1)))
        // A RAW of the phone's own: the name of the camera profile its file carries, said in White balance, and the
        // colour stock its film names, asked of the paired server (a server photo's come with its meta and `take`).
        if serverPhoto == nil {
            fileProfileName = decoded.isRAW ? source.flatMap(Self.dngProfileName) : nil
            if decoded.isRAW, recipe.film?.stock.isEmpty == false { askFilmStock() }
        }
        // The kernels are made: the note is not shown again with this build.
        if firstOpenNote, ImageDecoder.kernelsReady { firstOpen.record() }
        phase = .showing
        refine()
    }

    /// The note on the first open, for this build of the app (the stamp Settings shows).
    private var firstOpen: FirstOpenNote { FirstOpenNote(build: SettingsView.build) }

    /// Before a photo is decoded: whether its open shows the note on the first open (`raw`: whether its decode runs
    /// the kernels).
    private func noteFirstOpen(raw: Bool) {
        firstOpenNote = phase == .loading && firstOpen.shows(raw: raw, kernelsReady: ImageDecoder.kernelsReady)
    }

    /// The `ProfileName` of the camera profile a DNG carries (DNG 1.7, tag 50936), as ImageIO reads it; nil for any
    /// other file, or a DNG without one.
    nonisolated static func dngProfileName(_ url: URL) -> String? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let all = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any],
              let dng = all[kCGImagePropertyDNGDictionary as String] as? [String: Any],
              let name = dng[kCGImagePropertyDNGProfileName as String] as? String, !name.isEmpty
        else { return nil }
        return name
    }

    // MARK: A photo on the server (library mode)

    /// The open photo, when it lives on the server (ServerPhotos.swift): its history is kept there.
    private var serverPhoto: ServerPhoto?
    /// Its history as read when opening, for `beginEdit`.
    private var pendingServerHistory: ServerHistory?
    /// Saves to the server go one after another, in order.
    private var serverSaves: Task<Void, Never>?
    private let client = ServerClient()
    /// The editor open, for the server's event stream (TimelineSync.swift, an `edit` event) and the saves sent again
    /// (EditSaveQueue.swift); one is made (ContentView).
    private(set) static weak var current: EditorModel?
    /// Saves and other writes of this phone's on their way to the server: an `edit` event heard meanwhile is theirs,
    /// or waits for their answer.
    private var serverWrites = 0
    /// The server's head moved (an `edit` event) while this phone had changes unsaved or a save on its way: nothing
    /// was read again; the next save's three-way merge puts both sides together (cleared by a save's answer).
    private(set) var behindServer = false

    var isServerPhoto: Bool { serverPhoto != nil }
    /// A save the server could not merge: the same settings set two ways, for the person to resolve
    /// (`ConflictSheet`). Until then the edit is the fork the save made; nothing is lost.
    private(set) var conflict: ServerEditState.Conflict?
    /// Theirs, as the server holds it, for the resolution.
    private var conflictTheirs: ServerEdit?

    /// Resolves the conflict: theirs, with the settings in `yours` taken from this phone's side, saved on top of
    /// theirs; the edit then is the resolution.
    func resolveConflict(yours: Set<String>) {
        guard let conflict, let theirs = conflictTheirs, let photo = serverPhoto,
              let (server, token) = YourServer.shared.credentials
        else { return }
        self.conflict = nil
        conflictTheirs = nil
        let resolved = ServerEdit.resolved(theirs: theirs, conflict: conflict, yours: yours)
        let (key, session, client) = (photo.key, editSession, client)
        let previous = serverSaves
        serverWrites += 1
        serverSaves = Task { [weak self] in
            defer { self?.serverWrites -= 1 }
            await previous?.value
            do {
                let state = try await client.save(
                    server: server, token: token, key: key, edit: resolved, base: conflict.theirs, checkpoint: false,
                    session: session, resolves: conflict.yours)
                let history = try await client.history(server: server, token: token, key: key)
                guard let self, self.serverPhoto?.key == key else { return }
                self.took(state, history: history)
                self.recipe = state.edit.recipe
                self.committed = self.recipe
            } catch {
                guard let self, self.serverPhoto?.key == key else { return }
                self.notice = "Couldn’t save the resolution to your server: \(error)"
            }
        }
    }

    /// Keeps the fork instead: the conflict is put away, the edit stays as it is, and the next save goes on it.
    func keepConflictLater() {
        conflict = nil
        conflictTheirs = nil
    }

    /// A save's answer taken in: the server's head and history, and what it says of the save.
    private func took(_ state: ServerEditState, history: ServerHistory) {
        behindServer = false
        serverPhoto?.update(with: history)
        serverPhoto?.head = state.head
        serverPhoto?.etag = state.etag
        if var edit {
            edit.history = History(nodes: History(server: history).nodes, head: state.head)
            edit.draft = nil
            self.edit = edit
        }
        // A value outside its slider's range (an edit made before the server kept them) was kept to it: the edit here is
        // then the one saved, unless something changed meanwhile, whose own save does the same. No undo step: nothing the
        // person did.
        var kept = false
        if !state.clamped.isEmpty, let saved = edit?.history.headNode.recipe, recipe != saved, recipe.inRange == saved.inRange {
            (recipe, committed, kept) = (saved, saved, true)
        }
        if let conflict = state.conflict {
            self.conflict = conflict
            conflictTheirs = serverPhoto?.trees[conflict.theirs]
            if conflictTheirs == nil {
                // The server's head as the history has it.
                conflictTheirs = history.nodes.first { $0.id == conflict.theirs }?.edit
            }
        } else if state.merged != nil {
            notice = "Merged with a save made elsewhere since you opened the photo: the settings each side changed are both kept."
        } else if state.forked {
            notice = "Saved as a new branch: the photo had been edited elsewhere since you opened it."
        } else if kept {
            notice = "Kept to their sliders’ range when saved: \(state.clamped.joined(separator: ", "))."
        }
    }

    /// Opens a photo on the server (library mode), its history the server's: developed here from the server's mosaic
    /// where the server sends it (its S-23: the samples its LibRaw unpacked and its ingest's numbers, through the same
    /// ingest on this phone), else from the server's proxy. `fileName` when known (Recent); else the server's.
    func openServer(key: String, fileName: String?, longEdge: Int) {
        guard let decoder else { return }
        guard let (server, token) = YourServer.shared.credentials else {
            phase = .failed("Pair a server first (Settings → Your server).")
            return
        }
        loading?.cancel()
        phase = .loading
        let client = client
        loading = Task {
            do {
                await YourServer.shared.refreshIfStale()
                let mosaics = YourServer.shared.sendsMosaics
                // Without mosaics, the proxy is asked with the rest, as before.
                let early: Task<ServerProxy, Error>? = mosaics ? nil : Task {
                    try await client.proxy(server: server, token: token, key: key, longEdge: longEdge)
                }
                defer { early?.cancel() }
                async let meta = client.meta(server: server, token: token, key: key)
                async let history = client.history(server: server, token: token, key: key)
                // What the edit needs to render (the server's S-18): nil from an older server.
                async let render: ServerRender? = (try? await client.render(server: server, token: token, key: key)) ?? nil
                let (m, h) = try await (meta, history)
                let name = fileName ?? m.fileName
                // A ProRAW's own tone map, as the server resolves it for the edit (its S-25; nil from a server of
                // process 12, which applies none): the proxy has it unless asked without, and the loupe's tile from
                // the original follows (`decodedToneMap`).
                let rendered = await render
                let toneMap = rendered?.cameraToneMap ?? false
                var decoded: DecodedImage?
                var loupe: PhotoSource?
                // The server's mosaic goes through the phone's ingest and its kernels; its proxy runs none.
                noteFirstOpen(raw: mosaics && m.info.isRAW)
                if mosaics, m.info.isRAW, let made = await Self.fromMosaic(
                    client: client, server: server, token: token, key: key, decoder: decoder, longEdge: longEdge, name: name) {
                    (decoded, loupe) = made
                }
                if decoded == nil {
                    let p: ServerProxy
                    if let early, rendered?.cameraToneMap != false { p = try await early.value } else {
                        p = try await client.proxy(server: server, token: token, key: key, longEdge: longEdge,
                                                   cameraToneMap: rendered?.cameraToneMap ?? true)
                    }
                    let camera = m.info.color
                    let developed = !m.info.isRAW
                    let full = CGSize(width: m.info.width, height: m.info.height)
                    decoded = try await Task.detached(priority: .userInitiated) {
                        try decoder.decode(
                            proxyPixels: p.pixels, width: p.width, height: p.height, camera: camera, developed: developed,
                            fullSize: full, label: name)
                    }.value
                }
                guard let decoded else { return }
                try Task.checkCancellation()
                close()
                let photo = ServerPhoto(key: key, fileName: name, history: h)
                serverPhoto = photo
                // The editor the server's `edit` events reach (TimelineSync): this one, now that it holds the photo.
                // The one set in `init` may be a copy SwiftUI made and dropped (an `@State` initializer runs on each
                // rebuild of its view), which holds no photo and heard every event as another photo's.
                Self.current = self
                pendingServerHistory = h
                recentKey = photo.recentKey
                show(decoded, key: photo.recentKey, photos: EditRecipe(), fileName: name, source: nil, longEdge: longEdge,
                     toneMap: toneMap, loupe: loupe, crop: m.info.userCrop)
                RecentStore.shared.opened(photo.recentKey, fileName: name)
                // A RAW's camera, for the camera profile its file may carry: asked once the server has said what
                // the edit needs (`take`).
                serverCamera = m.info.isRAW ? m.info.color : nil
                fileProfileName = m.info.isRAW ? m.info.fileProfile : nil
                take(rendered, key: key)
            } catch is CancellationError {
            } catch {
                phase = .failed("\(error)")
            }
        }
    }

    /// A server photo's picture from the server's mosaic (ServerMosaic.swift; the server's S-23): the samples its
    /// LibRaw unpacked (kept in the caches folder by their ETag), with its ingest's numbers as they are (black, white,
    /// pattern, crop, orientation, white balance, clip level and the camera's colour: none measured again or looked up
    /// here), through the phone's copy of the server's ingest at full resolution, then reduced for the screen as a
    /// file's picture is. Nil where the server has no mosaic for the photo (`422`), the mosaic is too large for this
    /// phone (`ImageDecoder.decodesMosaic`), or anything fails: the photo is then developed from the proxy, as before.
    /// With the picture, where the loupe's tiles come from: the same samples, under the same key.
    nonisolated private static func fromMosaic(
        client: ServerClient, server: URL, token: String, key: String, decoder: ImageDecoder, longEdge: Int, name: String
    ) async -> (DecodedImage, PhotoSource)? {
        do {
            guard let mosaic = try await client.mosaic(server: server, token: token, key: key), mosaic.unusable == nil,
                  ImageDecoder.decodesMosaic(sensels: mosaic.samples.width * mosaic.samples.height)
            else { return nil }
            let samples = try await client.mosaicSamples(server: server, token: token, mosaic: mosaic)
            try Task.checkCancellation()
            let source = PhotoSource.mosaic(key: key + "|" + mosaic.samples.etag, sensels: mosaic.samples.width * mosaic.samples.height) {
                try mosaic.ingestInput(samplesAt: samples)
            }
            let decoded = try await Task.detached(priority: .userInitiated) {
                try decoder.decode(
                    mosaicKey: key + "|" + mosaic.samples.etag, sensels: mosaic.samples.width * mosaic.samples.height,
                    maxDimension: longEdge, label: name) { try mosaic.ingestInput(samplesAt: samples) }
            }.value
            return (decoded, source)
        } catch {
            return nil
        }
    }

    /// What a server photo's edit needs to render, as the server sent it with the photo (the owner, 2026-12-19: "all
    /// the information pertinent to editing an image on the phone whenever querying for an image"; the server's
    /// S-18): its lens profile, as a DNG's own would be; the LUT and the black-and-white stock the edit names, brought
    /// in from the server where this iPhone hasn't them, as though from Files; and what the server says the edit uses
    /// that this phone doesn't know, which holds the edit back (`incomplete`).
    private(set) var serverRender: ServerRender?

    private func take(_ render: ServerRender?, key: String) {
        guard serverPhoto?.key == key else { return }
        serverRender = render
        // The file's camera profile, by the route the server names for it; by the photo's own for an edit it didn't
        // describe (an older server, a version that isn't the saved one).
        if let route = render?.cameraProfile?.route {
            askCameraProfile(route: route)
        } else if recipe.cameraProfile == EditRecipe.fileProfile {
            askCameraProfile()
        }
        // A colour stock, by the routes the server names for it; by its id for an edit it didn't describe.
        if let stock = render?.filmStock, let route = stock.route {
            askFilmStock(route: route, profile: stock.profile, id: stock.id)
        } else if recipe.film?.stock.isEmpty == false {
            askFilmStock()
        }
        guard let render else { return }
        if let profile = render.lensProfile?.lensProfile {
            lensProfile = profile
            renderer?.lensProfile = profile
            loupeRenderer?.lensProfile = profile
        }
        guard let (server, token) = YourServer.shared.credentials else { return }
        let client = client
        if let lut = render.lut, LutLibrary.shared.isMissing(lut.id) {
            Task {
                guard let data = try? await client.file(server: server, token: token, route: lut.file),
                      (try? LutLibrary.shared.add(data, name: lut.name ?? "LUT")) != nil, serverPhoto?.key == key else { return }
                loadLookTable()
            }
        }
        if let stock = render.monochromeStock, let id = stock.id, let file = stock.file, StockShelf.shared.isMissing(id) {
            Task {
                guard let data = try? await client.file(server: server, token: token, route: file),
                      (try? await StockShelf.shared.add(data)) != nil, serverPhoto?.key == key else { return }
                await loadStock()
            }
        }
    }

    /// What the phone has of the camera profile the open server photo's file carries (the web's "The file's camera
    /// profile", White balance): `known` once the server sent it, or said the file carries none, where the server
    /// too renders with the camera's matrices.
    enum FileProfile: Equatable {
        case notAsked, asking, known
        case failed(String)
    }
    private(set) var fileProfile = FileProfile.notAsked { didSet { if fileProfile != oldValue { showRecipes() } } }
    /// The name of the camera profile the open RAW's file carries, if it carries one (the web's `fileProfile`,
    /// `meta.info.color.profile.name`): for a photo on the server, the server's; for a DNG opened on the phone,
    /// ImageIO's, which White balance names but can't render (`canChooseCameraProfile`).
    private(set) var fileProfileName: String?
    /// Whether White balance's Profile can be chosen: a RAW on the server whose file carries a profile. The phone's
    /// own RAW is decoded by Core Image, which gives neither the camera's own RGB the profile is read over nor the
    /// profile's tables in a form the decode can take (docs/DESIGN.md, "The camera profile").
    var canChooseCameraProfile: Bool { serverPhoto != nil && serverCamera != nil && fileProfileName != nil }

    /// White balance's Profile (the web's `setProfile`, WhiteBalanceSection.svelte): the file's own profile, or the
    /// camera matrix, which is no field at all in the edit.
    func setCameraProfile(fromFile: Bool) {
        recipe.cameraProfile = fromFile ? EditRecipe.fileProfile : nil
        commit()
    }
    /// The open server photo's camera, when it is a RAW: what its file's profile is rendered over.
    private var serverCamera: CameraColor?

    /// Asks the server for the camera profile the photo's file carries, by the route its render answer named or by
    /// the photo's key, and hands it to the renderers: an edit that asks for the file's profile renders with it
    /// (`CameraProfileSource`). Asked by itself where the edit uses it; again after a failure ("Try again").
    func askCameraProfile(route: String? = nil) {
        guard let photo = serverPhoto, let camera = serverCamera, fileProfile != .asking, fileProfile != .known else { return }
        guard let (server, token) = YourServer.shared.credentials else {
            fileProfile = .failed("This iPhone is no longer paired with the server.")
            return
        }
        fileProfile = .asking
        let (key, client) = (photo.key, client)
        Task {
            do {
                let profile = if let route {
                    try await client.cameraProfile(server: server, token: token, route: route)
                } else {
                    try await client.cameraProfile(server: server, token: token, key: key)
                }
                guard serverPhoto?.key == key else { return }
                let source = profile.map { CameraProfileSource(camera: camera, profile: $0) }
                renderer?.cameraProfile = source
                loupeRenderer?.cameraProfile = source
                fileProfile = .known
            } catch {
                guard serverPhoto?.key == key else { return }
                fileProfile = .failed((error as? ServerError)?.description ?? error.localizedDescription)
            }
        }
    }

    /// What the phone has of the colour stock the open server photo's edit names (`film.stock`): `known` once the
    /// server sent its model and profile, or said it can't profile the stock (it renders the film's per-channel
    /// curves then, as the phone does).
    enum FilmStock: Equatable {
        case notAsked
        case asking(String)
        case known(String)
        case failed(String, String)
    }
    private(set) var filmStock = FilmStock.notAsked { didSet { if filmStock != oldValue { showRecipes() } } }

    /// Asks the server for the colour stock the edit's film names, by the routes its render answer named or by the
    /// stock's id, and hands it to the renderers (`SlideStock`). Asked by itself where the edit names one; again after
    /// a failure ("Try again"). Any photo: a colour stock renders on a RAW opened on the phone as on one of the
    /// server's, from the same model and profile (`ColourStocks`), so long as a server is paired to send them.
    func askFilmStock(route: String? = nil, profile: String? = nil, id: String? = nil) {
        guard let key = photoKey, let id = id ?? recipe.film?.stock, !id.isEmpty else { return }
        switch filmStock {
        case .asking(id), .known(id): return
        default: break
        }
        guard YourServer.shared.credentials != nil else {
            filmStock = .failed(id, serverPhoto != nil
                ? "This iPhone is no longer paired with the server." : ColourStockError.notPaired.description)
            return
        }
        filmStock = .asking(id)
        Task {
            do {
                let stock = try await ColourStocks.shared.stock(id, route: route, profile: profile)
                guard photoKey == key, filmStock == .asking(id) else { return }
                renderer?.slideStock = stock
                loupeRenderer?.slideStock = stock
                filmStock = .known(id)
                if loupeOn { refreshLoupe() }
            } catch {
                guard photoKey == key, filmStock == .asking(id) else { return }
                let why = (error as? ServerError)?.description ?? (error as? ColourStockError)?.description
                    ?? error.localizedDescription
                filmStock = .failed(id, why)
            }
        }
    }

    /// The colour stock the film names was asked of the server, which answered that it can't profile it (it lacks
    /// the two standards; the web's `isUnmeasured`): rendered with the film's per-channel curves meanwhile.
    var colourStockUnmeasured: Bool {
        guard let id = recipe.film?.stock, !id.isEmpty, filmStock == .known(id) else { return false }
        return renderer?.slideStock?.id != id
    }

    /// The colour stock the film renders through (the web's `choose`, FilmRendering.svelte), or none for the
    /// per-channel curves.
    func setColourStock(_ id: String?) {
        guard recipe.film != nil else { return }
        recipe.film?.stock = id ?? ""
        commit()
    }

    /// The scene's light for a colour stock (the web's `setLight`); daylight, the default, is left out of the edit.
    func setFilmLight(_ id: String) {
        guard recipe.film != nil else { return }
        recipe.film?.light = id
        commit()
    }

    /// The edit as it is now, saved into the photo's history on the server: a checkpoint folds into the one before
    /// it from this opening; a save seals. The server minds the versions: the history comes back as it kept it, and
    /// a base that was no longer the head became a branch (`forked`), nothing lost.
    private func saveToServer(checkpoint: Bool) {
        guard let photo = serverPhoto, edit != nil, let (server, token) = YourServer.shared.credentials else { return }
        let recipe = recipe
        let (key, session, client) = (photo.key, editSession, client)
        let previous = serverSaves
        serverWrites += 1
        serverSaves = Task { [weak self] in
            defer { self?.serverWrites -= 1 }
            await previous?.value
            // A save of this photo the server couldn't be reached for waits (EditSaveQueue.swift): sent first, so
            // this one goes from the head it made; still unreachable, this save takes its place and waits with it.
            if EditSaveQueue.shared.has(key), await EditSaveQueue.shared.retry(key) == nil {
                guard let self, let photo = self.serverPhoto, photo.key == key, let edit = self.edit else { return }
                let base = edit.history.head
                EditSaveQueue.shared.keep(PendingEditSave(
                    key: key, edit: ServerEdit(recipe, over: photo.trees[base]), base: base, checkpoint: checkpoint, session: session))
                return
            }
            // The version this save is made from, read once the save before it has come back: read when the save
            // was asked for, a second save named the version before the first, and the server merged the phone's own
            // two saves as though another device had saved between them (the owner saw "Merged with a save made
            // elsewhere" at each change of tab, 2026-12-19).
            guard let self, let photo = self.serverPhoto, photo.key == key, let edit = self.edit else { return }
            let base = edit.history.head
            if checkpoint, edit.history.node(base)?.recipe == recipe { return }
            let tree = ServerEdit(recipe, over: photo.trees[base])
            do {
                let state = try await client.save(
                    server: server, token: token, key: key, edit: tree, base: base, checkpoint: checkpoint, session: session)
                let history = try await client.history(server: server, token: token, key: key)
                guard self.serverPhoto?.key == key else { return }
                self.took(state, history: history)
            } catch ServerError.unreachable(let why) {
                // Not dropped (docs/SYNC.md, step 2): kept and sent again when the server can be reached. Said once;
                // the saves after it, while it can't be, take its place quietly.
                let first = !EditSaveQueue.shared.has(key)
                EditSaveQueue.shared.keep(PendingEditSave(key: key, edit: tree, base: base, checkpoint: checkpoint, session: session))
                guard self.serverPhoto?.key == key, first else { return }
                self.notice = "Couldn’t reach your server to save (\(why)). The save is kept and will be sent again when it can be reached."
            } catch {
                guard self.serverPhoto?.key == key else { return }
                self.notice = "Couldn’t save to your server: \(error)"
            }
        }
    }

    /// The server's stream says a photo's history was written to (TimelineSync.swift; the server's S-43): this
    /// photo's, at a head this phone doesn't hold, is read again and shown, the view kept, when nothing here is
    /// unsaved and no save is on its way (Server's `EditRefresh.decide`, tested on Linux); with changes unsaved, or a
    /// save on its way whose answer will carry the head, only `behindServer` is set and the next save's merge puts
    /// both sides together. This phone's own save's event names the head the save answered, and is nothing.
    func hearServerEdit(_ change: EditChange) {
        let dirty = edit.map { recipe != $0.history.headNode.recipe } ?? false
        switch EditRefresh.decide(
            eventKey: change.key, eventHead: change.head, openKey: serverPhoto?.key, heldHead: serverPhoto?.head,
            dirty: dirty, saving: serverWrites > 0) {
        case .ignore: break
        case .behind: behindServer = true
        case .reload: refreshFromServer()
        }
    }

    /// The photo's edit and history read again from the server and shown: the head's recipe becomes the edit as a
    /// version opened from History does, one undo step back to what was shown (the owner, 2026-12-23: an undo step,
    /// for consistency; `adoptServerHead`, the path a checkout from the Versions sheet takes); the view (zoom, tool)
    /// is left as it is. A change made here meanwhile keeps the edit, marked behind, for the next save's merge.
    private func refreshFromServer() {
        guard let photo = serverPhoto, let (server, token) = YourServer.shared.credentials else { return }
        let key = photo.key, client = client, previous = serverSaves
        serverWrites += 1
        serverSaves = Task { [weak self] in
            defer { self?.serverWrites -= 1 }
            await previous?.value
            do {
                async let state = client.edit(server: server, token: token, key: key)
                async let history = client.history(server: server, token: token, key: key)
                let (st, h) = try await (state, history)
                guard let self, self.serverPhoto?.key == key else { return }
                if let edit = self.edit, self.recipe != edit.history.headNode.recipe { self.behindServer = true; return }
                self.checkpointTask?.cancel()
                self.took(st, history: h)
                guard let r = self.edit?.history.headNode.recipe else { return }
                self.adoptServerHead(r)
            } catch {
                // Not read: the next event, or the next save's merge, has it.
                guard let self, self.serverPhoto?.key == key else { return }
                self.behindServer = true
            }
        }
    }

    /// A save of this photo kept while the server couldn't be reached was delivered (EditSaveQueue.swift): its answer
    /// taken in as a save's is, before anything goes on from it — a conflict opens the ConflictSheet as a save's does.
    func tookRetriedSave(key: String, state: ServerEditState) async {
        guard serverPhoto?.key == key, let (server, token) = YourServer.shared.credentials else { return }
        let history = try? await client.history(server: server, token: token, key: key)
        guard serverPhoto?.key == key else { return }
        if let history {
            took(state, history: history)
        } else {
            serverPhoto?.head = state.head
            serverPhoto?.etag = state.etag
            behindServer = false
        }
    }

    /// A save kept to be sent again was refused by the server once reached (EditSaveQueue.swift): the person is told,
    /// as of a save refused at once.
    func retriedSaveRefused(key: String, error: Error) {
        guard serverPhoto?.key == key else { return }
        notice = "Couldn’t save to your server: \(error)"
    }

    #if DEBUG
    /// For checking the app without the picker or Photos access (simulator screenshots): `-TonaliteOpenFile <path>`
    /// shows that file, `-TonaliteRecipe '<json>'` applies a recipe to it, and `-TonaliteClip` marks clipping, `-TonaliteLoupe` opens the loupe, `-TonalitePeaking` turns focus peaking on and `-TonaliteMatch` matches the camera. Its history is kept in the app; nothing
    /// can be saved to Photos.
    func openForTesting(longEdge: Int) async {
        // Read raw: UserDefaults would parse the JSON as a property list.
        let arguments = ProcessInfo.processInfo.arguments
        func argument(_ name: String) -> String? {
            arguments.firstIndex(of: "-\(name)").flatMap { $0 + 1 < arguments.count ? arguments[$0 + 1] : nil }
        }
        // `-TonaliteSampleLUT`: a LUT kept, as though brought in from Files (the crawl's LUT tool).
        if arguments.contains("-TonaliteSampleLUT") { _ = try? LutLibrary.shared.add(LutLibrary.sample, name: "Crawl warm") }
        // `-TonaliteSampleStock <path>`: a stock file kept, as though brought in from Files (the crawl's stock test).
        if let path = argument("TonaliteSampleStock") { _ = try? await StockShelf.shared.add(fileAt: URL(fileURLWithPath: path)) }
        guard let decoder, let path = argument("TonaliteOpenFile") else { return }
        phase = .loading
        do {
            // Off the main thread, as a library photo is: a large RAW takes a while on a simulator.
            let toneMap = toneMapToOpen(key: "file:" + path, photos: EditRecipe())
            let url = URL(fileURLWithPath: path)
            noteFirstOpen(raw: ImageDecoder.isRAW(url))
            let decoded = try await Task.detached(priority: .userInitiated) {
                try decoder.decode(url, maxDimension: longEdge, toneMap: toneMap)
            }.value
            close()
            // The file's history is kept like a library photo's, under its path; it isn't listed in Recent.
            show(decoded, key: "file:" + path, photos: EditRecipe(), fileName: url.lastPathComponent, source: url,
                 longEdge: longEdge, toneMap: toneMap)
            if arguments.contains("-TonaliteClip") {
                clipHigh = true
                clipLow = true
            }
            if let json = argument("TonaliteRecipe") {
                recipe = try EditRecipe.decoded(Data(json.utf8))
                commit()
            }
            if arguments.contains("-TonaliteLoupe") { loupeOn = true }
            if arguments.contains("-TonalitePeaking") { peaking = true }
            if arguments.contains("-TonaliteMatch") { matchCamera() }
        } catch {
            phase = .failed("\(error)")
        }
    }
    #endif

    /// Renders the edit at full size and saves it to the photo in Photos (which asks the user first). The version it
    /// came from is kept in the history for good.
    func save() {
        guard let exporter, let session, let original, let photoID, phase == .showing else { return }
        record(checkpoint: false)
        let recipe = recipe
        let models = modelMasks
        let lut = lookTable(for: recipe)
        let depth = depthForExport(recipe)
        phase = .saving
        Task {
            do {
                let stock = await stockModel(for: recipe)
                let slide = await slideStock(for: recipe)
                if recipe.isDefault {
                    // Nothing to keep: the original is the edit.
                    try await PhotoLibrary.revert(localIdentifier: photoID)
                } else {
                    let edit = try recipe.encoded()
                    let source = original.url
                    try await PhotoLibrary.save(session, edit: edit) { destination in
                        try await Task.detached(priority: .userInitiated) {
                            try exporter.renderHEIC(
                                source: source, recipe: recipe, to: destination, models: models, lut: lut, stock: stock,
                                slide: slide,
                                depth: depth?.map, airlight: depth?.airlight)
                        }.value
                    }
                }
                savedRecipe = recipe
                if edit?.history.headNode.recipe == recipe {
                    edit?.history.markExported()
                    persist()
                }
                await refreshSession()
            } catch {
                notice = "Couldn't save: \(error.localizedDescription)"
            }
            phase = .showing
        }
    }

    /// Takes the photo in Photos back to its original, and the editor to the original version.
    func revert() {
        guard let photoID, phase == .showing else { return }
        phase = .saving
        Task {
            do {
                try await PhotoLibrary.revert(localIdentifier: photoID)
                savedRecipe = EditRecipe()
                // The history keeps every version; the original is current again.
                open(version: History.original)
                await refreshSession()
            } catch {
                notice = "Couldn't revert: \(error.localizedDescription)"
            }
            phase = .showing
        }
    }

    // MARK: Leaving and coming back

    /// Back to Home: the edit is kept (as leaving the page keeps it in Tonalité), with its thumbnail for Recent.
    func closePhoto() {
        // A photo still opening is not opened after all: Back while it opened came back to it a moment later (the
        // stress test's photos run, 2026-12-21).
        loading?.cancel()
        loading = nil
        keepThumbnail()
        close()
        viewport = .fit
        renderer?.image = nil
        loupeRenderer?.image = nil
        loupeOn = false
        info = nil
        filename = nil
        histogram = nil
        phase = .empty
    }

    /// The open photo as its edit renders it, for Recent. Made while the app can still use the GPU.
    func keepThumbnail() {
        guard let recentKey, let image = renderer?.thumbnail(longEdge: 512) else { return }
        RecentStore.shared.keepThumbnail(image, for: recentKey)
        // One of the camera's own: large too, for when its drive is not there (ShotPreviews.swift).
        if ShotPreviews.shared.isShot(recentKey), let large = renderer?.thumbnail(longEdge: ShotPreviews.large) {
            let key = recentKey
            Task.detached(priority: .utility) { ShotPreviews.shared.editedLarge(large, key: key) }
        }
    }

    /// Back on the screen. Photos may have changed the photo meanwhile (Revert in the Photos app, or another app's
    /// edit): what the library holds now is the photo's current version, and the history keeps the rest, as an
    /// edit Photos holds that the history lacks does on opening.
    func returnedToScreen() {
        guard let photoID, phase == .showing else { return }
        Task {
            guard let fresh = try? await PhotoLibrary.beginEditing(localIdentifier: photoID, format: Self.format),
                  self.photoID == photoID
            else { return }
            session = fresh
            let photos = fresh.storedEdit.flatMap { try? EditRecipe.decoded($0) } ?? EditRecipe()
            guard photos != savedRecipe else { return }
            savedRecipe = photos
            record(checkpoint: false)
            guard var edit else { return }
            let node: String
            if let found = edit.history.nodes.last(where: { $0.recipe == photos }) {
                node = found.id
            } else {
                edit.history.commit(photos, base: History.original, checkpoint: false, session: nil)
                edit.history.markExported()
                self.edit = edit
                persist()
                node = edit.history.head
            }
            open(version: node)
            notice = photos.isDefault
                ? "This photo was reverted to its original in Photos, so Tonalité shows the original now. Your other versions are in History."
                : "This photo's edit changed in Photos, so Tonalité shows that version now. Your other versions are in History."
        }
    }

    // MARK: Export

    /// Renders the edit into a file, as the Export sheet asks (Tonalité's Export: JPEG or 16-bit TIFF, a size, a
    /// colour space). The file is in the temporary directory, named after the photo.
    func exportFile(_ settings: ExportSettings) async throws -> URL {
        if serverPhoto != nil { throw ExportError.onServer }
        // The file the photo was opened from: the library's original, or (testing) a file.
        guard let exporter, let source = sourceURL else { throw ExportError.encodeFailed }
        record(checkpoint: false)
        let recipe = recipe
        let stem = (((filename ?? source.lastPathComponent) as NSString).deletingPathExtension as String)
        let size = settings.longEdge.map { "-\($0)px" } ?? ""
        let space = settings.colorSpace == .srgb ? "" : settings.colorSpace == .displayP3 ? "-p3" : "-rec2020"
        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(stem)-edit\(size)\(space).\(settings.fileExtension)")
        try? FileManager.default.removeItem(at: destination)
        let models = modelMasks
        let lut = lookTable(for: recipe)
        let depth = depthForExport(recipe)
        let stock = await stockModel(for: recipe)
        let slide = await slideStock(for: recipe)
        try await Task.detached(priority: .userInitiated) {
            try exporter.render(
                source: source, recipe: recipe, settings: settings, to: destination, models: models, lut: lut, stock: stock,
                slide: slide, depth: depth?.map, airlight: depth?.airlight)
        }.value
        if edit?.history.headNode.recipe == recipe {
            edit?.history.markExported()
            persist()
        }
        return destination
    }

    /// Clears every control, without saving.
    func reset() {
        recipe = EditRecipe()
        commit()
    }

    /// A new editing session after Photos changed the photo, so the next save builds on the current version.
    private func refreshSession() async {
        guard let photoID else { return }
        session = try? await PhotoLibrary.beginEditing(localIdentifier: photoID, format: Self.format)
    }

    private func storedRecipe(_ session: PhotoEditSession, key: String) -> EditRecipe {
        if let data = session.storedEdit {
            do {
                return try EditRecipe.decoded(data)
            } catch {
                notice = "\(error) Saving will replace it."
            }
        } else if session.hasForeignEdit, !Self.noticedForeign(key) {
            // Said once a photo: it opened ten times with the same words (the owner, 2026-12-15). A Portrait's
            // only edit is the Camera's depth effect, which Tonalité's original is without.
            notice = session.isDepthEffect
                ? "This is a Portrait: Tonalité starts from the picture before the Camera’s depth effect, and saving replaces that effect."
                : "This photo was edited in another app. Tonalité starts from the original; saving replaces that edit."
            Self.setNoticedForeign(key)
        }
        return EditRecipe()
    }

    private static let noticedForeignKey = "noticedForeignEdit"
    private static func noticedForeign(_ key: String) -> Bool {
        (UserDefaults.standard.stringArray(forKey: noticedForeignKey) ?? []).contains(key)
    }
    private static func setNoticedForeign(_ key: String) {
        var keys = UserDefaults.standard.stringArray(forKey: noticedForeignKey) ?? []
        keys.append(key)
        UserDefaults.standard.set(Array(keys.suffix(500)), forKey: noticedForeignKey)
    }

    private func close() {
        saveNow()
        grading = nil
        // The RAW decode's picture at full size, kept for this photo's loupe: some hundreds of megabytes.
        ImageDecoder.forgetRawPicture()
        serverRender = nil
        serverCamera = nil
        fileProfileName = nil
        fileProfile = .notAsked
        renderer?.cameraProfile = nil
        loupeRenderer?.cameraProfile = nil
        filmStock = .notAsked
        lastComplete = nil
        renderer?.slideStock = nil
        loupeRenderer?.slideStock = nil
        edit = nil
        editKey = nil
        photoKey = nil
        copy = nil
        copies = []
        stopComparing()
        holding = false
        comparedWith = nil
        split = false
        showCamera = false
        cameraTask?.cancel()
        cameraLoading = false
        cameraFrom = nil
        cameraFor = nil
        cameraRenderer?.image = nil
        loupeTask?.cancel()
        redecoding?.cancel()
        forgetFocus()
        sourceURL = nil
        fileCrop = nil
        looking = false
        looked = false
        gaze = Gaze()
        around = nil
        aroundIsSaid = true
        mayLie = false
        likelyFocal = nil
        loupeSource = nil
        originalTask?.cancel()
        originalTask = nil
        serverPhoto = nil
        pendingServerHistory = nil
        conflict = nil
        conflictTheirs = nil
        behindServer = false
        carriesToneMap = false
        shownLongEdge = 0
        if let original { try? FileManager.default.removeItem(at: original.url) }
        original = nil
        session = nil
        photoID = nil
        recentKey = nil
    }
}

/// Why a server's masks couldn't be had, in a sentence.
struct ServerMaskError: LocalizedError {
    let errorDescription: String?
    init(_ why: String) { errorDescription = why }
}
