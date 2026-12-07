// swift-tools-version: 6.2
// SPDX-License-Identifier: Apache-2.0
// The engine of Tonalité for iPhone, as packages that build and test without the app.
// Plain-Swift modules (ColorScience, Evidence, evidence-check) build on Linux too; Render needs Metal (docs/CI.md).

import PackageDescription

let package = Package(
    name: "TonaliteKit",
    platforms: [.iOS(.v26), .macOS(.v26)],
    products: [
        .library(name: "ColorScience", targets: ["ColorScience"]),
        .library(name: "Render", targets: ["Render"]),
        .executable(name: "evidence-check", targets: ["evidence-check"]),
    ],
    targets: [
        .target(name: "ColorScience"),
        .target(name: "Evidence", dependencies: ["ColorScience"]),
        .target(name: "Render", dependencies: ["ColorScience"], resources: [.process("Shaders")]),
        .executableTarget(name: "evidence-check", dependencies: ["Evidence"]),
        .testTarget(name: "ColorScienceTests", dependencies: ["ColorScience"]),
        .testTarget(name: "EvidenceTests", dependencies: ["Evidence"]),
        .testTarget(name: "RenderTests", dependencies: ["Render", "Evidence", "ColorScience"]),
    ],
    swiftLanguageModes: [.v6]
)
