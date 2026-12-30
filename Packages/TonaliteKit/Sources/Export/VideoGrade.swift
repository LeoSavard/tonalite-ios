// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The video editor's colour-grading pass (the owner, 2026-12-13: "use the tonality editor as a colour grading pass"):
// each frame of a graded clip goes through the photo editor's steps with
// the clip's recipe, as an exported photo does (EditPasses.swift). A frame arrives in its own colour (HLG
// from the phone's develop, or SDR), Core Image turns it into the editor's working space, linear Rec. 2020 with 1 the
// reference white, the develop renders it for an HLG screen's headroom (1000 cd/m² over 203, ITU-R BT.2408), and Core
// Image writes it back as HLG. A clip with no grade passes through untouched. A grade's LUT and black-and-white stock
// render from their files, which the app hands the grader (`provide`), as a photo's do through the renderer; without
// them the grade renders as a photo's edit does without its files (no look; the stock as panchromatic film). The steps are an exported photo's own (EditPasses.swift); what a film has no part in (its lens's
// profile, the masks from models, depth) the editor does not offer on one (the app's Tool.swift, `onFilm`).

#if canImport(Metal) && canImport(AVFoundation)
import AVFoundation
import ColorScience
import CoreImage
import Cut
import Develop
import Metal
import Render

/// One picture of a stretch of the composition, the storyline's clip or an overlay (the owner, 2026-12-16): its frames
/// from a track (a clip) or a file (a still), its own grade, turn and steadying, and where it sits in the frame.
public final class Layer: @unchecked Sendable {
    /// The clip's frames; none for a still.
    public let track: CMPersistentTrackID?
    /// The still's file; none for a clip.
    public let picture: URL?
    public let recipe: EditRecipe?
    /// The source track's own turn (`preferredTransform`), applied before the grade.
    public let transform: CGAffineTransform?
    /// The clip's steadying, and its time in the clip: where this use of it begins in the composition (`start`) and
    /// the clip's second there (`clipStart`).
    public let steady: Steadying?
    /// The clip framed on its people (Cut's Framing.swift), at the same time in the clip.
    public let framing: Framing?
    public let start: CMTime
    public let clipStart: Double
    /// The storyline item or overlay it is, by id, and where its picture sits (`Project.Transform`); `live`, the
    /// viewer's, holds the one being dragged, read in its place until the timeline is shown again.
    public let item: String?
    public let placement: Project.Transform?
    public let live: LiveTransforms?
    /// How much it covers what is under it.
    public let opacity: Double
    /// A title's words and look: drawn in the frame's pixels, placed at its own size.
    public let title: Project.Title?
    /// How fast the clip plays (its clip time is the time since `start` times this, from `clipStart`), and the fades
    /// over which it comes from and goes to nothing, ending at `end`.
    public let speed: Double
    public let fadeIn: Double
    public let fadeOut: Double
    public let end: CMTime
    /// The clip is SDR (its track's own tags; its frames reach the compositor already in the timeline's colour).
    public let sdr: Bool

    public init(track: CMPersistentTrackID? = nil, picture: URL? = nil, title: Project.Title? = nil, recipe: EditRecipe? = nil,
                transform: CGAffineTransform? = nil, steady: Steadying? = nil, framing: Framing? = nil, start: CMTime = .zero, clipStart: Double = 0,
                item: String? = nil, placement: Project.Transform? = nil, live: LiveTransforms? = nil, opacity: Double = 1,
                speed: Double = 1, fadeIn: Double = 0, fadeOut: Double = 0, end: CMTime = .invalid, sdr: Bool = false) {
        self.track = track
        self.picture = picture
        self.recipe = recipe
        self.transform = transform
        self.steady = steady
        self.framing = framing
        self.start = start
        self.clipStart = clipStart
        self.item = item
        self.placement = placement
        self.live = live
        self.opacity = opacity
        self.title = title
        self.speed = speed
        self.fadeIn = fadeIn
        self.fadeOut = fadeOut
        self.end = end
        self.sdr = sdr
    }

    /// How much it covers at `time`: its opacity through its fades.
    public func covering(at time: CMTime) -> Double {
        guard fadeIn > 0 || fadeOut > 0, end.isValid else { return opacityNow }
        return opacityNow * Project.faded(at: (time - start).seconds, length: (end - start).seconds, fadeIn: fadeIn, fadeOut: fadeOut)
    }

    /// Where the picture sits now: the one being dragged, else its own.
    public var placementNow: Project.Transform? { item.flatMap { live?[$0] } ?? placement }
    /// How much it covers now: the one being set, else its own.
    public var opacityNow: Double { item.flatMap { live?.opacity($0) } ?? opacity }
}

/// What a stretch of the composition shows: its layers, bottom first, over black, in the project's colour.
public final class GradeInstruction: NSObject, AVVideoCompositionInstructionProtocol, @unchecked Sendable {
    public let timeRange: CMTimeRange
    public let enablePostProcessing = false
    public let containsTweening = true
    public let requiredSourceTrackIDs: [NSValue]?
    public let passthroughTrackID: CMPersistentTrackID
    public let layers: [Layer]
    /// The colour the frame is written in (the project's), and whether a picture of another shape fills the frame.
    public let colour: ColourSpace
    public let fill: Bool
    /// SDR's middle tones kept as on an SDR screen in an HDR frame (`Encoding.sdrAsOnSDR`, the owner's A/B).
    public let sdrAsOnSDR: Bool

    public init(timeRange: CMTimeRange, layers: [Layer], colour: ColourSpace = .hlg, fill: Bool = false, sdrAsOnSDR: Bool = false) {
        self.timeRange = timeRange
        self.layers = layers
        self.colour = colour
        self.fill = fill
        self.sdrAsOnSDR = sdrAsOnSDR && colour.isHDR
        // Every frame through the compositor, graded or not: it also places each picture in the project's frame.
        let tracks = Array(Set(layers.compactMap(\.track))).sorted()
        requiredSourceTrackIDs = tracks.map { NSNumber(value: $0) }
        passthroughTrackID = kCMPersistentTrackID_Invalid
    }

    /// Nothing to show (a clip this device hasn't got, in a preview): black, with no source to wait for.
    public var gap: Bool { layers.isEmpty }
}

/// The stills overlays show, read once each for a headroom, the right way up: an HDR photo's gain map applied for the
/// timeline's headroom (HLG's 4.93 ×), by Apple's own weighting, so its brightest point lands at the timeline's peak
/// rather than past it, as your server renders it (its answer, 2026-12-17); a gain map Apple's reader doesn't hand
/// over (Ultra HDR, ISO 21496-1) expanded whole and its tones brought into the headroom.
final class Pictures: @unchecked Sendable {
    static let shared = Pictures()
    private let lock = NSLock()
    private struct Key: Hashable {
        let url: URL
        let headroom: Double
    }
    private var read: [Key: CIImage] = [:]

    func image(_ url: URL, headroom: Double) -> CIImage? {
        lock.withLock {
            let key = Key(url: url, headroom: headroom)
            if let i = read[key] { return i }
            guard let i = Self.load(url, headroom: headroom) else { return nil }
            if read.count > 16 { read.removeAll() }
            read[key] = i
            return i
        }
    }

    private static func load(_ url: URL, headroom: Double) -> CIImage? {
        let upright: [CIImageOption: Any] = [.applyOrientationProperty: true]
        guard let base = CIImage(contentsOf: url, options: upright) else { return nil }
        guard headroom > 1, #available(iOS 18, macOS 15, *) else { return base }
        if let gain = CIImage(contentsOf: url, options: [.auxiliaryHDRGainMap: true, .applyOrientationProperty: true]) {
            return base.applyingGainMap(gain, headroom: Float(headroom))
        }
        guard let hdr = CIImage(contentsOf: url, options: [.expandToHDR: true, .applyOrientationProperty: true]) else { return base }
        guard hdr.contentHeadroom > Float(headroom) else { return hdr }
        return hdr.applyingFilter("CIToneMapHeadroom", parameters: [
            "inputSourceHeadroom": hdr.contentHeadroom, "inputTargetHeadroom": Float(headroom)])
    }
}

/// The transforms being dragged on the viewer, by item id, read by the compositor in place of the items' own: a frame
/// redrawn without making the storyline again.
public final class LiveTransforms: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Project.Transform] = [:]
    private var opacities: [String: Double] = [:]

    public init() {}

    public func opacity(_ id: String) -> Double? { lock.withLock { opacities[id] } }
    public func setOpacity(_ id: String, _ value: Double?) { lock.withLock { opacities[id] = value } }

    public subscript(id: String) -> Project.Transform? {
        get { lock.withLock { values[id] } }
        set { lock.withLock { values[id] = newValue } }
    }

    public func clear() {
        lock.withLock {
            values.removeAll()
            opacities.removeAll()
        }
    }
}

/// Develops a frame with a recipe: shared by the compositor and a still of a clip.
public final class FrameGrader: @unchecked Sendable {
    /// What an HLG screen holds above reference white: 1000 cd/m² over 203.
    public static let hlgHeadroom = 1000.0 / 203.0

    private let gpu: GPU
    /// An exported photo's steps, in its order.
    private let passes: EditPasses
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
        passes = try EditPasses(gpu: gpu)
        context = CIContext(mtlCommandQueue: gpu.queue, options: [
            .workingColorSpace: linear, .workingFormat: CIFormat.RGBAh, .cacheIntermediates: false, .name: "Tonalité grade",
        ])
    }

    /// The stocks and LUTs the grades name, by id: a stock's model, a LUT's table on the GPU. (A colour stock is a RAW's alone.)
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

    /// A layer's textures, kept from frame to frame while the size holds: made anew for each frame, a 3840-wide
    /// export grew the app by 170 MB a frame until the system killed it at 3.4 GB, a frame's two textures not yet
    /// returned when the next frame's were made (2026-12-15, the owner's graded take; at playback speed they were).
    /// A pair a layer (`slot`: the storyline's 0, each overlay above it the next), at the size it is graded at.
    private final class Slot {
        let source: MTLTexture
        let out: MTLTexture
        /// What the steps read of the frame, the masks and the cropped picture.
        let scratch = MapScratch()
        /// What was developed last, and where it is.
        var developed: Developed?
        var result: MTLTexture?
        /// The noise of the clip it is graded for (`Developed.item`): measured on the first of its frames seen, since a read-back and
        /// a measurement for each frame would not keep up with playing, and a clip's noise does not change from frame to frame.
        var noise: (item: String, noise: DetailNoise?)?
        /// The frame it was last used for.
        var used = 0

        init(source: MTLTexture, out: MTLTexture) { (self.source, self.out) = (source, out) }
    }
    private var slots: [Int: Slot] = [:]
    /// The frames composed so far. A slot no frame has used for
    /// `idleFrames` gives its textures back: a stretch of many graded layers, once played, was paid for until the app
    /// closed (eight layers' textures still held with one layer showing: the memory check, 2026-12-18). Not at once:
    /// layers that come and go from one frame to the next would make theirs anew each time, which is what filled the
    /// memory on 2026-12-15.
    private var composed = 0
    static let idleFrames = 30

    private func slot(_ n: Int, _ w: Int, _ h: Int) throws -> Slot {
        if let k = slots[n], k.source.width == w, k.source.height == h {
            k.used = composed
            return k
        }
        slots[n] = nil
        let k = try textures(w, h, label: "\(n)")
        k.used = composed
        slots[n] = k
        return k
    }

    private func textures(_ w: Int, _ h: Int, label: String) throws -> Slot {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: w, height: h, mipmapped: false)
        // Core Image renders the frame into `source` (a render target, then) and reads what the develop wrote.
        d.usage = [.shaderRead, .shaderWrite, .renderTarget]
        d.storageMode = .shared
        guard let source = gpu.device.makeTexture(descriptor: d), let out = gpu.device.makeTexture(descriptor: d) else {
            throw RenderError.commandFailed("texture")
        }
        source.label = "grade, frame \(label)"
        out.label = "grade, developed \(label)"
        return Slot(source: source, out: out)
    }

    /// What a slot holds, developed: the same layer at the same moment with the same grade and size
    /// is laid again from it, not developed again. A paused frame redrawn while its picture is dragged on the viewer
    /// (the owner, 2026-12-16: the geometry editor stuttered, each step developing the whole frame again).
    public struct Developed: Equatable, Sendable {
        public let item: String
        public let time: CMTime
        public let recipe: EditRecipe
        public let width: Int
        public let height: Int

        public init(item: String, time: CMTime, recipe: EditRecipe, width: Int, height: Int) {
            (self.item, self.time, self.recipe, self.width, self.height) = (item, time, recipe, width, height)
        }
    }

    /// One layer of a frame for `compose`: its picture (turned, steadied, no larger than it is shown), its grade,
    /// where it sits, how much it covers.
    public struct Piece {
        public let image: CIImage
        public let recipe: EditRecipe?
        public let transform: Project.Transform?
        public let opacity: Double
        /// At its own size, not fitted to the frame (a title).
        public let natural: Bool
        /// What it is, developed, so the same again is laid from what was developed.
        public let developed: Developed?
        /// How much smaller the picture is than the film's own (0.5: half as wide), which Sharpening's radius goes by.
        public let shrunk: Double

        public init(image: CIImage, recipe: EditRecipe?, transform: Project.Transform?, opacity: Double = 1, natural: Bool = false,
                    developed: Developed? = nil, shrunk: Double = 1) {
            (self.image, self.recipe, self.transform, self.opacity, self.natural) = (image, recipe, transform, opacity, natural)
            (self.developed, self.shrunk) = (developed, shrunk)
        }
    }

    /// The layers of a frame, bottom first, each graded with its recipe through its own kept textures, placed and
    /// laid over the ones under it, over black, written into `buffer` in `colour`: the compositor's frame, under the
    /// lock from the first render to the last.
    public func compose(_ pieces: [Piece], colour: ColourSpace = .hlg, fill: Bool = false, into buffer: CVPixelBuffer) throws {
        lock.lock()
        defer { lock.unlock() }
        try autoreleasepool {
            let size = (Double(CVPixelBufferGetWidth(buffer)), Double(CVPixelBufferGetHeight(buffer)))
            var under: CIImage?
            for (n, piece) in pieces.enumerated() {
                var image = piece.image
                if let recipe = piece.recipe {
                    let extent = image.extent.integral
                    let slot = try slot(n, Int(extent.width), Int(extent.height))
                    if let d = piece.developed, slot.developed == d, let kept = slot.result,
                       let again = CIImage(mtlTexture: kept, options: [.colorSpace: linear]) {
                        image = again.oriented(.downMirrored)
                    } else {
                        slot.developed = nil
                        image = try develop(image, recipe: recipe, headroom: colour.headroom, slot: slot, item: piece.developed?.item, shrunk: piece.shrunk)
                        slot.developed = piece.developed
                    }
                }
                var layer = placed(image, in: size, fill: fill, transform: piece.transform, natural: piece.natural)
                if piece.opacity < 1 {
                    layer = layer.applyingFilter("CIColorMatrix", parameters: [
                        "inputAVector": CIVector(x: 0, y: 0, z: 0, w: CGFloat(max(piece.opacity, 0)))])
                }
                under = under.map { layer.composited(over: $0) } ?? layer
            }
            render(under ?? CIImage.empty(), to: buffer, colour: colour)
        }
        composed += 1
        slots = slots.filter { composed - $0.value.used <= Self.idleFrames }
    }

    /// `frame` developed with `recipe` into `buffer`, placed as `transform` says: a frame of one layer.
    public func grade(_ frame: CIImage, recipe: EditRecipe, colour: ColourSpace = .hlg, fill: Bool = false,
                      transform: Project.Transform? = nil, into buffer: CVPixelBuffer) throws {
        try compose([Piece(image: frame, recipe: recipe, transform: transform)], colour: colour, fill: fill, into: buffer)
    }

    /// `frame` developed with `recipe` for `headroom`, linear Rec. 2020, the right way up, in textures of its own
    /// (a still of a clip; the compositor's frames go through `grade`).
    public func graded(_ frame: CIImage, recipe: EditRecipe, headroom: Double = FrameGrader.hlgHeadroom) throws -> CIImage {
        lock.lock()
        defer { lock.unlock() }
        let extent = frame.extent.integral
        return try develop(frame, recipe: recipe, headroom: headroom, slot: textures(Int(extent.width), Int(extent.height), label: "still"))
    }

    private func develop(_ frame: CIImage, recipe: EditRecipe, headroom: Double, slot: Slot, item: String? = nil, shrunk: Double = 1) throws -> CIImage {
        let extent = frame.extent.integral
        guard var commands = gpu.queue.makeCommandBuffer() else { throw RenderError.commandFailed("commands") }
        // Core Image's rows run bottom to top, Metal's top to bottom.
        let upright = frame.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
            .oriented(.downMirrored)
        context.render(upright, to: slot.source, commandBuffer: commands,
                       bounds: CGRect(x: 0, y: 0, width: slot.source.width, height: slot.source.height), colorSpace: linear)
        let recipe = Self.recipe(recipe, shrunk: shrunk)
        // The develop ends in Rec. 2020 here: the frame goes back to Core Image as linear Rec. 2020 (`linear`) and on
        // to HLG in Rec. 2020's primaries, so the gamut the picture is held to is the container's.
        var given = EditPasses.Given(asShot: WhitePoint.d65, isRAW: false, display: .rec2020)
        given.stock = recipe.monochrome?.stock.flatMap { stocks[$0] }
        given.look = recipe.lut.flatMap { l in looks[l.id].map { (lut: l, table: $0) } }
        if EditPasses.needsNoise(recipe) {
            if let item, let known = slot.noise, known.item == item {
                given.noise = known.noise
            } else {
                // The frame is to be there first.
                commands.commit()
                given.noise = passes.noise(of: slot.source)
                slot.noise = item.map { ($0, given.noise) }
                guard let next = gpu.queue.makeCommandBuffer() else { throw RenderError.commandFailed("commands") }
                commands = next
            }
        }
        let ready = passes.prepare(into: commands, source: slot.source, spare: slot.out, recipe: recipe, given: given, scratch: slot.scratch)
        guard let made = passes.develop(into: commands, ready, destination: ready.free, recipe: recipe, given: given, headroom: headroom,
                                        scratch: slot.scratch)
        else { throw RenderError.commandFailed("texture") }
        commands.commit()
        commands.waitUntilCompleted()
        if let error = commands.error { throw RenderError.commandFailed("develop: \(error)") }
        slot.result = made
        guard let image = CIImage(mtlTexture: made, options: [.colorSpace: linear]) else { throw RenderError.commandFailed("image") }
        return image.oriented(.downMirrored)
    }

    /// `recipe` for a frame made `shrunk` times its size: Sharpening's radius is in the film's own pixels, and one under what the
    /// step can do (0.3 of a pixel) is nothing left to sharpen, as a photo's on the screen, whose sharpening is the loupe's.
    static func recipe(_ recipe: EditRecipe, shrunk: Double) -> EditRecipe {
        guard shrunk < 1, var d = recipe.detail else { return recipe }
        var r = recipe
        d.sharpenRadius *= shrunk
        if d.sharpenRadius < 0.3 { d.sharpenAmount = 0 }
        r.detail = d
        return r
    }

    /// How much smaller than its own a picture of `size` (as it is turned) may be made before it is graded, for a frame of `frame`
    /// it is laid in with its grade's crop: no smaller than it is shown, `scale` times fitted (1 at most).
    static func shrink(_ size: CGSize, geometry: Geometry?, frame: CGSize, fill: Bool, scale: Double) -> Double {
        let kept = Grade.size(of: (Double(size.width), Double(size.height)), geometry: geometry)
        let m = Project.Transform().matrix(source: kept, frame: (Double(frame.width), Double(frame.height)), fill: fill)
        return min(hypot(m.a, m.b) * scale, 1)
    }

    /// The image into the frame, fitted (black around where the shapes differ) or filling it (cropped about its
    /// middle), then cropped, scaled, turned and moved as `transform` says (Cut/Transform.swift's matrix, the one
    /// the viewer's outline is drawn with), written in `colour`.
    public func write(_ image: CIImage, to buffer: CVPixelBuffer, colour: ColourSpace = .hlg, fill: Bool = false,
                      transform: Project.Transform? = nil) {
        let size = (Double(CVPixelBufferGetWidth(buffer)), Double(CVPixelBufferGetHeight(buffer)))
        render(placed(image, in: size, fill: fill, transform: transform), to: buffer, colour: colour)
    }

    /// The image placed in a frame of `size` (fitted or filling it, then as `transform` says), with nothing around.
    func placed(_ image: CIImage, in size: (Double, Double), fill: Bool, transform: Project.Transform?, natural: Bool = false) -> CIImage {
        let bw = CGFloat(size.0), bh = CGFloat(size.1)
        let e = image.extent
        let frame = CGRect(x: 0, y: 0, width: bw, height: bh)
        let t = transform ?? Project.Transform()
        var picture = image
        if !t.crop.isNone {
            let k = t.kept(source: (Double(e.width), Double(e.height)))
            picture = picture.cropped(to: CGRect(x: e.minX + k.x, y: e.minY + e.height - k.y - k.height, width: k.width, height: k.height))
        }
        let m = t.matrix(source: (Double(e.width), Double(e.height)), frame: (Double(bw), Double(bh)), fill: fill, natural: natural)
        // Core Image's y runs up: from the image's pixels to the picture's from its top left, through the matrix, to
        // the frame's from its bottom left.
        let down = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: -e.minX, ty: e.minY + e.height)
        let up = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: bh)
        let fitted = picture.transformed(by: down.concatenating(CGAffineTransform(a: m.a, b: m.b, c: m.c, d: m.d, tx: m.tx, ty: m.ty))
            .concatenating(up))
        return fitted.cropped(to: frame)
    }

    /// `image` over black, written into `buffer` in `colour`, tagged with it.
    func render(_ image: CIImage, to buffer: CVPixelBuffer, colour: ColourSpace) {
        let frame = CGRect(x: 0, y: 0, width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer))
        let framed = image.cropped(to: frame).composited(over: CIImage(color: .black).cropped(to: frame))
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
    /// Told what each graded frame took (GradeCost.swift).
    nonisolated(unsafe) public static var cost: GradeCost?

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
            guard let instruction = request.videoCompositionInstruction as? GradeInstruction else {
                request.finish(with: NSError(domain: "Tonalite.Grade", code: 1, userInfo: [NSLocalizedDescriptionKey: "no instruction"]))
                return
            }
            guard let grader = Self.grader, let out = request.renderContext.newPixelBuffer() else {
                if let track = instruction.layers.first?.track, let frame = request.sourceFrame(byTrackID: track) {
                    request.finish(withComposedVideoFrame: frame)
                } else {
                    request.finish(with: NSError(domain: "Tonalite.Grade", code: 2, userInfo: [NSLocalizedDescriptionKey: "no buffer"]))
                }
                return
            }
            do {
                let size = request.renderContext.size
                var pieces: [FrameGrader.Piece] = []
                for layer in instruction.layers {
                    var image: CIImage
                    if let title = layer.title {
                        // Drawn in the frame's own pixels: nothing to shrink, turn or steady.
                        let drawn = TitleRenderer.shared.image(title, frame: size)
                        pieces.append(FrameGrader.Piece(image: instruction.sdrAsOnSDR ? Self.asOnSDR(drawn) : drawn, recipe: nil,
                                                        transform: layer.placementNow, opacity: layer.covering(at: request.compositionTime),
                                                        natural: true))
                        continue
                    } else if let track = layer.track {
                        guard let frame = request.sourceFrame(byTrackID: track) else { continue }
                        image = CIImage(cvPixelBuffer: frame)
                        if instruction.sdrAsOnSDR && layer.sdr { image = Self.asOnSDR(image) }
                    } else if let url = layer.picture, let still = Pictures.shared.image(url, headroom: instruction.colour.headroom) {
                        // A photo without an HDR gain map is SDR.
                        image = instruction.sdrAsOnSDR && still.contentHeadroom <= 1 ? Self.asOnSDR(still) : still
                    } else {
                        continue
                    }
                    // The picture no larger than it is shown (the viewer renders at half size: a 4216 × 3016 take's
                    // frame would otherwise be graded whole, two 102 MB textures a frame, 2026-12-15; an overlay
                    // scaled down smaller still, one scaled up at the detail it is shown at), then the steadying (in
                    // the stored picture, as it was measured), the source's own rotation, then the grade.
                    let placement = layer.placementNow
                    let e = image.extent
                    // In steps of twice the size, so a pinch develops the frame again only now and then.
                    let shown = pow(2, ceil(log2(max(placement?.scale ?? 1, 0.1))))
                    let onItsSide = layer.transform.map { abs($0.b) > abs($0.a) } ?? false
                    let fit = FrameGrader.shrink(onItsSide ? CGSize(width: e.height, height: e.width) : e.size, geometry: layer.recipe?.geometry,
                                                 frame: size, fill: instruction.fill, scale: shown)
                    if fit < 1 {
                        image = image.transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY)
                            .concatenating(CGAffineTransform(scaleX: fit, y: fit)))
                    }
                    if Self.diary { Self.note("frame \(Int(e.width))×\(Int(e.height)) → ×\(String(format: "%.2f", fit)) at \(String(format: "%.2f", request.compositionTime.seconds)) s") }
                    if let steady = layer.steady {
                        let t = (request.compositionTime - layer.start).seconds * layer.speed + layer.clipStart
                        image = Self.steadied(image, steady, at: t)
                    }
                    if let framing = layer.framing {
                        let t = (request.compositionTime - layer.start).seconds * layer.speed + layer.clipStart
                        image = Self.framed(image, framing, at: t)
                    }
                    if let turn = layer.transform, !turn.isIdentity {
                        image = image.transformed(by: Self.coreImage(turn, height: image.extent.height))
                    }
                    let developed = layer.recipe.map {
                        // This layer of this composition (a storyline made again, with another steadying or turn, is
                        // another), at this moment.
                        FrameGrader.Developed(item: "\(ObjectIdentifier(layer).hashValue)-\(layer.item ?? "")",
                                              time: request.compositionTime, recipe: $0,
                                              width: Int(image.extent.width), height: Int(image.extent.height))
                    }
                    pieces.append(FrameGrader.Piece(image: image, recipe: layer.recipe, transform: placement,
                                                    opacity: layer.covering(at: request.compositionTime), developed: developed, shrunk: fit))
                }
                let began = ProcessInfo.processInfo.systemUptime
                try grader.compose(pieces, colour: instruction.colour, fill: instruction.fill, into: out)
                if let cost = Self.cost, pieces.contains(where: { $0.recipe != nil }) {
                    cost.add(seconds: ProcessInfo.processInfo.systemUptime - began, width: Int(size.width), height: Int(size.height),
                             recipes: pieces.compactMap(\.recipe))
                }
                if Self.diary { Self.note("written") }
                request.finish(withComposedVideoFrame: out)
            } catch {
                request.finish(with: error)
            }
        } }
    }


    /// SDR light raised to the power 1/1.2 (in Core Image's linear working space), so HLG's system gamma brings its
    /// middle tones back where an SDR screen shows them; white and black stay (the owner's A/B, B).
    static func asOnSDR(_ image: CIImage) -> CIImage {
        image.applyingFilter("CIGammaAdjust", parameters: ["inputPower": 1 / 1.2])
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

    /// `image` framed at `time`: the framing's window on it, enlarged to the image's own frame.
    static func framed(_ image: CIImage, _ framing: Framing, at time: Double) -> CIImage {
        let e = image.extent
        let w = framing.window(at: time)
        guard w.size < 0.999 else { return image }
        // The window's middle, in Core Image's y up, brought to the frame's middle and enlarged about it.
        let cx = e.minX + CGFloat(w.cx) * e.width, cy = e.minY + CGFloat(1 - w.cy) * e.height
        let z = CGFloat(1 / w.size)
        let t = CGAffineTransform(translationX: -cx, y: -cy)
            .concatenating(CGAffineTransform(scaleX: z, y: z))
            .concatenating(CGAffineTransform(translationX: e.midX, y: e.midY))
        return image.transformed(by: t).cropped(to: e)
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
