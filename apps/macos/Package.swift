// swift-tools-version: 5.9
import Foundation
import PackageDescription

let packageDirectory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
let repositoryDirectory = packageDirectory.deletingLastPathComponent().deletingLastPathComponent()
let rustLibraryDirectory = repositoryDirectory.appendingPathComponent("target/debug").path

let package = Package(
    name: "MoonReader",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "MoonReader", targets: ["MoonReader"])
    ],
    targets: [
        .systemLibrary(
            name: "MoonReaderCoreFFI",
            path: "Sources/MoonReaderCoreFFI"
        ),
        .target(
            name: "MoonReaderCore",
            dependencies: ["MoonReaderCoreFFI"],
            linkerSettings: [
                .linkedLibrary("moonreader_core"),
                .unsafeFlags([
                    "-L\(rustLibraryDirectory)",
                    "-Xlinker", "-rpath",
                    "-Xlinker", rustLibraryDirectory
                ])
            ]
        ),
        .executableTarget(
            name: "MoonReader",
            dependencies: ["MoonReaderCore"]
        ),
        .testTarget(name: "MoonReaderTests", dependencies: ["MoonReader"])
    ]
)
