import AppKit
import AVFoundation
import CoreImage
import ImageIO
import Testing
@testable import LoopsmithCore
@testable import Loopsmith

func artwork(_ color: CIColor) throws -> VideoOverlay {
    let image = CIImage(color: color).cropped(to: CGRect(x: 0, y: 0, width: 64, height: 64))
    return VideoOverlay(image: try #require(FilterRender.context.createCGImage(image, from: image.extent)), extent: 2)
}

struct OverlayTests {
    @Test func fadesUseSourceTimeAndExclusiveEnd() throws {
        var art = try artwork(.red)
        art.start = 0.3
        art.end = 1.3
        art.opacity = 0.8
        #expect(art.alpha(at: 0.3.nextDown) == 0.8)
        #expect(art.alpha(at: 1.3.nextDown) == 0)
        art.fadeIn = 0.4
        art.fadeOut = 0.2
        #expect(abs(art.alpha(at: 0.5) - 0.4) < 0.001)
        #expect(abs(art.alpha(at: 1.2) - 0.4) < 0.001)
        art.enabled = false
        #expect(art.alpha(at: 0.8) == 0)
    }

    @Test func artworkBudgetCountsSharedAndReplacedBitmapsOnce() throws {
        let original = OverlayLayer(artwork: try artwork(.red), name: "Original")
        let bytes = original.artwork.image.bytesPerRow * original.artwork.image.height
        var copy = original
        copy.id = UUID()
        #expect(copy.fits(in: [original], byteLimit: bytes))
        #expect(!copy.fits(in: [original], byteLimit: bytes - 1))
        var edit = copy
        edit.artwork = try artwork(.blue)
        #expect(edit.fits(in: [copy], byteLimit: bytes))
        #expect(!edit.fits(in: [original, copy], byteLimit: bytes))
        #expect(edit.fits(in: [original, copy], byteLimit: 2 * bytes))
    }

    @Test func placementBlendsAndTransparency() throws {
        let base = try artwork(.blue)
        let back = try artwork(.green)
        var front = try artwork(.red)
        front.extent = 0.4
        front.center = CGPoint(x: 0.25, y: 0.25)
        front.degrees = 45
        func sample(_ art: VideoOverlay) throws -> [UInt8] {
            let renderer = try FrameRenderer(crop: Crop(), width: 64, height: 64, grayscale: false, overlays: [back, art])
            return try renderer.pixels(base.image)
        }
        let offset = (16 * 64 + 16) * 4
        let image = try sample(front)
        #expect(image[offset] == 255 && image[offset + 1] == 0)
        #expect(image[1] == 255)
        front.opacity = 0.5
        let mixed = try sample(front)
        #expect(mixed[offset] > 120 && mixed[offset + 1] > 120)
        for blend in VideoOverlay.Blend.allCases {
            front.blend = blend
            let bytes = try sample(front)
            #expect(bytes[1] == 255 && bytes[offset + 3] == 255)
        }
    }

    @Test func transparentImageImportsKeepAlpha() async throws {
        let folder = try ExportTests().directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("badge.png")
        let bounds = CGRect(x: 0, y: 0, width: 64, height: 64)
        let badge = CIImage(color: .red).cropped(to: bounds.insetBy(dx: 16, dy: 16))
            .composited(over: CIImage(color: .clear).cropped(to: bounds))
        try FilterRender.context.writePNGRepresentation(of: badge, to: url, format: .RGBA8, colorSpace: FilterRender.space)
        var layer = try await VideoOverlay.loadImage(url)
        #expect(!layer.hasAnimation)
        layer.extent = 1
        let renderer = try FrameRenderer(crop: Crop(), width: 64, height: 64, grayscale: false, overlays: [layer])
        let bytes = try renderer.pixels(artwork(.blue).image)
        #expect(bytes[2] == 255 && bytes[(32 * 64 + 32) * 4] == 255)
    }

    @Test func timedOverlaysReachEachEncoder() async throws {
        let helper = ExportTests()
        let folder = try helper.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let info = try await VideoInfo.load(helper.fixture(in: folder))
        var art = try artwork(.green)
        for (i, format) in [OutputFormat.gif, .apng, .apng, .webp, .gif, .webp].enumerated() {
            var settings = ExportSettings(start: 0.1, end: 0.4, fps: 10, width: 60, height: 36,
                                          crop: Crop(), format: format, colors: 16, webpLossless: i == 3,
                                          colorMode: i == 4 ? .automatic : .custom, loopType: .reverse,
                                          reduceAPNGColors: i == 2)
            if i == 2 {
                settings.loopType = .palindrome
                art.start = 0.2
                art.end = 0.3
            } else {
                art.start = 0.3
                art.end = 0.4
            }
            settings.overlays = [art]
            let url = folder.appendingPathComponent("overlay-\(i).\(format.fileExtension)")
            try await AnimationExporter().export(info: info, settings: settings, to: url) { _ in }
            let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
            for (n, index) in settings.frameIndices.enumerated() {
                let frame = try #require(CGImageSourceCreateImageAtIndex(source, n, nil))
                let bytes = try rgbaBytes(frame)
                // Palette reduction changes channel values. Check the dominant
                // color of the green overlay or the red upper half of the source.
                let visible = index == (i == 2 ? 1 : 2)
                let dominance = Int(bytes[1]) - Int(bytes[0])
                #expect(visible ? dominance > 150 : dominance < -150, "mode \(i) frame \(n) \(bytes.prefix(4))")
            }
        }
    }
}

extension EditorTests {
    @Test func overlayEditsReachPausedAndRunningVideo() async throws {
        let folder = try helper.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let editor = try await loaded(helper.fixture(in: folder, frameCount: 80))
        let item = try #require(editor.player.currentItem)
        let display = AVPlayerLayer(player: editor.player)
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ])
        item.add(output)
        defer { editor.pause(); item.remove(output) }
        try await show(editor, 0.4)
        let layer = OverlayLayer(artwork: try artwork(.green), name: "Green")
        editor.insertLayer(layer)
        func checkGreen(_ visible: Bool) async throws {
            try await eventually("overlay visibility \(visible)") {
                guard display.isReadyForDisplay, let pixel = firstPixel(output, on: item) else { return false }
                return visible ? pixel[1] > 225 : pixel[1] < 40
            }
        }
        try await checkGreen(true)
        editor.layers[0].customEnd = 0.4
        try await checkGreen(false)
        editor.togglePlayback()
        try await eventually("playing with overlays") { editor.player.timeControlStatus == .playing }
        editor.layers[0].customEnd = nil
        try await checkGreen(true)
        editor.layers[0].artwork.enabled = false
        try await checkGreen(false)
        #expect(editor.playing && editor.player.currentItem === item)
        editor.removeLayer(layer.id)
        #expect(editor.selectedLayer == nil && editor.settings.overlays.isEmpty)
    }

    @Test func captionsAndStickersRenderOnTransparentBackgrounds() throws {
        for text in ["Overlay", "🎉", "★"] {
            let image = try #require(Caption(text: text, outline: false).raster())
            let pixels = try rgbaBytes(image)
            #expect(pixels[3] == 0)
            #expect(pixels.contains { $0 > 200 })
        }
    }

    @Test func overlayImportBlocksExportAndRecoversAfterReadFailure() async throws {
        let folder = try helper.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let editor = try await loaded(helper.fixture(in: folder))
        let url = folder.appendingPathComponent("badge.png")
        let badge = CIImage(color: .red).cropped(to: CGRect(x: 0, y: 0, width: 32, height: 32))
        try FilterRender.context.writePNGRepresentation(of: badge, to: url, format: .RGBA8, colorSpace: FilterRender.space)
        #expect(editor.canExport)
        editor.importOverlayImage(url)
        #expect(editor.busy && !editor.canExport)
        editor.importOverlayImage(url)
        await editor.overlayImport?.value
        #expect(editor.canExport && editor.settings.overlays.count == 1)
        #expect(editor.sidebar == .overlays && editor.selectedLayer == editor.layers.first?.id)
        editor.importOverlayImage(folder.appendingPathComponent("missing.png"))
        await editor.overlayImport?.value
        #expect(editor.error != nil && editor.canExport && editor.layers.count == 1)
    }

    @Test func copiedLayersKeepTheirOrderArtworkAndTiming() async throws {
        let folder = try helper.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let editor = try await loaded(helper.fixture(in: folder))
        editor.addCaption(Caption(text: "★", outline: false, sticker: true))
        let original = try #require(editor.layers.first)
        editor.duplicateLayer(original)
        var copy = try #require(editor.layers.first)
        #expect(copy.id != original.id && copy.artwork.image === original.artwork.image)
        copy.caption?.text = "♥"
        copy.customStart = 0.4
        editor.updateLayer(copy)
        editor.setStart(0.2)
        let stack = editor.settings.overlays
        try #require(stack.count == 2)
        #expect(stack[0].image === original.artwork.image && stack[0].start == 0.2)
        #expect(stack[1].image !== original.artwork.image && stack[1].start == 0.4)
        #expect(stack[1].extent == original.artwork.extent && stack[1].end == editor.selectionEnd)
        editor.removeLayer(copy.id)
        editor.updateLayer(copy)
        #expect(editor.selectedLayer == original.id && editor.layers.count == 1)
    }

    @Test func overlayHandlesFollowZoomAndLeaveEmptySpaceForPanning() throws {
        let editor = Editor()
        let view = OverlayCanvas(frame: CGRect(x: 0, y: 0, width: 400, height: 400))
        view.image = CGRect(x: -200, y: -200, width: 800, height: 800)
        var art = try artwork(.green)
        art.extent = 0.1
        let layer = OverlayLayer(artwork: art, name: "Square")
        editor.layers = [layer]
        view.configure(editor, active: true)
        func drag(_ start: CGPoint, _ end: CGPoint) throws {
            view.mouseDown(with: try cropEvent(.leftMouseDown, at: start, in: view, flags: []))
            view.mouseDragged(with: try cropEvent(.leftMouseDragged, at: end, in: view, flags: []))
            view.mouseUp(with: try cropEvent(.leftMouseUp, at: end, in: view, flags: []))
        }
        try drag(CGPoint(x: 200, y: 200), CGPoint(x: 280, y: 200))
        #expect(editor.selectedLayer == layer.id)
        #expect(editor.layers[0].artwork.center == CGPoint(x: 0.6, y: 0.5))
        try drag(CGPoint(x: 320, y: 240), CGPoint(x: 360, y: 280))
        #expect(editor.layers[0].artwork.scale == 2)
        try drag(CGPoint(x: 280, y: 98), CGPoint(x: 382, y: 200))
        #expect(editor.layers[0].artwork.degrees == 90)
        #expect(view.hitTest(CGPoint(x: 5, y: 5)) == nil)
        editor.layers[0].artwork.scale = OverlayLayer.scaleRange.lowerBound
        try drag(CGPoint(x: 280, y: 200), CGPoint(x: 200, y: 200))
        #expect(editor.layers[0].artwork.center == CGPoint(x: 0.5, y: 0.5))
        #expect(editor.layers[0].artwork.scale == OverlayLayer.scaleRange.lowerBound)
    }
}
