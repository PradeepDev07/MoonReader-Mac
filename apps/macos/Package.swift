// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "MoonReader",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "MoonReader", targets: ["MoonReader"])
    ],
    targets: [
        .executableTarget(name: "MoonReader"),
        .testTarget(name: "MoonReaderTests", dependencies: ["MoonReader"])
    ]
)
