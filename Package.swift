// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Cove",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "Cove", targets: ["Cove"]),
        .executable(name: "cove-clipd", targets: ["CoveClipd"]),
    ],
    targets: [
        .executableTarget(name: "Cove", dependencies: ["CoveClipboard"]),
        .executableTarget(name: "CoveClipd", dependencies: ["CoveClipboard"]),
        .target(name: "CoveClipboard"),
        .testTarget(name: "CoveTests", dependencies: ["Cove", "CoveClipboard"]),
    ]
)
