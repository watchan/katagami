// swift-tools-version:5.10
// SPDX-License-Identifier: GPL-3.0-or-later
import PackageDescription
let fast: [SwiftSetting] = [.unsafeFlags(["-Ounchecked"], .when(configuration: .release))]
let package = Package(
    name: "Katagami",
    platforms: [.macOS(.v14)],
    products: [.library(name: "KatagamiCore", targets: ["KatagamiCore"])],
    targets: [
        .target(name: "KatagamiCore", swiftSettings: fast),
        .executableTarget(name: "Katagami", dependencies: ["KatagamiCore"]),
        .executableTarget(name: "katacheck", dependencies: ["KatagamiCore"]),
    ]
)
