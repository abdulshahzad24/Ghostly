// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Ghostly",
    platforms: [.macOS("27.0")],
    targets: [
        .target(name: "ClipShelfKit", path: "Sources/ClipShelfKit"),
        .target(name: "DropHopKit", path: "Sources/DropHopKit"),
        .executableTarget(name: "Ghostly", dependencies: ["ClipShelfKit", "DropHopKit"], path: "Sources/Ghostly"),
    ]
)
