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
            if measuresNoise { noise = nil }
            region = nil
            haze = nil
            view?.requestDraw()
        }
    }
    /// The image is part of a larger frame (the loupe's tile, at full resolution): the renderer showing the whole
    /// frame, whose map Highlights by region reads, where the part's first pixel sits in the frame, and the frame's
    /// size, in the part's pixels.
    public var partOf: (whole: PhotoRenderer, origin: SIMD2<Float>, frame: SIMD2<Float>)? {
        didSet { developedFor = nil; view?.requestDraw() }
    }
    /// The white the decoder made neutral.
    public var asShot: Chromaticity = WhitePoint.d65 { didSet { developedFor = nil; view?.requestDraw() } }
    /// Whether the photo is a RAW (scene-referred) rather than a developed file.
    public var isRAW = false { didSet { developedFor = nil; view?.requestDraw() } }
    /// The edit being shown.
    public var recipe = EditRecipe() { didSet { view?.requestDraw() } }
    /// The crop, straighten, keystone and turns the view shows (`Geometry`): the shown edit's, or in the crop tool
    /// the whole picture around the crop. Nil shows the picture as developed. The map it makes is applied by the
    /// present pass, as Tonalité's view pass applies it, so the developed texture is never resampled on the way.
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
    /// The decoded photo's size in pixels: the picture, before any crop.
    public var imageSize: CGSize? { image.map { CGSize(width: $0.width, height: $0.height) } }
    /// What is shown, in pixels: the geometry's output, or the picture without one. What the viewport places.
    public var shownSize: CGSize? {
        guard let image else { return nil }
        if let geometry, !geometry.isIdentity {
            let s = geometry.outputSize(SIMD2(image.width, image.height))
            return CGSize(width: s.x, height: s.y)
        }
        return CGSize(width: image.width, height: image.height)
    }
    /// Output (0…1) → the developed texture's uv, for the present pass.
    private var shownMap: Matrix3 {
        guard let image, let geometry, !geometry.isIdentity else { return .identity }
        return geometry.toPicture(Double(image.width) / Double(max(1, image.height)))
    }
    /// Show each image pixel as a sharp square when the image is enlarged (the loupe), rather than smoothed.
    public var pixelated = false { didSet { view?.requestDraw() } }
    /// Mark pixels at the screen's white (red) and at black (blue).
    public var showClipping = (high: false, low: false) { didSet { view?.requestDraw() } }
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
    private var detailedFor: (detail: Detail, noise: DetailNoise?)?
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
        if let image, let developed = develops ? developedTexture(like: image) : image {
            let headroom = headroom(view)
            var tones = recipe
            tones.geometry = nil
            let fresh = develops && !(developedFor.map { $0.recipe == tones && $0.headroom == headroom } ?? false)
            if fresh {
                develop(recipe, from: detailSource(for: recipe, commands: commands), into: developed, headroom: headroom, commands: commands)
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
            let levels = HistogramKernel.thresholds(headroom: headroom)
            let clip = Clipping(
                high: showClipping.high, low: showClipping.low, highLevel: levels.high, lowLevel: levels.low)
            var columns: Range<Float>?
            if develops, let split, let other = comparedTexture(like: image) {
                develop(split.recipe, from: image, into: other, headroom: headroom, commands: commands)
                let line = Float((Double(target.width) * min(max(split.at, 0), 1)).rounded())
                present.encode(
                    into: commands, source: other, destination: target, placement: placement, geometry: map,
                    background: background, clip: clip, nearest: pixelated, columns: 0..<line)
                columns = line..<Float(target.width)
            }
            present.encode(
                into: commands, source: developed, destination: target, placement: placement, geometry: map,
                background: background, clip: clip, nearest: pixelated, columns: columns)
            if develops, histogramDue { countTones(developed, headroom: headroom, into: commands) }
            if Self.diary {
                commands.addCompletedHandler { b in
                    print(String(format: "draw: %@ %.1f ms GPU", fresh ? "developed" : "presented", (b.gpuEndTime - b.gpuStartTime) * 1000))
                }
            }
        } else {
            present.encode(into: commands, source: blank, destination: target, placement: .zero, background: background)
        }
        commands.present(drawable)
        commands.commit()
    }

    /// What the develop reads for `recipe`: the photo after Sharpening and noise when the edit asks for them (the
    /// screen's picture denoised only, the loupe's tile both), else the photo itself.
    private func detailSource(for recipe: EditRecipe, commands: MTLCommandBuffer) -> MTLTexture? {
        guard let image, var detail = recipe.detail else { return image }
        if partOf == nil { detail.sharpenAmount = 0 }
        if detail.denoises, noise == nil {
            measureNoise(of: image)
            detail.denoiseLuminance = 0
            detail.denoiseChroma = 0
        }
        guard !detail.isNoop, let detailed = detailedTexture(like: image) else { return image }
        if let detailedFor, detailedFor.detail == detail, detailedFor.noise == noise { return detailed }
        guard detailKernel.encode(into: commands, source: image, destination: detailed, detail: detail, noise: noise)
        else { return image }
        detailedFor = (detail, noise)
        commands.addCompletedHandler { [weak self] b in
            if b.status != .completed { Task { @MainActor in self?.detailedFor = nil } }
        }
        return detailed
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

    private func develop(_ recipe: EditRecipe, from source: MTLTexture?, into target: MTLTexture, headroom: Double, commands: MTLCommandBuffer) {
        guard let image, let source else { return }
        let parameters = DevelopParameters(recipe, asShot: asShot, headroom: headroom, isRAW: isRAW)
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
            region: parameters.needsLocalMap ? regionMap() : nil, haze: parameters.needsHazeMap ? hazeMap(parameters) : nil, frame: frame, density: density)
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
        let parameters = DevelopParameters(recipe, asShot: asShot, headroom: 1, isRAW: isRAW)
        developKernel.encode(
            into: commands, source: image, destination: target, parameters: parameters,
            region: parameters.needsLocalMap ? regionMap() : nil, haze: parameters.needsHazeMap ? hazeMap(parameters) : nil)
        // Through the edit's crop, as the export goes (Tonalité's thumbnails show the crop).
        var cropped = target
        if let geometry = recipe.geometry, !geometry.isIdentity,
           let warped = WarpKernel.output(for: target, geometry: geometry, on: gpu.device) {
            warp.encode(into: commands, source: target, destination: warped, geometry: geometry)
            cropped = warped
        }
        commands.commit()
        commands.waitUntilCompleted()
        guard commands.status == .completed,
              let linear = CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020),
              let sRGB = CGColorSpace(name: CGColorSpace.sRGB),
              let developed = CIImage(mtlTexture: cropped, options: [.colorSpace: linear])
        else { return nil }
        let scale = min(1, Double(longEdge) / Double(max(cropped.width, cropped.height)))
        let shown = developed.oriented(.downMirrored)
            .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        return CIContext(mtlCommandQueue: gpu.queue).createCGImage(shown, from: shown.extent.integral, format: .RGBA8, colorSpace: sRGB)
    }

    /// The map Highlights by region reads: the whole frame's, placed for a part of it; else the image's own, made
    /// The developed picture's luminance (Rec. 2020 weights on the linear develop at headroom 1), box-averaged to
    /// at most `edge` on its long side, rows top first: what Upright finds lines in. Nil without a photo.
    public func luminance(edge: Int) -> (lum: [Float], width: Int, height: Int)? {
        guard let image, let commands = gpu.queue.makeCommandBuffer() else { return nil }
        let d = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float, width: image.width, height: image.height, mipmapped: false)
        d.usage = [.shaderRead, .shaderWrite]
        d.storageMode = .private
        guard let target = gpu.device.makeTexture(descriptor: d) else { return nil }
        let parameters = DevelopParameters(recipe, asShot: asShot, headroom: 1, isRAW: isRAW)
        developKernel.encode(
            into: commands, source: image, destination: target, parameters: parameters,
            region: parameters.needsLocalMap ? regionMap() : nil, haze: parameters.needsHazeMap ? hazeMap(parameters) : nil)
        commands.commit()
        commands.waitUntilCompleted()
        guard commands.status == .completed,
              let linear = CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020),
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

    /// The developed image's texture, made once per photo.
    private func developedTexture(like image: MTLTexture) -> MTLTexture? {
        if let developed, developed.width == image.width, developed.height == image.height { return developed }
        let d = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float, width: image.width, height: image.height, mipmapped: false)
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
    private func comparedTexture(like image: MTLTexture) -> MTLTexture? {
        if let compared, compared.width == image.width, compared.height == image.height { return compared }
        let d = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float, width: image.width, height: image.height, mipmapped: false)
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
