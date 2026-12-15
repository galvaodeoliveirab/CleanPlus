// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "Atualizador",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "Atualizador", path: "Sources/Atualizador")
    ]
)
