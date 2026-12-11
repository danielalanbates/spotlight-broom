// swift-tools-version:5.10
// Copyright (c) 2026 Daniel Bates, BatesAI (https://batesai.org). All rights reserved.
// Licensed under the PolyForm Noncommercial 1.0.0 license plus the BatesAI Commercial Use Addendum. See LICENSE.
import PackageDescription

let package = Package(
    name: "SpotlightBroom",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "SpotlightBroom", targets: ["SpotlightBroom"]),
        .library(name: "BroomCore", targets: ["BroomCore"]),
    ],
    targets: [
        .target(name: "BroomCore", path: "Sources/BroomCore"),
        .executableTarget(name: "SpotlightBroom", dependencies: ["BroomCore"], path: "Sources/SpotlightBroom"),
        .testTarget(name: "BroomCoreTests", dependencies: ["BroomCore"], path: "Tests/BroomCoreTests"),
    ]
)
