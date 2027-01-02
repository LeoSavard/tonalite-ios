// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The photo camera's picture developed as it is seen (docs/PHOTO-MODE.md, "The look"; the owner, 2026-12-27: "a preview
// of […] what a developed frame would look like"): each of the sensor's frames made small and linear (Shaders/Live.metal),
// then through the editor's own develop with an edit, so that the screen shows what the photo opens as. No imitation of
// it to keep in step: the same kernel, the same parameters, the same maps. Held to the editor's picture of the same
// frame's DNG by `LiveDevelopTests`.
//
// What belongs to one photo is not drawn: crop, spots, masks, sharpening and noise reduction, the lens, the depth
// (`EditRecipe.live`). Without the camera: a frame is its words on the GPU and what it says of itself.

#if canImport(Metal)
import ColorScience
import Develop
import Foundation
import Metal

/// One camera's frames: `encode` is called from one queue at a time (the frames'); the look and the headroom are set from
/// any.
public final class LiveDevelop: @unchecked Sendable {
    /// What the frames are developed with, and what its edit names: a LUT's table, a black-and-white stock's model, a colour
    /// stock. A part that isn't given isn't drawn, as in the editor.
    public struct Look: Sendable {
        public let recipe: EditRecipe
        let table: LookTable?
        let stock: StockModel?
        let slide: SlideStock?

        public init(_ recipe: EditRecipe, table: LookTable? = nil, stock: StockModel? = nil, slide: SlideStock? = nil) {
            (self.recipe, self.table, self.stock, self.slide) = (recipe.live, table, stock, slide)
        }

        /// A new photo as the editor opens it.
        public static let developed = Look(EditRecipe())

        /// What it names beside its sliders and whether that was found, for the app's log: no name in it.
        public var words: String {
            var out: [String] = []
            if recipe.lut != nil { out.append(table == nil ? "its LUT not there" : "a LUT") }
            if recipe.monochrome?.stock != nil {
                out.append(stock == nil ? "its stock not there" : "a stock")
            } else if let id = recipe.film?.stock, !id.isEmpty, recipe.monochrome == nil {
                out.append(slide == nil ? "its colour stock not there" : "a colour stock")
            }
            return out.isEmpty ? "sliders alone" : out.joined(separator: ", ")
        }
    }

    /// What a frame says of itself (`Btp2Frame`), its first sensel blue.
    public struct Frame: Sendable {
        /// In sensels.
        public let width, height: Int
        public let black, white: Float
        /// White-balanced camera RGB → XYZ (D65), row-major.
        public let cameraToXYZ: [Float]
        /// What the camera multiplies the sensor's values by for a normal exposure: the DNG's BaselineExposure, 2 to it.
        public let gain: Float

        public init(width: Int, height: Int, black: Float, white: Float, cameraToXYZ: [Float], gain: Float) {
            (self.width, self.height, self.black, self.white, self.cameraToXYZ, self.gain) = (width, height, black, white, cameraToXYZ, gain)
        }

        /// Its camera as the photo's DNG states it (Still's MosaicDNG: the inverse matrix, a neutral of 1, 1, 1).
        var camera: CameraColor {
            let m = cameraToXYZ.map(Double.init)
            let inverse = Matrix3(rows: SIMD3(m[0], m[1], m[2]), SIMD3(m[3], m[4], m[5]), SIMD3(m[6], m[7], m[8])).inverse
            return CameraColor(
                asShotMul: [1, 1, 1],
                calibrations: [.init(temperatureK: 6504, xyzToCamera: (0..<3).map { r in (0..<3).map { inverse[r, $0] } })],
                baselineExposure: gain > 0 ? log2(Double(gain)) : 0)
        }
    }

    /// Pictures kept: one on the screen while the next is made.
    public static let slots = 3
    /// The frame's 2 × 2 blocks on a side of each pixel: 1056 × 756 of the main camera's 4224 × 3024.
    public static let scale = 2

    public let gpu: GPU
    /// The developed pictures, linear Display P3 (1 is SDR white), one a slot; nil before the first frame.
    public private(set) var images: [MTLTexture] = []
    /// How many times the edit was made into the kernel's parameters: once a change, not once a frame.
    private(set) var parametersMade = 0

    private let frames: MTLComputePipelineState
    private let kernel: DevelopKernel
    private let region: LocalMapKernel
    private let haze: HazeMapKernel
    private let density: DensityMapKernel
    /// The maps' textures, kept from one frame to the next.
    private let scratch = MapScratch()
    private let darks: MTLBuffer
    private var working: MTLTexture?
    private var from: (width: Int, height: Int) = (0, 0)

    private let lock = NSLock()
    // Under `lock`.
    private var wanted = Look.developed
    private var changes = 0
    private var bright = 1.0
    // On the frames' queue: what the parameters were made from.
    private struct Key: Equatable {
        let changes: Int
        let headroom: Double
        /// The camera's matrix, where the edit reads it: the white is the frame's own otherwise, whatever it is.
        let camera: [Float]?
    }
    private var made: (key: Key, parameters: DevelopParameters)?
    private var toWorking: (camera: [Float], matrix: Matrix3)?

    /// Compiles the kernels: call it off the main thread.
    public init(gpu: GPU) throws {
        self.gpu = gpu
        frames = try gpu.pipeline("live_frame")
        kernel = try DevelopKernel(gpu: gpu)
        region = try LocalMapKernel(gpu: gpu)
        haze = try HazeMapKernel(gpu: gpu)
        density = try DensityMapKernel(gpu: gpu)
        guard let b = gpu.device.makeBuffer(length: 4 * Self.slots, options: .storageModeShared) else { throw RenderError.commandFailed("live counts") }
        darks = b
    }

    public var look: Look {
        get { lock.withLock { wanted } }
        set { lock.withLock { (wanted, changes) = (newValue, changes + 1) } }
    }

    /// How much brighter than SDR white the screen can show now, as the editor asks it. A change under a fiftieth is not
    /// taken: the screen's own moves with every frame it dims or brightens.
    public var headroom: Double {
        get { lock.withLock { bright } }
        set { lock.withLock { if abs(newValue / bright - 1) > 0.02 { bright = max(1, newValue) } } }
    }

    /// `frame` developed into `images[slot]`; its rows' 32-bit words are `words`. `lift`: as if it had had that many stops more light.
    /// False where there was no memory for it.
    @discardableResult
    public func encode(into commands: MTLCommandBuffer, words: MTLTexture, frame: Frame, slot: Int, lift: Double = 0) -> Bool {
        guard fit(frame), let working, images.indices.contains(slot), let encoder = commands.makeComputeCommandEncoder() else { return false }
        let (look, key) = lock.withLock {
            (wanted, Key(changes: changes, headroom: bright, camera: wanted.recipe.readsCamera ? frame.cameraToXYZ : nil))
        }
        if toWorking?.camera != frame.cameraToXYZ {
            // At a gain of 1: the frame's own, which moves with the exposure, multiplies it.
            var camera = frame.camera
            camera.baselineExposure = 0
            toWorking = (frame.cameraToXYZ, camera.proxyMatrix(developed: false))
        }
        guard let matrix = toWorking?.matrix else { return false }
        let gain = Double(max(frame.gain, 0)) * pow(2, lift)
        func column(_ c: Int) -> SIMD4<Float> { SIMD4(Float(matrix[0, c] * gain), Float(matrix[1, c] * gain), Float(matrix[2, c] * gain), 0) }
        var u = Uniforms(m0: column(0), m1: column(1), m2: column(2), scale: UInt32(Self.scale), black: frame.black,
                         range: max(frame.white - frame.black, 1), dark: 1 / 512)
        darks.contents().bindMemory(to: UInt32.self, capacity: Self.slots)[slot] = 0
        encoder.label = "live frame"
        encoder.setComputePipelineState(frames)
        encoder.setTexture(words, index: 0)
        encoder.setTexture(working, index: 1)
        encoder.setBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
        encoder.setBuffer(darks, offset: 4 * slot, index: 1)
        let w = frames.threadExecutionWidth
        encoder.dispatchThreads(MTLSize(width: working.width, height: working.height, depth: 1),
                                threadsPerThreadgroup: MTLSize(width: w, height: max(1, frames.maxTotalThreadsPerThreadgroup / w), depth: 1))
        encoder.endEncoding()

        let parameters: DevelopParameters
        if let made, made.key == key {
            parameters = made.parameters
        } else {
            let camera = frame.camera
            parameters = DevelopParameters(look.recipe, asShot: camera.asShot, headroom: key.headroom, isRAW: true, stock: look.stock,
                                           slide: look.slide, sensor: camera, balance: camera)
            made = (key, parameters)
            parametersMade += 1
        }
        let map = parameters.needsLocalMap || parameters.needsHazeMap ? region.encode(into: commands, source: working, scratch: scratch) : nil
        let air = parameters.needsHazeMap ? map.flatMap { haze.encode(into: commands, region: $0, whiteBalance: parameters.whiteBalance, scratch: scratch) } : nil
        let grains = density.encode(into: commands, source: working, parameters: parameters)
        let lut = look.recipe.lut.flatMap { l in look.table.flatMap { $0.id == l.id ? (lut: l, table: $0) : nil } }
        kernel.encode(into: commands, source: working, destination: images[slot], parameters: parameters, region: map, haze: air,
                      density: grains, look: lut)
        return true
    }

    /// The share of slot `slot`'s picture, 0 to 1, too dark to be anything, once its commands have completed.
    public func dark(slot: Int) -> Double {
        guard let i = images.first else { return 1 }
        return Double(darks.contents().bindMemory(to: UInt32.self, capacity: Self.slots)[slot]) / Double(max(i.width * i.height, 1))
    }

    private struct Uniforms {
        var m0, m1, m2: SIMD4<Float>
        var scale: UInt32
        var black, range, dark: Float
    }

    /// Textures for frames of this size.
    private func fit(_ f: Frame) -> Bool {
        if working != nil, from == (f.width, f.height) { return true }
        let (w, h) = (f.width / 2 / Self.scale, f.height / 2 / Self.scale)
        guard w > 0, h > 0, f.cameraToXYZ.count == 9 else { return false }
        func texture(_ label: String) -> MTLTexture? {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: w, height: h, mipmapped: false)
            d.usage = [.shaderRead, .shaderWrite]
            d.storageMode = .private
            let t = gpu.device.makeTexture(descriptor: d)
            t?.label = label
            return t
        }
        let pictures = (0..<Self.slots).compactMap { texture("live picture \($0)") }
        guard let light = texture("live working image"), pictures.count == Self.slots else { return false }
        (working, images, from) = (light, pictures, (f.width, f.height))
        return true
    }
}

/// Textures a map's kernels take up again from one picture to the next of the same size, by their labels: a map made for
/// each of the camera's frames would otherwise allocate its own thirty times a second. One queue's: Metal orders the
/// commands that write and read them. A film's grade takes them up too, a set for each of its layers (Export's VideoGrade.swift).
public final class MapScratch {
    private var kept: [String: MTLTexture] = [:]
    /// What the mask layers' texture was last made for, where it does not depend on the picture (`MaskKernel`).
    var masksFor: (layers: [MaskLayer], frame: SIMD2<Int>)?

    public init() {}

    func texture(_ device: MTLDevice, width: Int, height: Int, label: String, format: MTLPixelFormat) -> MTLTexture? {
        if let t = kept[label], t.width == width, t.height == height, t.pixelFormat == format { return t }
        let t = LocalMapKernel.texture(device, width: width, height: height, label: label, format: format)
        kept[label] = t
        return t
    }

    /// A texture of `slices` slices.
    func slices(_ device: MTLDevice, width: Int, height: Int, count: Int, label: String, format: MTLPixelFormat) -> MTLTexture? {
        if let t = kept[label], t.width == width, t.height == height, t.arrayLength == count, t.pixelFormat == format { return t }
        let t = MaskKernel.slices(device, width: width, height: height, count: count, format: format)
        kept[label] = t
        masksFor = nil
        return t
    }
}
#endif
