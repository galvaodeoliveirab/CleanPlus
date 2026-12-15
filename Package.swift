// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "CleanPlus",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "CleanPlus", path: "Sources/CleanPlus")
    ]
)
