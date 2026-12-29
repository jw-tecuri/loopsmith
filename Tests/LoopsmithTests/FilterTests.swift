import AVFoundation
import CoreImage
import ImageIO
import Testing
@testable import LoopsmithCore
@testable import Loopsmith

struct FilterTests {
    private let kinds = VideoFilter.groups.flatMap(\.filters)

    @MainActor @Test func duplicateTitlesFollowStackOrderIncludingDisabledFilters() throws {
        let blur = try #require(kinds.first { $0.title == "Gaussian Blur" })
        let invert = try #require(kinds.first { $0.title == "Invert" })
        var filters = [VideoFilter(blur), VideoFilter(invert), VideoFilter(blur), VideoFilter(blur)]
        filters[0].enabled = false
        let firstID = filters[0].id
        let rows = FilterControls.rows(for: filters)
        #expect(rows.map(\.title) == ["Gaussian Blur", "Invert", "Gaussian Blur (2)", "Gaussian Blur (3)"])
        filters.swapAt(0, 3)
        let moved = FilterControls.rows(for: filters)
        #expect(moved.last?.filter.id == firstID)
        #expect(moved.last?.title == "Gaussian Blur (3)")
        filters.removeFirst()
        #expect(FilterControls.rows(for: filters).map(\.title) == ["Invert", "Gaussian Blur", "Gaussian Blur (2)"])
        filters.remove(at: 1)
        #expect(FilterControls.rows(for: filters).last?.title == "Gaussian Blur")
    }

    @Test func filterSlidersRepresentDefaultsAndEndpoints() {
        for parameter in kinds.flatMap(\.parameters) {
            guard case let .slider(range, initial) = parameter.control else { continue }
            #expect(range.lowerBound < range.upperBound)
            #expect(range.contains(initial))
            for value in [range.lowerBound, initial, range.upperBound] {
                #expect(parameter.roundedValue(value) == value)
            }
            if range.lowerBound < 0 {
                #expect(parameter.roundedValue(-0.00001).sign == .plus)
            }
        }
    }

    @Test func catalogRendersAtOutputSize() throws {
        #expect(kinds.count == 57)
        #expect(Set(kinds.map(\.name)).count == kinds.count)
        let input = CIImage(color: CIColor(red: 0.3, green: 0.5, blue: 0.8))
            .cropped(to: CGRect(x: 0, y: 0, width: 120, height: 90))
        for kind in kinds {
            let effect = try #require(CIFilter(name: kind.name))
            #expect(!kind.help.isEmpty)
            #expect(Set(kind.parameters.map(\.key)).count == kind.parameters.count)
            for key in VideoFilter(kind).inputs(in: input.extent).keys {
                #expect(effect.inputKeys.contains(key), "\(kind.name) does not support \(key)")
            }
            let render = try #require(FilterRender(filters: [VideoFilter(kind)], width: 73, height: 51,
                                                   crop: Crop(x: 0.2, y: 0.1, width: 0.6, height: 0.5)))
            let output = render.render(input)
            #expect(output.extent == CGRect(x: 0, y: 0, width: 73, height: 51))
            #expect(FilterRender.context.createCGImage(output, from: output.extent) != nil)
            #expect(render.render(input, editingCrop: true).extent == input.extent)
        }
    }

    @Test func lightAndColorDefaultsPreserveSourceColors() throws {
        let group = try #require(VideoFilter.groups.first { $0.title == "Light & Color" })
        var bytes = [UInt8]()
        for i in 0...255 {
            let v = UInt8(i)
            bytes += [v, v, v, 255, v, 255 - v, v &* 7, 255]
        }
        let source = CIImage(bitmapData: Data(bytes), bytesPerRow: 256 * 4,
                             size: CGSize(width: 256, height: 2), format: .RGBA8, colorSpace: FilterRender.space)
        for kind in group.filters {
            let result = VideoFilter(kind).apply(to: source)
            var rendered = [UInt8](repeating: 0, count: bytes.count)
            FilterRender.context.render(result, toBitmap: &rendered, rowBytes: 256 * 4,
                                        bounds: source.extent, format: .RGBA8, colorSpace: FilterRender.space)
            let delta = zip(bytes, rendered).map { abs(Int($0) - Int($1)) }.max() ?? 0
            #expect(delta <= 1, "\(kind.title) changed a channel by \(delta)")
        }
    }

    @Test(arguments: ["CILineOverlay", "CIEdgeWork"])
    func drawingEffectsProduceOpaqueDarkAndLightPixels(name: String) throws {
        let filter = VideoFilter(try #require(kinds.first { $0.name == name }))
        let bounds = CGRect(x: 0, y: 0, width: 160, height: 90)
        let pattern = try #require(CIFilter(name: "CICheckerboardGenerator",
                                            parameters: ["inputWidth": 13])?.outputImage).cropped(to: bounds)
        let image = try #require(FilterRender.context.createCGImage(pattern, from: bounds))
        let renderer = try FrameRenderer(crop: Crop(), width: 160, height: 90, grayscale: false, filters: [filter])
        let pixels = try renderer.pixels(image)
        let offsets = stride(from: 0, to: pixels.count, by: 4)
        #expect(offsets.contains { pixels[$0] < 100 })
        #expect(offsets.contains { pixels[$0] > 240 })
        let drawing = filter.apply(to: pattern)
        var alpha = [UInt8](repeating: 0, count: 160 * 90)
        FilterRender.context.render(drawing, toBitmap: &alpha, rowBytes: 160, bounds: bounds,
                                    format: .A8, colorSpace: nil)
        #expect(alpha.allSatisfy { $0 == 255 })
    }

    @Test func filterControlsConvertToCoreImageUnits() throws {
        func filter(_ name: String) throws -> VideoFilter {
            VideoFilter(try #require(kinds.first { $0.name == name }))
        }
        let bounds = CGRect(x: 10, y: 20, width: 120, height: 240)
        var box = try filter("CIBoxBlur")
        box.values["inputBoxRadius"] = 1
        #expect(box.inputs(in: bounds)["inputRadius"] as? Double == 3)

        var tunnel = try filter("CILightTunnel")
        tunnel.values = ["inputRotation": 90, "inputRadiusPercent": 25]
        let inputs = tunnel.inputs(in: bounds)
        #expect((inputs["inputCenter"] as? CIVector)?.cgPointValue == CGPoint(x: 70, y: 140))
        #expect(inputs["inputRadius"] as? CGFloat == 30)
        #expect(inputs["inputRotation"] as? Double == Double.pi / 2)

        var color = try filter("CITemperatureAndTint")
        color.values = ["inputTemperature": 7200, "inputTint": -10]
        let neutral = color.inputs(in: bounds)["inputNeutral"] as? CIVector
        #expect(neutral?.cgPointValue == CGPoint(x: 7200, y: -10))

        var curve = try filter("CIToneCurve")
        curve.values = ["inputPoint1": -1, "inputPoint2": 0.6, "inputPoint3": 2]
        let points = curve.inputs(in: bounds)
        #expect((points["inputPoint1"] as? CIVector)?.cgPointValue == CGPoint(x: 0.25, y: 0))
        #expect((points["inputPoint2"] as? CIVector)?.cgPointValue == CGPoint(x: 0.5, y: 0.6))
        #expect((points["inputPoint3"] as? CIVector)?.cgPointValue == CGPoint(x: 0.75, y: 1))
    }

    @Test func unboundedPlaybackFrameUsesVideoDimensionsBeforeCropping() throws {
        let invert = VideoFilter(try #require(kinds.first { $0.title == "Invert" }))
        let render = try #require(FilterRender(filters: [invert], width: 40, height: 30,
                                               crop: Crop(x: 0.5, y: 0, width: 0.5, height: 1)))
        let source = CIImage(color: .red)
        #expect(source.extent.isInfinite)
        let size = CGSize(width: 160, height: 90)
        let output = render.render(source, sourceSize: size)
        #expect(output.extent == CGRect(x: 0, y: 0, width: 40, height: 30))
        let editing = render.render(source, editingCrop: true, sourceSize: size)
        #expect(editing.extent == CGRect(origin: .zero, size: size))
        let image = try #require(FilterRender.context.createCGImage(editing, from: editing.extent))
        let pixels = try rgbaBytes(image)
        #expect(pixels[0] == 255 && pixels[1] == 0)
        #expect(pixels[120 * 4] == 0 && pixels[120 * 4 + 1] == 255)
        #expect(render.render(CIImage.empty()).extent.isEmpty)
    }

    @Test func stackOrderBypassAndFilteredPalette() throws {
        let input = CIImage(color: .red).cropped(to: CGRect(x: 0, y: 0, width: 64, height: 40))
        let image = try #require(FilterRender.context.createCGImage(input, from: input.extent))
        let invert = VideoFilter(try #require(kinds.first { $0.title == "Invert" }))
        let maximum = VideoFilter(try #require(kinds.first { $0.title == "Maximum Channel" }))
        func renderer(_ filters: [VideoFilter]) throws -> FrameRenderer {
            try FrameRenderer(crop: Crop(), width: 192, height: 120, grayscale: false, filters: filters)
        }
        let white = try renderer([invert, maximum])
        #expect(try white.pixels(image).first == 255)
        #expect(try white.paletteSample(image).first == 255)
        #expect(try renderer([maximum, invert]).pixels(image).first == 0)
        var disabled = invert
        disabled.enabled = false
        #expect(try renderer([disabled]).pixels(image).elementsEqual(renderer([]).pixels(image)))
    }

    @Test func filteredExportCropsBeforeEffectsAndQuantization() async throws {
        let helper = ExportTests()
        let folder = try helper.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let info = try await VideoInfo.load(helper.fixture(in: folder))
        let invert = VideoFilter(try #require(kinds.first { $0.title == "Invert" }))
        for (i, format) in [OutputFormat.gif, .apng, .apng, .webp, .gif].enumerated() {
            var settings = ExportSettings(start: 0, end: 0.2, fps: 10, width: 60, height: 18,
                                          crop: Crop(x: 0, y: 0, width: 1, height: 0.5),
                                          format: format, colors: 16, webpLossless: true,
                                          colorMode: i == 4 ? .automatic : .custom, reduceAPNGColors: i == 2)
            settings.filters = [invert]
            let url = folder.appendingPathComponent("test-\(i).\(format.fileExtension)")
            try await AnimationExporter().export(info: info, settings: settings, to: url) { _ in }
            let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
            let frame = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
            let pixel = try rgbaBytes(frame)
            // The compressed fixture isn't pure red. Core Image inverts linear
            // values, so compare cyan dominance rather than expecting zero red.
            #expect(pixel[0] < 165 && pixel[1] > 220 && pixel[2] > 220, "format \(i), \(pixel.prefix(4))")
        }
    }
}

extension EditorTests {
    private func firstPixel(_ output: AVPlayerItemVideoOutput, on item: AVPlayerItem) -> [UInt8]? {
        guard let buffer = output.copyPixelBuffer(forItemTime: item.currentTime(), itemTimeForDisplay: nil),
              CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA,
              CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        return Array(UnsafeRawBufferPointer(start: base, count: 4))
    }

    @Test func filterEditDuringScrubbingUsesFinalTargetAndResetsOnNewClip() async throws {
        let folder = try helper.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let editor = try await loaded(helper.fixture(in: folder))
        let kind = try #require(VideoFilter.groups.flatMap(\.filters).first { $0.title == "Invert" })
        editor.seek(1.7)
        editor.addFilter(kind)
        editor.seek(0.2)
        editor.seek(1.1)
        try await eventually("last scrubbed position with the new filter") {
            editor.seekID == nil && showing(editor, 1.1) && editor.player.currentItem?.videoComposition != nil
        }
        #expect(!editor.playing && editor.settings.filters == editor.filters)
        editor.load(try await helper.fixture(in: folder, rotated: true))
        await editor.importTask?.value
        #expect(editor.error == nil && editor.info?.height == 80)
        #expect(editor.filters.isEmpty && !editor.showingFilters && !editor.previewIncludesCrop)
        #expect(editor.player.currentItem?.videoComposition == nil)
    }

    @Test func controlEditsChangePausedAndPlayingPixelsWithoutReplacingTheItem() async throws {
        let folder = try helper.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let editor = try await loaded(helper.fixture(in: folder, frameCount: 80))
        let item = try #require(editor.player.currentItem)
        let layer = AVPlayerLayer(player: editor.player)
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ])
        item.add(output)
        defer { editor.pause(); item.remove(output) }
        try await show(editor, 0.4)
        editor.addFilter(try #require(VideoFilter.groups.flatMap(\.filters).first { $0.title == "Color Controls" }))
        func checkBrightness(_ value: Double) async throws {
            editor.filters[0].values["inputBrightness"] = value
            try await eventually("brightness \(value) on the visible frame") {
                guard layer.isReadyForDisplay, let pixel = firstPixel(output, on: item) else { return false }
                return value > 0 ? pixel[1] > 225 : pixel[2] < 30
            }
        }
        try await checkBrightness(1)
        try await checkBrightness(-1)
        #expect(!editor.playing && showing(editor, 0.4))
        editor.togglePlayback()
        try await eventually("playing with filters") { editor.player.timeControlStatus == .playing }
        try await checkBrightness(1)
        try await checkBrightness(-1)
        #expect(editor.playing && editor.player.rate > 0 && editor.player.currentItem === item)
    }

    @Test func openingFramesPreserveHDRTransferAndLeaveSDRAsImages() throws {
        let chart = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 63, height: 35))
        let view = PlayerView()
        defer { view.setOpeningFrame(nil) }
        for (name, transfer) in [(CGColorSpace.itur_2100_PQ, kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ),
                                 (CGColorSpace.itur_2100_HLG, kCVImageBufferTransferFunction_ITU_R_2100_HLG)] {
            let space = try #require(CGColorSpace(name: name))
            let frame = try #require(FilterRender.context.createCGImage(chart, from: chart.extent,
                                                                       format: .RGBAh, colorSpace: space))
            guard case .video(let sample) = OpeningFrame.make(frame, preview: nil) else {
                Issue.record("Expected an HDR video sample for \(name)")
                continue
            }
            view.setOpeningFrame(.video(sample))
            #expect(view.displayedSample === sample)
            let buffer = try #require(sample.imageBuffer)
            #expect(CVPixelBufferGetWidth(buffer) == 63)
            #expect(CVPixelBufferGetHeight(buffer) == 35)
            #expect(CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange)
            #expect(sample.sampleAttachments[0][.displayImmediately] as? Bool == true)
            let tag = CVBufferCopyAttachment(buffer, kCVImageBufferTransferFunctionKey, nil)
            #expect(tag as? String == transfer as String)
        }
        let sdr = try #require(FilterRender.context.createCGImage(chart, from: chart.extent, format: .RGBA8,
                                                                 colorSpace: FilterRender.space))
        guard case .image(let frame) = OpeningFrame.make(sdr, preview: nil) else {
            Issue.record("Expected the original SDR image")
            return
        }
        view.setOpeningFrame(.image(frame))
        #expect(view.displayedSample == nil)
        #expect(frame === sdr)
    }

    @Test func hdrPlaybackRetainsAssetCompositionColorSettings() async throws {
        let folder = try helper.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = try await helper.fixture(in: folder)
        let info = try await VideoInfo.load(url)
        #expect(!info.isHDR)
        let hdr = VideoInfo(url: url, duration: info.duration, width: info.width, height: info.height,
                            fps: info.fps, frameTimes: info.frameTimes, isHDR: true)
        let asset = AVURLAsset(url: url)
        let item = AVPlayerItem(asset: asset)
        let original = AVMutableVideoComposition(asset: asset, applyingCIFiltersWithHandler: { request in
            request.finish(with: request.sourceImage, context: FilterRender.context)
        })
        PlaybackFilters().configure(nil, asset: asset, info: hdr, pausedItem: item)
        let video = try #require(item.videoComposition)
        #expect(video.colorPrimaries == original.colorPrimaries)
        #expect(video.colorTransferFunction == original.colorTransferFunction)
        #expect(video.colorYCbCrMatrix == original.colorYCbCrMatrix)
    }

    @Test func filterChangesRefreshPausedPictureAndSurviveLoops() async throws {
        let folder = try helper.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let editor = try await loaded(helper.fixture(in: folder))
        let kinds = VideoFilter.groups.flatMap(\.filters)
        let item = try #require(editor.player.currentItem)
        let layer = AVPlayerLayer(player: editor.player)
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ])
        item.add(output)
        defer { editor.pause(); item.remove(output) }
        try await show(editor, 0.3)
        func checkColorTags(_ item: AVPlayerItem) throws {
            let video = try #require(item.videoComposition)
            #expect(video.colorPrimaries == AVVideoColorPrimaries_ITU_R_709_2)
            #expect(video.colorTransferFunction == (kCVImageBufferTransferFunction_sRGB as String))
            #expect(video.colorYCbCrMatrix == AVVideoYCbCrMatrix_ITU_R_709_2)
        }
        func waitForRed(_ red: Bool) async throws {
            var last: [UInt8] = []
            try await eventually("red channel high = \(red), last \(last), error \(editor.error ?? "none")") {
                guard layer.isReadyForDisplay, editor.seekID == nil,
                      let pixel = firstPixel(output, on: item) else { return false }
                last = pixel
                return red ? (pixel[2] > 200 && pixel[1] < 100) : (pixel[2] < 165 && pixel[1] > 220 && pixel[0] > 220)
            }
        }
        try await waitForRed(true)
        editor.addFilter(try #require(kinds.first { $0.title == "Invert" }))
        try await waitForRed(false)
        try checkColorTags(item)
        editor.filters[0].enabled = false
        try await waitForRed(true)
        try checkColorTags(item)
        #expect(!editor.playing && abs(editor.playhead - 0.3) < 0.001)
        editor.setStart(0.2); editor.setEnd(1.0)
        editor.togglePlayback()
        try await eventually("playing the original") { editor.player.timeControlStatus == .playing }
        editor.filters[0].enabled = true
        try await eventually(
            "a filtered loop replica, clock \(editor.player.currentTime().seconds), rate \(editor.player.rate), "
                + "same item \(item === editor.player.currentItem), ready \(layer.isReadyForDisplay), "
                + "compositions \(editor.player.items().map { $0.videoComposition != nil }), error \(editor.error ?? "none")"
        ) {
            editor.player.currentItem !== item && editor.player.currentItem?.videoComposition != nil
                && editor.player.timeControlStatus == .playing && layer.isReadyForDisplay
        }
        let first = try #require(editor.player.currentItem)
        try await eventually("a complete wrap with the effect still active") {
            editor.player.currentItem !== first && editor.player.currentItem?.videoComposition != nil
                && editor.player.timeControlStatus == .playing && layer.isReadyForDisplay
                && (0.25..<1.0).contains(editor.player.currentTime().seconds)
        }
        let replica = try #require(editor.player.currentItem)
        try checkColorTags(replica)
        editor.cropping = true
        editor.crop = Crop(x: 0, y: 0, width: 0.5, height: 1)
        try await eventually("crop adjustment during playback") {
            guard case .image(let image) = editor.openingFrame else { return false }
            return editor.playing && !editor.previewIncludesCrop && image.width == 80
        }
        editor.cropping = false
        try await eventually("cropped loop still") {
            guard case .image(let image) = editor.openingFrame else { return false }
            return editor.playing && editor.previewIncludesCrop && image.width == editor.width
        }
        editor.filters.removeAll()
        try await eventually("native playback restored") {
            editor.playing && editor.player.timeControlStatus == .playing
                && editor.player.currentItem != nil && editor.player.currentItem?.videoComposition == nil
        }
    }

    @Test func shortFilteredLoopsKeepDeliveringFramesWithBoundedLookahead() async throws {
        let folder = try helper.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let editor = try await loaded(helper.fixture(in: folder))
        let player = editor.player
        let layer = AVPlayerLayer(player: player)
        defer { editor.pause() }
        editor.setStart(0.2)
        editor.setEnd(0.8)
        try await show(editor, 0.3)
        editor.addFilter(try #require(VideoFilter.groups.flatMap(\.filters).first { $0.title == "Invert" }))
        try await eventually("paused filter") { editor.previewIncludesCrop && layer.isReadyForDisplay }
        editor.togglePlayback()
        for pass in 1...4 {
            var items: [AVPlayerItem] = []
            try await eventually("prepare successor \(pass)") {
                items = player.items()
                return items.count >= 2
            }
            try #require(items.count == 2)
            let next = items[1]
            #expect(next.videoComposition != nil)
            #expect(abs(next.forwardPlaybackEndTime.seconds - 0.8) < VideoInfo.timeTolerance)
            let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
            ])
            next.add(output)
            defer { next.remove(output) }
            var first: CMTime?
            try await eventually("two filtered pictures on pass \(pass)") {
                guard player.currentItem === next, layer.isReadyForDisplay else { return false }
                var time = CMTime.invalid
                guard output.copyPixelBuffer(forItemTime: next.currentTime(), itemTimeForDisplay: &time) != nil,
                      time.isNumeric else { return false }
                #expect(time.seconds >= 0.2 - VideoInfo.timeTolerance && time.seconds < 0.8)
                if let first { return time > first }
                first = time
                return false
            }
        }
    }

    @Test func switchingFiltersAfterEndPreservesTheCurrentPass() async throws {
        let folder = try helper.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let editor = try await loaded(helper.fixture(in: folder, frameCount: 80))
        let player = editor.player
        let layer = AVPlayerLayer(player: player)
        defer { editor.pause() }
        editor.setStart(0.5)
        editor.setEnd(1.5)
        let info = try #require(editor.info)
        try await show(editor, 4)
        editor.togglePlayback()
        try await eventually("playing beyond End") { player.currentTime().seconds > 4.1 }
        let invert = try #require(VideoFilter.groups.flatMap(\.filters).first { $0.name == "CIColorInvert" })
        for enabled in [true, false] {
            let previous = try #require(player.currentItem)
            let position = player.currentTime().seconds
            if enabled { editor.addFilter(invert) } else { editor.filters.removeAll() }
            try await eventually("replacement playing after End, filtered = \(enabled)") {
                guard let item = player.currentItem, item !== previous else { return false }
                return (item.videoComposition != nil) == enabled && layer.isReadyForDisplay
                    && player.timeControlStatus == .playing
            }
            let item = try #require(player.currentItem)
            let resumed = player.currentTime().seconds
            #expect(resumed >= position - info.frameInterval)
            #expect(abs(item.forwardPlaybackEndTime.seconds - info.duration) < VideoInfo.timeTolerance)
            try await eventually("replacement clock advancing") {
                player.currentItem === item && player.currentTime().seconds > resumed + 0.1
            }
        }
    }

    @Test func stalledFilterReplacementRecoversWhilePlaybackIsRequested() async throws {
        let folder = try helper.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let editor = try await loaded(helper.fixture(in: folder, frameCount: 80))
        let view = PlayerView(frame: NSRect(x: 0, y: 0, width: 320, height: 180))
        view.layout()
        view.playerLayer.player = editor.player
        editor.playerView = view
        defer { editor.pause(); view.clearHeldFrame() }
        editor.togglePlayback()
        try await eventually("playing before filter change") {
            view.playerLayer.isReadyForDisplay && editor.player.currentTime().seconds > 0.1
        }
        editor.addFilter(try #require(VideoFilter.groups.flatMap(\.filters).first { $0.title == "Invert" }))
        try await eventually("filtered replacement") { editor.player.currentItem?.videoComposition != nil }
        // Stop only the underlying clock to simulate a stall. A user pause
        // invalidates the session and must never trigger automatic recovery.
        editor.player.pause()
        let stalled = try #require(editor.player.currentItem)
        let position = stalled.currentTime().seconds
        try await eventually("playing after one replacement retry") {
            editor.player.currentItem !== stalled && editor.player.currentItem?.videoComposition != nil
                && view.playerLayer.isReadyForDisplay && editor.player.currentTime().seconds > position + 0.1
        }
        editor.filters.removeAll()
        try await eventually("returned to native playback") { editor.player.currentItem?.videoComposition == nil }
        editor.pause()
        let paused = editor.player.currentItem
        try await Task.sleep(for: .seconds(2))
        #expect(editor.player.currentItem === paused)
        #expect(!editor.playing && editor.player.rate == 0)
    }

    @Test func removingLastFilterDuringLoopKeepsVideoMoving() async throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let editor = try await loaded(root.appendingPathComponent("test-media/comic.mp4"))
        try #require(editor.info != nil)
        let view = PlayerView(frame: NSRect(x: 0, y: 0, width: 640, height: 360))
        editor.playerView = view
        let layer = view.playerLayer
        layer.player = editor.player
        defer { editor.pause(); view.clearHeldFrame() }
        let player = editor.player
        let kinds = VideoFilter.groups.flatMap(\.filters)
        let blur = try #require(kinds.first { $0.title == "Gaussian Blur" })
        let invert = try #require(kinds.first { $0.title == "Invert" })
        editor.setStart(0.2)
        editor.setEnd(0.7)
        editor.addFilter(blur)
        editor.addFilter(invert)
        func state() -> String {
            "clock \(player.currentTime().seconds), rate \(player.rate), ready \(layer.isReadyForDisplay), "
                + "error \(editor.error ?? "none")"
        }
        try await eventually("paused filters \(state())") { layer.isReadyForDisplay && editor.previewIncludesCrop }
        editor.togglePlayback()
        for i in 0..<3 {
            try await eventually("filtered loop \(i) \(state())") {
                player.currentItem?.videoComposition != nil && player.timeControlStatus == .playing
                    && player.currentTime().seconds >= 0.48 && layer.isReadyForDisplay
            }
            editor.filters.removeLast()
            try await Task.sleep(for: .milliseconds(50 + i * 64))
            editor.filters.removeAll()
            try await eventually("native playback \(i) \(state())") {
                !editor.previewIncludesCrop && player.currentItem != nil && player.currentItem?.videoComposition == nil
                    && player.timeControlStatus == .playing && layer.isReadyForDisplay
            }
            #expect(player.items().count <= 2)
            let item = player.currentItem
            try await eventually("native wrap \(i) \(state())") {
                player.currentItem !== item && player.currentItem != nil && player.currentItem?.videoComposition == nil
                    && player.timeControlStatus == .playing && layer.isReadyForDisplay && player.currentTime().seconds > 0.32
            }
            if i < 2 {
                editor.addFilter(blur)
                editor.addFilter(invert)
            }
        }
        editor.pause()
        try await eventually("pause after removal") { editor.seekID == nil && !editor.playing }
        let paused = player.currentTime()
        let pausedItem = player.currentItem
        editor.togglePlayback()
        try await eventually("resume after removal \(state())") {
            player.timeControlStatus == .playing && layer.isReadyForDisplay
                && (player.currentItem !== pausedItem || player.currentTime().seconds > paused.seconds + 0.02)
        }
    }

    @Test func togglingExposureKeepsThePlayingItemAndRestoresSourcePixels() async throws {
        let folder = try helper.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let editor = try await loaded(helper.fixture(in: folder, frameCount: 100))
        let player = editor.player
        let item = try #require(player.currentItem)
        let layer = AVPlayerLayer(player: player)
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ])
        item.add(output)
        defer { editor.pause(); item.remove(output) }
        try await show(editor, 0.3)
        editor.width = 160
        editor.updateWidth()
        let exposure = try #require(VideoFilter.groups.flatMap(\.filters).first { $0.name == "CIExposureAdjust" })
        editor.addFilter(exposure)
        editor.filters[0].values["inputEV"] = -4
        try await eventually("darkened paused frame") {
            guard layer.isReadyForDisplay, let pixel = firstPixel(output, on: item) else { return false }
            return (20...120).contains(pixel[2])
        }
        let composition = try #require(item.videoComposition)
        editor.togglePlayback()
        try await eventually("playing with Exposure") { player.timeControlStatus == .playing }
        for enabled in [false, true, false] {
            let time = player.currentTime().seconds
            editor.filters[0].enabled = enabled
            try await eventually("Exposure enabled = \(enabled), clock \(player.currentTime().seconds)") {
                guard player.currentItem === item, layer.isReadyForDisplay,
                      player.currentTime().seconds > time + 0.1,
                      let pixel = firstPixel(output, on: item) else { return false }
                return enabled ? (20...120).contains(pixel[2]) : pixel[2] > 200
            }
            #expect(item.videoComposition === composition)
            #expect(editor.previewIncludesCrop)
        }
    }
}
