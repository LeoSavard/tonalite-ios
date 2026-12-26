// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Draws the photo being edited into an MTKView, on demand, in extended dynamic range: develop (the recipe, for this
// screen's headroom), then present (fit, Display P3). With a split, a second recipe is developed too and drawn left of
// the line (Tonalité's split, web/src/lib/editor/editor.svelte.ts). An image that is already a rendering (the
// camera's own, beside the edit) is shown as it is. The developed picture is kept between draws while nothing it
// depends on changes: straightening, cropping, zooming and the clipping marks only present it again (the owner,
// 2026-12-15: the crop's guide moved in steps while straightening a 48 MP photo, each step a develop of the whole).

#if canImport(MetalKit)
import ColorScience
import CoreImage
import Develop
import Metal
import MetalKit
import QuartzCore
#if canImport(UIKit)
import UIKit
#endif

@MainActor
public final class PhotoRenderer: NSObject, MTKViewDelegate {
    public let gpu: GPU
    private let developKernel: DevelopKernel
    private let localMapKernel: LocalMapKernel
    private let hazeMapKernel: HazeMapKernel
    private let densityKernel: DensityMapKernel
    private let detailKernel: DetailKernel
    private let lensKernel: LensKernel
    private let retouchKernel: RetouchKernel
    private let depthKernel: DepthKernel
    private let maskKernel: MaskKernel
    private let present: PresentKernel
    private let warp: WarpKernel
    private let histogramKernel: HistogramKernel
    private let histogramBuffer: MTLBuffer?
    /// A histogram is being read back; a newer draw asks for another when it arrives.
    private var histogramBusy = false
    private var histogramStale = false

    /// The photo as decoded, linear Rec. 2020, scene-referred.
    public var image: MTLTexture? {
        didSet {
            developed = nil
            developedFor = nil
            detailed = nil
            detailedFor = nil
            lensed = nil
            fringed = nil
            lensedFor = nil
            retouched = nil
            retouchedFor = nil
            depthState.forget()
            if measuresNoise { noise = nil }
            region = nil
            haze = nil
            masks = nil
            view?.requestDraw()
        }
    }
    /// The image is part of a larger frame (the loupe's tile, at full resolution): the renderer showing the whole
    /// frame, whose map Highlights by region reads, where the part's first pixel sits in the frame, and the frame's
    /// size, in the part's pixels.
    public var partOf: (whole: PhotoRenderer, origin: SIMD2<Float>, frame: SIMD2<Float>)? {
        didSet { developedFor = nil; lensedFor = nil; retouchedFor = nil; view?.requestDraw() }
    }
    /// What is shown is this rectangle of `image`'s pixel grid rather than the image itself: its origin from the
    /// image's first pixel (may fall outside it), its size. Set with a loupe tile decoded with a margin around it,
    /// which the lens pass reads from; nil shows the image whole.
    public var output: (origin: SIMD2<Int>, size: SIMD2<Int>)? {
        didSet { developed = nil; developedFor = nil; lensed = nil; fringed = nil; lensedFor = nil; retouchedFor = nil; view?.requestDraw() }
    }
    /// The lens corrections the photo's file carries (`ImageDecoder.lensProfile`), what the edit's `lens` is set
    /// against; nil for a file without.
    public var lensProfile: LensProfile? {
        didSet { if lensProfile != oldValue { lensedFor = nil; developedFor = nil; view?.requestDraw() } }
    }
    /// The white the decoder made neutral.
    public var asShot: Chromaticity = WhitePoint.d65 { didSet { developedFor = nil; view?.requestDraw() } }
    /// Whether the photo is a RAW (scene-referred) rather than a developed file.
    public var isRAW = false { didSet { developedFor = nil; view?.requestDraw() } }
    /// The photo's camera, where it is known (`DecodedImage.camera`): what the channels' tool reaches the photosites
    /// with. nil has it change the finished picture's channels instead.
    public var sensor: CameraColor? {
        didSet { if sensor != oldValue { developedFor = nil; view?.requestDraw() } }
    }
    /// The camera whose multipliers and matrix made the image (`DecodedImage.balance`: the phone's own decode of a
    /// mosaic, a server's proxy): the global white balance is then the server's (`DevelopParameters.whiteBalance`).
    /// nil (a RAW Core Image decoded, a developed file) re-adapts the image from its as-shot white instead.
    public var balance: CameraColor? {
        didSet { if balance != oldValue { detailedFor = nil; developedFor = nil; view?.requestDraw() } }
    }
    /// The photo's camera and the profile its file carries, where both are known (a photo from the server): an edit
    /// that asks for the file's profile (`EditRecipe.cameraProfile`) renders with it. nil renders with the camera's
    /// matrix alone.
    public var cameraProfile: CameraProfileSource? {
        didSet { if cameraProfile != oldValue { developedFor = nil; view?.requestDraw() } }
    }
    /// The colour stock the shown edit's film names (`Film.stock`), from the server's model and profile: an edit that
    /// names it renders through it. nil renders the film's per-channel curves.
    public var slideStock: SlideStock? {
        didSet { if slideStock != oldValue { developedFor = nil; view?.requestDraw() } }
    }
    /// The edit being shown.
    public var recipe = EditRecipe() { didSet { view?.requestDraw() } }
    /// The crop, straighten, keystone and turns the view shows (`Geometry`): the shown edit's, or in the crop tool
    /// the whole picture around the crop. Nil shows the picture as developed. The map it makes is applied by the
    /// present pass, as Tonalité's view pass applies it, so the developed texture is never resampled on the way.
    /// Its pane, for a panorama looked at from inside or cropped there, is applied there too: looking around only
    /// presents again.
    public var geometry: Geometry? { didSet { if geometry != oldValue { view?.requestDraw() } } }
    /// Another version, left of a vertical line `at` this share of the view's width; the edit is right of it.
    public var split: (recipe: EditRecipe, at: Double)? { didSet { view?.requestDraw() } }
    /// Whether the image is developed with the recipe; off, it is shown as it is (a rendering already).
    public var develops = true { didSet { view?.requestDraw() } }
    /// Around the photo: linear Display P3. A mid-grey by default (Tonalité's `ground`, #3a3a3a), because a dark or
    /// tinted surround changes how the eye reads white balance and contrast.
    public var background = SIMD3<Float>(repeating: 0.0423) { didSet { view?.requestDraw() } }
    /// Zoom and pan, in the view's points (Tonalité's viewport): fit by default.
    public var viewport = Viewport.fit { didSet { if viewport != oldValue { view?.requestDraw() } } }
    /// The picture's size in pixels (`output`'s when set, else the decoded image's), before any crop.
    private var pictureSize: SIMD2<Int>? {
        if let output { return output.size }
        return image.map { SIMD2($0.width, $0.height) }
    }
    /// The decoded photo's size in pixels: the picture, before any crop.
    public var imageSize: CGSize? { pictureSize.map { CGSize(width: $0.x, height: $0.y) } }
    /// What is shown, in pixels: the geometry's output, or the picture without one. What the viewport places.
    public var shownSize: CGSize? {
        guard let size = pictureSize else { return nil }
        if let geometry, !geometry.isIdentity {
            let s = geometry.outputSize(size)
            return CGSize(width: s.x, height: s.y)
        }
        return CGSize(width: size.x, height: size.y)
    }
    /// Output (0…1) → the developed texture's uv, for the present pass; or, with a pane, the pane's.
    private var shownMap: Matrix3 {
        guard let size = pictureSize, let geometry, !geometry.isIdentity else { return .identity }
        return geometry.toPicture(geometry.seenAspect(size))
    }
    /// Show each image pixel as a sharp square when the image is enlarged (the loupe), rather than smoothed.
    public var pixelated = false { didSet { view?.requestDraw() } }
    /// Mark pixels at the screen's white (red) and at black (blue).
    public var showClipping = (high: false, low: false) { didSet { view?.requestDraw() } }
    /// Focus peaking (Tonalité's View): what is in focus drawn in the peaking colour, where `focusMask` says, after
    /// the clipping marks. Nothing is drawn until the mask is here.
    public var showPeaking = false { didSet { if showPeaking != oldValue { view?.requestDraw() } } }
    /// The photo's focus mask (`FocusKernel`, `ImageDecoder.focusMask`: one channel, 0…1, over the whole photo as
    /// decoded, before the lens correction). It is the photo's own, whatever the edit, and stays when the photo is
    /// decoded again; whoever opens another photo forgets it. Drawn through the edit's lens correction, as the
    /// picture goes (the web's `correctLens`: the mask moves with the picture, without the vignetting's gain).
    public var focusMask: MTLTexture? {
        didSet {
            focusLensed = nil
            view?.requestDraw()
        }
    }
    /// `focusMask` through a lens correction, kept while the mask, the edit's lens and the profile hold.
    private var focusLensed: (texture: MTLTexture, lens: Lens, profile: LensProfile)?
    /// The mask layer shown over the picture (the masks panel's Show), by its place in the recipe's layers: what it
    /// leaves out goes grey and dim. Nil shows none.
    public var shownMask: Int? { didSet { if shownMask != oldValue { view?.requestDraw() } } }
    /// The photo's masks from models (Vision's subject, the photo's own sky, skin and hair), by name: one channel,
    /// 0…1, over the whole photo before the lens correction (a layer on one takes it through the correction, as the
    /// picture goes). A mask layer on one renders while it is here. A loupe's
    /// tile reads its whole photo's.
    public var modelMasks: [String: MTLTexture] = [:] {
        didSet {
            masks = nil
            detailedFor = nil
            developedFor = nil
            view?.requestDraw()
        }
    }
    /// The photo's depth map (`DepthMap`: nearness over the whole photo as decoded, before the lens correction), which
    /// the edit's lens blur and haze by distance read (`EditRecipe.lensBlur`, `haze`): they render while it is here,
    /// and an edit with either renders without them while it is not. A loupe's tile reads its whole photo's.
    public var depth: DepthMap? {
        didSet {
            guard depth != oldValue else { return }
            depthState.forget()
            depthState.coarse = nil
            developedFor = nil
            view?.requestDraw()
        }
    }
    /// The `.cube` tables the edits' LUTs name (`EditRecipe.lut`), by id, on the GPU: a LUT renders while its table is
    /// here (`setLookTable`). A loupe's tile reads its whole photo's.
    public private(set) var lookTables: [String: LookTable] = [:] {
        didSet {
            developedFor = nil
            view?.requestDraw()
        }
    }

    /// Loads a `.cube` file's table for the LUT `id` names, or forgets it (nil).
    public func setLookTable(_ lut: CubeLut?, id: String) throws {
        if let lut {
            if lookTables[id]?.lut == lut { return }
            lookTables[id] = try LookTable(lut, id: id, gpu: gpu)
        } else if lookTables[id] != nil {
            lookTables[id] = nil
        }
    }

    /// The stocks the edits' black and white names (`Monochrome.stock`), by id: each one's model, derived from its
    /// file (`StockLibrary.model`; tonality-editor, web/src/lib/modules/film/stocks.ts's `stockFor`). A stock renders
    /// while its model is here (`setStock`); without it, as panchromatic film with no curve of its own. A loupe's
    /// tile reads its whole photo's.
    public private(set) var stocks: [String: StockModel] = [:] {
        didSet {
            developedFor = nil
            view?.requestDraw()
        }
    }

    /// Takes the model of the stock `id` names, or forgets it (nil).
    public func setStock(_ model: StockModel?, id: String) {
        if stocks[id] != model { stocks[id] = model }
    }

    /// The model of the stock the recipe's black and white names, when it is here; a loupe's is its whole's.
    private func stock(for recipe: EditRecipe) -> StockModel? {
        recipe.monochrome?.stock.flatMap { (partOf?.whole.stocks ?? stocks)[$0] }
    }

    /// Called with the developed photo's histogram after draws, at most one being counted at a time. Set, it asks
    /// for a draw: a histogram shown again is counted now, not at the next change (an empty one, on the iPhone).
    public var onHistogram: (@MainActor (HistogramData) -> Void)? {
        didSet { if onHistogram != nil { histogramDue = true; view?.requestDraw() } }
    }
    /// The developed picture is to be counted at the next draw: it was developed anew, or a histogram was asked for.
    private var histogramDue = true

    private weak var view: MTKView?
    private var developed: MTLTexture?
    /// What `developed` holds: the recipe without its geometry (the geometry is the present pass's), and the headroom
    /// it was developed for. Nil when it has to be made again.
    private var developedFor: (recipe: EditRecipe, headroom: Double)?
    /// The photo after Sharpening and noise (`DetailKernel`), what the develop reads when the edit asks for them:
    /// kept while the detail settings and the noise measurement hold. The screen's picture is denoised only, as the
    /// web's proxy is (sharpening shows in the loupe and the export); the loupe's tile gets both.
    private var detailed: MTLTexture?
    private var detailedFor: DetailKey?
    private struct DetailKey: Equatable {
        var detail: Detail
        var noise: DetailNoise?
        var spots: [Spot]
        /// With mask layers that have a Detail of their own: what each adds, the masks' shapes, the lens correction
        /// they go through, the white balance a colour range judges under, and where the image sits in the frame.
        var layers: [DetailLayer?] = []
        var shapes: [MaskLayer] = []
        var lens: LensModel.Params?
        var whiteBalance: Matrix3?
        var origin = SIMD2<Float>.zero
    }
    /// The photo with the edit's retouch spots (`RetouchKernel`), the image's size: what every pass after reads
    /// when there are spots; kept while they and the tile's place hold.
    private var retouched: MTLTexture?
    private var retouchedFor: RetouchKey?
    private struct RetouchKey: Equatable {
        var spots: [Spot]
        var offset: SIMD2<Double>
        var frame: SIMD2<Int>
    }
    /// The picture after the lens correction (`LensKernel`), and after the defringe, at the picture's size: what
    /// the develop reads when the edit asks for either (or the image is a tile with a margin to cut away).
    private var lensed: MTLTexture?
    private var fringed: MTLTexture?
    private var lensedFor: LensKey?
    private struct LensKey: Equatable {
        var detail: DetailKey?
        var spots: [Spot]
        var lens: Lens?
        var defringe: Defringe?
        var profile: LensProfile?
    }
    /// The photo's noise, measured on its centre the first time noise reduction asks for it (off the main thread;
    /// the picture is drawn without it until then), or given by whoever knows the photo at full size (the loupe).
    public var noise: DetailNoise? {
        didSet {
            detailedFor = nil
            developedFor = nil
            view?.requestDraw()
        }
    }
    /// Whether this renderer measures the noise on its own image. Off for the loupe, whose tile is a part of the
    /// photo: the editor measures the whole photo's centre at full size and sets `noise`.
    public var measuresNoise = true
    private var measuringNoise = false
    /// A line on the console a draw, with its GPU time, when the app runs with `-steady.log YES`.
    private static let diary = UserDefaults.standard.bool(forKey: "steady.log")
    /// The split's other side, developed.
    private var compared: MTLTexture?
    /// The image's own map, made the first time an edit needs it.
    private var region: RegionMap?
    /// The haze map, under the white balance it was made with.
    private var haze: HazeTexture?
    /// The mask layers' masks over the whole photo, and what they were made from: the layers, the lens correction
    /// they went through (nil: none, they are over the picture as decoded), and what a colour range judged (nil
    /// without one).
    private var masks: (texture: MTLTexture, layers: [MaskLayer], lens: LensModel.Params?, judged: MaskJudged?)?
    /// What a colour range judged colours on: the frame, which making of it, and under which white balance.
    private struct MaskJudged: Equatable {
        var whiteBalance: Matrix3
        var source: ObjectIdentifier
        var made: Int
    }
    /// The depth effects' textures (`depthSource`), kept while what each was made from holds.
    private struct DepthState {
        /// The map as given, on the GPU.
        var coarse: MTLTexture?
        /// The photo's airlight, read once a photo.
        var airlight: SIMD3<Double>?
        /// The map in the frame the effects run on (through the lens correction, with the photo's edges), and what
        /// it was made from; `made` counts the times it was.
        var inFrame: (texture: MTLTexture, key: FrameKey)?
        var made = 0
        /// The times the effects' own picture was counted in `sourceMade`: the rest is the chain before them.
        var bumps = 0
        /// The picture with the effects, and what it was made from.
        var output: MTLTexture?
        var outputFor: OutputKey?

        struct FrameKey: Equatable {
            var source: ObjectIdentifier
            var sourceMade: Int
            var lens: LensModel.Params?
        }
        struct OutputKey: Equatable {
            var params: DepthParams
            var source: ObjectIdentifier
            var sourceMade: Int
            var depth: ObjectIdentifier
            var depthMade: Int
        }

        /// The photo changed: everything but the map itself is to be made again.
        mutating func forget() {
            airlight = nil
            inFrame = nil
            output = nil
            outputFor = nil
        }
    }
    private var depthState = DepthState()
    /// `sourceMade` without the depth effects' own count: the times the chain before them made its picture.
    private var lensedMade: Int { sourceMade - depthState.bumps }
    /// Counts the times a pass before the develop (spots, sharpening and noise, lens, defringe) made its picture
    /// again: what was made from one of them (a colour range's mask) is as old as the count it was made at.
    private var sourceMade = 0
    /// The lens correction as the masks take it, kept while what it was worked out from holds.
    private var maskLensFor: (lens: Lens, profile: LensProfile, frame: SIMD2<Int>, params: LensModel.Params?)?
    /// A draw was asked for while the app was in the background, where iOS refuses work on the GPU: it is made
    /// when the app is active again.
    private var drawWhenActive = false
    private var activeObserver: NSObjectProtocol?

    public init(gpu: GPU) throws {
        self.gpu = gpu
        developKernel = try DevelopKernel(gpu: gpu)
        localMapKernel = try LocalMapKernel(gpu: gpu)
        hazeMapKernel = try HazeMapKernel(gpu: gpu)
        densityKernel = try DensityMapKernel(gpu: gpu)
        detailKernel = try DetailKernel(gpu: gpu)
        lensKernel = try LensKernel(gpu: gpu)
        retouchKernel = try RetouchKernel(gpu: gpu)
        depthKernel = try DepthKernel(gpu: gpu)
        maskKernel = try MaskKernel(gpu: gpu)
        present = try PresentKernel(gpu: gpu)
        warp = try WarpKernel(gpu: gpu)
        histogramKernel = try HistogramKernel(gpu: gpu)
        histogramBuffer = histogramKernel.makeBuffer()
    }

    /// Sets the view up for linear, extended-range output in Display P3, and takes over its drawing.
    public func attach(to view: MTKView) {
        view.device = gpu.device
        view.colorPixelFormat = .rgba16Float
        view.framebufferOnly = false  // the present kernel writes the drawable from a compute pass
        view.enableSetNeedsDisplay = true
        view.isPaused = true
        view.autoResizeDrawable = true
        if let layer = view.layer as? CAMetalLayer {
            layer.colorspace = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)
            layer.wantsExtendedDynamicRangeContent = true
        }
        view.delegate = self
        self.view = view
        view.requestDraw()
        #if canImport(UIKit)
        if activeObserver == nil {
            activeObserver = NotificationCenter.default.addObserver(
                forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.becameActive() }
            }
        }
        #endif
    }

    /// Back on the screen: a draw missed in the background is made now (the switcher's snapshot asks for one).
    private func becameActive() {
        guard drawWhenActive else { return }
        drawWhenActive = false
        view?.requestDraw()
    }

    /// iOS refuses GPU work from an app in the background: a command buffer sent then fails, and what it drew and
    /// counted is empty (an empty histogram after coming back from the Photos app).
    private var inBackground: Bool {
        #if canImport(UIKit)
        return UIApplication.shared.applicationState == .background
        #else
        return false
        #endif
    }

    public nonisolated func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        MainActor.assumeIsolated { view.requestDraw() }
    }

    public nonisolated func draw(in view: MTKView) {
        MainActor.assumeIsolated { render(view) }
    }

    /// How much brighter than SDR white the screen can show right now (1 on an SDR screen).
    private func headroom(_ view: MTKView) -> Double {
        #if canImport(UIKit)
        return Double(max(1, view.window?.windowScene?.screen.currentEDRHeadroom ?? 1))
        #else
        return 1
        #endif
    }

    private func render(_ view: MTKView) {
        if inBackground {
            drawWhenActive = true
            return
        }
        guard let drawable = view.currentDrawable, let commands = gpu.queue.makeCommandBuffer() else { return }
        commands.label = "photo view"
        let target = drawable.texture
        if let image, let developed = develops ? developedTexture() : image {
            let headroom = headroom(view)
            var tones = recipe
            tones.geometry = nil
            let fresh = develops && !(developedFor.map { $0.recipe == tones && $0.headroom == headroom } ?? false)
            if fresh {
                let source = developSource(for: recipe, commands: commands) ?? image
                develop(recipe, from: source, into: developed, headroom: headroom, lensed: true, commands: commands)
                developedFor = (tones, headroom)
                histogramDue = true
                // A failed develop (the app went to the background mid-draw) left nothing to keep.
                commands.addCompletedHandler { [weak self] b in
                    if b.status != .completed { Task { @MainActor in self?.developedFor = nil } }
                }
            }
            // The viewport is in points; the drawable in pixels.
            let perPoint = view.bounds.width > 0 ? Double(target.width) / view.bounds.width : 1
            let zoomed = Viewport(zoom: viewport.zoom, panX: viewport.panX * perPoint, panY: viewport.panY * perPoint)
            let placement = zoomed.placement(
                of: shownSize ?? CGSize(width: image.width, height: image.height),
                in: CGSize(width: target.width, height: target.height)).rect
            let map = shownMap
            let pane = geometry?.pane?.map
            let levels = HistogramKernel.thresholds(headroom: headroom)
            let clip = Clipping(
                high: showClipping.high, low: showClipping.low, highLevel: levels.high, lowLevel: levels.low)
            // Focus peaking, over the whole photo's picture (the loupe is the detail itself, and has none).
            let peaking = develops && showPeaking && partOf == nil && output == nil ? focusMask : nil
            var columns: Range<Float>?
            if develops, output == nil, let split, let other = comparedTexture() {
                // Through its own chain before the develop (spots, detail, lens, depth), as the edit's side goes: the
                // passes' textures are kept by what they were made for, so the two sides take turns with them only
                // while one changes.
                let otherSource = developSource(for: split.recipe, commands: commands) ?? image
                develop(split.recipe, from: otherSource, into: other, headroom: headroom, lensed: true, commands: commands)
                let line = Float((Double(target.width) * min(max(split.at, 0), 1)).rounded())
                present.encode(
                    into: commands, source: other, space: .developed, destination: target, placement: placement, geometry: map, pane: pane,
                    background: background, clip: clip, nearest: pixelated, columns: 0..<line, focus: peaking,
                    transparent: split.recipe.channels?.isTransparent == true)
                columns = line..<Float(target.width)
            }
            // The camera's rendering (`develops` off: `image` itself, `ImageDecoder.cameraTexture`, linear Rec. 2020) is
            // taken to the screen's space here; the develop's output is there already.
            present.encode(
                into: commands, source: developed, space: develops ? .developed : .rec2020(), destination: target,
                placement: placement, geometry: map, pane: pane,
                background: background, clip: clip, nearest: pixelated, columns: columns,
                mask: develops ? maskShown(headroom: headroom, size: SIMD2(developed.width, developed.height), commands: commands) : nil,
                focus: peaking.map { focusThroughLens($0, for: recipe, commands: commands) },
                transparent: develops && recipe.channels?.isTransparent == true)
            if develops, histogramDue { countTones(developed, headroom: headroom, into: commands) }
            if Self.diary {
                commands.addCompletedHandler { b in
                    print(String(format: "draw: %@ %.1f ms GPU", fresh ? "developed" : "presented", (b.gpuEndTime - b.gpuStartTime) * 1000))
                }
            }
        } else {
            present.encode(into: commands, source: blank, space: .developed, destination: target, placement: .zero, background: background)
        }
        commands.present(drawable)
        commands.commit()
    }

    /// What the develop reads for `recipe`: the photo through the chain before the develop, as Tonalité's engine
    /// orders it: spots, sharpening and noise, lens, defringe; each pass is skipped when the edit asks for nothing of
    /// it, and kept while what it depends on holds. Nil without a photo.
    private func developSource(for recipe: EditRecipe, commands: MTLCommandBuffer) -> MTLTexture? {
        guard let lensed = lensedSource(for: recipe, commands: commands) else { return nil }
        return depthSource(for: recipe, from: lensed, commands: commands)
    }

    /// For the tests: what the develop would read for `recipe`, encoded into `commands`.
    func sourceForDevelop(_ recipe: EditRecipe, commands: MTLCommandBuffer) -> MTLTexture? {
        developSource(for: recipe, commands: commands)
    }

    /// The chain up to the lens correction and the defringe: what the depth effects read, and refine the map against.
    private func lensedSource(for recipe: EditRecipe, commands: MTLCommandBuffer) -> MTLTexture? {
        guard let image else { return nil }
        let base = retouchSource(for: recipe, commands: commands) ?? image
        return lensSource(for: recipe, from: detailSource(for: recipe, from: base, commands: commands) ?? base, commands: commands)
    }

    /// The photo's airlight, the light haze by distance tends to (`DepthMap.airlight`): the photo as decoded over the
    /// farthest part of its depth map, read once a photo (it waits for the GPU). Nil without a photo or a map. An
    /// export given this one hazes toward the same light as the screen (`Exporter`'s `airlight:`).
    public func depthAirlight() -> SIMD3<Double>? {
        if let partOf { return partOf.whole.depthAirlight() }
        guard let image, let depth else { return nil }
        if let airlight = depthState.airlight { return airlight }
        depthState.airlight = depthKernel.airlight(of: image, map: depth)
        return depthState.airlight
    }

    /// What the develop reads after `source` (the picture after the lens correction and the defringe): the edit's
    /// haze and lens blur by distance (`DepthKernel`), last before the develop as Tonalité's engine orders them,
    /// when the edit asks for either and the photo has a depth map; else `source` itself. A loupe's tile reads its
    /// whole photo's map and is placed in its frame; its blur gathers from the tile alone, so within the blur's reach
    /// (`DepthParams.reach`) of the tile's border it can differ a little from the export.
    private func depthSource(for recipe: EditRecipe, from source: MTLTexture, commands: MTLCommandBuffer) -> MTLTexture {
        let whole = partOf?.whole ?? self
        guard DepthParams.wanted(recipe), whole.depth != nil, let size = pictureSize, source.width == size.x, source.height == size.y,
              let airlight = whole.depthAirlight()
        else { return source }
        let frame = partOf.map { SIMD2(Int($0.frame.x.rounded()), Int($0.frame.y.rounded())) } ?? size
        let offset = partOf.map { SIMD2(Double($0.origin.x), Double($0.origin.y)) } ?? .zero
        guard let params = DepthParams(recipe, airlight: airlight, frame: frame, offset: offset),
              let map = whole.depthInFrame(for: recipe, commands: commands)
        else { return source }
        if depthState.output.map({ $0.width != size.x || $0.height != size.y }) ?? true {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: size.x, height: size.y, mipmapped: false)
            d.usage = [.shaderRead, .shaderWrite]
            d.storageMode = .private
            depthState.output = gpu.device.makeTexture(descriptor: d)
            depthState.output?.label = "depth effects"
            depthState.outputFor = nil
        }
        guard let output = depthState.output else { return source }
        let key = DepthState.OutputKey(
            params: params, source: ObjectIdentifier(source), sourceMade: source === image ? 0 : lensedMade,
            depth: ObjectIdentifier(map), depthMade: whole.depthState.made)
        if depthState.outputFor == key { return output }
        guard depthKernel.encode(into: commands, source: source, destination: output, depth: map, params: params) else { return source }
        // This pass made a picture the develop reads too: counted with the others (a colour range judges it).
        sourceMade += 1
        depthState.bumps += 1
        depthState.outputFor = key
        commands.addCompletedHandler { [weak self] b in
            if b.status != .completed { Task { @MainActor in self?.depthState.outputFor = nil } }
        }
        return output
    }

    /// The whole photo's depth map as the effects read it for `recipe` (`DepthKernel.encodeRefine`): through the
    /// edit's lens correction, with the edges of the frame the effects run on, at up to 2,048 pixels; the map as
    /// given when there is nothing to repair. Kept while that frame, the correction and the map hold; encoded into
    /// `commands`, ahead of the effects. Nil without a map.
    private func depthInFrame(for recipe: EditRecipe, commands: MTLCommandBuffer) -> MTLTexture? {
        guard let image, let depth, let photo = lensedSource(for: recipe, commands: commands) else { return nil }
        if depthState.coarse == nil { depthState.coarse = depthKernel.texture(depth) }
        guard let coarse = depthState.coarse else { return nil }
        let lens = maskLens(for: recipe)
        let key = DepthState.FrameKey(source: ObjectIdentifier(photo), sourceMade: photo === image ? 0 : lensedMade, lens: lens)
        if let kept = depthState.inFrame, kept.key == key { return kept.texture }
        let masksSize = MaskRaster.size(frameWidth: image.width, frameHeight: image.height)
        guard let texture = depthKernel.encodeRefine(
            into: commands, photo: photo, depth: coarse, frame: SIMD2(image.width, image.height), lens: lens,
            lensFrame: SIMD2(masksSize.width, masksSize.height))
        else { return nil }
        depthState.inFrame = (texture, key)
        depthState.made += 1
        commands.addCompletedHandler { [weak self] b in
            if b.status != .completed { Task { @MainActor in self?.depthState.inFrame = nil } }
        }
        return texture
    }

    /// The photo with the edit's spots healed, cloned and fixed, when it has any (the loupe's tile gets the spots
    /// that touch it, placed in the frame), else the photo itself.
    private func retouchSource(for recipe: EditRecipe, commands: MTLCommandBuffer) -> MTLTexture? {
        guard let image else { return nil }
        guard !recipe.spots.isEmpty else { return image }
        let frame = partOf.map { SIMD2(Int($0.frame.x.rounded()), Int($0.frame.y.rounded())) } ?? SIMD2(image.width, image.height)
        let outOffset = partOf.map { SIMD2(Double($0.origin.x), Double($0.origin.y)) } ?? .zero
        let offset = outOffset - SIMD2(Double(output?.origin.x ?? 0), Double(output?.origin.y ?? 0))
        let key = RetouchKey(spots: recipe.spots, offset: offset, frame: frame)
        guard let retouched = sized(&retouched, SIMD2(image.width, image.height), "retouched") else { return image }
        if retouchedFor == key { return retouched }
        let spots = recipe.spots.map { PixelSpot($0, frame: frame, offset: offset) }
        guard retouchKernel.encode(into: commands, source: image, destination: retouched, spots: spots) else { return image }
        retouchedFor = key
        sourceMade += 1
        commands.addCompletedHandler { [weak self] b in
            if b.status != .completed { Task { @MainActor in self?.retouchedFor = nil } }
        }
        return retouched
    }

    /// What the develop reads for `recipe` after `source` (the photo, with its spots): the photo after Sharpening
    /// and noise when the edit, or a mask layer's own Detail, asks for them (the screen's picture denoised only, the
    /// loupe's tile both), else `source` itself. A layer's sharpness and noise reduction are added to the edit's
    /// where its mask is (`DetailStrength`): the masks are the develop's, read at the same place in this frame,
    /// before the lens correction moves it, as on the web.
    private func detailSource(for recipe: EditRecipe, from source: MTLTexture, commands: MTLCommandBuffer) -> MTLTexture? {
        guard let image else { return source }
        let whole = partOf?.whole ?? self
        var layers = DetailStrength.layers(recipe.masks, models: Set(whole.modelMasks.keys))
        var detail = recipe.detail ?? Detail()
        // By a flag, not a key path: a key path captured in the closure is a non-Sendable value Swift 6's region
        // checking refuses in a whole-module (Release) build.
        func without(noise: Bool) {
            layers = layers.map { layer in
                guard var l = layer else { return nil }
                if noise { l.noise = 0 } else { l.sharpness = 0 }
                return l.noise == 0 && l.sharpness == 0 ? nil : l
            }
        }
        if partOf == nil {
            detail.sharpenAmount = 0
            without(noise: false)
        }
        if DetailStrength.most(detail, layers).denoises, noise == nil {
            measureNoise(of: image)
            detail.denoiseLuminance = 0
            detail.denoiseChroma = 0
            without(noise: true)
        }
        guard !DetailStrength.most(detail, layers).isNoop, let detailed = detailedTexture(like: image) else { return source }
        var key = DetailKey(detail: detail, noise: noise, spots: recipe.spots)
        let layered = layers.contains { $0 != nil }
        if layered {
            key.layers = layers
            key.shapes = recipe.masks.map { m in
                var shape = MaskLayer(mask: m.mask)
                (shape.gradient, shape.color, shape.strokes) = (m.gradient, m.color, m.strokes)
                return shape
            }
            key.lens = whole.maskLens(for: recipe)
            if recipe.masks.contains(where: { $0.mask == MaskLayer.colorKind }) {
                key.whiteBalance = DevelopParameters.whiteBalance(
                    asShot: asShot, target: recipe.whiteBalance?.chromaticity ?? asShot, camera: balance)
            }
            // Where this image's first pixel sits in the frame the masks cover: a loupe's tile, less its margin.
            if let partOf { key.origin = partOf.origin - SIMD2(Float(output?.origin.x ?? 0), Float(output?.origin.y ?? 0)) }
        }
        if detailedFor == key { return detailed }
        var masks: DetailMasks?
        if layered {
            // Without the masks (no memory for them) the layers add nothing, and the edit's own amounts stay.
            masks = whole.detailMaskTexture(for: recipe, whiteBalance: key.whiteBalance, commands: commands).map {
                DetailMasks(
                    texture: $0, layers: layers, origin: key.origin,
                    frame: partOf?.frame ?? SIMD2(Float(image.width), Float(image.height)))
            }
        }
        guard detailKernel.encode(
            into: commands, source: source, destination: detailed, detail: detail, noise: noise, masks: masks)
        else { return source }
        detailedFor = key
        sourceMade += 1
        commands.addCompletedHandler { [weak self] b in
            if b.status != .completed { Task { @MainActor in self?.detailedFor = nil } }
        }
        return detailed
    }

    /// What the develop reads after `source` (the photo, or the photo after Sharpening and noise): the lens
    /// correction when the edit asks for one and the file has a profile, the defringe when the edit asks for it,
    /// else `source` itself. A tile with a margin around it (`output`) is cut to the picture here, by an identity
    /// remap, when the edit asks for no correction.
    private func lensSource(for recipe: EditRecipe, from source: MTLTexture, commands: MTLCommandBuffer) -> MTLTexture {
        guard let size = pictureSize else { return source }
        let frame = partOf.map { SIMD2(Int($0.frame.x.rounded()), Int($0.frame.y.rounded())) } ?? size
        var effective: LensModel.Effective?
        if let lens = recipe.lens, let lensProfile {
            let e = LensModel.effective(lensProfile, lens, aspect: Double(frame.x) / Double(max(frame.y, 1)))
            if e.flags != 0 { effective = e }
        }
        if effective == nil, output != nil { effective = .identity }
        let defringe = recipe.defringe.flatMap { $0.isZero ? nil : $0 }
        guard effective != nil || defringe != nil else { return source }
        guard let lensed = sized(&lensed, size, "lensed") else { return source }
        let key = LensKey(
            detail: source === detailed ? detailedFor : nil, spots: recipe.spots, lens: recipe.lens, defringe: defringe,
            profile: lensProfile)
        let result: MTLTexture
        if defringe != nil, effective != nil {
            guard let fringed = sized(&fringed, size, "defringed") else { return source }
            result = fringed
        } else {
            result = lensed
        }
        if lensedFor == key { return result }
        var stage = source
        if let effective {
            let outOffset = partOf.map { SIMD2(Double($0.origin.x), Double($0.origin.y)) } ?? .zero
            let inOffset = outOffset - SIMD2(Double(output?.origin.x ?? 0), Double(output?.origin.y ?? 0))
            let params = LensModel.Params(
                effective, center: lensProfile?.center ?? SIMD2(0.5, 0.5), frame: frame, outOffset: outOffset, inOffset: inOffset)
            lensKernel.encodeRemap(into: commands, source: stage, destination: lensed, params: params)
            stage = lensed
        }
        if let defringe {
            lensKernel.encodeDefringe(into: commands, source: stage, destination: result, defringe: defringe, longEdge: max(frame.x, frame.y))
        }
        lensedFor = key
        sourceMade += 1
        commands.addCompletedHandler { [weak self] b in
            if b.status != .completed { Task { @MainActor in self?.lensedFor = nil } }
        }
        return result
    }

    /// A texture of the picture's size, made or kept.
    private func sized(_ slot: inout MTLTexture?, _ size: SIMD2<Int>, _ label: String) -> MTLTexture? {
        if let t = slot, t.width == size.x, t.height == size.y { return t }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: size.x, height: size.y, mipmapped: false)
        d.usage = [.shaderRead, .shaderWrite]
        d.storageMode = .private
        slot = gpu.device.makeTexture(descriptor: d)
        slot?.label = label
        lensedFor = nil
        retouchedFor = nil
        return slot
    }

    /// The picture's log₂ luminance as the passes after the spots read it (the retouched photo when the edit has
    /// spots, else the photo), box-averaged to at most `edge` on its long side, rows top first: what a heal or a
    /// clone chooses its source on (the web's `proxyLuminance`). Waits for the GPU. Nil without a photo.
    public func sourceLuminance(edge: Int) -> (lum: [Float], width: Int, height: Int)? {
        guard let image else { return nil }
        let source = (!recipe.spots.isEmpty && retouchedFor != nil ? retouched : nil) ?? image
        guard let linear = CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020),
              let picture = CIImage(mtlTexture: source, options: [.colorSpace: linear])
        else { return nil }
        let k = max(1, (max(source.width, source.height) + edge - 1) / edge)
        let (w, h) = (source.width / k, source.height / k)
        guard w > 0, h > 0 else { return nil }
        let shown = picture.oriented(.downMirrored).transformed(by: CGAffineTransform(scaleX: 1 / Double(k), y: 1 / Double(k)))
        var pixels = [Float](repeating: 0, count: w * h * 4)
        pixels.withUnsafeMutableBytes { bytes in
            CIContext(mtlCommandQueue: gpu.queue).render(
                shown, toBitmap: bytes.baseAddress!, rowBytes: w * 16, bounds: CGRect(x: 0, y: 0, width: w, height: h), format: .RGBAf, colorSpace: linear)
        }
        var lum = [Float](repeating: 0, count: w * h)
        for i in 0..<(w * h) {
            lum[i] = log2(max(0.2627 * pixels[i * 4] + 0.6780 * pixels[i * 4 + 1] + 0.0593 * pixels[i * 4 + 2], 1e-6))
        }
        return (lum, w, h)
    }

    /// The decoded photo's colours, linear Rec. 2020 as the develop reads them, box-averaged to at most `edge` pixels
    /// on the long side, rows from the top: what a film negative starts from and its base is picked on.
    public func sourcePixels(edge: Int) -> (rgb: [SIMD3<Double>], width: Int, height: Int)? {
        guard let image, let linear = CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020),
              let picture = CIImage(mtlTexture: image, options: [.colorSpace: linear])
        else { return nil }
        let k = max(1, (max(image.width, image.height) + edge - 1) / edge)
        let (w, h) = (image.width / k, image.height / k)
        guard w > 0, h > 0 else { return nil }
        let shown = picture.oriented(.downMirrored).transformed(by: CGAffineTransform(scaleX: 1 / Double(k), y: 1 / Double(k)))
        var pixels = [Float](repeating: 0, count: w * h * 4)
        pixels.withUnsafeMutableBytes { bytes in
            CIContext(mtlCommandQueue: gpu.queue).render(
                shown, toBitmap: bytes.baseAddress!, rowBytes: w * 16, bounds: CGRect(x: 0, y: 0, width: w, height: h), format: .RGBAf, colorSpace: linear)
        }
        let rgb = (0..<(w * h)).map { i in SIMD3(Double(pixels[i * 4]), Double(pixels[i * 4 + 1]), Double(pixels[i * 4 + 2])) }
        return (rgb, w, h)
    }

    /// The decoded photo's colours in a rectangle of it, linear Rec. 2020 as the develop reads them, rows from the top: what
    /// the white balance eyedropper averages (`WhitePick.patch`). Waits for the GPU. Nil without a photo.
    public func sourcePatch(x: Range<Int>, y: Range<Int>) -> [SIMD3<Double>]? {
        guard let image, let linear = CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020),
              let picture = CIImage(mtlTexture: image, options: [.colorSpace: linear]) else { return nil }
        let x = x.clamped(to: 0..<image.width), y = y.clamped(to: 0..<image.height)
        guard !x.isEmpty, !y.isEmpty else { return nil }
        // Core Image's rows run from the bottom; the bitmap's come out from the top.
        let rect = CGRect(x: x.lowerBound, y: image.height - y.upperBound, width: x.count, height: y.count)
        var pixels = [Float](repeating: 0, count: x.count * y.count * 4)
        pixels.withUnsafeMutableBytes { bytes in
            CIContext(mtlCommandQueue: gpu.queue).render(
                picture.oriented(.downMirrored), toBitmap: bytes.baseAddress!, rowBytes: x.count * 16, bounds: rect, format: .RGBAf, colorSpace: linear)
        }
        var rgb: [SIMD3<Double>] = []
        rgb.reserveCapacity(x.count * y.count)
        for p in stride(from: 0, to: pixels.count, by: 4) {
            let c = SIMD3<Float>(pixels[p], pixels[p + 1], pixels[p + 2])
            rgb.append(SIMD3<Double>(c))
        }
        return rgb
    }

    /// Measures the photo's noise on its centre, once, off the main thread, and draws again with it.
    private func measureNoise(of image: MTLTexture) {
        guard measuresNoise, !measuringNoise, let centre = detailKernel.centre(of: image, queue: gpu.queue) else { return }
        measuringNoise = true
        Task.detached(priority: .userInitiated) { [weak self] in
            let noise = DetailNoise(rgb: centre.rgb, width: centre.width, height: centre.height)
            await MainActor.run {
                guard let self else { return }
                self.measuringNoise = false
                if self.measuresNoise { self.noise = noise }
            }
        }
    }

    /// The whole photo's noise at full size, measured on `texture`'s centre (the editor's decode of it), for a
    /// renderer that shows a part of it. Waits for the GPU, then measures off the main thread.
    public func measureNoise(from texture: MTLTexture) async -> DetailNoise? {
        guard let centre = detailKernel.centre(of: texture, queue: gpu.queue) else { return nil }
        return await Task.detached(priority: .userInitiated) {
            DetailNoise(rgb: centre.rgb, width: centre.width, height: centre.height)
        }.value
    }

    /// `lensed`: `source` is the photo through the chain before the develop (`developSource`), so the mask layers go
    /// through its lens correction; not when it is the photo as decoded.
    private func develop(
        _ recipe: EditRecipe, from source: MTLTexture?, into target: MTLTexture, headroom: Double, lensed: Bool, commands: MTLCommandBuffer
    ) {
        guard let image, let source else { return }
        let parameters = DevelopParameters(
            recipe, asShot: asShot, headroom: headroom, isRAW: isRAW, stock: stock(for: recipe), camera: cameraProfile,
            slide: slideStock, sensor: sensor, balance: balance, opaque: false)
        // The loupe's tile is part of a larger frame: its grain is the frame's, where the tile sits in it, and its
        // density map the whole photo's.
        let frame = partOf.map { (origin: $0.origin, longEdge: max($0.frame.x, $0.frame.y)) }
        var density: DensityTexture?
        if parameters.needsDensityMap {
            if let partOf {
                density = partOf.whole.densityMap(parameters, commands: commands)?.reading(ofFrame: partOf.frame)
            } else {
                density = densityKernel.encode(into: commands, source: image, parameters: parameters)
            }
        }
        developKernel.encode(
            into: commands, source: source, destination: target, parameters: parameters,
            region: parameters.needsLocalMap ? regionMap() : nil, haze: parameters.needsHazeMap ? hazeMap(parameters) : nil, frame: frame, density: density,
            masks: maskReading(recipe, parameters, headroom: headroom, size: SIMD2(target.width, target.height), lensed: lensed, commands: commands),
            look: look(for: recipe))
    }

    /// The recipe's LUT and its table, when the table is loaded (`lookTables`); a loupe's are its whole's.
    private func look(for recipe: EditRecipe) -> (lut: LookLut, table: LookTable)? {
        guard let lut = recipe.lut, let table = (partOf?.whole.lookTables ?? lookTables)[lut.id] else { return nil }
        return (lut, table)
    }

    /// The mask layers as the develop step reads them for an image `size` pixels big: the whole frame's masks, placed
    /// for a loupe's tile in it. `lensed`: the image developed went through the lens correction, when the edit has
    /// one (`maskTexture`). Nil without layers.
    private func maskReading(
        _ recipe: EditRecipe, _ parameters: DevelopParameters, headroom: Double, size: SIMD2<Int>, lensed: Bool, commands: MTLCommandBuffer
    ) -> (textures: MaskTextures, origin: SIMD2<Float>, size: SIMD2<Float>)? {
        guard !recipe.masks.isEmpty else { return nil }
        let whole = partOf?.whole ?? self
        let layers = MaskParameters(
            recipe, global: parameters, asShot: asShot, headroom: headroom, isRAW: isRAW, models: Set(whole.modelMasks.keys))
        guard !layers.isEmpty else { return nil }
        guard let texture = whole.maskTexture(for: recipe, whiteBalance: parameters.whiteBalance, lensed: lensed, commands: commands) else { return nil }
        let place = partOf.map { ($0.origin, $0.frame) } ?? (SIMD2<Float>.zero, SIMD2<Float>(size))
        return (MaskTextures(texture: texture, parameters: layers), place.0, place.1)
    }

    /// The shown mask layer's mask, placed for the developed image (`size` pixels; a loupe's tile in its frame).
    private func maskShown(headroom: Double, size: SIMD2<Int>, commands: MTLCommandBuffer) -> PresentKernel.ShownMask? {
        guard let i = shownMask, recipe.masks.indices.contains(i) else { return nil }
        let parameters = DevelopParameters(
            recipe, asShot: asShot, headroom: headroom, isRAW: isRAW, stock: stock(for: recipe), camera: cameraProfile,
            slide: slideStock, sensor: sensor, balance: balance)
        let whole = partOf?.whole ?? self
        // Over the picture shown, which went through the lens correction.
        guard let texture = whole.maskTexture(for: recipe, whiteBalance: parameters.whiteBalance, lensed: true, commands: commands) else { return nil }
        let place = partOf.map {
            SIMD4($0.origin.x / $0.frame.x, $0.origin.y / $0.frame.y, Float(size.x) / $0.frame.x, Float(size.y) / $0.frame.y)
        } ?? SIMD4(0, 0, 1, 1)
        return PresentKernel.ShownMask(texture: texture, slice: i, invert: recipe.masks[i].invert, place: place)
    }

    /// `recipe`'s layers' masks over the whole photo (`MaskKernel`), for the frame the develop reads. `lensed`: that
    /// frame is the photo through the chain before the develop (the screen's picture, the loupe's tile), not the photo
    /// as decoded (the thumbnail, the split's other side). Then, as Tonalité's editor does (`maskLens`,
    /// `layerTexture`): the gradients, the strokes and the models' masks, placed on the picture before the lens, go
    /// through the edit's lens correction, and a colour range judges the corrected frame, unmoved. Made when the
    /// layers change, or the correction, or what a colour range judges (that frame, the white balance); encoded into
    /// `commands`, ahead of the develop.
    func maskTexture(for recipe: EditRecipe, whiteBalance: Matrix3, lensed: Bool, commands: MTLCommandBuffer) -> MTLTexture? {
        guard let image else { return nil }
        let layers = recipe.masks
        let lens = lensed ? maskLens(for: recipe) : nil
        var source = image
        var judged: MaskJudged?
        if layers.contains(where: { $0.mask == MaskLayer.colorKind }) {
            // This renderer's own frame for the edit: kept from its last draw, or made here (a loupe's tile asking
            // first).
            if lensed { source = developSource(for: recipe, commands: commands) ?? image }
            judged = MaskJudged(whiteBalance: whiteBalance, source: ObjectIdentifier(source), made: source === image ? 0 : sourceMade)
        }
        // A change of model masks clears the cache (`modelMasks`).
        if let masks, masks.layers == layers, masks.lens == lens, masks.judged == judged { return masks.texture }
        guard let texture = maskKernel.encode(
            into: commands, layers: layers, frame: SIMD2(image.width, image.height), source: source, whiteBalance: whiteBalance,
            models: modelMasks, lens: lens)
        else { return nil }
        texture.label = "masks"
        masks = (texture, layers, lens, judged)
        commands.addCompletedHandler { [weak self] b in
            if b.status != .completed { Task { @MainActor in self?.masks = nil } }
        }
        return texture
    }

    /// The layers' masks as Sharpening and noise read them (`detailSource`), over the whole photo: the develop's own
    /// (`maskTexture`, through the lens correction), which are in the develop's frame and read at the same place in
    /// the frame before the lens. With a colour range among the layers the develop's masks can't be had yet (a colour
    /// range judges the frame after Sharpening and noise): they are made here, the colour range judging the photo
    /// before them, under `whiteBalance`.
    func detailMaskTexture(for recipe: EditRecipe, whiteBalance: Matrix3?, commands: MTLCommandBuffer) -> MTLTexture? {
        guard let image else { return nil }
        guard let whiteBalance else {
            return maskTexture(for: recipe, whiteBalance: .identity, lensed: true, commands: commands)
        }
        let texture = maskKernel.encode(
            into: commands, layers: recipe.masks, frame: SIMD2(image.width, image.height),
            source: retouchSource(for: recipe, commands: commands) ?? image, whiteBalance: whiteBalance, models: modelMasks,
            lens: maskLens(for: recipe))
        texture?.label = "masks, for detail"
        return texture
    }

    /// A point of the corrected picture (0…1) in the photo as decoded, before the edit's lens correction: where a tap
    /// places a stroke, a gradient's handle or a spot (the web's `screenToSource`). The point itself without a
    /// correction that moves the picture.
    public func beforeLens(_ p: SIMD2<Double>) -> SIMD2<Double> {
        guard let image, let params = maskLens(for: recipe) else { return p }
        let s = MaskRaster.size(frameWidth: image.width, frameHeight: image.height)
        return params.uncorrected(p, size: SIMD2(Double(s.width), Double(s.height)))
    }

    /// `beforeLens` the other way: where a point of the photo as decoded shows in the corrected picture (the web's
    /// `sourceToScreen`); nil where the correction doesn't reach it.
    public func afterLens(_ p: SIMD2<Double>) -> SIMD2<Double>? {
        guard let image, let params = maskLens(for: recipe) else { return p }
        let s = MaskRaster.size(frameWidth: image.width, frameHeight: image.height)
        return params.corrected(p, size: SIMD2(Double(s.width), Double(s.height)))
    }

    /// The edit's lens correction as the whole photo's masks take it (`MaskRaster.lens`): nil when the edit has none,
    /// the file no profile, or the correction leaves the picture in place.
    private func maskLens(for recipe: EditRecipe) -> LensModel.Params? {
        guard let image, let lens = recipe.lens, let lensProfile else { return nil }
        let frame = SIMD2(image.width, image.height)
        if let m = maskLensFor, m.lens == lens, m.profile == lensProfile, m.frame == frame { return m.params }
        let effective = LensModel.effective(lensProfile, lens, aspect: Double(frame.x) / Double(max(frame.y, 1)))
        let params = MaskRaster.lens(effective, center: lensProfile.center, frameWidth: frame.x, frameHeight: frame.y)
        maskLensFor = (lens, lensProfile, frame, params)
        return params
    }

    /// The focus mask as the picture developed with `recipe` shows it: through the edit's lens correction when it
    /// moves the picture (the web's `correctLens`), every channel by the green's geometry and without the
    /// vignetting's gain, as the mask layers go (`MaskRaster.lens`); else the mask itself. Encoded into `commands`
    /// when the lens, the profile or the mask changed.
    private func focusThroughLens(_ mask: MTLTexture, for recipe: EditRecipe, commands: MTLCommandBuffer) -> MTLTexture {
        guard let image, let lens = recipe.lens, let lensProfile else { return mask }
        if let kept = focusLensed, kept.lens == lens, kept.profile == lensProfile { return kept.texture }
        var moving = lens
        moving.vignetting = 0
        var effective = LensModel.effective(lensProfile, moving, aspect: Double(image.width) / Double(max(image.height, 1)))
        guard effective.moves else { return mask }
        effective.flags &= ~LensModel.chromaticFlag
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: mask.width, height: mask.height, mipmapped: false)
        d.usage = [.shaderRead, .shaderWrite]
        d.storageMode = .private
        guard let texture = gpu.device.makeTexture(descriptor: d) else { return mask }
        texture.label = "focus mask, through the lens"
        lensKernel.encodeRemap(
            into: commands, source: mask, destination: texture,
            params: LensModel.Params(effective, center: lensProfile.center, frame: SIMD2(mask.width, mask.height)))
        focusLensed = (texture, lens, lensProfile)
        commands.addCompletedHandler { [weak self] b in
            if b.status != .completed { Task { @MainActor in self?.focusLensed = nil } }
        }
        return texture
    }

    /// The photo's density map for an edit (`DensityMapKernel`), made from the decoded image: what the loupe's tile
    /// reads, as the screen's picture does.
    func densityMap(_ parameters: DevelopParameters, commands: MTLCommandBuffer) -> DensityTexture? {
        guard let image else { return nil }
        return densityKernel.encode(into: commands, source: image, parameters: parameters)
    }

    /// Counts the developed photo's tones for the histogram, unless a count is still being read back.
    private func countTones(_ developed: MTLTexture, headroom: Double, into commands: MTLCommandBuffer) {
        guard onHistogram != nil, let buffer = histogramBuffer else { return }
        if histogramBusy {
            histogramStale = true
            return
        }
        histogramBusy = true
        histogramDue = false
        histogramKernel.encode(into: commands, developed: developed, buffer: buffer, headroom: headroom)
        nonisolated(unsafe) let counted = buffer
        commands.addCompletedHandler { [weak self] buffer in
            // A failed command buffer (the app went to the background mid-draw) counted nothing: draw again
            // rather than show an empty histogram.
            let completed = buffer.status == .completed
            let data = completed ? HistogramKernel.read(counted) : nil
            Task { @MainActor in
                guard let self else { return }
                self.histogramBusy = false
                if let data { self.onHistogram?(data) } else { self.histogramStale = true }
                if self.histogramStale {
                    self.histogramStale = false
                    self.histogramDue = true
                    self.view?.requestDraw()
                }
            }
        }
    }

    /// The photo as the edit renders it on an SDR screen, `longEdge` pixels across at most, in sRGB: the Recent
    /// list's thumbnail. Nil without a photo.
    public func thumbnail(longEdge: Int) -> CGImage? {
        guard let image, let commands = gpu.queue.makeCommandBuffer() else { return nil }
        let d = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float, width: image.width, height: image.height, mipmapped: false)
        d.usage = [.shaderRead, .shaderWrite]
        d.storageMode = .private
        guard let target = gpu.device.makeTexture(descriptor: d) else { return nil }
        let parameters = DevelopParameters(
            recipe, asShot: asShot, headroom: 1, isRAW: isRAW, stock: stock(for: recipe), camera: cameraProfile,
            slide: slideStock, sensor: sensor, balance: balance)
        // The photo through the edit's chain before the develop (spots, detail, lens, depth), as the screen shows it.
        let source = developSource(for: recipe, commands: commands) ?? image
        developKernel.encode(
            into: commands, source: source, destination: target, parameters: parameters,
            region: parameters.needsLocalMap ? regionMap() : nil, haze: parameters.needsHazeMap ? hazeMap(parameters) : nil,
            masks: maskReading(recipe, parameters, headroom: 1, size: SIMD2(target.width, target.height), lensed: true, commands: commands),
            look: look(for: recipe))
        // Through the edit's crop, as the export goes (Tonalité's thumbnails show the crop).
        var cropped = target
        if let geometry = recipe.geometry, !geometry.isIdentity,
           let warped = WarpKernel.output(for: target, geometry: geometry, on: gpu.device) {
            warp.encode(into: commands, source: target, destination: warped, geometry: geometry)
            cropped = warped
        }
        commands.commit()
        commands.waitUntilCompleted()
        // The develop ends in Display P3 (`DevelopParameters.display`), so the texture is tagged as that.
        guard commands.status == .completed,
              let linear = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3),
              let sRGB = CGColorSpace(name: CGColorSpace.sRGB),
              let developed = CIImage(mtlTexture: cropped, options: [.colorSpace: linear])
        else { return nil }
        let scale = min(1, Double(longEdge) / Double(max(cropped.width, cropped.height)))
        let shown = developed.oriented(.downMirrored)
            .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        return CIContext(mtlCommandQueue: gpu.queue).createCGImage(shown, from: shown.extent.integral, format: .RGBA8, colorSpace: sRGB)
    }

    /// The map Highlights by region reads: the whole frame's, placed for a part of it; else the image's own, made
    /// The developed picture's luminance (Rec. 709's weights on the display-linear develop, Display P3, at headroom
    /// 1), box-averaged to at most `edge` on its long side, rows top first: what Upright finds lines in. Nil without a
    /// photo.
    public func luminance(edge: Int) -> (lum: [Float], width: Int, height: Int)? {
        guard let image, let commands = gpu.queue.makeCommandBuffer() else { return nil }
        let d = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float, width: image.width, height: image.height, mipmapped: false)
        d.usage = [.shaderRead, .shaderWrite]
        d.storageMode = .private
        guard let target = gpu.device.makeTexture(descriptor: d) else { return nil }
        let parameters = DevelopParameters(
            recipe, asShot: asShot, headroom: 1, isRAW: isRAW, stock: stock(for: recipe), camera: cameraProfile,
            slide: slideStock, sensor: sensor, balance: balance)
        developKernel.encode(
            into: commands, source: image, destination: target, parameters: parameters,
            region: parameters.needsLocalMap ? regionMap() : nil, haze: parameters.needsHazeMap ? hazeMap(parameters) : nil)
        commands.commit()
        commands.waitUntilCompleted()
        guard commands.status == .completed,
              let linear = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3),
              let developed = CIImage(mtlTexture: target, options: [.colorSpace: linear])
        else { return nil }
        // Box-averaged by k, as the web does it, so the lines are the picture's and not the noise's.
        let k = max(1, (max(image.width, image.height) + edge - 1) / edge)
        let (w, h) = (image.width / k, image.height / k)
        guard w > 0, h > 0 else { return nil }
        let shown = developed.oriented(.downMirrored)
            .transformed(by: CGAffineTransform(scaleX: 1 / Double(k), y: 1 / Double(k)))
        var pixels = [Float](repeating: 0, count: w * h * 4)
        let rect = CGRect(x: 0, y: 0, width: w, height: h)
        pixels.withUnsafeMutableBytes { bytes in
            CIContext(mtlCommandQueue: gpu.queue).render(
                shown, toBitmap: bytes.baseAddress!, rowBytes: w * 16, bounds: rect, format: .RGBAf, colorSpace: linear)
        }
        var lum = [Float](repeating: 0, count: w * h)
        for i in 0..<(w * h) {
            lum[i] = 0.2126 * pixels[i * 4] + 0.7152 * pixels[i * 4 + 1] + 0.0722 * pixels[i * 4 + 2]
        }
        return (lum, w, h)
    }

    // MARK: The generated develop against this one (docs/SHADER-COMPARISON.md, step 3)

    /// The develop tonality-editor generates from its WGSL (`GeneratedDevelop`) against this renderer's own
    /// (`DevelopKernel`, Shaders/Develop.metal), on the photo as the develop reads it under `recipe` at headroom 1:
    /// each run `runs` times, its GPU time read from its command buffer, the two pictures compared in ΔE2000 over
    /// up to a million pixels. Nothing shown changes. The LUT pass is left out of both (the server's look is a pass of
    /// its own, not the develop's). Throws when the generated kernel cannot be built on this GPU (`KernelFailure`).
    public func compareGeneratedDevelop(runs: Int = 20) throws -> GeneratedDevelopComparison {
        guard let image else { throw RenderError.commandFailed("no photo is open") }
        guard let setup = gpu.queue.makeCommandBuffer() else { throw RenderError.commandFailed("command buffer") }
        setup.label = "generated develop: setup"
        let source = developSource(for: recipe, commands: setup) ?? image
        let parameters = DevelopParameters(
            recipe, asShot: asShot, headroom: 1, isRAW: isRAW, stock: stock(for: recipe), camera: cameraProfile,
            slide: slideStock, balance: balance)
        let region = parameters.needsLocalMap || parameters.needsHazeMap ? regionMap() : nil
        let haze = parameters.needsHazeMap ? hazeMap(parameters) : nil
        let density = parameters.needsDensityMap ? densityKernel.encode(into: setup, source: image, parameters: parameters) : nil
        let size = SIMD2(source.width, source.height)
        let masks = maskReading(recipe, parameters, headroom: 1, size: size, lensed: true, commands: setup)
        setup.commit()
        setup.waitUntilCompleted()
        let generated = try GeneratedDevelop(gpu: gpu)
        try generated.prepare()
        func target(_ label: String) throws -> MTLTexture {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba32Float, width: size.x, height: size.y, mipmapped: false)
            d.usage = [.shaderRead, .shaderWrite]
            #if os(macOS)
            d.storageMode = gpu.device.hasUnifiedMemory ? .shared : .managed
            #else
            d.storageMode = .shared
            #endif
            guard let t = gpu.device.makeTexture(descriptor: d) else { throw RenderError.commandFailed("texture \(label)") }
            t.label = label
            return t
        }
        let hand = try target("develop, hand-written"), gen = try target("develop, generated")
        var handTimes: [Double] = [], genTimes: [Double] = []
        for _ in 0..<max(1, runs) {
            guard let a = gpu.queue.makeCommandBuffer(), let b = gpu.queue.makeCommandBuffer() else { throw RenderError.commandFailed("command buffer") }
            developKernel.encode(
                into: a, source: source, destination: hand, parameters: parameters, region: parameters.needsLocalMap ? region : nil,
                haze: haze, density: density, masks: masks)
            a.commit()
            a.waitUntilCompleted()
            handTimes.append((a.gpuEndTime - a.gpuStartTime) * 1000)
            generated.encode(
                into: b, source: source, destination: gen, parameters: parameters, recipe: recipe, region: region, haze: haze,
                density: density, masks: masks?.textures, models: Set(modelMasks.keys))
            b.commit()
            b.waitUntilCompleted()
            try generated.check()
            genTimes.append((b.gpuEndTime - b.gpuStartTime) * 1000)
        }
        #if os(macOS)
        if hand.storageMode == .managed, let sync = gpu.queue.makeCommandBuffer(), let blit = sync.makeBlitCommandEncoder() {
            blit.synchronize(resource: hand)
            blit.synchronize(resource: gen)
            blit.endEncoding()
            sync.commit()
            sync.waitUntilCompleted()
        }
        #endif
        let stride = max(1, size.x * size.y / 1_000_000)
        let d = GeneratedDevelop.difference(hand, gen, stride: stride)
        func quantile(_ v: [Double], _ q: Double) -> Double {
            let s = v.sorted()
            return s.isEmpty ? 0 : s[min(s.count - 1, Int((Double(s.count) * q).rounded(.up)) - 1)]
        }
        var notes = [
            "the LUT pass is left out of both kernels",
            "the generated kernel reads the phone's working image (white-balanced Rec. 2020, the baseline applied): wb_mul 1, cam_to_work the white balance and primaries",
            "a layer's Temperature and Tint: the hand-written kernel's cone gains against the generated kernel's camera-space gains, left at 1 here",
            "the density map and the maps are the phone's (the same grid as the server's), packed into the kernel's textures",
        ]
        if recipe.lut != nil { notes.append("the recipe's LUT was not applied") }
        if !modelMasks.isEmpty { notes.append("model masks: \(modelMasks.keys.sorted().joined(separator: ", "))") }
        let compile = generated.compileTime ?? (0, false)
        return GeneratedDevelopComparison(
            date: ISO8601DateFormatter().string(from: Date()), device: gpu.name, width: size.x, height: size.y, isRAW: isRAW,
            recipe: (try? recipe.encoded()).map { String(decoding: $0, as: UTF8.self) } ?? "",
            runs: max(1, runs), samples: d.samples, deltaEMean: d.mean, deltaEP99: d.p99, deltaEMax: d.max,
            handWrittenMedianMS: quantile(handTimes, 0.5), handWrittenP95MS: quantile(handTimes, 0.95),
            generatedMedianMS: quantile(genTimes, 0.5), generatedP95MS: quantile(genTimes, 0.95),
            compileSeconds: compile.seconds, compiledFromArchive: compile.archived, notes: notes)
    }

    /// once (on the same queue, so it is ready before any develop sent after it).
    public func regionMap() -> RegionMap? {
        if let partOf {
            return partOf.whole.regionMap()?.reading(part: partOf.origin, ofFrame: partOf.frame)
        }
        if let region { return region }
        guard let image, let commands = gpu.queue.makeCommandBuffer() else { return nil }
        commands.label = "region map"
        region = localMapKernel.encode(into: commands, source: image)
        commands.commit()
        return region
    }

    /// The frame's haze map under the edit's white balance (`HazeMapKernel`): made the first time Dehaze moves and kept
    /// while the white balance stays; the loupe's tile reads the whole frame's, placed for the tile.
    public func hazeMap(_ parameters: DevelopParameters) -> HazeTexture? {
        if let partOf {
            return partOf.whole.hazeMap(parameters)?.reading(part: partOf.origin, ofFrame: partOf.frame)
        }
        if let haze, haze.whiteBalance == parameters.whiteBalance { return haze }
        guard let region = regionMap(), let commands = gpu.queue.makeCommandBuffer() else { return nil }
        commands.label = "haze map"
        haze = hazeMapKernel.encode(into: commands, region: region, whiteBalance: parameters.whiteBalance)
        commands.commit()
        return haze
    }

    /// The developed picture's texture, made once per photo.
    private func developedTexture() -> MTLTexture? {
        guard let size = pictureSize else { return nil }
        if let developed, developed.width == size.x, developed.height == size.y { return developed }
        let d = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float, width: size.x, height: size.y, mipmapped: false)
        d.usage = [.shaderRead, .shaderWrite]
        d.storageMode = .private
        developed = gpu.device.makeTexture(descriptor: d)
        developed?.label = "developed"
        developedFor = nil
        return developed
    }

    /// The photo after Sharpening and noise, made when the edit first asks for them and kept while the photo's size stays.
    private func detailedTexture(like image: MTLTexture) -> MTLTexture? {
        if let detailed, detailed.width == image.width, detailed.height == image.height { return detailed }
        let d = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float, width: image.width, height: image.height, mipmapped: false)
        d.usage = [.shaderRead, .shaderWrite]
        d.storageMode = .private
        detailed = gpu.device.makeTexture(descriptor: d)
        detailed?.label = "detailed"
        detailedFor = nil
        return detailed
    }

    /// The split's other side, made when a split is first drawn and kept while the photo's size stays.
    private func comparedTexture() -> MTLTexture? {
        guard let size = pictureSize else { return nil }
        if let compared, compared.width == size.x, compared.height == size.y { return compared }
        let d = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float, width: size.x, height: size.y, mipmapped: false)
        d.usage = [.shaderRead, .shaderWrite]
        d.storageMode = .private
        compared = gpu.device.makeTexture(descriptor: d)
        compared?.label = "compared"
        return compared
    }

    /// A 1×1 texture to bind when there is no photo; the kernel draws only the background then.
    private lazy var blank: MTLTexture = {
        let d = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float, width: 1, height: 1, mipmapped: false)
        d.usage = .shaderRead
        return gpu.device.makeTexture(descriptor: d)!
    }()
}

extension MTKView {
    /// Asks for one draw, on iOS and macOS alike.
    func requestDraw() {
        #if os(macOS)
        needsDisplay = true
        #else
        setNeedsDisplay()
        #endif
    }
}
#endif
