// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Jarvis",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "Jarvis", path: "Sources/Jarvis"),
        .testTarget(name: "JarvisTests", dependencies: ["Jarvis"], path: "Tests"),
    ]
)
