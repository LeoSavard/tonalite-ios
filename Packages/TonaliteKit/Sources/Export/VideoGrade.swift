// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The video editor's colour-grading pass (the owner, 2026-12-13: "use the tonality editor as a colour grading pass"):
// each frame of a graded clip goes through the photo editor's develop (Render's DevelopKernel, Develop.metal), with
// the clip's recipe, as an exported photo does (Exporter.swift, `developed`). A frame arrives in its own colour (HLG
// from the phone's develop, or SDR), Core Image turns it into the editor's working space, linear Rec. 2020 with 1 the
// reference white, the develop renders it for an HLG screen's headroom (1000 cd/m² over 203, ITU-R BT.2408), and Core
// Image writes it back as HLG. A clip with no grade passes through untouched. A grade's LUT and black-and-white stock
// render from their files, which the app hands the grader (`provide`), as a photo's do through the renderer; without
// them the grade renders as a photo's edit does without its files (no look; the stock as panchromatic film).

#if canImport(Metal) && canImport(AVFoundation)
import AVFoundation
import ColorScience
import CoreImage
import Cut
import Develop
import Metal
import Render

/// Which recipe grades which stretch of the composition.
public final class GradeInstruction: NSObject, AVVideoCompositionInstructionProtocol, @unchecked Sendable {
    public let timeRange: CMTimeRange
    public let enablePostProcessing = false
    public let containsTweening = true
    public let requiredSourceTrackIDs: [NSValue]?
    public let passthroughTrackID: CMPersistentTrackID
    public let track: CMPersistentTrackID
    public let recipe: EditRecipe?
    /// The source track's own turn (`preferredTransform`), applied before the grade.
    public let transform: CGAffineTransform?
    /// The clip's steadying, and where in the clip this stretch starts (seconds): a frame's time in the clip is its
    /// time in the stretch plus that.
    public let steady: Steadying?
    public let clipStart: Double
    /// The colour the frame is written in (the project's), and whether a clip of another shape fills the frame.
    public let colour: ColourSpace
    public let fill: Bool
    /// A clip this device hasn't got, in a preview: black, with no source to wait for.
    public let gap: Bool
    /// The storyline item this stretch is, and where its picture sits in the frame (`Project.Transform`); `live`, the
    /// viewer's, holds the one being dragged, read in its place until the timeline is shown again.
    public let item: String?
    public let placement: Project.Transform?
    public let live: LiveTransforms?

    public init(timeRange: CMTimeRange, track: CMPersistentTrackID, recipe: EditRecipe?, transform: CGAffineTransform? = nil,
                steady: Steadying? = nil, clipStart: Double = 0, colour: ColourSpace = .hlg, fill: Bool = false, gap: Bool = false,
                item: String? = nil, placement: Project.Transform? = nil, live: LiveTransforms? = nil) {
        self.gap = gap
        self.item = item
        self.placement = placement
        self.live = live
        self.timeRange = timeRange
        self.track = track
        self.recipe = recipe
        self.transform = transform
        self.steady = steady
        self.clipStart = clipStart
        self.colour = colour
        self.fill = fill
        // Every frame through the compositor, graded or not: it also fits the clip into the project's frame.
        requiredSourceTrackIDs = gap ? [] : [NSNumber(value: track)]
        passthroughTrackID = kCMPersistentTrackID_Invalid
    }

    /// Where the picture sits now: the one being dragged, else the item's.
    public var placementNow: Project.Transform? { item.flatMap { live?[$0] } ?? placement }
}

/// The transforms being dragged on the viewer, by item id, read by the compositor in place of the items' own: a frame
/// redrawn without making the storyline again.
public final class LiveTransforms: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Project.Transform] = [:]

    public init() {}

    public subscript(id: String) -> Project.Transform? {
        get { lock.withLock { values[id] } }
        set { lock.withLock { values[id] = newValue } }
    }

    public func clear() { lock.withLock { values.removeAll() } }
}

/// Develops a frame with a recipe: shared by the compositor and a still of a clip.
public final class FrameGrader: @unchecked Sendable {
    /// What an HLG screen holds above reference white: 1000 cd/m² over 203.
    public static let hlgHeadroom = 1000.0 / 203.0

    private let gpu: GPU
    private let develop: DevelopKernel
    private let localMap: LocalMapKernel
    private let densityMap: DensityMapKernel
    private let context: CIContext
    private let lock = NSLock()
    private let linear = CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020)!
    public let hlg = CGColorSpace(name: CGColorSpace.itur_2100_HLG)!

    /// Core Image's space for a colour, with 1 in the working space at reference white: HLG's code 0.75, PQ's 0.58
    /// (203 cd/m²), Rec. 709's 1 (measured on the Mac, 2026-12-15).
    public static func colorSpace(_ colour: ColourSpace) -> CGColorSpace {
        switch colour {
        case .hlg: CGColorSpace(name: CGColorSpace.itur_2100_HLG)!
        case .pq: CGColorSpace(name: CGColorSpace.itur_2100_PQ)!
        case .sdr: CGColorSpace(name: CGColorSpace.itur_709)!
        }
    }

    /// The tags a frame and a file carry for a colour (primaries, transfer, matrix).
    public static func tags(_ colour: ColourSpace) -> (primaries: CFString, transfer: CFString, matrix: CFString) {
        switch colour {
        case .hlg: (kCVImageBufferColorPrimaries_ITU_R_2020, kCVImageBufferTransferFunction_ITU_R_2100_HLG, kCVImageBufferYCbCrMatrix_ITU_R_2020)
        case .pq: (kCVImageBufferColorPrimaries_ITU_R_2020, kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ, kCVImageBufferYCbCrMatrix_ITU_R_2020)
        case .sdr: (kCVImageBufferColorPrimaries_ITU_R_709_2, kCVImageBufferTransferFunction_ITU_R_709_2, kCVImageBufferYCbCrMatrix_ITU_R_709_2)
        }
    }

    public init(gpu: GPU) throws {
        self.gpu = gpu
        develop = try DevelopKernel(gpu: gpu)
        localMap = try LocalMapKernel(gpu: gpu)
        densityMap = try DensityMapKernel(gpu: gpu)
        context = CIContext(mtlCommandQueue: gpu.queue, options: [
            .workingColorSpace: linear, .workingFormat: CIFormat.RGBAh, .cacheIntermediates: false, .name: "Tonalité grade",
        ])
    }

    /// The stocks and LUTs the grades name, by id: a stock's model, a LUT's table on the GPU.
    private var stocks: [String: StockModel] = [:]
    private var looks: [String: LookTable] = [:]

    /// Takes the model of the stock `id` names, or forgets it (nil).
    public func provide(stock id: String, _ model: StockModel?) {
        lock.lock()
        defer { lock.unlock() }
        stocks[id] = model
    }

    /// Takes the table of the LUT `id` names (made once on the GPU), or forgets it (nil).
    public func provide(lut id: String, _ table: CubeLut?) {
        lock.lock()
        defer { lock.unlock() }
        if let table {
            if looks[id] == nil { looks[id] = try? LookTable(table, id: id, gpu: gpu) }
        } else {
            looks[id] = nil
        }
    }

    /// Whether the grader has the files `recipe` names (its LUT's table, its stock's model).
    public func has(filesFor recipe: EditRecipe) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return (recipe.lut.map { looks[$0.id] != nil } ?? true) && (recipe.monochrome?.stock.map { stocks[$0] != nil } ?? true)
    }

    /// The frame's textures, kept from frame to frame while the size holds: made anew for each frame, a 3840-wide
    /// export grew the app by 170 MB a frame until the system killed it at 3.4 GB, a frame's two textures not yet
    /// returned when the next frame's were made (2026-12-15, the owner's graded take; at playback speed they were).
    private var kept: (source: MTLTexture, out: MTLTexture)?

    private func textures(_ w: Int, _ h: Int) throws -> (source: MTLTexture, out: MTLTexture) {
        if let kept, kept.source.width == w, kept.source.height == h { return kept }
        kept = nil
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: w, height: h, mipmapped: false)
        // Core Image renders the frame into `source` (a render target, then) and reads the develop's `out`.
        d.usage = [.shaderRead, .shaderWrite, .renderTarget]
        d.storageMode = .shared
        guard let source = gpu.device.makeTexture(descriptor: d), let out = gpu.device.makeTexture(descriptor: d) else {
            throw RenderError.commandFailed("texture")
        }
        source.label = "grade, frame"
        out.label = "grade, developed"
        kept = (source, out)
        return (source, out)
    }

    /// `frame` developed with `recipe` for `headroom` into `buffer`, as HLG: the compositor's frame, through the
    /// kept textures, under the lock from the first render to the last.
    public func grade(_ frame: CIImage, recipe: EditRecipe, colour: ColourSpace = .hlg, fill: Bool = false,
                      transform: Project.Transform? = nil, into buffer: CVPixelBuffer) throws {
        lock.lock()
        defer { lock.unlock() }
        try autoreleasepool {
            let extent = frame.extent.integral
            let (source, out) = try textures(Int(extent.width), Int(extent.height))
            let image = try develop(frame, recipe: recipe, headroom: colour.headroom, source: source, out: out)
            write(image, to: buffer, colour: colour, fill: fill, transform: transform)
        }
    }

    /// `frame` developed with `recipe` for `headroom`, linear Rec. 2020, the right way up, in textures of its own
    /// (a still of a clip; the compositor's frames go through `grade`).
    public func graded(_ frame: CIImage, recipe: EditRecipe, headroom: Double = FrameGrader.hlgHeadroom) throws -> CIImage {
        lock.lock()
        defer { lock.unlock() }
        let extent = frame.extent.integral
        let w = Int(extent.width), h = Int(extent.height)
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: w, height: h, mipmapped: false)
        d.usage = [.shaderRead, .shaderWrite, .renderTarget]
        d.storageMode = .shared
        guard let source = gpu.device.makeTexture(descriptor: d), let out = gpu.device.makeTexture(descriptor: d) else {
            throw RenderError.commandFailed("texture")
        }
        return try develop(frame, recipe: recipe, headroom: headroom, source: source, out: out)
    }

    private func develop(_ frame: CIImage, recipe: EditRecipe, headroom: Double, source: MTLTexture, out: MTLTexture) throws -> CIImage {
        let extent = frame.extent.integral
        let w = Int(extent.width), h = Int(extent.height)
        guard let commands = gpu.queue.makeCommandBuffer() else { throw RenderError.commandFailed("commands") }
        // Core Image's rows run bottom to top, Metal's top to bottom.
        let upright = frame.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
            .oriented(.downMirrored)
        context.render(upright, to: source, commandBuffer: commands, bounds: CGRect(x: 0, y: 0, width: w, height: h),
                       colorSpace: linear)
        let stock = recipe.monochrome?.stock.flatMap { stocks[$0] }
        let parameters = DevelopParameters(recipe, asShot: WhitePoint.d65, headroom: headroom, isRAW: false, stock: stock)
        let look = recipe.lut.flatMap { l in looks[l.id].map { (lut: l, table: $0) } }
        let region = parameters.regional > 0 ? localMap.encode(into: commands, source: source) : nil
        let density = densityMap.encode(into: commands, source: source, parameters: parameters)
        develop.encode(
            into: commands, source: source, destination: out, parameters: parameters, region: region, density: density,
            look: look)
        commands.commit()
        commands.waitUntilCompleted()
        if let error = commands.error { throw RenderError.commandFailed("develop: \(error)") }
        guard let image = CIImage(mtlTexture: out, options: [.colorSpace: linear]) else { throw RenderError.commandFailed("image") }
        return image.oriented(.downMirrored)
    }

    /// The image into the frame, fitted (black around where the shapes differ) or filling it (cropped about its
    /// middle), then cropped, scaled, turned and moved as `transform` says (Cut/Transform.swift's matrix, the one
    /// the viewer's outline is drawn with), written in `colour`.
    public func write(_ image: CIImage, to buffer: CVPixelBuffer, colour: ColourSpace = .hlg, fill: Bool = false,
                      transform: Project.Transform? = nil) {
        let bw = CGFloat(CVPixelBufferGetWidth(buffer)), bh = CGFloat(CVPixelBufferGetHeight(buffer))
        let e = image.extent
        let frame = CGRect(x: 0, y: 0, width: bw, height: bh)
        let t = transform ?? Project.Transform()
        var picture = image
        if !t.crop.isNone {
            let k = t.kept(source: (Double(e.width), Double(e.height)))
            picture = picture.cropped(to: CGRect(x: e.minX + k.x, y: e.minY + e.height - k.y - k.height, width: k.width, height: k.height))
        }
        let m = t.matrix(source: (Double(e.width), Double(e.height)), frame: (Double(bw), Double(bh)), fill: fill)
        // Core Image's y runs up: from the image's pixels to the picture's from its top left, through the matrix, to
        // the frame's from its bottom left.
        let down = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: -e.minX, ty: e.minY + e.height)
        let up = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: bh)
        let fitted = picture.transformed(by: down.concatenating(CGAffineTransform(a: m.a, b: m.b, c: m.c, d: m.d, tx: m.tx, ty: m.ty))
            .concatenating(up))
            .cropped(to: frame)
        let framed = fitted.composited(over: CIImage(color: .black).cropped(to: frame))
        let tags = Self.tags(colour)
        CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey, tags.primaries, .shouldPropagate)
        CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey, tags.transfer, .shouldPropagate)
        CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey, tags.matrix, .shouldPropagate)
        context.render(framed, to: buffer, bounds: frame, colorSpace: Self.colorSpace(colour))
    }
}

/// AVFoundation's compositor for a graded storyline (`GradeInstruction`).
public final class GradeCompositor: NSObject, AVVideoCompositing, @unchecked Sendable {
    /// One grader for the app: the compositor is made by AVFoundation, which passes it nothing.
    nonisolated(unsafe) public static var grader: FrameGrader?

    public let supportsHDRSourceFrames = true
    public let supportsWideColorSourceFrames = true
    private let queue = DispatchQueue(label: "grade.compositor", qos: .userInitiated)
    private var cancelled = false

    public var sourcePixelBufferAttributes: [String: any Sendable]? {
        [kCVPixelBufferPixelFormatTypeKey as String: [kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange, kCVPixelFormatType_64RGBAHalf],
         kCVPixelBufferMetalCompatibilityKey as String: true]
    }

    public var requiredPixelBufferAttributesForRenderContext: [String: any Sendable] {
        [kCVPixelBufferPixelFormatTypeKey as String: [kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange],
         kCVPixelBufferMetalCompatibilityKey as String: true]
    }

    public func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {}

    /// A 10-bit video-range frame made black: luma at 64, chroma at 512, each in the high bits of 16.
    static func black(_ buffer: CVPixelBuffer) {
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        for plane in 0..<CVPixelBufferGetPlaneCount(buffer) {
            guard let base = CVPixelBufferGetBaseAddressOfPlane(buffer, plane) else { continue }
            let rows = CVPixelBufferGetHeightOfPlane(buffer, plane)
            let bytesPerRow = CVPixelBufferGetBytesPerRowOfPlane(buffer, plane)
            let value: UInt16 = plane == 0 ? 64 << 6 : 512 << 6
            let words = bytesPerRow / 2
            for y in 0..<rows {
                let row = (base + y * bytesPerRow).assumingMemoryBound(to: UInt16.self)
                for x in 0..<words { row[x] = value }
            }
        }
    }

    public func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
        queue.async { [self] in autoreleasepool {
            if cancelled {
                request.finishCancelledRequest()
                return
            }
            if let instruction = request.videoCompositionInstruction as? GradeInstruction, instruction.gap {
                guard let out = request.renderContext.newPixelBuffer() else {
                    request.finish(with: NSError(domain: "Tonalite.Grade", code: 2, userInfo: [NSLocalizedDescriptionKey: "no buffer"]))
                    return
                }
                Self.black(out)
                request.finish(withComposedVideoFrame: out)
                return
            }
            guard let instruction = request.videoCompositionInstruction as? GradeInstruction,
                  let frame = request.sourceFrame(byTrackID: instruction.track) else {
                request.finish(with: NSError(domain: "Tonalite.Grade", code: 1, userInfo: [NSLocalizedDescriptionKey: "no frame"]))
                return
            }
            guard let grader = Self.grader, let out = request.renderContext.newPixelBuffer() else {
                request.finish(withComposedVideoFrame: frame)
                return
            }
            do {
                // The frame no larger than the output needs (the viewer renders at half size: a 4216 × 3016 take's
                // frame would otherwise be graded whole, two 102 MB textures a frame, 2026-12-15), then the steadying
                // (in the stored picture, as it was measured), the source's own rotation, then the grade.
                var image = CIImage(cvPixelBuffer: frame)
                let size = request.renderContext.size, e = image.extent
                // A picture scaled up keeps the detail it is shown at.
                let placement = instruction.placementNow
                let zoom = max(placement?.scale ?? 1, 1)
                let fit = min(max(size.width, size.height) * zoom / max(e.width, e.height), 1)
                if fit < 1 { image = image.transformed(by: CGAffineTransform(scaleX: fit, y: fit)) }
                if Self.diary { Self.note("frame \(Int(e.width))×\(Int(e.height)) → ×\(String(format: "%.2f", fit)) at \(String(format: "%.2f", request.compositionTime.seconds)) s") }
                if let steady = instruction.steady {
                    let t = (request.compositionTime - instruction.timeRange.start).seconds + instruction.clipStart
                    image = Self.steadied(image, steady, at: t)
                }
                if let turn = instruction.transform, !turn.isIdentity {
                    image = image.transformed(by: Self.coreImage(turn, height: image.extent.height))
                }
                if let recipe = instruction.recipe {
                    try grader.grade(image, recipe: recipe, colour: instruction.colour, fill: instruction.fill,
                                     transform: placement, into: out)
                } else {
                    grader.write(image, to: out, colour: instruction.colour, fill: instruction.fill, transform: placement)
                }
                if Self.diary { Self.note("written") }
                request.finish(withComposedVideoFrame: out)
            } catch {
                request.finish(with: error)
            }
        } }
    }

    /// A line on the app's console for each frame, with its memory, when the app runs with `-steady.log YES`
    /// (tonalite-ios's clip editor keeps a diary then; a kill by the system leaves the phone no report, 2026-12-15).
    static let diary = UserDefaults.standard.bool(forKey: "steady.log")

    static func note(_ what: String) {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        let footprint = kr == KERN_SUCCESS ? Double(info.phys_footprint) / 1e6 : -1
        print(String(format: "grade: footprint %5.0f MB  %@", footprint, what))
    }

    /// `image` steadied at `time`: turned by the steadying's homography (by the phone's motion), or shifted and
    /// enlarged about its middle (measured on the picture); cropped to its own frame again.
    static func steadied(_ image: CIImage, _ steady: Steadying, at time: Double) -> CIImage {
        let e = image.extent
        if let h = steady.homography(at: time), let size = steady.size, size.count == 2, let inverse = Self.inverse(h) {
            // The homography is in the film's pixels, y down: from a steadied pixel to the frame's. Where each corner
            // of the frame lands, through its inverse, in this image's pixels with Core Image's y up.
            let sx = Double(e.width) / Double(size[0]), sy = Double(e.height) / Double(size[1])
            let w = Double(size[0]), hgt = Double(size[1])
            func land(_ x: Double, _ y: Double) -> CIVector {
                let p = (inverse[0] * x + inverse[1] * y + inverse[2], inverse[3] * x + inverse[4] * y + inverse[5],
                         inverse[6] * x + inverse[7] * y + inverse[8])
                return CIVector(x: e.minX + p.0 / p.2 * sx, y: e.minY + (hgt - p.1 / p.2) * sy)
            }
            let f = CIFilter(name: "CIPerspectiveTransform")!
            f.setValue(image, forKey: kCIInputImageKey)
            f.setValue(land(0, 0), forKey: "inputTopLeft")
            f.setValue(land(w, 0), forKey: "inputTopRight")
            f.setValue(land(0, hgt), forKey: "inputBottomLeft")
            f.setValue(land(w, hgt), forKey: "inputBottomRight")
            return (f.outputImage ?? image).cropped(to: e)
        }
        let (dx, dy) = steady.shift(at: time)
        let z = CGFloat(steady.zoom)
        // Core Image's y is up: a shift down is a negative y.
        let t = CGAffineTransform(translationX: CGFloat(dx) * e.width, y: -CGFloat(dy) * e.height)
            .concatenating(CGAffineTransform(translationX: -e.midX, y: -e.midY))
            .concatenating(CGAffineTransform(scaleX: z, y: z))
            .concatenating(CGAffineTransform(translationX: e.midX, y: e.midY))
        return image.clampedToExtent().transformed(by: t).cropped(to: e)
    }

    /// A 3 × 3 matrix's inverse (row-major), in doubles; nil if it has none.
    static func inverse(_ m: [Float]) -> [Double]? {
        let a = m.map(Double.init)
        let c00 = a[4] * a[8] - a[5] * a[7], c01 = a[5] * a[6] - a[3] * a[8], c02 = a[3] * a[7] - a[4] * a[6]
        let det = a[0] * c00 + a[1] * c01 + a[2] * c02
        guard abs(det) > 1e-12 else { return nil }
        let r = 1 / det
        return [c00 * r, (a[2] * a[7] - a[1] * a[8]) * r, (a[1] * a[5] - a[2] * a[4]) * r,
                c01 * r, (a[0] * a[8] - a[2] * a[6]) * r, (a[2] * a[3] - a[0] * a[5]) * r,
                c02 * r, (a[1] * a[6] - a[0] * a[7]) * r, (a[0] * a[4] - a[1] * a[3]) * r]
    }

    /// A track's `preferredTransform` (y down) as Core Image's (y up): flipped in, turned, flipped out. Where the
    /// result lands does not matter: the grade and the fit both start from the image's own corner.
    static func coreImage(_ t: CGAffineTransform, height: CGFloat) -> CGAffineTransform {
        CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: height)
            .concatenating(t)
            .concatenating(CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: 0))
    }

    public func cancelAllPendingVideoCompositionRequests() {
        queue.sync { cancelled = true }
        queue.async { [self] in cancelled = false }
    }
}
#endif
