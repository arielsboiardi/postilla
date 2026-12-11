// swift-tools-version: 5.9
// SPDX-License-Identifier: GPL-3.0-or-later

import PackageDescription

let package = Package(
    name: "Palimpsest",
    platforms: [.macOS(.v13), .iOS(.v16)],
    products: [
        .library(name: "Palimpsest", targets: ["Palimpsest"]),
        // Saving PDFKit documents as incremental updates through Palimpsest.
        .library(name: "PalimpsestKit", targets: ["PalimpsestKit"]),
    ],
    targets: [
        .target(name: "Palimpsest"),
        .target(name: "PalimpsestKit", dependencies: ["Palimpsest"]),
        // Writes the test fixtures byte by byte, without Palimpsest's own writer.
        .executableTarget(name: "palimpsest-fixtures", path: "Tests/FixtureMaker"),
        .testTarget(
            name: "PalimpsestTests",
            dependencies: ["Palimpsest"],
            exclude: ["Fixtures"]
        ),
        .testTarget(
            name: "PalimpsestKitTests",
            dependencies: ["PalimpsestKit", "Palimpsest"]
        ),
    ]
)
