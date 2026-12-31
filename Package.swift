// swift-tools-version: 6.2
import PackageDescription
import Foundation

let webpLibraries = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Vendor/libwebp/lib").path

let package = Package(
    name: "Loopsmith",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "Loopsmith", targets: ["Loopsmith"])],
    targets: [
        .target(name: "CWebP", publicHeadersPath: "include", linkerSettings: [
            .unsafeFlags(["\(webpLibraries)/libwebpmux.a", "\(webpLibraries)/libwebp.a", "\(webpLibraries)/libsharpyuv.a"])
        ]),
        // Test-only WebP decoding for verifying exports; the app never links it.
        .target(name: "CWebPTestSupport", dependencies: ["CWebP"], path: "Tests/CWebPTestSupport", linkerSettings: [
            .unsafeFlags(["\(webpLibraries)/libwebpdemux.a"])
        ]),
        .target(name: "LoopsmithCore", dependencies: ["CWebP"]),
        .executableTarget(name: "Loopsmith", dependencies: ["LoopsmithCore"]),
        // Media pipeline and editor-model tests; the editor is tested through the app target itself.
        .testTarget(name: "LoopsmithTests", dependencies: ["LoopsmithCore", "Loopsmith", "CWebP", "CWebPTestSupport"])
    ]
)
