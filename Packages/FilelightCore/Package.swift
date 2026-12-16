// swift-tools-version: 6.0
// SPDX-License-Identifier: GPL-2.0-only OR GPL-3.0-only OR LicenseRef-KDE-Accepted-GPL
// SPDX-FileCopyrightText: 2026 Filelight for macOS contributors

import PackageDescription

let package = Package(
    name: "FilelightCore",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "FilelightCore", targets: ["FilelightCore"]),
    ],
    targets: [
        .target(
            name: "FilelightCore",
            swiftSettings: [
                .enableUpcomingFeature("ExistentialAny"),
            ]
        ),
        .executableTarget(
            name: "filelight-bench",
            dependencies: ["FilelightCore"],
            path: "Sources/filelight-bench"
        ),
        .testTarget(
            name: "FilelightCoreTests",
            dependencies: ["FilelightCore"],
            exclude: ["Fixtures"] // read from the source tree via #filePath
        ),
    ]
)
