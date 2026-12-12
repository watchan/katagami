// swift-tools-version:5.10
import PackageDescription
let fast: [SwiftSetting] = [.unsafeFlags(["-Ounchecked"], .when(configuration: .release))]
let package = Package(
    name: "Katagami",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "KatagamiCore", swiftSettings: fast),
        .executableTarget(name: "Katagami", dependencies: ["KatagamiCore"]),
        .executableTarget(name: "katacheck", dependencies: ["KatagamiCore"]),
    ]
)
