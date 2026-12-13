// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The video editor's colour-grading pass (the owner, 2026-12-13: "use the tonality editor as a colour grading pass"):
// each frame of a graded clip goes through the photo editor's develop (Render's DevelopKernel, Develop.metal), with
// the clip's recipe, as an exported photo does (Exporter.swift, `developed`). A frame arrives in its own colour (HLG
// from the phone's develop, or SDR), Core Image turns it into the editor's working space, linear Rec. 2020 with 1 the
// reference white, the develop renders it for an HLG screen's headroom (1000 cd/m² over 203, ITU-R BT.2408), and Core
// Image writes it back as HLG. A clip with no grade passes through untouched.

#if canImport(Metal) && canImport(AVFoundation)
import AVFoundation
import ColorScience
import CoreImage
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

    public init(timeRange: CMTimeRange, track: CMPersistentTrackID, recipe: EditRecipe?, transform: CGAffineTransform? = nil) {
        self.timeRange = timeRange
        self.track = track
        self.recipe = recipe
        self.transform = transform
        // Every frame through the compositor, graded or not: it also fits the clip into the project's frame.
        requiredSourceTrackIDs = [NSNumber(value: track)]
        passthroughTrackID = kCMPersistentTrackID_Invalid
    }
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

    public init(gpu: GPU) throws {
        self.gpu = gpu
        develop = try DevelopKernel(gpu: gpu)
        localMap = try LocalMapKernel(gpu: gpu)
        densityMap = try DensityMapKernel(gpu: gpu)
        context = CIContext(mtlCommandQueue: gpu.queue, options: [
            .workingColorSpace: linear, .workingFormat: CIFormat.RGBAh, .cacheIntermediates: false, .name: "Tonalité grade",
        ])
    }

    /// `frame` developed with `recipe` for `headroom`, linear Rec. 2020, the right way up.
    public func graded(_ frame: CIImage, recipe: EditRecipe, headroom: Double = FrameGrader.hlgHeadroom) throws -> CIImage {
        lock.lock()
        defer { lock.unlock() }
        let extent = frame.extent.integral
        let w = Int(extent.width), h = Int(extent.height)
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: w, height: h, mipmapped: false)
        d.usage = [.shaderRead, .shaderWrite]
        d.storageMode = .private
        guard let source = gpu.device.makeTexture(descriptor: d), let out = gpu.device.makeTexture(descriptor: d),
              let commands = gpu.queue.makeCommandBuffer() else { throw RenderError.commandFailed("texture") }
        // Core Image's rows run bottom to top, Metal's top to bottom.
        let upright = frame.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
            .oriented(.downMirrored)
        context.render(upright, to: source, commandBuffer: commands, bounds: CGRect(x: 0, y: 0, width: w, height: h),
                       colorSpace: linear)
        let parameters = DevelopParameters(recipe, asShot: WhitePoint.d65, headroom: headroom, isRAW: false)
        let region = parameters.regional > 0 ? localMap.encode(into: commands, source: source) : nil
        let density = densityMap.encode(into: commands, source: source, parameters: parameters)
        develop.encode(into: commands, source: source, destination: out, parameters: parameters, region: region, density: density)
        commands.commit()
        commands.waitUntilCompleted()
        guard let image = CIImage(mtlTexture: out, options: [.colorSpace: linear]) else { throw RenderError.commandFailed("image") }
        return image.oriented(.downMirrored)
    }

    /// Writes `image` into `buffer` as HLG, fitted inside it (letterboxed in black where the shapes differ).
    public func write(_ image: CIImage, to buffer: CVPixelBuffer) {
        let bw = CGFloat(CVPixelBufferGetWidth(buffer)), bh = CGFloat(CVPixelBufferGetHeight(buffer))
        let e = image.extent
        let scale = min(bw / e.width, bh / e.height)
        let fitted = image.transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY)
            .concatenating(CGAffineTransform(scaleX: scale, y: scale))
            .concatenating(CGAffineTransform(translationX: (bw - e.width * scale) / 2, y: (bh - e.height * scale) / 2)))
        let framed = fitted.composited(over: CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: bw, height: bh)))
        CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_2020, .shouldPropagate)
        CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_2100_HLG, .shouldPropagate)
        CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_2020, .shouldPropagate)
        context.render(framed, to: buffer, bounds: CGRect(x: 0, y: 0, width: bw, height: bh), colorSpace: hlg)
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

    public func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
        queue.async { [self] in
            if cancelled {
                request.finishCancelledRequest()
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
                // The source's own rotation, then the grade.
                var image = CIImage(cvPixelBuffer: frame)
                if let turn = instruction.transform, !turn.isIdentity {
                    image = image.transformed(by: Self.coreImage(turn, height: image.extent.height))
                }
                if let recipe = instruction.recipe { image = try grader.graded(image, recipe: recipe) }
                grader.write(image, to: out)
                request.finish(withComposedVideoFrame: out)
            } catch {
                request.finish(with: error)
            }
        }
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
