// swift-tools-version: 6.2
// SPDX-License-Identifier: Apache-2.0
// The engine of Tonalité for iPhone, as packages that build and test without the app.
// Plain-Swift modules (ColorScience, Develop, Masks, History, Match, Server, Evidence, evidence-check) build on Linux too. Render (Metal), Decode (Core
// Image) and Library (PhotoKit) need Apple platforms; on Linux their sources compile to nothing (docs/CI.md).

import PackageDescription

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
        .executable(name: "evidence-check", targets: ["evidence-check"]),
    ],
    targets: [
        .target(name: "ColorScience"),
        .target(name: "Evidence", dependencies: ["ColorScience", "Develop", "Masks"]),
        .target(name: "Render", dependencies: ["ColorScience", "Develop", "Masks"], resources: [.process("Shaders")]),
        .target(name: "Develop", dependencies: ["ColorScience"]),
        .target(name: "Masks", dependencies: ["ColorScience", "Develop"]),
        .target(name: "Decode", dependencies: ["Render", "Develop", "ColorScience"]),
        .target(name: "Export", dependencies: ["Decode", "Render", "Develop", "ColorScience", "Match"]),
        .target(name: "Library"),
        .target(name: "History", dependencies: ["Develop", "ColorScience"]),
        .target(name: "Match", dependencies: ["Develop", "ColorScience"]),
        .target(name: "Server"),
        .executableTarget(name: "evidence-check", dependencies: ["Evidence"]),
        .testTarget(name: "ColorScienceTests", dependencies: ["ColorScience"]),
        .testTarget(name: "EvidenceTests", dependencies: ["Evidence"]),
        .testTarget(name: "DevelopTests", dependencies: ["Develop", "ColorScience"]),
        .testTarget(name: "MasksTests", dependencies: ["Masks", "Develop", "ColorScience"]),
        .testTarget(name: "HistoryTests", dependencies: ["History", "Develop", "ColorScience"]),
        .testTarget(name: "MatchTests", dependencies: ["Match", "Develop", "ColorScience"]),
        .testTarget(name: "ServerTests", dependencies: ["Server"]),
        .testTarget(name: "RenderTests", dependencies: ["Render", "Decode", "Export", "Develop", "Masks", "Evidence", "ColorScience"]),
    ],
    swiftLanguageModes: [.v6]
)
