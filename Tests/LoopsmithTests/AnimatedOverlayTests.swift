import Foundation
import ImageIO
import Testing
@testable import LoopsmithCore
@testable import Loopsmith

// Three 16×16 transparent frames with a red, green, then blue stripe.
// Encoded independently with Pillow. The delays are 30, 120 and 50 ms.
// The PNG and WebP use partial rectangles, exercising disposal and blending.
enum AnimatedBadge: String, CaseIterable, Sendable {
    case gif, png, webp

    func write(in folder: URL) throws -> URL {
        let encoded = switch self {
        case .gif:
            """
            R0lGODlhEAAQAIEAAAAAAP8AAAAAAAAAACH/C05FVFNDQVBFMi4wAwEBAAAh+QQJAwAAACwAAAAAEAAQAAAI
            NgADCBQIoKDBgwAGEkSIUGEAhg0VQjzocKLBihYTSsyI0WLHiR8hhmQ4MuLAjBpPctzokeXEgAAh+QQJDAAA
            ACwAAAAAEAAQAIEAAAAA/wAAAAAAAAAIOAABCBQYoGDBgQgRGjyYMOHCAA0dLoyocCJFghYvPryI0SBHABs5
            htSYkeJIkyUjnlSZsuFKAAEBACH5BAkFAAAALAAAAAAQABAAgQAAAAAA/wAAAAAAAAg2AAEIHEgwgEGDBBMK
            PIhQYUGGDh8ejDiQYQCKCyFitIgRAMeNGil+FBky4kiTJR2eVJlSIceAADs=
            """
        case .png:
            """
            iVBORw0KGgoAAAANSUhEUgAAABAAAAAQCAYAAAAf8/9hAAAACGFjVEwAAAADAAAAAbnqilYAAAAaZmNUTAAA
            AAAAAAAQAAAAEAAAAAAAAAAAAAMAZAAAW896bwAAACpJREFUeJxj/M/A8J8BDTCCEXGAiViFowbgBkwMFAKm
            UQMYRsOAgfIwAABgYAIgmRb8ZAAAABpmY1RMAAAAAQAAAAoAAAAQAAAAAAAAAAAAAwAZAADywkvGAAAAJGZk
            QVQAAAACeJxjZMAG/jP8RxdiYiASMI0qxAeY8MoyjHSFABjpAh5uH64qAAAAGmZjVEwAAAADAAAACgAAABAA
            AAAFAAAAAAABABQAABwb9F4AAAAjZmRBVAAAAAR4nGNkwAr+/0cXYWIgEjCNKsQHmPDKMox0hQAX6gIeMS2L
            BwAAAABJRU5ErkJggg==
            """
        case .webp:
            """
            UklGRrYAAABXRUJQVlA4WAoAAAASAAAADwAADwAAQU5JTQYAAAAAAAAAAQBBTk1GKAAAAAAAAAAAAAQAAA8A
            AB4AAANWUDhMDwAAAC8EwAMABxD9j/4HIqL/AQBBTk1GKgAAAAIAAAAAAAUAAA8AAHgAAAFWUDhMEQAAAC8F
            wAMQDzD/EfMfjPpE9D8AAEFOTUYoAAAABQAAAAAABAAADwAAMgAAAFZQOEwPAAAALwTAAwAHENH//gciov8B
            AA==
            """
        }
        let url = folder.appendingPathComponent("badge." + rawValue)
        let data = try #require(Data(base64Encoded: encoded, options: .ignoreUnknownCharacters))
        try data.write(to: url)
        return url
    }
}

extension OverlayTests {
    @Test(arguments: AnimatedBadge.allCases)
    func animatedImagesFollowSourceTimeAndFreezeIndependently(_ format: AnimatedBadge) async throws {
        let folder = try ExportTests().directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = try format.write(in: folder)
        var art = try await VideoOverlay.loadImage(url)
        try FileManager.default.removeItem(at: url)
        try #require(art.hasAnimation && art.animate)
        art.extent = 1
        art.start = 0.3
        art.end = 1
        let base = try artwork(.black).image
        func check(_ layer: VideoOverlay, _ time: Double, _ expected: Int?) throws {
            let renderer = try FrameRenderer(crop: Crop(), width: 16, height: 16, grayscale: false, overlays: [layer])
            let pixels = try renderer.pixels(base, at: time)
            for stripe in 0..<3 {
                let offset = (8 * 16 + 2 + stripe * 5) * 4
                #expect(pixels[offset + stripe] == (expected == stripe ? 255 : 0), "time \(time), stripe \(stripe)")
            }
        }
        try check(art, 0.29, nil)
        try check(art, 0.3, 0)
        try check(art, 0.329, 0)
        try check(art, 0.33, 1)
        try check(art, 0.449, 1)
        try check(art, 0.45, 2)
        try check(art, 0.5, 0)
        try check(art, 0.91, 0)
        try check(art, 1, nil)
        var copy = art
        copy.animate = false
        try check(copy, 0.45, 0)
        try check(art, 0.45, 2)
        copy.animate = true
        try check(copy, 0.36, 1)
        copy.image = base
        #expect(!copy.hasAnimation)
    }

    @Test(arguments: AnimatedBadge.allCases)
    func animatedArtworkChargesEveryFrameOnce(_ format: AnimatedBadge) async throws {
        let folder = try ExportTests().directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = try format.write(in: folder)
        let art = try await VideoOverlay.loadImage(url)
        let bytes = art.artworkBytes
        #expect(bytes >= 3 * 16 * 16 * 4)
        let exact = try await VideoOverlay.loadImage(url, byteLimit: bytes)
        #expect(exact.artworkBytes == bytes)
        await #expect(throws: LoopsmithError.self) {
            try await VideoOverlay.loadImage(url, byteLimit: bytes - 1)
        }
        let original = OverlayLayer(artwork: art, name: "Original")
        var copy = original
        copy.id = UUID()
        copy.artwork.animate = false
        #expect(copy.artwork.animation === art.animation)
        #expect(copy.fits(in: [original], byteLimit: bytes))
        #expect(OverlayLayer.availableBytes(in: [original, copy]) == 128 * 1024 * 1024 - bytes)
        #expect(!OverlayLayer(artwork: exact, name: "New").fits(in: [original, copy], byteLimit: 2 * bytes - 1))
    }

    @Test func truncatedAPNGDoesNotBecomeAStillOverlay() async throws {
        let folder = try ExportTests().directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = try AnimatedBadge.png.write(in: folder)
        let bytes = try Data(contentsOf: url)
        // The animation header and the first complete frame survive both cuts.
        for missing in [70, 100] {
            try bytes.dropLast(missing).write(to: url)
            await #expect(throws: LoopsmithError.self) { try await VideoOverlay.loadImage(url) }
        }
    }

    @Test func grayscaleAnimationFitsItsActualDecodedBudget() async throws {
        let folder = try ExportTests().directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("gray.png")
        let settings = ExportSettings(start: 0, end: 0.2, fps: 10, width: 256, height: 64,
                                      crop: Crop(), format: .apng, grayscale: true)
        let writer = try APNGWriter(url: url, settings: settings, palette: nil, allowKey: false)
        for value: UInt8 in [64, 192] {
            try writer.add(Array(repeating: value, count: settings.width * settings.height * 4), milliseconds: 100)
        }
        try writer.finish()
        let art = try await VideoOverlay.loadImage(url)
        try #require(art.hasAnimation)
        let exact = try await VideoOverlay.loadImage(url, byteLimit: art.artworkBytes)
        #expect(exact.artworkBytes == art.artworkBytes)
        await #expect(throws: LoopsmithError.self) {
            try await VideoOverlay.loadImage(url, byteLimit: art.artworkBytes - 1)
        }
    }

    @Test func cancelledImageDecodeDoesNotStartReading() async {
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await VideoOverlay.loadImage(URL(fileURLWithPath: "/missing.gif"))
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @Test func cancellationBetweenFramesStopsFurtherDecoding() async throws {
        let image = try artwork(.red).image
        let task = Task {
            var calls = 0
            do {
                _ = try OverlayAnimation(count: 4, byteLimit: VideoOverlay.artworkLimit) { _ in
                    calls += 1
                    if calls == 2 { withUnsafeCurrentTask { $0?.cancel() } }
                    return (image, 0.1)
                }
                Issue.record("A cancelled animation was returned.")
            } catch is CancellationError {
                #expect(calls == 2)
            }
        }
        try await task.value
    }

    @Test func animationLimitsStopBeforeUnneededFrames() throws {
        let image = try artwork(.red).image
        let bytes = image.bytesPerRow * image.height
        var decoded = 0
        func decode(_ count: Int) throws {
            _ = try OverlayAnimation(count: count, byteLimit: bytes) { _ in
                decoded += 1
                return (image, 0.1)
            }
        }
        #expect(throws: LoopsmithError.self) { try decode(ExportSettings.maximumFrameCount + 1) }
        #expect(decoded == 0)
        #expect(throws: LoopsmithError.self) { try decode(4) }
        #expect(decoded == 2)
    }

    @Test func animatedLayersRetraceSourceFramesInAllFormats() async throws {
        let helper = ExportTests()
        let folder = try helper.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let info = try await VideoInfo.load(helper.fixture(in: folder))
        let png = try AnimatedBadge.png.write(in: folder)
        let apng = folder.appendingPathComponent("badge.apng")
        try FileManager.default.moveItem(at: png, to: apng)
        var art = try await VideoOverlay.loadImage(apng)
        art.start = 0.1
        art.extent = 1
        for format in [OutputFormat.gif, .apng, .webp] {
            var settings = ExportSettings(start: 0.1, end: 0.5, fps: 10, width: 64, height: 64,
                                          crop: Crop(), format: format, colors: 16, webpLossless: true,
                                          loopType: .palindrome)
            settings.overlays = [art]
            let url = folder.appendingPathComponent("animated.\(format.fileExtension)")
            try await AnimationExporter().export(info: info, settings: settings, to: url) { _ in }
            let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
            #expect(CGImageSourceGetCount(source) == settings.frameIndices.count)
            for (output, index) in settings.frameIndices.enumerated() {
                let frame = try #require(CGImageSourceCreateImageAtIndex(source, output, nil))
                let bytes = try rgbaBytes(frame)
                // The center stripe is green at 100 ms and clear at the start of each cycle.
                let offset = (12 * 64 + 28) * 4
                let green = Int(bytes[offset + 1]) - Int(bytes[offset])
                #expect(index.isMultiple(of: 2) ? green < -150 : green > 150, "\(format) at \(output)")
            }
        }
    }
}

extension EditorTests {
    @Test func cancellingAnimatedImportPreservesSelectionAndAllowsRetry() async throws {
        let folder = try helper.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let editor = try await loaded(helper.fixture(in: folder))
        editor.addCaption()
        let previous = editor.selectedLayer
        let url = try AnimatedBadge.webp.write(in: folder)
        editor.importOverlayImage(url)
        let pending = try #require(editor.overlayImport)
        pending.cancel()
        await pending.value
        #expect(editor.layers.count == 1 && editor.selectedLayer == previous)
        #expect(editor.error == nil && editor.canExport && !editor.busy)
        editor.importOverlayImage(url)
        await editor.overlayImport?.value
        #expect(editor.layers.count == 2 && editor.layers.first?.artwork.hasAnimation == true)
        #expect(editor.canExport && editor.error == nil)
    }
}
