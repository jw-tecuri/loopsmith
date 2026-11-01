// swift-tools-version: 5.9
import PackageDescription
import Foundation

let webpLibraries = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Vendor/libwebp/lib").path

let package = Package(
    name: "Loopsmith",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "Loopsmith", targets: ["Loopsmith"])],
    targets: [
        .target(name: "CWebP", publicHeadersPath: "include", linkerSettings: [
            .unsafeFlags(["\(webpLibraries)/libwebpmux.a", "\(webpLibraries)/libwebpdemux.a", "\(webpLibraries)/libwebp.a", "\(webpLibraries)/libsharpyuv.a"])
        ]),
        .target(name: "LoopsmithCore", dependencies: ["CWebP"]),
        .executableTarget(name: "Loopsmith", dependencies: ["LoopsmithCore"]),
        .testTarget(name: "LoopsmithCoreTests", dependencies: ["LoopsmithCore"])
    ]
)
