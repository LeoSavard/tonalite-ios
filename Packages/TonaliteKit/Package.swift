// swift-tools-version: 6.2
// SPDX-License-Identifier: Apache-2.0
// The engine of Tonalité for iPhone, as packages that build and test without the app.

import PackageDescription

let package = Package(
    name: "TonaliteKit",
    platforms: [.iOS(.v26), .macOS(.v26)],
    products: [
        .library(name: "ColorScience", targets: ["ColorScience"]),
    ],
    targets: [
        .target(name: "ColorScience"),
        .testTarget(name: "ColorScienceTests", dependencies: ["ColorScience"]),
    ],
    swiftLanguageModes: [.v6]
)
