// swift-tools-version: 5.9
// SPDX-License-Identifier: GPL-3.0-or-later

import PackageDescription

let package = Package(
    name: "Palimpsest",
    platforms: [.macOS(.v13), .iOS(.v16)],
    products: [
        .library(name: "Palimpsest", targets: ["Palimpsest"]),
    ],
    targets: [
        .target(name: "Palimpsest"),
        // Writes the test fixtures byte by byte, without Palimpsest's own writer.
        .executableTarget(name: "palimpsest-fixtures", path: "Tests/FixtureMaker"),
        .testTarget(
            name: "PalimpsestTests",
            dependencies: ["Palimpsest"],
            exclude: ["Fixtures"]
        ),
    ]
)
