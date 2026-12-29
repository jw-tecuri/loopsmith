import AppKit
import Foundation
import ImageIO
import Testing
@testable import LoopsmithCore
@testable import Loopsmith

struct CompressionTests {
    @MainActor @Test func defaultTicksMatchNativeThumbCenters() throws {
        try checkTicks(ExportSettings.webpQualityRange, step: 1,
                       defaults: [ExportSettings.defaultWebPQuality, ExportSettings.Compression().webpEffort])
        try checkTicks(-1...1, defaults: [-1, 0, 1])
        try checkTicks(0.25...4, defaults: [1])
        try checkTicks(0...2000, defaults: [150])
    }

    @MainActor private func checkTicks(_ range: ClosedRange<Double>, step: Double? = nil, defaults: [Double]) throws {
        let inset = DefaultValueSlider.measureThumbInset()
        for width: CGFloat in [193, 208] {
            // macOS 26 can reuse the previous knob geometry after resizing an
            // unattached slider. Give each width its own control from the start.
            let slider = NSSlider(frame: NSRect(x: 0, y: 0, width: width, height: 20))
            slider.minValue = range.lowerBound
            slider.maxValue = range.upperBound
            if let step {
                slider.numberOfTickMarks = Int(((range.upperBound - range.lowerBound) / step).rounded()) + 1
                slider.allowsTickMarkValuesOnly = true
            } else {
                slider.numberOfTickMarks = 7
                slider.allowsTickMarkValuesOnly = false
            }
            slider.frame = slider.frame(forAlignmentRect: NSRect(x: 0, y: 0, width: width, height: 20))
            let cell = try #require(slider.cell as? NSSliderCell)
            for value in defaults {
                slider.doubleValue = value
                let center = cell.knobRect(flipped: slider.isFlipped).midX - slider.alignmentRectInsets.left
                let tick = DefaultValueSlider.tickPosition(value: value, range: range, width: width, inset: inset)
                #expect(abs(center - tick) <= 0.5, "range \(range), width \(width), value \(value), center \(center), tick \(tick)")
            }
        }
    }

    @Test func ditheringLabelsFollowSliderStrength() {
        let labels = DitherMethod.allCases.map(\.strengthLabel)
        #expect(labels == ["Disabled", "Almost imperceptible", "Very subtle", "Subtle",
                           "Moderate", "Strong", "Very strong"])
        #expect(ExportSettings.defaultDither.strengthLabel == "Subtle")
    }

    @MainActor @Test func defaultDitherIsBayer3AtEveryPaletteSize() {
        let model = Editor()
        model.reduceAPNGColors = true
        for format in [OutputFormat.gif, .apng] {
            model.format = format
            for grayscale in [false, true] {
                model.grayscale = grayscale
                for count in model.settings.paletteChoices {
                    if grayscale && format == .apng { model.apngShades = count } else { model.colors = count }
                    let expected: DitherMethod = grayscale && count == 256 ? .none : .bayer3
                    #expect(model.settings.effectiveDither == expected)
                }
            }
        }
    }

    @MainActor @Test(arguments: DitherMethod.allCases)
    func grayscalePaletteSizesAndDitheringFollowTheFormat(method: DitherMethod) {
        let model = Editor()
        model.dither = method
        model.grayscale = true
        #expect(model.settings.colors == 256 && !model.settings.canAdjustPalette)
        #expect(model.settings.effectiveDither == .none)
        model.reduceAPNGColors = true
        for format in [OutputFormat.gif, .apng] {
            model.format = format
            if format == .apng {
                #expect(model.settings.paletteChoices == [16, 32, 64, 128])
                #expect(model.settings.defaultPaletteSize == 128 && model.settings.colors == 128)
            }
            for count in model.settings.paletteChoices where count < 256 {
                if format == .apng { model.apngShades = count } else { model.colors = count }
                #expect(model.settings.colors == count && model.settings.canAdjustPalette)
                #expect(model.settings.effectiveDither == method)
            }
        }
        model.grayscale = false
        #expect(model.settings.effectiveDither == method)
    }

    @MainActor @Test func reducedAPNGRemembersItsOwnShadeCount() {
        let model = Editor()
        model.format = .apng
        model.grayscale = true
        model.reduceAPNGColors = true
        model.apngShades = 32
        model.reduceAPNGColors = false
        #expect(!model.settings.usesPalette)
        model.reduceAPNGColors = true
        #expect(model.settings.colors == 32)
        model.format = .gif
        #expect(model.settings.colors == 256)
        model.colors = 64
        model.format = .apng
        #expect(model.settings.colors == 32)
        model.grayscale = false
        #expect(model.settings.colors == 64)
    }

    @MainActor @Test func grayscaleOptimizationIsIndependentAndOnlyActiveBelow256Shades() {
        let model = Editor()
        model.colors = 32
        #expect(model.settings.usesOptimizedPalette)
        model.grayscale = true
        #expect(model.settings.canAdjustPalette && !model.settings.usesOptimizedPalette)
        model.optimizeGrayscalePalette = true
        #expect(model.settings.usesOptimizedPalette)
        model.colors = 256
        #expect(!model.settings.canAdjustPalette && !model.settings.usesOptimizedPalette)
        model.colors = 32
        model.colorMode = .automatic
        #expect(!model.settings.usesOptimizedPalette)
        model.format = .webp
        #expect(!model.settings.usesOptimizedPalette)
        model.format = .apng
        #expect(!model.settings.usesOptimizedPalette)
        model.reduceAPNGColors = true
        #expect(model.settings.usesOptimizedPalette)
        model.grayscale = false
        model.optimizePalette = false
        #expect(!model.settings.usesOptimizedPalette)
        model.grayscale = true
        #expect(model.settings.usesOptimizedPalette)
    }

    @MainActor @Test func webpModesKeepSeparateSlidersAndMinimizeChoicesButShareMethod() {
        let model = Editor()
        let defaults = model.settings.compression
        #expect(defaults.pngLevel == 6)
        #expect(defaults.webpMethod == 4 && defaults.webpEffort == 50)
        model.format = .webp
        #expect(model.settings.webpMinimizeSize && model.settings.webpEncoderQuality == 80)
        model.webpLossless = true
        #expect(!model.settings.webpMinimizeSize && model.settings.webpEncoderQuality == 50)
        model.webpLossless = false
        model.compression.pngLevel = 9
        model.compression.webpMinimizeLossySize = false
        model.compression.webpMethod = 5
        model.compression.webpEffort = 99
        model.webpQuality = 43
        #expect(model.settings.webpEncoderQuality == 43)
        model.webpLossless = true
        #expect(model.settings.webpEncoderQuality == 99)
        model.compression.webpMinimizeLosslessSize = true
        model.webpLossless = false
        #expect(!model.settings.webpMinimizeSize && model.settings.webpEncoderQuality == 43)
        model.webpLossless = true
        #expect(model.settings.compression.webpMethod == 5 && model.settings.webpMinimizeSize)
        model.format = .apng
        #expect(model.settings.compression.pngLevel == 9)
    }

    @Test func onlyActiveCompressionSettingsRequireValidValues() {
        var settings = ExportSettings(start: 0, end: 1, fps: 10, width: 32, height: 24, crop: Crop())
        settings.compression.pngLevel = 10
        settings.compression.webpMethod = 7
        settings.compression.webpEffort = -1
        settings.webpQuality = .nan
        #expect(settings.problem(duration: 1) == nil)
        settings.format = .apng
        #expect(settings.problem(duration: 1) != nil)
        settings.compression.pngLevel = 0
        #expect(settings.problem(duration: 1) != nil)
        settings.compression.pngLevel = 1
        #expect(settings.problem(duration: 1) == nil)
        settings.format = .webp
        settings.webpLossless = true
        #expect(settings.problem(duration: 1) != nil)
        settings.compression.webpMethod = 6
        #expect(settings.problem(duration: 1) != nil)
        settings.compression.webpEffort = .nan
        #expect(settings.problem(duration: 1) != nil)
        settings.compression.webpEffort = 100
        #expect(settings.problem(duration: 1) == nil)
        settings.webpLossless = false
        #expect(settings.problem(duration: 1) != nil)
        settings.webpQuality = 0
        settings.compression.webpEffort = -1
        #expect(settings.problem(duration: 1) == nil)
    }

    @Test(arguments: ExportSettings.colorChoices)
    func fixedPaletteReservesTransparency(colors: Int) {
        let palette = IndexedPalette.fixed(colors: colors, reservingTransparency: true)
        #expect(palette.rgb.count == colors * 3)
        let pixels = (1..<colors).flatMap { i in
            Array(palette.rgb[(3*i)..<(3*i+3)]) + [UInt8(255)]
        }
        let indices = palette.indices(pixels, width: colors - 1, dither: .none)
        #expect(indices == (1..<colors).map { UInt8($0) })
    }

    @Test func deltaGIFPreservesRepeatedFramesAndSparseChanges() throws {
        let folder = try ExportTests().directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let palette: [UInt8] = (0..<16).flatMap { [UInt8($0 * 16), 0, 0] }
        let first = (0..<4096).map { UInt8(1 + $0 % 15) }
        var sparse = first
        sparse[0] = 4
        sparse[4095] = 4
        var patch = sparse
        patch[2000] = 12
        var opaqueZero = first
        opaqueZero[0] = 0
        opaqueZero[4095] = 0
        let pictures = [first, sparse, sparse, patch, first, opaqueZero, first.map { 16 - $0 }]
        let url = folder.appendingPathComponent("delta.gif")
        let writer = try GIFWriter(url: url, width: 64, height: 64, palette: palette, loopCount: 3)
        for pixels in pictures { try writer.add(pixels, delay: 0.1) }
        try writer.finish()
        let data = try Data(contentsOf: url)
        #expect(data.range(of: Data([0x21, 0xF9, 4, 5, 10, 0, 0, 0])) != nil)
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        #expect(CGImageSourceGetCount(source) == pictures.count)
        for (index, pixels) in pictures.enumerated() {
            let image = try #require(CGImageSourceCreateImageAtIndex(source, index, nil))
            let rgba = try rgbaBytes(image)
            #expect(pixels.indices.allSatisfy { rgba[4 * $0] == pixels[$0] * 16 && rgba[4 * $0 + 3] == 255 })
        }
    }

    enum PNGMode: CaseIterable, Sendable { case rgb, grayscale, indexed }

    @Test(arguments: PNGMode.allCases, [false, true])
    func pngDeltasPreserveSparseAndRepeatedFrames(mode: PNGMode, sparse: Bool) throws {
        let folder = try ExportTests().directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let result = folder.appendingPathComponent("delta.png")
        let settings = ExportSettings(start: 0, end: 0.4, fps: 10, width: 96, height: 64, crop: Crop(),
                                      format: .apng, colors: 16, grayscale: mode == .grayscale, reduceAPNGColors: mode == .indexed)
        let palette = mode == .indexed ? IndexedPalette.fixed(colors: 16, reservingTransparency: true) : nil
        let writer = try APNGWriter(url: result, settings: settings, palette: palette?.rgb, allowKey: true)
        var pictures = [[UInt8]]()
        var state: UInt32 = 123
        var rgba = [UInt8]()
        for _ in 0..<(96 * 64) {
            state = state &* 1664525 &+ 1013904223
            let v = UInt8(state >> 25)
            rgba += settings.grayscale ? [v, v, v, 255] :
                [v, UInt8(truncatingIfNeeded: state >> 16), UInt8(truncatingIfNeeded: state >> 8), 255]
        }
        for i in 0..<4 {
            if i == 1 { rgba.replaceSubrange(0..<4, with: [255, 255, 255, 255]) }
            if i == 3 && sparse {
                rgba.replaceSubrange(0..<4, with: [0, 0, 0, 255])
                rgba.replaceSubrange((rgba.count-4)..<rgba.count, with: [255, 255, 255, 255])
            }
            if let palette {
                let indices = palette.indices(rgba, width: 96, dither: settings.dither)
                try writer.addIndices(indices, milliseconds: 100)
                var expected = rgba
                for (i, index) in indices.enumerated() {
                    let offset = Int(index) * 3
                    for c in 0..<3 { expected[4*i+c] = palette.rgb[offset+c] }
                }
                pictures.append(expected)
            } else {
                try writer.add(rgba, milliseconds: 100)
                pictures.append(rgba)
            }
        }
        try writer.finish()
        let data = try Data(contentsOf: result)
        let chunks = try pngChunks(data)
        #expect(chunks.contains { $0.type == "tRNS" } == sparse)
        let controls = chunks.filter { $0.type == "fcTL" }
        try #require(controls.count == 4)
        #expect(controls[2].payload[7] == 1 && controls[2].payload[11] == 1)
        #expect(controls[3].payload[25] == (sparse ? 1 : 0))
        let after = try #require(CGImageSourceCreateWithURL(result as CFURL, nil))
        for i in 0..<4 {
            let image = try #require(CGImageSourceCreateImageAtIndex(after, i, nil))
            #expect(try rgbaBytes(image) == pictures[i])
        }
    }

    @Test func insertingTransparencyPreservesLargeFirstFrame() throws {
        let folder = try ExportTests().directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("large.png")
        let settings = ExportSettings(start: 0, end: 0.2, fps: 10, width: 800, height: 480,
                                      crop: Crop(), format: .apng)
        let writer = try APNGWriter(url: url, settings: settings, palette: nil, allowKey: true)
        var state: UInt32 = 123
        var rgba = [UInt8]()
        for _ in 0..<(settings.width * settings.height) {
            state = state &* 1664525 &+ 1013904223
            rgba.append(contentsOf: [UInt8(state >> 24) | 1, UInt8(truncatingIfNeeded: state >> 16),
                                     UInt8(truncatingIfNeeded: state >> 8), 255])
        }
        try writer.add(rgba, milliseconds: 100)
        rgba[0] ^= 1
        rgba[rgba.count - 4] ^= 1
        try writer.add(rgba, milliseconds: 100)
        try writer.finish()
        let chunks = try pngChunks(Data(contentsOf: url))
        // Inserting tRNS must shift more than one 1 MiB block without altering IDAT.
        let first = try #require(chunks.first { $0.type == "IDAT" })
        #expect(first.payload.count > 1 << 20)
        #expect(chunks.contains { $0.type == "tRNS" })
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 1, nil))
        let decoded = try rgbaBytes(image)
        #expect(decoded.elementsEqual(rgba))
    }

    @Test(arguments: [false, true])
    func lateKeyCollisionRequiresOpaqueRetry(grayscale: Bool) throws {
        let folder = try ExportTests().directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let settings = ExportSettings(start: 0, end: 0.3, fps: 10, width: 64, height: 64,
                                      crop: Crop(), format: .apng, grayscale: grayscale)
        var first = [UInt8]()
        for i in 0..<4096 {
            let v = UInt8(i % 251)
            first += grayscale ? [v, v, v, 255] : [128, v, UInt8(i / 64), 255]
        }
        var sparse = first
        sparse.replaceSubrange(0..<4, with: [255, 255, 255, 255])
        sparse.replaceSubrange((sparse.count-4)..., with: [255, 255, 255, 255])
        var last = sparse
        // Every candidate key now represents an opaque pixel.
        for i in 0..<256 {
            let v = UInt8(i)
            last.replaceSubrange((4*i)..<(4*i+4), with: grayscale ? [v, v, v, 255] : [0, 0, v, 255])
        }
        let trial = try APNGWriter(url: folder.appendingPathComponent("trial.png"), settings: settings,
                                   palette: nil, allowKey: true)
        try trial.add(first, milliseconds: 100)
        try trial.add(sparse, milliseconds: 100)
        #expect(throws: APNGWriter.Retry.self) { try trial.add(last, milliseconds: 100) }

        let url = folder.appendingPathComponent("opaque.png")
        let writer = try APNGWriter(url: url, settings: settings, palette: nil, allowKey: false)
        for picture in [first, sparse, last] { try writer.add(picture, milliseconds: 100) }
        try writer.finish()
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 2, nil))
        #expect(try rgbaBytes(image) == last)
    }

    @Test(arguments: [false, true])
    func pngCompressionPreservesPixelsAndMetadata(indexed: Bool) async throws {
        let helper = ExportTests(), folder = try helper.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let info = try await VideoInfo.load(helper.fixture(in: folder))
        var settings = ExportSettings(start: 0, end: 0.5, fps: 10, width: 80, height: 48, crop: Crop(),
                                      format: .apng, loopCount: 3, loopDelayMS: 150, reduceAPNGColors: indexed)
        var original = [[UInt8]]()
        for level in ExportSettings.Compression.pngLevels {
            settings.compression.pngLevel = level
            #expect(settings.reservesTransparency == indexed)
            let url = folder.appendingPathComponent("level-\(level).png")
            try await AnimationExporter().export(info: info, settings: settings, to: url) { _ in }
            let data = try Data(contentsOf: url)
            let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
            #expect(CGImageSourceGetCount(source) == settings.frameCount)
            let properties = CGImageSourceCopyProperties(source, nil) as NSDictionary?
            let png = properties?[kCGImagePropertyPNGDictionary] as? NSDictionary
            #expect(png?[kCGImagePropertyAPNGLoopCount] as? Int == 3)
            for index in 0..<settings.frameCount {
                let image = try #require(CGImageSourceCreateImageAtIndex(source, index, nil))
                let rgba = try rgbaBytes(image)
                if level == 1 { original.append(rgba) }
                else { #expect(rgba == original[index]) }
                let frame = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as NSDictionary?
                let timing = frame?[kCGImagePropertyPNGDictionary] as? NSDictionary
                let delay = try #require(timing?[kCGImagePropertyAPNGUnclampedDelayTime] as? Double)
                #expect(abs(delay - (index == settings.frameCount - 1 ? 0.25 : 0.1)) < 0.001)
            }
        }
    }
}
