// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Decodes a photo file into a linear Rec. 2020 Metal texture, on the GPU.
//
// RAW files go through Core Image's CIRAWFilter, with its look turned off (no boost, no local tone mapping), so the
// result is scene-referred: proportional to the light, values above 1 kept; and with its own choices set to what
// Tonalité's server does (docs/DESIGN.md, "The decode, as the server's"). Other files (HEIC, JPEG, …) are read with
// their HDR gain map applied where they have one, then linearised by Core Image's colour management.

#if canImport(CoreImage) && canImport(Metal)
import ColorScience
import CoreImage
import CoreImage.CIFilterBuiltins
import Develop
import Metal
import ImageIO
import RawDecode
import Render
import UniformTypeIdentifiers

public enum DecodeError: Error, CustomStringConvertible {
    case unreadable(URL)
    case emptyImage
    case noTexture

    public var description: String {
        switch self {
        case .unreadable(let url): "can't read \(url.lastPathComponent) as an image"
        case .emptyImage: "the image is empty"
        case .noTexture: "couldn't allocate the image on the GPU"
        }
    }
}

/// A decoded photo, linear Rec. 2020 in an `rgba16Float` texture. The texture is fully written before `decode`
/// returns and only read afterwards, so it may cross threads (`@unchecked Sendable`).
public struct DecodedImage: @unchecked Sendable {
    public let texture: MTLTexture
    /// Whether it came from a RAW file (through CIRAWFilter).
    public let isRAW: Bool
    /// The file's own size, before any reduction for the screen.
    public let fullSize: CGSize
    /// The white the decoder made neutral: the camera's as-shot white for a RAW, D65 for other files (already
    /// balanced, and in a D65 colour space).
    public let asShot: Chromaticity
    /// The file carries its own local tone map, which `toneMap` applies: Apple's ProRAW (DNG's ProfileGainTableMap).
    public var carriesToneMap = false
    /// A loupe's tile (`decodeRegion`): where its first pixel sits in the upright photo at full resolution, and that
    /// photo's size, in pixels.
    public var placement: (origin: CGPoint, frame: CGSize)?
    /// A loupe's tile decoded with a margin around it for the lens pass's reads (`decodeRegion`'s `reading`): the
    /// tile itself within `texture`, its origin from the texture's first pixel (may fall outside it).
    public var shown: (origin: CGPoint, size: CGSize)?
    /// Apple's semantic sky matte, when asked for and the file has one (iPhone photos): one channel, 1 the sky, a
    /// third of the photo's size each way, upright as `texture` is. `SkyMatteKernel` brings it to the texture's size.
    public var skyMatte: MTLTexture?
    /// For a RAW decoded from a file: which decode made the picture (MosaicDecode.swift). Nil for a developed file,
    /// and for a server's proxy, which is the server's decode by its nature.
    public var rawDecode: RawDecodeKind?
    /// A RAW's camera, where it is known: its own file's colour (`RawFile.camera`) or the server's. With it the working
    /// image can be taken back to the photosites' red, green and blue (`DevelopParameters.sites`).
    public var camera: CameraColor?
    /// The camera whose multipliers and matrix made `texture` (`CameraColor.proxyMatrix`: the phone's own decode of a
    /// mosaic, `rawDecode` `.tonalite`, or a server's proxy), for the develop's global white balance to be the server's
    /// (`DevelopParameters`, `balance`). nil for a RAW Core Image decoded, whose picture is Apple's rendering at the
    /// as-shot white, and for a developed file: the develop re-adapts those from their as-shot white instead.
    public var balance: CameraColor? { rawDecode == .apple ? nil : camera }
    /// Where a RAW's sensor clipped, at `texture`'s size: known for the phone's own decode of a mosaic and a server's proxy;
    /// nil where nothing did, or where it isn't known (Core Image's decode). The white balance eyedropper leaves it out.
    public var clipped: ClipMask?
}

/// Decodes files with Core Image on the shared GPU. Core Image contexts are thread-safe (`@unchecked Sendable`).
public final class ImageDecoder: @unchecked Sendable {
    let gpu: GPU
    let context: CIContext
    let linearRec2020 = CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020)!

    public init(gpu: GPU) {
        self.gpu = gpu
        context = CIContext(mtlCommandQueue: gpu.queue, options: [
            .workingColorSpace: linearRec2020,
            .workingFormat: CIFormat.RGBAh,
            .cacheIntermediates: false,
            .name: "Tonalité decode",
        ])
    }

    /// Decodes `url`, reduced so that its long edge is at most `maxDimension` pixels (never enlarged). With
    /// `toneMap`, a file that carries its own local tone map has it applied (`DecodedImage.carriesToneMap`). With
    /// `skyMatte`, Apple's sky matte comes too where the file has one (`DecodedImage.skyMatte`). Never wider or higher
    /// than a texture holds: a panorama all the way round is.
    public func decode(_ url: URL, maxDimension: Int, toneMap: Bool = false, skyMatte: Bool = false) throws -> DecodedImage {
        let ((image, isRAW, fullSize, asShot, carries), rawDecode, clipped) = try Self.loadTelling(
            url, maxDimension: CGFloat(min(maxDimension, Pane.longestSide)), toneMap: toneMap)
        let texture = try render(image, label: url.lastPathComponent)
        var decoded = DecodedImage(texture: texture, isRAW: isRAW, fullSize: fullSize, asShot: asShot, carriesToneMap: carries)
        decoded.rawDecode = rawDecode
        decoded.clipped = clipped
        if isRAW { decoded.camera = MosaicDecode.camera(url) }
        if skyMatte, let matte = Self.appleSkyMatte(url) {
            decoded.skyMatte = try render(matte, label: "Apple's sky matte", format: .r8Unorm, managed: false)
        }
        return decoded
    }

    /// Apple's semantic sky matte in `url`, upright as the photo decodes: in a ProRAW, Core Image's
    /// `semanticSegmentationSkyMatte`, which stays as the file stores it whatever orientation the filter is given (so
    /// it is turned here, as the photo is); in a HEIC or JPEG, its auxiliary image. Nil for a file without one.
    public static func appleSkyMatte(_ url: URL) -> CIImage? {
        if isRAW(url) {
            guard let raw = CIRAWFilter(imageURL: url) else { return nil }
            return raw.semanticSegmentationSkyMatte?.oriented(raw.orientation)
        }
        return CIImage(contentsOf: url, options: [.auxiliarySemanticSegmentationSkyMatte: true, .applyOrientationProperty: true])
    }

    /// Decodes a `size` × `size` square of `url` at full resolution, centred on `center` (0…1 across and down the
    /// upright image), moved inside the image where it would cross an edge: the loupe's tile. Core Image decodes only
    /// what the square needs. Its texture is the tile; the rest describes the whole photo.
    /// `reading`, given the tile's rectangle and the photo's size (upright, top-left origin, pixels), names the
    /// rectangle to decode instead: what a lens correction of the tile reads from. The texture is then that
    /// rectangle (clipped to the photo) and `shown` places the tile within it.
    public func decodeRegion(
        _ url: URL, center: CGPoint, size: Int, toneMap: Bool = false, reading: ((CGRect, CGSize) -> CGRect)? = nil
    ) throws -> DecodedImage {
        try decodeRegion(.file(url), center: center, size: size, toneMap: toneMap, reading: reading)
    }

    /// `decodeRegion` of a photo's picture wherever it comes from (`PhotoSource`): a server photo's mosaic, through
    /// the same ingest and the same picture kept at full size as the screen's picture was decoded with.
    public func decodeRegion(
        _ source: PhotoSource, center: CGPoint, size: Int, toneMap: Bool = false, reading: ((CGRect, CGSize) -> CGRect)? = nil
    ) throws -> DecodedImage {
        let (image, isRAW, fullSize, asShot, carries) = try Self.loadFull(source, toneMap: toneMap)
        let extent = image.extent.integral
        let side = CGFloat(size)
        let w = min(side, extent.width), h = min(side, extent.height)
        // Core Image's y runs up from the bottom.
        var x = extent.minX + center.x * extent.width - w / 2
        var y = extent.maxY - center.y * extent.height - h / 2
        x = min(max(x, extent.minX), extent.maxX - w).rounded()
        y = min(max(y, extent.minY), extent.maxY - h).rounded()
        let tileRect = CGRect(x: x - extent.minX, y: extent.maxY - (y + h), width: w, height: h)
        var read = tileRect
        var shown: (origin: CGPoint, size: CGSize)?
        if let reading {
            let asked = reading(tileRect, extent.size).integral.intersection(CGRect(origin: .zero, size: extent.size))
            if !asked.isNull, asked.width >= 1, asked.height >= 1, asked != tileRect {
                read = asked
                shown = (CGPoint(x: tileRect.minX - asked.minX, y: tileRect.minY - asked.minY), tileRect.size)
            }
        }
        let crop = CGRect(x: extent.minX + read.minX, y: extent.maxY - read.maxY, width: read.width, height: read.height)
        let tile = try render(image.cropped(to: crop), label: "loupe")
        return DecodedImage(
            texture: tile, isRAW: isRAW, fullSize: fullSize, asShot: asShot, carriesToneMap: carries,
            placement: (read.origin, extent.size), shown: shown)
    }

    // MARK: The file's lens profile

    /// The lens corrections a file carries, as a profile for the photo as the phone shows it (upright): a DNG's
    /// WarpRectilinear and FixVignetteRadial opcodes (DNG 1.7 §7; the warp from OpcodeList3, the vignette from
    /// either list), as Tonalité's server reads them. Nil for a file without them: other RAWs' tables (Sony's,
    /// Fujifilm's, lensfun) are the server's.
    public static func lensProfile(url: URL) -> LensProfile? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: 1 << 20), let tiff = LinearDNG.Tiff(Array(head)),
              let ifd0At = tiff.u32(4), let ifd0 = tiff.ifd(at: ifd0At), ifd0[50706] != nil,  // DNGVersion
              let mainAt = tiff.mainOffset(ifd0, ifd0At: ifd0At), let main = tiff.ifd(at: mainAt)
        else { return nil }
        func bytes(_ tag: Int) -> Data? {
            guard let entry = tiff.bytesEntry(tag, at: mainAt), entry.offset >= 0, entry.count <= 1 << 20 else { return nil }
            if entry.offset + entry.count <= head.count {
                return head.subdata(in: entry.offset..<(entry.offset + entry.count))
            }
            guard (try? handle.seek(toOffset: UInt64(entry.offset))) != nil,
                  let data = try? handle.read(upToCount: entry.count), data.count == entry.count
            else { return nil }
            return data
        }
        let list2 = bytes(51009).flatMap(DNGOpcodes.parse) ?? []
        let list3 = bytes(51022).flatMap(DNGOpcodes.parse) ?? []
        guard !list2.isEmpty || !list3.isEmpty else { return nil }
        // The opcodes are stated over the active area of the sensor (the image before its default crop).
        var size = SIMD2(Int(main[256]?.first ?? 0), Int(main[257]?.first ?? 0))
        if let a = main[50829], a.count == 4, a[3] > a[1], a[2] > a[0] { size = SIMD2(Int(a[3] - a[1]), Int(a[2] - a[0])) }
        guard size.x > 0, size.y > 0, var profile = DNGOpcodes.profile(list2: list2, list3: list3, size: size) else { return nil }
        let orientation = Int(ifd0[274]?.first ?? 1)
        profile.center = LensProfile.orientedCenter(profile.center, exifOrientation: orientation)
        return profile
    }

    /// Where the camera's own rendering of a RAW came from.
    public enum CameraRendering: String, Sendable {
        /// The JPEG the camera embedded in the file.
        case embeddedPreview
        /// Apple's default rendering of the RAW (its look on), when the file has no usable preview.
        case appleDefault
    }

    /// The camera's own rendering of a RAW, `width × height`, sRGB 8-bit RGBA, upright as the RAW decodes: the
    /// JPEG it embedded when that has the RAW's proportions, else Apple's default rendering. Nil for other files.
    public func cameraRendering(_ url: URL, width: Int, height: Int) throws -> (rgba: [UInt8], from: CameraRendering)? {
        guard let (scaled, from) = Self.camera(url, width: width, height: height) else { return nil }
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
        // A bitmap's rows run top to bottom already, as the developed texture's do.
        context.render(
            scaled, toBitmap: &rgba, rowBytes: width * 4, bounds: CGRect(x: 0, y: 0, width: width, height: height),
            format: .RGBA8, colorSpace: sRGB)
        return (rgba, from)
    }

    /// The camera's own rendering of a RAW (as `cameraRendering` chooses it), `width × height`, as a linear Rec. 2020
    /// texture: shown beside the edit, at the edit's zoom (the web's "Camera's rendering"). Nil for other files.
    public func cameraTexture(_ url: URL, width: Int, height: Int) throws -> CameraTexture? {
        guard let (scaled, from) = Self.camera(url, width: width, height: height) else { return nil }
        let frame = CGRect(x: 0, y: 0, width: width, height: height)
        return CameraTexture(texture: try render(scaled.cropped(to: frame), label: "camera's rendering"), from: from)
    }

    /// A RAW's camera rendering, scaled to `width × height` at the origin: the JPEG it embeds when that has the RAW's
    /// proportions, else Apple's default rendering. Nil for other files.
    private static func camera(_ url: URL, width: Int, height: Int) -> (CIImage, CameraRendering)? {
        // A fresh filter keeps Apple's defaults: its boost, tone mapping and gamut mapping on.
        guard isRAW(url), let raw = CIRAWFilter(imageURL: url), let decoded = raw.outputImage else { return nil }
        let aspect = decoded.extent.width / max(decoded.extent.height, 1)
        var image = decoded
        var from = CameraRendering.appleDefault
        if let preview = raw.previewImage, preview.extent.height > 0,
           abs(preview.extent.width / preview.extent.height - aspect) / aspect < 0.03
        {
            image = preview
            from = .embeddedPreview
        }
        let e = image.extent
        return (image
            .transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY))
            .transformed(by: CGAffineTransform(scaleX: CGFloat(width) / e.width, y: CGFloat(height) / e.height)), from)
    }

    /// The camera's rendering, as a texture, and where it came from.
    public struct CameraTexture: @unchecked Sendable {
        public let texture: MTLTexture
        public let from: CameraRendering
    }

    /// Renders `image` (its own extent) into a new texture: linear Rec. 2020 half floats by default; not `managed`,
    /// as it is stored (a matte: no colour space, so no colour management).
    func render(
        _ image: CIImage, label: String, format: MTLPixelFormat = .rgba16Float, managed: Bool = true
    ) throws -> MTLTexture {
        let extent = image.extent.integral
        guard extent.width > 0, extent.height > 0, extent.width.isFinite, extent.height.isFinite else {
            throw DecodeError.emptyImage
        }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: format, width: Int(extent.width), height: Int(extent.height), mipmapped: false)
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .private
        guard let texture = gpu.device.makeTexture(descriptor: descriptor) else { throw DecodeError.noTexture }
        texture.label = label

        // Metal's rows run top to bottom, Core Image's bottom to top: the destination flips.
        let destination = CIRenderDestination(mtlTexture: texture, commandBuffer: nil)
        destination.isFlipped = true
        destination.colorSpace = managed ? linearRec2020 : nil
        let task = try context.startTask(
            toRender: image.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY)),
            to: destination)
        _ = try task.waitUntilCompleted()
        return texture
    }

    /// Tonalité's baseline exposure for a RAW that states none it reads (tonality-editor, crates/color/src/params.rs,
    /// `BASELINE_EV`): where a correctly exposed capture puts middle grey, measured against 196 cameras' own JPEGs.
    /// One number for every camera, as the server applies it; Core Image's own table differs by camera (Canon EOS
    /// 5D Mark IV 0.6, Sony α7 III 0.35, Fujifilm X-T3 0.12). `CameraColor`'s number, which the contract holds.
    public static let standInBaselineEV = CameraColor.standInBaselineEV

    /// The stops the decode brightens a RAW's values by: the BaselineExposure it states when it is a linear DNG the
    /// server decodes itself (ProRAW, a merge) or a photo of Tonalité's own camera, which opens as its preview showed it;
    /// the stand-in for any other. A RAW's white decodes to 2 to this.
    public static func baselineExposure(_ url: URL) -> Double {
        if let stated = LinearDNG.baselineExposure(url) { return stated }
        guard let file = try? Data(contentsOf: url, options: .mappedIfSafe) else { return standInBaselineEV }
        return DNGFile.ownExposure(file) ?? standInBaselineEV
    }

    /// The BaselineExposure a DNG states, whether the decode takes it or not: what its values still want of gain, which
    /// a camera may give each frame of a bracket another of.
    public static func statedBaselineExposure(_ url: URL) -> Double? { LinearDNG.statedBaselineExposure(url) }

    // MARK: Into memory, for merging

    private static let memoryContext = CIContext(options: [
        .workingColorSpace: CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020)!,
        .workingFormat: CIFormat.RGBAh,
        .cacheIntermediates: false,
        .name: "Tonalité decode to memory",
    ])

    /// Decodes `url` as `decode` does (scene-referred, linear Rec. 2020, upright, reduced to `maxDimension` on its
    /// long edge), into memory rather than a texture, a band of rows at a time, so that a large photo is never held
    /// whole twice: `begin` is told the size, then `band` gets each band's first row, its rows, and its RGBA half
    /// floats (`width` × 8 bytes a row), top to bottom. Alpha is 1, but 0 where the server's ingest found the pixel
    /// clipped (a RAW the phone decodes as the server does, MosaicDecode.swift: `ClipMask`): what it gives there
    /// was rebuilt, not measured, and the merges take it for saturated as the server's merge does.
    public static func decodeRows(_ url: URL, maxDimension: Int, rowsAtATime: Int = 256, begin: (_ width: Int, _ height: Int) -> Void,
                                  band: (_ y: Int, _ rows: Int, _ rgbaHalf: UnsafeRawBufferPointer) -> Void) throws {
        // In a pool of its own: what Core Image sets aside for a photo (its filter, its picture and what they hold)
        // goes when the photo is read. Left to the caller's pool, a merge kept every photo's until it ended: 800 MB
        // more for two photos of 30 MP read twice each (2026-12-17).
        try autoreleasepool {
            // `load`, with the server's decode's clip mask where it made the picture.
            let decoded: CIImage, clipped: ClipMask?
            if let own = MosaicDecode.load(url, maxDimension: CGFloat(maxDimension)) {
                (decoded, clipped) = (own.image, own.clipped)
            } else {
                (decoded, clipped) = (try loadApple(url, maxDimension: CGFloat(maxDimension), toneMap: false).0, nil)
            }
            let extent = decoded.extent.integral
            guard extent.width > 0, extent.height > 0, extent.width.isFinite, extent.height.isFinite else { throw DecodeError.emptyImage }
            let image = decoded.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
            let w = Int(extent.width), h = Int(extent.height)
            begin(w, h)
            let space = CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020)!
            var buffer = [UInt8](repeating: 0, count: w * 8 * min(rowsAtATime, h))
            var y = 0
            while y < h {
                let rows = min(rowsAtATime, h - y)
                // Core Image's y runs up from the bottom; the bitmap's rows run down from the band's top.
                let bounds = CGRect(x: 0, y: h - y - rows, width: w, height: rows)
                buffer.withUnsafeMutableBytes { b in
                    memoryContext.render(image, toBitmap: b.baseAddress!, rowBytes: w * 8, bounds: bounds, format: .RGBAh, colorSpace: space)
                    if let clipped, clipped.width == w, clipped.height == h {
                        let halves = b.bindMemory(to: UInt16.self)
                        for r in 0..<rows { for x in 0..<w where clipped.contains(x: x, y: y + r) { halves[(r * w + x) * 4 + 3] = 0 } }
                    }
                }
                buffer.withUnsafeBytes { band(y, rows, UnsafeRawBufferPointer(rebasing: $0[0..<(w * 8 * rows)])) }
                y += rows
            }
        }
    }

    /// The size `decodeRows` gives `url` at `maxDimension`, without decoding it.
    public static func decodedSize(_ url: URL, maxDimension: Int) throws -> (width: Int, height: Int) {
        try autoreleasepool {
            let (decoded, _, _, _, _) = try load(url, maxDimension: CGFloat(maxDimension), toneMap: false)
            let extent = decoded.extent.integral
            guard extent.width > 0, extent.height > 0, extent.width.isFinite, extent.height.isFinite else { throw DecodeError.emptyImage }
            return (Int(extent.width), Int(extent.height))
        }
    }

    /// What a photo's metadata says of how it was taken: when, with which camera, and its focal length (in 35 mm
    /// film's terms where the file says, else as is), for ordering and placing photos merged afterwards.
    public struct Taken: Sendable, Equatable {
        public var date: Date?
        /// Make and model together ("Nikon Z 8"), and each.
        public var camera: String?
        public var make: String?
        public var model: String?
        public var focalLength: Double?
        public var focalLength35: Double?
        /// Its exposure: the shutter's seconds, the ISO and the f-number, where the file says (a bracket's steps).
        public var exposureSeconds: Double?
        public var iso: Double?
        public var fNumber: Double?
    }

    public static func taken(_ url: URL) -> Taken {
        var t = Taken()
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let p = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return t }
        let exif = p[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        let tiff = p[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        t.focalLength = (exif[kCGImagePropertyExifFocalLength] as? NSNumber)?.doubleValue
        t.focalLength35 = (exif[kCGImagePropertyExifFocalLenIn35mmFilm] as? NSNumber)?.doubleValue
        t.exposureSeconds = (exif[kCGImagePropertyExifExposureTime] as? NSNumber)?.doubleValue
        t.iso = (exif[kCGImagePropertyExifISOSpeedRatings] as? [NSNumber])?.first?.doubleValue
        t.fNumber = (exif[kCGImagePropertyExifFNumber] as? NSNumber)?.doubleValue
        t.make = (tiff[kCGImagePropertyTIFFMake] as? String)?.trimmingCharacters(in: .whitespaces)
        t.model = (tiff[kCGImagePropertyTIFFModel] as? String)?.trimmingCharacters(in: .whitespaces)
        t.camera = [t.make, t.model].compactMap { $0 }.joined(separator: " ")
        if let s = exif[kCGImagePropertyExifDateTimeOriginal] as? String {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.dateFormat = "yyyy:MM:dd HH:mm:ss"
            var date = f.date(from: s)
            if let digits = (exif[kCGImagePropertyExifSubsecTimeOriginal] as? String)?.trimmingCharacters(in: .whitespaces),
               let sub = Double(digits), let d = date {
                date = d.addingTimeInterval(sub / pow(10, Double(digits.count)))
            }
            t.date = date
        }
        return t
    }

    /// Whether this process has made the RAW decode's GPU kernels (MosaicDecode): once it has, a RAW opens without
    /// compiling them (`FirstOpenNote`).
    public static var kernelsReady: Bool { MosaicDecode.kernelsReady }

    /// Whether the file is a RAW, by its content (ImageIO reads the header), not its name. CIRAWFilter alone won't
    /// tell: it opens ordinary images too.
    public static func isRAW(_ url: URL) -> Bool {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let type = CGImageSourceGetType(source).map({ UTType($0 as String) }) ?? nil
        else { return false }
        return type.conforms(to: .rawImage)
    }

    /// Whether a RAW carries its own local tone map: Apple's ProRAW, whose DNG stores one (ProfileGainTableMap, DNG
    /// 1.6) that Photos applies. Core Image offers a local tone map for other RAWs too, but there it would be Apple's
    /// own, not the camera's data, so only Apple's files count.
    static func carriesToneMap(_ raw: CIRAWFilter, _ url: URL) -> Bool {
        guard raw.isLocalToneMapSupported, let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
        else { return false }
        return (tiff[kCGImagePropertyTIFFMake] as? String)?.trimmingCharacters(in: .whitespaces) == "Apple"
    }

    /// The file as a Core Image picture, upright, linear in the light, reduced to `maxDimension` on its long edge;
    /// with whether it is a RAW, its own size, the white made neutral, and whether it carries its own tone map.
    static func load(_ url: URL, maxDimension: CGFloat, toneMap: Bool) throws -> (CIImage, Bool, CGSize, Chromaticity, Bool) {
        try loadTelling(url, maxDimension: maxDimension, toneMap: toneMap).picture
    }

    /// `load`, and which decode a RAW's picture came from and where it clipped.
    static func loadTelling(_ url: URL, maxDimension: CGFloat, toneMap: Bool) throws
        -> (picture: (CIImage, Bool, CGSize, Chromaticity, Bool), rawDecode: RawDecodeKind?, clipped: ClipMask?) {
        // A RAW the phone unpacks itself goes through the server's decode (MosaicDecode.swift); any other through
        // Core Image's below.
        if let own = MosaicDecode.load(url, maxDimension: maxDimension) {
            return ((own.image, true, own.fullSize, own.asShot, false), .tonalite, own.clipped)
        }
        let picture = try loadApple(url, maxDimension: maxDimension, toneMap: toneMap)
        return (picture, picture.1 ? .apple : nil, nil)
    }

    static func loadApple(_ url: URL, maxDimension: CGFloat, toneMap: Bool) throws -> (CIImage, Bool, CGSize, Chromaticity, Bool) {
        if Self.isRAW(url), let raw = CIRAWFilter(imageURL: url) {
            let native = raw.nativeSize
            let longEdge = max(native.width, native.height)
            // Decode at a reduced size directly: much faster than decoding in full and scaling down.
            raw.scaleFactor = Float(min(1, maxDimension / max(longEdge, 1)))
            raw.boostAmount = 0             // no tone curve: linear in the light
            // As Tonalité's server decodes (docs/DESIGN.md, "The decode, as the server's"): its baseline exposure,
            // no lift of the shadows (Core Image's shadow bias, 3 on the cameras measured), no lens correction
            // until the edit asks for one (Core Image corrects some cameras' lenses by default).
            raw.baselineExposure = Float(Self.baselineExposure(url))
            raw.shadowBias = 0
            raw.isLensCorrectionEnabled = false
            // No local tone mapping, unless asked for and the file carries its own (ProRAW): then the file's, in the
            // linear light, before the develop (the owner's A/B, 2026-12-07).
            let carries = Self.carriesToneMap(raw, url)
            raw.localToneMapAmount = toneMap && carries ? 1 : 0
            // No extended dynamic range: on Apple's own files it raises the tones above about 0.7 by up to 1.3
            // stops and applies the tone map at four fifths; at 0 the map applies as the DNG specification says,
            // as the server applies it. Other RAWs decode the same either way, values above 1 kept.
            raw.extendedDynamicRangeAmount = 0
            raw.isGamutMappingEnabled = false   // keep colours outside the display gamut; Rec. 2020 holds them
            guard let image = raw.outputImage else { throw DecodeError.unreadable(url) }
            let neutral = raw.neutralChromaticity
            let asShot = neutral.x > 0 && neutral.y > 0
                ? Chromaticity(x: Double(neutral.x), y: Double(neutral.y)) : WhitePoint.d65
            return (image, true, native, asShot, carries)
        }
        guard let image = CIImage(contentsOf: url, options: [.applyOrientationProperty: true, .expandToHDR: true])
        else { throw DecodeError.unreadable(url) }
        let size = image.extent.size
        let scale = min(1, maxDimension / max(size.width, size.height, 1))
        guard scale < 1 else { return (image, false, size, WhitePoint.d65, false) }
        let lanczos = CIFilter.lanczosScaleTransform()
        lanczos.inputImage = image
        lanczos.scale = Float(scale)
        lanczos.aspectRatio = 1
        return (lanczos.outputImage ?? image, false, size, WhitePoint.d65, false)
    }
}
#endif
