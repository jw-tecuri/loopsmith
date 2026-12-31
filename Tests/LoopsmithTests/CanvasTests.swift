import AppKit
import CoreImage
import ImageIO
import Testing
@testable import Loopsmith
@testable import LoopsmithCore

extension EditorTests {
    @Test func canvasAspectMenuTracksSelectionAcrossBothMenus() throws {
        let button = AspectButton()
        let main = try #require(button.menu)
        let iPad = try #require(main.items.last?.submenu)
        let label = try #require(main.items.first)
        let options = main.items + iPad.items
        var selected: CropAspectPreset?
        button.selectPreset = { selected = $0 }
        for preset in CropAspectPreset.allCases {
            let menu = preset.isIPad ? iPad : main
            // The hidden pull-down title also reads “Free” initially.
            let index = try #require(menu.items.firstIndex { ($0.representedObject as? CropAspectPreset) == preset })
            #expect(!menu.items[index].isHidden)
            #expect(menu.items[index].title == preset.menuLabel)
            if button.preset != preset {
                menu.performActionForItem(at: index)
                #expect(selected == preset)
            }
            button.preset = preset
            #expect(label.title == preset.shortLabel)
            #expect(label.image != nil)
            #expect(options.filter { $0.state == .on } == [menu.items[index]])
        }
    }

    @Test func canvasGuideStaysOutsideThePictureAndFollowsZoom() throws {
        let view = PlayerView(frame: CGRect(x: 0, y: 0, width: 360, height: 200))
        view.showCanvasEdge = true
        view.outputRatio = 1
        func sample(_ x: Int) throws -> CGFloat {
            view.layout()
            let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: bitmap)
            let px = x * bitmap.pixelsWide / Int(view.bounds.width)
            let color = try #require(bitmap.colorAt(x: px, y: bitmap.pixelsHigh / 2)?.usingColorSpace(.sRGB))
            return color.redComponent
        }
        let outside = try sample(10)
        #expect(outside > 0)
        #expect(try sample(79) > outside)
        #expect(try sample(80) == 0)
        view.zoom.zoomIn()
        #expect(try sample(54) > outside)
        #expect(try sample(79) == 0)
        view.showCanvasEdge = false
        #expect(try sample(54) == 0)
    }

    @Test func canvasSizingAndPositionFollowTheCroppedPicture() {
        let editor = Editor()
        editor.info = VideoInfo(url: URL(fileURLWithPath: "/unused.mov"), duration: 1, width: 80, height: 48, fps: 10, frameTimes: [0])
        editor.setPixelCrop(.width, 60)
        #expect(editor.settings.canvas == nil)
        editor.chooseCanvasAspect(.square)
        #expect(!editor.cropping && editor.editingCanvas)
        #expect(editor.canvas == VideoCanvas(width: 60, height: 60, y: 6))
        #expect(editor.width == editor.height)
        #expect(!editor.canStepCanvas(.width, by: -1))
        editor.setCanvasPixel(.height, 100)
        #expect(editor.canvas == VideoCanvas(width: 100, height: 100, x: 20, y: 26))
        editor.setCanvasPixel(.x, 7)
        editor.setCanvasPixel(.width, 120)
        #expect(editor.canvas.x == 7 && editor.canvas.y == 36)
        editor.layout.vertical = .end
        editor.useCanvasSizeForOutput()
        #expect(editor.width == 120 && editor.height == 120 && editor.canvas.y == 72)
        editor.setCanvasPixel(.width, Int.max)
        editor.useCanvasSizeForOutput()
        #expect(editor.width == 4096 && editor.height == 4096)
        editor.layout = CanvasLayout()
        #expect(editor.renderCanvas == nil && editor.pixelCrop(.width) == 60)
        #expect(editor.width == 4096 && editor.height == 3277)
    }

    @Test func canvasDraggingKeepsTheOppositeEdgeAndSnapsToCenter() {
        let video = CGSize(width: 80, height: 48)
        let scale = CGSize(width: 2, height: 2)
        let layout = CanvasLayout().dragged(.topLeft, delta: CGPoint(x: -40, y: -64), scale: scale, video: video)
        #expect(layout.resolved(video) == VideoCanvas(width: 100, height: 80, x: 20, y: 32))
        let moved = layout.dragged(nil, delta: CGPoint(x: -18, y: -34), scale: scale, video: video)
        #expect(moved.resolved(video) == VideoCanvas(width: 100, height: 80, x: 10, y: 16))
        let clamped = moved.dragged(nil, delta: CGPoint(x: -400, y: 400), scale: scale, video: video)
        #expect(clamped.resolved(video) == VideoCanvas(width: 100, height: 80, x: 0, y: 32))
    }

    @Test func lockedCanvasCornersShrinkAlongEitherAxis() {
        let video = CGSize(width: 80, height: 48)
        let scale = CGSize(width: 1, height: 1)
        var layout = CanvasLayout()
        layout.choose(.square, video: video, original: 80.0 / 48)
        layout.set(.width, 120, video: video)
        for delta in [CGPoint(x: -10, y: 0), CGPoint(x: 0, y: -10)] {
            let next = layout.dragged(.bottomRight, delta: delta, scale: scale, video: video)
            #expect(next.resolved(video) == VideoCanvas(width: 110, height: 110, x: 20, y: 36))
        }
        let dragged = layout.dragged(nil, delta: CGPoint(x: 100, y: 0), scale: scale, video: video)
        #expect(dragged.horizontal == .end)
        var expanded = dragged
        expanded.set(.width, 300, video: video)
        #expect(expanded.resolved(video).x == 220)
    }

    @Test func canvasHandleTracksRefittingButStopsAfterZoomOrWindowResize() throws {
        for zoom in [true, false] {
            let editor = Editor()
            editor.info = VideoInfo(url: URL(fileURLWithPath: "/unused.mov"), duration: 1,
                                    width: 80, height: 48, fps: 10, frameTimes: [0])
            editor.setCanvasPixel(.height, 80)
            let view = PlayerView(frame: NSRect(x: 0, y: 0, width: 444, height: 244))
            let overlay = view.overlay
            overlay.canvasEditor = editor
            view.editingCanvas = true
            view.outputRatio = 1
            view.layout()
            let image = try #require(overlay.imageRect)
            let handle = CGPoint(x: image.maxX, y: image.midY)
            overlay.mouseDown(with: try cropEvent(.leftMouseDown, at: handle, in: overlay, flags: []))
            func drag(_ dx: Double) throws {
                let point = CGPoint(x: handle.x + dx, y: handle.y)
                overlay.mouseDragged(with: try cropEvent(.leftMouseDragged, at: point, in: overlay, flags: []))
            }
            try drag(50)
            #expect(editor.canvas.width == 100)
            view.outputRatio = editor.outputAspect
            view.layout()
            try drag(100)
            #expect(editor.canvas.width > 100)
            let before = editor.canvas
            if zoom { view.zoom.zoomIn() } else { view.setFrameSize(CGSize(width: 500, height: 300)) }
            view.layout()
            try drag(200)
            #expect(editor.canvas == before)
        }
    }

    @Test func canvasOnlyPlaybackAndReset() async throws {
        let folder = try helper.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let editor = try await loaded(helper.fixture(in: folder, frameCount: 80))
        editor.togglePlayback()
        defer { editor.pause() }
        try await eventually("source playback") { editor.playhead > 0 }
        editor.chooseCanvasAspect(.square)
        try await eventually("canvas playback") { editor.previewIncludesCrop && editor.player.rate > 0 }
        let before = editor.playhead
        editor.setCanvasPixel(.y, 10)
        try await eventually("moving video") { editor.playhead > before + 0.2 }
        editor.layout = CanvasLayout()
        try await eventually("native playback") { !editor.previewIncludesCrop && editor.player.rate > 0 }
        #expect(editor.playing)
    }
}

struct CanvasTests {
    @Test func movingVideoKeepsItsSizeAtFractionalOutputScales() {
        let video = CGSize(width: 79, height: 47)
        for offset in 0...21 {
            let canvas = VideoCanvas(width: 100, height: 68, x: offset, y: offset)
            let rect = canvas.videoRect(cropSize: video, output: CGSize(width: 50, height: 34))
            #expect(rect.size == CGSize(width: 40, height: 24))
            #expect(rect.maxX <= 50 && rect.maxY <= 34)
            #expect(canvas.videoRect(cropSize: video, output: CGSize(width: 1, height: 1)) == CGRect(x: 0, y: 0, width: 1, height: 1))
        }
    }

    @Test func canvasSamplesCachedOutputEvenBeyondThePlainVideoThreshold() {
        var settings = ExportSettings(start: 0, end: 3, fps: 30, width: 320, height: 320, crop: Crop())
        #expect(AnimationExporter.canReuseRenderedFrames(settings))
        #expect(!AnimationExporter.samplesRenderedFrames(settings))
        settings.canvas = VideoCanvas(width: 640, height: 640, y: 80)
        #expect(AnimationExporter.samplesRenderedFrames(settings))
    }

    @Test func invalidCanvasCannotClipTheCropOrReplaceAnExport() async throws {
        let helper = ExportTests()
        let folder = try helper.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let info = try await VideoInfo.load(helper.fixture(in: folder))
        let url = folder.appendingPathComponent("previous.gif")
        let previous = Data("previous".utf8)
        try previous.write(to: url)
        var settings = ExportSettings(start: 0, end: 1, fps: 10, width: 80, height: 80, crop: Crop())
        for offset in [-1, 33, Int.max] {
            settings.canvas = VideoCanvas(width: 80, height: 80, y: offset)
            do {
                try await AnimationExporter().export(info: info, settings: settings, to: url) { _ in }
                Issue.record("Accepted an invalid canvas offset")
            } catch LoopsmithError.invalidSettings { }
            #expect(try Data(contentsOf: url) == previous)
        }
    }

    @Test func anamorphicPlaybackUsesDisplayPixelsForCropAndCanvas() throws {
        let input = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 80, height: 48))
        let size = CGSize(width: 96, height: 48)
        let canvas = VideoCanvas(width: 120, height: 60, x: 12, y: 6)
        for crop in [Crop(), Crop(x: 0.25, width: 0.75)] {
            let renderer = try #require(FilterRender(filters: [], width: 120, height: 60, crop: crop, canvas: canvas))
            let preview = renderer.render(input, sourceSize: size)
            let frame = try #require(FilterRender.context.createCGImage(preview, from: preview.extent))
            let pixels = try rgbaBytes(frame)
            let white = (0..<120).filter { pixels[(30 * 120 + $0) * 4] > 128 }
            #expect(white == Array(12..<(crop.width == 1 ? 108 : 84)))
            #expect(renderer.render(input, editingCrop: true, sourceSize: size).extent.size == size)
        }
    }

    @Test func filtersStayInsideVideoAndCropEditingRestoresSourceCoordinates() throws {
        let input = CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: 80, height: 48))
        let invert = try #require(VideoFilter.groups.flatMap(\.filters).first { $0.title == "Invert" })
        let canvas = VideoCanvas(width: 80, height: 80, x: 6, y: 24,
                                 background: .init(red: 0, green: 255, blue: 0))
        let renderer = try #require(FilterRender(filters: [VideoFilter(invert)], width: 40, height: 40,
                                                crop: Crop(x: 0.25, width: 0.75), canvas: canvas))
        func bytes(_ image: CIImage) throws -> [UInt8] {
            let frame = try #require(FilterRender.context.createCGImage(image, from: image.extent))
            return try rgbaBytes(frame)
        }
        let preview = try bytes(renderer.render(input))
        #expect(Array(preview.prefix(4)) == [0, 255, 0, 255])
        #expect(preview[(40 * 20 + 20) * 4] == 255)
        let editing = renderer.render(input, editingCrop: true)
        #expect(editing.extent == input.extent)
        let source = try bytes(editing)
        #expect(source[(80 * 20 + 5) * 4] == 0)
        #expect(source[(80 * 20 + 25) * 4] == 255)
    }

    @Test func marginsAndArtworkSurviveAllEncoders() async throws {
        let helper = ExportTests()
        let folder = try helper.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let info = try await VideoInfo.load(helper.fixture(in: folder))
        let white = try #require(FilterRender.context.createCGImage(CIImage(color: .white),
            from: CGRect(x: 0, y: 0, width: 10, height: 10)))
        var layer = VideoOverlay(image: white, extent: 0.125)
        layer.center = CGPoint(x: 0.5, y: 0.125)
        for format in [OutputFormat.gif, .apng, .webp] {
            var settings = ExportSettings(start: 0, end: 0.4, fps: 10, width: 80, height: 80,
                crop: Crop(x: 0.25, width: 0.75), format: format, colors: 256, webpLossless: true)
            settings.canvas = VideoCanvas(width: 80, height: 80, x: 6, y: 24,
                                          background: .init(red: 0, green: 255, blue: 0))
            settings.overlays = [layer]
            let url = folder.appendingPathComponent("canvas.\(format.fileExtension)")
            try await AnimationExporter().export(info: info, settings: settings, to: url) { _ in }
            let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
            let frame = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
            let bytes = try rgbaBytes(frame)
            func pixel(_ x: Int, _ y: Int) -> [UInt8] {
                let i = (y * 80 + x) * 4
                return Array(bytes[i..<i+3])
            }
            #expect(pixel(40, 10).allSatisfy { $0 > 220 })
            #expect(pixel(40, 20)[1] > 220)
            #expect(pixel(40, 30)[0] > 220)
            #expect(pixel(40, 65)[2] > 220)
            #expect(pixel(70, 40)[1] > 220)
        }
    }
}
