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
        #expect(kinds.count == 55)
        #expect(Set(kinds.map(\.name)).count == 55)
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

    @Test func filterControlsConvertToCoreImageUnits() throws {
        func filter(_ name: String) throws -> VideoFilter {
            VideoFilter(try #require(kinds.first { $0.name == name }))
        }
        let bounds = CGRect(x: 10, y: 20, width: 120, height: 240)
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
        editor.filters[0].enabled = false
        try await waitForRed(true)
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
        editor.cropping = true
        editor.crop = Crop(x: 0, y: 0, width: 0.5, height: 1)
        try await eventually("crop adjustment during playback") {
            editor.playing && !editor.previewIncludesCrop && editor.openingFrame?.width == 80
        }
        editor.cropping = false
        try await eventually("cropped loop still") {
            editor.playing && editor.previewIncludesCrop && editor.openingFrame?.width == editor.width
        }
        editor.filters.removeAll()
        try await eventually("native playback restored") {
            editor.playing && editor.player.timeControlStatus == .playing
                && editor.player.currentItem != nil && editor.player.currentItem?.videoComposition == nil
        }
    }
}
