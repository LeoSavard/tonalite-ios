// swift-tools-version: 6.2
// SPDX-License-Identifier: Apache-2.0
// The engine of Tonalité for iPhone, as packages that build and test without the app.
// Plain-Swift modules (ColorScience, Develop, Masks, History, Match, Server, Still, Stitch, MultiFrame, Cut, TimelineFuzz, Evidence, evidence-check, panorama-merge) build on Linux too. Render (Metal), Decode (Core
// Image) and Library (PhotoKit) need Apple platforms; on Linux their sources compile to nothing (docs/CI.md).
// The camera's libraries (MetalKernels, RawIngest, Video, Capture, take-develop) came from Tonalité NLE's NLEKit with
// their history (docs/ONE-APP.md). Their kernels are Tonalité's WGSL translated by naga (tonality-editor's
// `tonality-capture-msl`, run by dev/sync-kernels): Swift never writes their pixel operations. MetalKernels, RawIngest and
// Video build in Swift 6; Capture and take-develop still in the Swift 5 language mode until they are moved too (Capture's
// recorder and camera screen have some 160 places strict concurrency checking flags).

import PackageDescription

let swift5: [SwiftSetting] = [.swiftLanguageMode(.v5)]
/// Optimised in Debug builds too: loops over a whole sensor (Still's stacking and DNGs) are many times slower without.
let optimised: [SwiftSetting] = [.unsafeFlags(["-O"], .when(configuration: .debug))]

let package = Package(
    name: "TonaliteKit",
    platforms: [.iOS(.v26), .macOS(.v26)],
    products: [
        .library(name: "ColorScience", targets: ["ColorScience"]),
        .library(name: "Develop", targets: ["Develop"]),
        .library(name: "Masks", targets: ["Masks"]),
        .library(name: "Render", targets: ["Render"]),
        .library(name: "Decode", targets: ["Decode"]),
        .library(name: "Export", targets: ["Export"]),
        .library(name: "Library", targets: ["Library"]),
        .library(name: "History", targets: ["History"]),
        .library(name: "Match", targets: ["Match"]),
        .library(name: "Server", targets: ["Server"]),
        .library(name: "Still", targets: ["Still"]),
        .library(name: "Cut", targets: ["Cut"]),
        .library(name: "Stitch", targets: ["Stitch"]),
        .library(name: "MultiFrame", targets: ["MultiFrame"]),
        .library(name: "PhotoMerge", targets: ["PhotoMerge"]),
        .executable(name: "evidence-check", targets: ["evidence-check"]),
        .library(name: "RawDecode", targets: ["RawDecode"]),
        .library(name: "MetalKernels", targets: ["MetalKernels"]),
        .library(name: "DevelopUniforms", targets: ["DevelopUniforms"]),
        .library(name: "RawIngest", targets: ["RawIngest"]),
        .library(name: "Video", targets: ["Video"]),
        .library(name: "Capture", targets: ["Capture"]),
        .executable(name: "take-develop", targets: ["take-develop"]),
        .executable(name: "panorama-merge", targets: ["panorama-merge"]),
        .executable(name: "series-merge", targets: ["series-merge"]),
        .executable(name: "photo-develop", targets: ["photo-develop"]),
    ],
    targets: [
        .target(name: "ColorScience"),
        .target(name: "Evidence", dependencies: ["ColorScience", "Develop", "Masks", "RawDecode"]),
        // Render also runs the generated develop (`GeneratedDevelop`, docs/SHADER-COMPARISON.md step 3) beside its own.
        .target(name: "Render", dependencies: ["ColorScience", "Develop", "Masks", "MetalKernels", "DevelopUniforms"],
                resources: [.process("Shaders")]),
        .target(name: "Develop", dependencies: ["ColorScience", "DevelopUniforms"]),
        // The develop kernel's uniform structs as tonality-capture-msl writes them from the WGSL (DevelopUniforms.swift,
        // moved here by dev/sync-kernels): plain Swift, so Develop fills them and the tests check them on Linux.
        .target(name: "DevelopUniforms"),
        .target(name: "Masks", dependencies: ["ColorScience", "Develop"]),
        .target(name: "Decode", dependencies: ["Render", "Develop", "ColorScience", "RawDecode", "RawIngest", "MetalKernels"]),
        // Its fonts: Inter Display for titles, under the SIL Open Font License 1.1 (CLAUDE.md's font exception).
        .target(name: "Export", dependencies: ["Decode", "Render", "Develop", "ColorScience", "Match", "Cut"],
                resources: [.copy("Fonts")]),
        .target(name: "Library"),
        .target(name: "History", dependencies: ["Develop", "ColorScience", "Cut"]),
        .target(name: "Match", dependencies: ["Develop", "ColorScience"]),
        // RawDecode: the server's mosaic (ServerMosaic.swift) is the mosaic the phone's ingest takes.
        .target(name: "Server", dependencies: ["ColorScience", "Develop", "Cut", "RawDecode"]),
        // Photo mode's files: the sensor's mosaic as a DNG with the LiDAR's depth inside, and the shot's description.
        .target(name: "Still", swiftSettings: optimised),
        // A RAW file to the linear picture the develop takes, as Tonalité's server makes it: the unpackers (written
        // from public specifications, docs/CLEAN-ROOM.md) and the server's ingest in plain Swift.
        // Its resource: the cameras' entries for files that are not DNG, one file a camera (CameraEntry.swift), made
        // by `raw-unpack camera-table` from Adobe's DNGs of the cameras' files.
        .target(name: "RawDecode", dependencies: ["ColorScience"], resources: [.copy("Resources/Cameras")],
                swiftSettings: optimised),
        // Merges: a panorama's frames, or a shot's three cameras, into one linear DNG.
        // RawDecode: its frames are developed by the editor's own ingest.
        .target(name: "Stitch", dependencies: ["Still", "RawDecode"], swiftSettings: optimised),
        // A panorama's folder merged from a command line, with the engine's own develop: what the server's merge of
        // the same folder is checked against (docs/PANORAMA.md, "The same merge on the server").
        .executableTarget(name: "panorama-merge", dependencies: ["Stitch", "Still"], swiftSettings: optimised),
        // Merges of frames of one view (tonality-editor's crates/merge): a bracket into one radiance picture, a focus
        // stack into one sharp one; each one linear DNG.
        .target(name: "MultiFrame", dependencies: ["Develop", "Still", "RawDecode"], swiftSettings: optimised),
        .target(name: "PhotoMerge", dependencies: ["Decode", "Stitch", "Still", "MultiFrame"], swiftSettings: optimised),
        // A bracket's or a burst's folder merged from a command line, with the processor's demosaic: for measuring
        // the merge on real series (docs/MERGES.md, "From the sensels").
        .executableTarget(name: "series-merge", dependencies: ["MultiFrame", "Still"], swiftSettings: optimised),
        // A photo developed from a command line as the app exports it, and a picture written as a merge's linear DNG:
        // for looking at merges as the app shows them. The develop needs a Mac (built by xcodebuild, for the shaders).
        .executableTarget(name: "photo-develop", dependencies: ["Export", "Render", "Develop", "Still"], swiftSettings: optimised),
        // The video editor's projects: the web NLE's, each clip graded by the photo editor's recipe.
        .target(name: "Cut", dependencies: ["Develop"]),
        // The fuzz tests' generator of timelines, their changes and the rules they must keep (docs/TESTING.md): a
        // library of no product, for the test targets alone (FuzzTests on every machine, RenderTests on a Mac).
        .target(name: "TimelineFuzz", dependencies: ["Cut"]),
        .executableTarget(name: "evidence-check", dependencies: ["Evidence"]),
        // A RAW file's mosaic as the phone unpacks it, written for the reference harness (docs/TESTING.md, "The RAW decode").
        .executableTarget(name: "raw-unpack", dependencies: ["RawDecode", "ColorScience"], swiftSettings: optimised),
        // Tonalité's WGSL on Metal: the kernels, compiled once each when first used and dispatched by name. Copied as
        // they are: SwiftPM would otherwise build them into one library, where every translation's helpers collide.
        .target(name: "MetalKernels", resources: [.copy("Kernels")]),
        // Tonalité's RAW ingest for one sensor frame ('btp2' or sensels) to HLG planes.
        .target(name: "RawIngest", dependencies: ["ColorScience", "MetalKernels", "RawDecode"]),
        // HLG frames, movies, and what a screen shows of them.
        .target(name: "Video", dependencies: ["MetalKernels"]),
        // The capture module: the sensor's mosaic recorded during a take, and developed later.
        // Render: the photo camera's picture is the editor's develop of each frame (StillMonitor).
        .target(name: "Capture", dependencies: ["Catching", "MetalKernels", "RawDecode", "RawIngest", "Render", "Video", "Still"], swiftSettings: swift5),
        // One Objective-C function: what the camera's framework raises, caught (empty on Linux).
        .target(name: "Catching"),
        // The develop as a Mac command (a take, or 'btp2' frames, to a movie).
        .executableTarget(name: "take-develop", dependencies: ["MetalKernels", "RawIngest", "Video", "Capture"],
                          swiftSettings: swift5),
        .testTarget(name: "ColorScienceTests", dependencies: ["ColorScience"]),
        .testTarget(name: "LibraryTests", dependencies: ["Library"]),
        .testTarget(name: "EvidenceTests", dependencies: ["Evidence"]),
        // The fixtures are Tonalité's own (tonality-editor, crates/color/testdata): the synthetic stocks, as they are.
        // Server: the whole-develop reference test reads the server's edits through the phone's translation;
        // the edits of the `pack` reference case are the server's own JSON (`ServerEdit`).
        .testTarget(name: "DevelopTests", dependencies: ["Develop", "ColorScience", "DevelopUniforms", "Server"],
                    resources: [.copy("Fixtures")]),
        // The kernels' table against the generated uniforms: plain Swift, on every machine.
        .testTarget(name: "MetalKernelsTests", dependencies: ["MetalKernels", "DevelopUniforms"]),
        .testTarget(name: "MasksTests", dependencies: ["Masks", "Develop", "ColorScience"]),
        .testTarget(name: "HistoryTests", dependencies: ["History", "Develop", "ColorScience", "Cut"]),
        .testTarget(name: "MatchTests", dependencies: ["Match", "Develop", "ColorScience"]),
        // ColorScience and Develop: the pipeline's contract reads the constants of every stage (PipelineContractTests).
        .testTarget(name: "ServerTests", dependencies: ["Server", "RawDecode", "ColorScience", "Develop"]),
        .testTarget(name: "StillTests", dependencies: ["Still", "RawDecode"]),
        .testTarget(name: "RawDecodeTests", dependencies: ["RawDecode", "ColorScience", "Still", "RawIngest", "MetalKernels"], resources: [.copy("Fixtures")],
                    swiftSettings: optimised),
        // Optimised: the contract's pictures are loops over every pixel.
        .testTarget(name: "StitchTests", dependencies: ["Stitch", "Still", "RawDecode"], swiftSettings: optimised),
        // Optimised: its made-up photos are loops over every pixel.
        .testTarget(name: "MultiFrameTests", dependencies: ["MultiFrame", "Still"], swiftSettings: optimised),
        .testTarget(name: "CutTests", dependencies: ["Cut", "Develop"]),
        // The timeline's model under random changes, its history and its server form with it (docs/TESTING.md).
        .testTarget(name: "FuzzTests", dependencies: ["TimelineFuzz", "Cut", "History", "Server"]),
        // The take develop's kernels on this machine's GPU, on drawn mosaics (optimised: one is the whole sensor).
        .testTarget(name: "RawIngestTests", dependencies: ["RawIngest", "MetalKernels", "Capture", "Video"], swiftSettings: optimised),
        .testTarget(name: "RenderTests", dependencies: ["Render", "Decode", "PhotoMerge", "Stitch", "MultiFrame", "Export", "Develop", "Masks", "Evidence", "ColorScience", "Cut", "TimelineFuzz", "RawIngest", "MetalKernels", "RawDecode", "Still", "Server"]),
    ],
    swiftLanguageModes: [.v6]
)
