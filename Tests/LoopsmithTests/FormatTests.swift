import Testing
import AVFoundation
import ImageIO
import CWebPTestSupport
@testable import LoopsmithCore

struct FormatTests {
    @Test func grayscalePreservesSRGBLuminanceAndEveryNeutralShade() throws {
        // Primaries, secondaries, dark and midtone colors, then the full neutral ramp.
        let samples: [(UInt8, UInt8, UInt8, UInt8)] = [
            (255, 0, 0, 127), (0, 255, 0, 220), (0, 0, 255, 76),
            (255, 255, 0, 247), (0, 255, 255, 229), (255, 0, 255, 145),
            (1, 3, 7, 3), (10, 20, 30, 19), (19, 83, 210, 93)
        ] + (UInt8.min...UInt8.max).map { ($0, $0, $0, $0) }
        let bytes = samples.flatMap { [$0.0, $0.1, $0.2, UInt8(255)] }
        let provider = try #require(CGDataProvider(data: Data(bytes) as CFData))
        let image = try #require(CGImage(width: samples.count, height: 1, bitsPerComponent: 8, bitsPerPixel: 32,
            bytesPerRow: bytes.count, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let gray = try FrameProcessor.render(image, crop: Crop(), width: samples.count, height: 1, grayscale: true)
        let expected = samples.flatMap { [$0.3, $0.3, $0.3, UInt8(255)] }
        #expect(try rgbaBytes(gray) == expected)
        let color = try FrameProcessor.render(image, crop: Crop(), width: samples.count, height: 1)
        #expect(try rgbaBytes(color) == bytes)
    }

    @Test func nativeGrayPNGPreservesTheFullRampAndSparseChanges() throws {
        let folder = try ExportTests().directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("ramp.png")
        let settings = ExportSettings(start: 0, end: 0.3, fps: 10, width: 256, height: 8, crop: Crop(),
                                      format: .apng, grayscale: true)
        let writer = try APNGWriter(url: url, settings: settings, palette: nil, allowKey: true)
        let ramp = (0...255).flatMap { (i: Int) -> [UInt8] in [UInt8(i), UInt8(i), UInt8(i), 255] }
        let first = Array(repeating: ramp, count: 8).flatMap { $0 }
        var modified = first
        modified.replaceSubrange(20..<24, with: [127, 127, 127, 255])
        let frames = [first, modified, first]
        for frame in frames { try writer.add(frame, milliseconds: 100) }
        try writer.finish()
        let chunks = try pngChunks(Data(contentsOf: url))
        #expect(!chunks.contains { $0.type == "tRNS" || $0.type == "PLTE" })
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        for (i, frame) in frames.enumerated() {
            let image = try #require(CGImageSourceCreateImageAtIndex(source, i, nil))
            #expect(try rgbaBytes(image).elementsEqual(frame))
        }
    }

    @Test func grayPalettesUseAllAvailableShades() {
        let ramp = (0...255).flatMap { (i: Int) -> [UInt8] in [UInt8(i), UInt8(i), UInt8(i), 255] }
        for colors in ExportSettings.colorChoices {
            for reserve in [false, true] {
                let palette = IndexedPalette.grayscale(colors: colors, reservingTransparency: reserve)
                let mapped = palette.indices(ramp, width: 256, dither: .none)
                #expect(Set(mapped).count == colors - (reserve ? 1 : 0))
                #expect(mapped.first == (reserve ? 1 : 0))
                #expect(mapped.last == UInt8(colors - 1))
                if colors == 256 {
                    var expected = Array(UInt8.min...UInt8.max)
                    if reserve { expected[127] = 128 }
                    #expect(mapped.map { palette.rgb[3 * Int($0)] } == expected)
                }
                for dither in DitherMethod.choices(grayscale: true) {
                    let indices = palette.indices(ramp, width: 256, dither: dither)
                    #expect(indices.allSatisfy { Int($0) < colors && (!reserve || $0 > 0) })
                }
            }
        }
    }

    @Test func optimizedGrayShadesMinimizeInterpolationError() {
        // With just one interior shade we can check every possible palette directly.
        var histogram = GrayscaleHistogram()
        let samples = Array(repeating: UInt8(37), count: 500) + Array(repeating: UInt8(182), count: 80)
        histogram.add(samples.flatMap { [$0, $0, $0, 255] })
        let tones = samples.map(Int.init) + Array(0...255)
        func error(_ shade: Int) -> Int {
            tones.reduce(0) { sum, x in
                sum + (x <= shade ? x * (shade - x) : (x - shade) * (255 - x))
            }
        }
        let shades = histogram.shades(count: 3)
        #expect(error(shades[1]) == (1..<255).map(error).min())
    }

    @Test func optimizedGrayPalettesFavorSampledTonesAndPreserveEndpoints() {
        var histogram = GrayscaleHistogram()
        let dark = (16...47).flatMap { (i: Int) -> [UInt8] in [UInt8(i), UInt8(i), UInt8(i), 255] }
        for _ in 0..<1000 { histogram.add(dark) }
        let ramp = (0...255).flatMap { (i: Int) -> [UInt8] in [UInt8(i), UInt8(i), UInt8(i), 255] }
        for colors in ExportSettings.colorChoices where colors < 256 {
            for reserve in [false, true] {
                let palette = IndexedPalette(grayscale: histogram, colors: colors, reservingTransparency: reserve)
                let start = reserve ? 1 : 0
                let shades = (start..<colors).map { palette.rgb[$0 * 3] }
                #expect(shades.first == 0 && shades.last == 255)
                #expect(shades == Set(shades).sorted())
                #expect(shades.filter { (16...47).contains($0) }.count > colors / 8)
                for dither in DitherMethod.choices(grayscale: true) {
                    let indices = palette.indices(ramp, width: 256, dither: dither)
                    #expect(indices.allSatisfy { (start..<colors).contains(Int($0)) })
                    if dither == .none || dither == .ordered {
                        for (i, shade) in shades.enumerated() {
                            #expect(Int(indices[Int(shade)]) == i + start)
                        }
                    }
                }
            }
        }
    }

    @Test func reducedGrayscaleAPNGDefaultsTo128AndRejects256() async throws {
        let helper = ExportTests(), folder = try helper.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let info = try await VideoInfo.load(helper.fixture(in: folder))
        let url = folder.appendingPathComponent("gray.png")
        var settings = ExportSettings(start: 0, end: 0.5, fps: 10, width: 40, height: 24, crop: Crop(),
                                      format: .apng, grayscale: true, reduceAPNGColors: true)
        try await AnimationExporter().export(info: info, settings: settings, to: url) { _ in }
        let chunks = try pngChunks(Data(contentsOf: url))
        #expect(chunks.first { $0.type == "PLTE" }?.payload.count == 128 * 3)
        settings.colors = 256
        #expect(settings.problem(duration: info.duration) != nil)
        settings.grayscale = false
        #expect(settings.problem(duration: info.duration) == nil)
    }

    @Test func gifAndAPNGShareTheOptimizedGrayscalePalette() async throws {
        let helper = ExportTests(), folder = try helper.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let info = try await VideoInfo.load(helper.fixture(in: folder))
        var settings = ExportSettings(start: 0, end: 0.5, fps: 10, width: 40, height: 24, crop: Crop(),
                                      colors: 16, grayscale: true, reduceAPNGColors: true)
        settings.optimizeGrayscalePalette = true
        var palettes = [[UInt8]]()
        for format in [OutputFormat.gif, .apng] {
            settings.format = format
            let url = folder.appendingPathComponent("gray.\(format.fileExtension)")
            try await AnimationExporter().export(info: info, settings: settings, to: url) { _ in }
            let data = try Data(contentsOf: url)
            if format == .gif {
                palettes.append(Array(data.dropFirst(13).prefix(48)))
            } else {
                let chunks = try pngChunks(data)
                let palette = try #require(chunks.first { $0.type == "PLTE" })
                palettes.append(Array(palette.payload))
            }
        }
        try #require(palettes[0].count == settings.colors * 3)
        #expect(palettes[0] == palettes[1])
        #expect(palettes[0] != IndexedPalette.grayscale(colors: 16, reservingTransparency: true).rgb)
        for i in stride(from: 0, to: palettes[0].count, by: 3) {
            #expect(Set(palettes[0][i..<(i + 3)]).count == 1)
        }
    }

    @Test func grayscaleExportsAreNeutralAcrossEncoders() async throws {
        let helper = ExportTests(), folder = try helper.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let info = try await VideoInfo.load(helper.fixture(in: folder))
        for format in OutputFormat.allCases {
            for alternate in [false, true] {
                let settings = ExportSettings(start: 0, end: 0.5, fps: 10, width: 39, height: 23, crop: Crop(),
                                              format: format, colors: 16, grayscale: true, webpLossless: alternate,
                                              colorMode: alternate ? .automatic : .custom, reduceAPNGColors: alternate)
                let url = folder.appendingPathComponent("gray-\(alternate).\(format.fileExtension)")
                try await AnimationExporter().export(info: info, settings: settings, to: url) { _ in }
                let data = try Data(contentsOf: url)
                if format == .apng { #expect(data[25] == (alternate ? 3 : 0)) }
                var bytes = [UInt8](repeating: 0, count: 39 * 23 * 4)
                if format == .webp {
                    let ok = bytes.withUnsafeMutableBufferPointer { output in
                        data.withUnsafeBytes { input in
                            LoopsmithWebPCopyFrame(input.bindMemory(to: UInt8.self).baseAddress, data.count,
                                                   0, output.baseAddress, output.count)
                        }
                    }
                    try #require(ok == 1)
                } else {
                    let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
                    let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
                    bytes = try rgbaBytes(image)
                }
                let spread = stride(from: 0, to: bytes.count, by: 4).map {
                    max(bytes[$0], bytes[$0+1], bytes[$0+2]) - min(bytes[$0], bytes[$0+1], bytes[$0+2])
                }.max()!
                // Lossy WebP can round neutral YUV values a level apart in RGB.
                let tolerance: UInt8 = format == .webp && !settings.webpLossless ? 1 : 0
                #expect(spread <= tolerance, "format \(format), alternate \(alternate)")
                #expect(stride(from: 3, to: bytes.count, by: 4).allSatisfy { bytes[$0] == 255 })
                #expect(Set(stride(from: 0, to: bytes.count, by: 4).map { bytes[$0] }).count > 1)
            }
        }
    }

    @Test func errorDiffusionPreservesAverageToneAndHandlesNarrowImages() {
        let palette = IndexedPalette(rgb: [0,0,0,255,255,255])
        let gray = Array(repeating: [UInt8](arrayLiteral:80,80,80,255), count: 128*64).flatMap { $0 }
        let none = palette.indices(gray, width: 128, dither: .none)
        var outputs = [[UInt8]]()
        for dither in [DitherMethod.sierra, .floydSteinberg] {
            let output = palette.indices(gray, width: 128, dither: dither)
            let average = Double(output.reduce(0) { $0 + Int($1)*255 }) / Double(output.count)
            #expect(abs(average-80) < 5)
            #expect(output != none)
            #expect(output == palette.indices(gray, width: 128, dither: dither))
            outputs.append(output)
            for (width,height) in [(1,1),(1,100),(2,100),(100,1)] {
                for value: UInt8 in [0,80,255] {
                    let image = Array(repeating: [UInt8](arrayLiteral:value,value,value,255), count: width*height).flatMap { $0 }
                    let indices = palette.indices(image, width: width, dither: dither)
                    #expect(indices.count == width*height)
                    #expect(indices.allSatisfy { $0 < 2 })
                    if value != 80 { #expect(indices.allSatisfy { $0 == (value == 0 ? 0 : 1) }) }
                }
            }
        }
        #expect(outputs[0] != outputs[1])
    }

    @Test func orderedUsesActualGrayscaleIntervals() {
        for colors in ExportSettings.colorChoices {
            for reserve in [true, false] {
                let palette = IndexedPalette.grayscale(colors: colors, reservingTransparency: reserve)
                for value in 0...255 {
                    let v = UInt8(value)
                    let tile = Array(repeating: [v, v, v, UInt8(255)], count: 64).flatMap { $0 }
                    let indices = palette.indices(tile, width: 8, dither: .ordered)
                    let sum = indices.reduce(0) { $0 + Int(palette.rgb[Int($1) * 3]) }
                    if palette.rgb.contains(v) {
                        #expect(indices.allSatisfy { palette.rgb[Int($0) * 3] == v })
                    }
                    // Nearest whole dot, even for the widest interval of 19.
                    #expect(abs(sum - value * 64) <= 9)
                }
            }
        }
    }

    @Test func exactPaletteColorsRemainSolid() {
        // The center of black's 5-bit cell is closer to (8,4,4) than to black.
        let rgb: [UInt8] = [0,0,0, 8,4,4, 255,255,255]
        let palette = IndexedPalette(rgb: rgb, reservingTransparency: true)
        for i in 0..<3 {
            let pixel = Array(rgb[(3*i)..<(3*i+3)]) + [255]
            let input = Array(repeating: pixel, count: 64).flatMap { $0 }
            for method in DitherMethod.choices(grayscale: false) {
                let indices = palette.indices(input, width: 8, dither: method)
                #expect(indices.allSatisfy { $0 == UInt8(i+1) })
            }
        }
    }

    @Test func knollUsesLowBitsEvenWhenEverySampledCellFits() {
        // Every bin has a palette entry. The old lookup rendered this ramp as
        // solid bands even though most input colors were between entries.
        for colors in ExportSettings.colorChoices {
            var histogram = PaletteHistogram()
            var samples: [UInt8] = [36, 36, 36, 255, 44, 44, 44, 255]
            // Fill the remaining opaque slots with distinct bins far from the ramp.
            for i in 0..<(colors - 3) {
                samples += [UInt8(i / 32 * 8), UInt8(i % 32 * 8), 240, 255]
            }
            histogram.add(samples)
            let palette = IndexedPalette(rgb: histogram.palette(colors: colors - 1), reservingTransparency: true)
            #expect(palette.rgb.count == colors * 3)
            for value in UInt8(36)...44 {
                let tile = Array(repeating: [value, value, value, UInt8(255)], count: 64).flatMap { $0 }
                let indices = palette.indices(tile, width: 8, dither: .knoll)
                #expect(!indices.contains(0))
                let sum = indices.reduce(0) { $0 + Int(palette.rgb[Int($1) * 3]) }
                #expect(sum == 64 * Int(value))
                #expect(Set(indices).count == (value == 36 || value == 44 ? 1 : 2))
                #expect(indices == palette.indices(tile, width: 8, dither: .knoll))
            }
        }
    }

    private func paletteWithSharedCell() -> IndexedPalette {
        // Both reds share a cell. In an animated 256-entry palette the second
        // one uses index 255, which must remain a valid opaque color.
        var rgb = (0..<253).flatMap { (i: Int) -> [UInt8] in [0, UInt8(i), 200] }
        rgb += [96, 0, 0, 102, 0, 0]
        return IndexedPalette(rgb: rgb, reservingTransparency: true)
    }

    @Test(arguments: [DitherMethod.knoll, .twoColor, .adaptive])
    func orderedRGBDistinguishesColorsSharingOneCell(method: DitherMethod) {
        let palette = paletteWithSharedCell()
        let cases: [(UInt8, Int)] = [(96, 0), (99, 32), (102, 64)]
        for (red, expectedHigh) in cases {
            let pixel: [UInt8] = [red, 0, 0, 255]
            let tile = Array(repeating: pixel, count: 64).flatMap { $0 }
            let indices = palette.indices(tile, width: 8, dither: method)
            #expect(indices.allSatisfy { $0 == 254 || $0 == 255 })
            #expect(indices.filter { $0 == 255 }.count == expectedHigh)
        }
    }

    @Test func exactRGBMatchesStaySolidWhenPaletteColorsShareACell() {
        let palette = paletteWithSharedCell()
        for method in [DitherMethod.none, .floydSteinberg, .sierra] {
            for index in [254, 255] {
                let pixel: [UInt8] = [palette.rgb[index * 3], 0, 0, 255]
                let tile = Array(repeating: pixel, count: 64).flatMap { $0 }
                let indices = palette.indices(tile, width: 8, dither: method)
                #expect(indices.allSatisfy { $0 == UInt8(index) })
            }
        }
    }

    @Test func nearestRGBMatchesFullSearchAcrossCellBoundaries() {
        // Include occupied and empty cells, and a competitor in a neighboring cell.
        let colors: [UInt8] = [95, 98, 102, 101, 100, 96, 103, 96, 102, 110, 107, 108]
        let palette = IndexedPalette(rgb: colors, reservingTransparency: true)
        var pixels = [UInt8]()
        for r in 88..<112 {
            for g in 96..<112 {
                for b in 96..<112 { pixels += [UInt8(r), UInt8(g), UInt8(b), 255] }
            }
        }
        let indices = palette.indices(pixels, width: 16, dither: .none)
        for (pixel, index) in indices.enumerated() {
            func distance(_ offset: Int) -> Int {
                var sum = 0
                for c in 0..<3 {
                    let delta = Int(pixels[pixel * 4 + c]) - Int(palette.rgb[offset + c])
                    sum += delta * delta
                }
                return sum
            }
            let best = stride(from: 3, to: palette.rgb.count, by: 3).map(distance).min()
            #expect(index != 0 && distance(Int(index) * 3) == best)
        }
    }

    @Test func smallPalettesMixColorsAcrossWideGaps() {
        for colors in [16, 32] {
            let palette = IndexedPalette.fixed(colors: colors, reservingTransparency: true)
            let pixel: [UInt8] = [60, 100, 180, 255]
            let input = Array(repeating: pixel, count: 64 * 64).flatMap { $0 }
            for method in [DitherMethod.knoll, .floydSteinberg, .sierra] {
                let indices = palette.indices(input, width: 64, dither: method)
                #expect(!indices.contains(0))
                for channel in 0..<3 {
                    let sum = indices.reduce(0) { $0 + Int(palette.rgb[Int($1)*3 + channel]) }
                    #expect(abs(sum / indices.count - Int(pixel[channel])) <= 10)
                }
            }
        }
    }

    @Test(arguments: [DitherMethod.knoll, .twoColor, .adaptive])
    func orderedDitherPatternIsCanvasAlignedForAnyWidth(method: DitherMethod) {
        let palette = IndexedPalette(rgb: [0,0,0,255,255,255])
        func dithered(width: Int) -> [UInt8] {
            let gray = Array(repeating: [UInt8](arrayLiteral:128,128,128,255), count: width*16).flatMap { $0 }
            return palette.indices(gray, width: width, dither: method)
        }
        let reference = dithered(width: 16)
        for width in [13, 8, 3] {
            let output = dithered(width: width)
            #expect((0..<16).allSatisfy { y in (0..<width).allSatisfy { x in output[y*width+x] == reference[y*16+x] } }, "width \(width)")
        }
    }

    @Test func rgbDefaultsToKnollAndGrayscaleKeepsOrderedShades() {
        #expect(ExportSettings.defaultDither == .knoll)
        #expect(DitherMethod.choices(grayscale: false) == [.none, .knoll, .twoColor, .adaptive, .floydSteinberg, .sierra])
        #expect(DitherMethod.choices(grayscale: true) == [.none, .ordered, .floydSteinberg, .sierra])
        #expect(DitherMethod.ordered.effective(grayscale: false) == .knoll)
        let palette = IndexedPalette.grayscale(colors: 16, reservingTransparency: true)
        let ramp = (0...255).flatMap { (i: Int) -> [UInt8] in [UInt8(i), UInt8(i), UInt8(i), 255] }
        let expected = palette.indices(ramp, width: 16, dither: .ordered)
        for method in [DitherMethod.knoll, .twoColor, .adaptive] {
            #expect(method.effective(grayscale: true) == .ordered)
            #expect(palette.indices(ramp, width: 16, dither: method) == expected)
        }
    }

    @Test func positionalMixesStayIndependentAcrossFramesAndMethods() {
        let palette = paletteWithSharedCell()
        func tile(_ red: UInt8) -> [UInt8] {
            Array(repeating: [red, 0, 0, UInt8(255)], count: 64).flatMap { $0 }
        }
        let input = tile(97)
        let knoll = palette.indices(input, width: 8, dither: .knoll)
        // Unit error feedback selects three high samples out of sixteen.
        #expect(knoll.filter { $0 == 255 }.count == 12)
        let smooth = palette.indices(input, width: 8, dither: .twoColor)
        #expect(smooth.allSatisfy { $0 == 254 })
        for method in [DitherMethod.knoll, .twoColor, .adaptive] {
            let halfway = palette.indices(tile(99), width: 8, dither: method)
            #expect(halfway.filter { $0 == 255 }.count == 32)
            #expect(halfway.filter { $0 == 254 }.count == 32)
        }
        #expect(palette.indices(input, width: 8, dither: .knoll) == knoll)
    }

    @Test(arguments: [DitherMethod.knoll, .twoColor, .adaptive])
    func orderedCacheCollisionsPreserveOpaqueColors(method: DitherMethod) {
        // RGB 0x000000 and 0x0590f5 collide in the 19-bit RGB cache.
        // Zero is a valid opaque index in a still image.
        let palette = IndexedPalette(rgb: [0, 0, 0, 5, 144, 245])
        let pixels: [UInt8] = [0, 0, 0, 255, 5, 144, 245, 255, 0, 0, 0, 255]
        #expect(palette.indices(pixels, width: 3, dither: method) == [0, 1, 0])
    }

    @Test func adaptiveCacheDistinguishesCollidingColorsAndRanks() {
        // Black at rank 5 and 0x027bc2 at rank 13 collide in the 20-bit cache.
        let palette = IndexedPalette(rgb: [0, 0, 0, 2, 123, 194])
        let pixels: [UInt8] = [0, 0, 0, 255, 2, 123, 194, 255]
        for _ in 0..<2 {
            #expect(palette.indices(pixels, width: 2, dither: .adaptive) == [0, 1])
        }
    }

    @Test func adaptivePatternScalesWithLocalSpacingAndSkipsTransparency() {
        let palette = IndexedPalette(rgb: [32,32,32, 64,64,64, 160,160,160, 224,224,224],
                                     reservingTransparency: true)
        func tile(_ shade: UInt8) -> [UInt8] {
            let rgba = Array(repeating: [shade, shade, shade, UInt8(255)], count: 16).flatMap { $0 }
            return palette.indices(rgba, width: 4, dither: .adaptive)
        }
        // One quarter of the way to the next color in two differently spaced pairs.
        let pattern: [UInt8] = [1,1,1,1, 1,2,1,2, 1,1,1,1, 1,2,1,2]
        #expect(tile(40) == pattern)
        #expect(tile(176) == pattern.map { $0 + 2 })
        #expect(tile(0) == Array(repeating: 1, count: 16))
        #expect(tile(40) == pattern)
    }

    @Test func twoColorMatchesExhaustivePairAndRatioSearch() {
        let colors: [SIMD3<Double>] = [
            [0,0,0], [8,4,4], [96,0,0], [102,0,0], [255,50,20],
            [0,230,60], [20,10,250], [130,125,155], [255,255,255]
        ]
        let rgb = colors.flatMap { [UInt8($0.x), UInt8($0.y), UInt8($0.z)] }
        let mixer = TwoColorMixer(rgb: [0,0,0] + rgb, firstOpaqueIndex: 1)
        func distance(_ v: SIMD3<Double>) -> Double {
            let weights = SIMD3<Double>(0.299, 0.587, 0.114)
            let luma = (v * weights).sum()
            return 0.75 * (v * v * weights).sum() + luma * luma
        }
        for r in [0, 7, 96, 103, 128, 135, 248, 255] {
            for g in [0, 7, 64, 71, 248, 255] {
                for b in [0, 7, 160, 167, 248, 255] {
                    let target = SIMD3(Double(r), Double(g), Double(b))
                    func cost(_ i: Int, _ j: Int, _ count: Int) -> Double {
                        let t = Double(count) / 16
                        let mix = colors[i] * (1-t) + colors[j] * t
                        let penalty = 0.1 * max(t, 1-t) * distance(colors[i] - colors[j])
                        return distance(target - mix) + penalty
                    }
                    var best = Double.infinity
                    for i in colors.indices {
                        for j in i..<colors.count {
                            for n in 1...15 { best = min(best, cost(i, j, n)) }
                        }
                    }
                    let mix = mixer.mix(r, g, b)
                    let a = Int(mix[0]), z = Int(mix[15])
                    let count = (0..<16).filter { Int(mix[$0]) == z }.count
                    #expect(a > 0 && z > 0)
                    guard a > 0 && z > 0 else { return }
                    #expect(abs(cost(a-1, z-1, count) - best) < 0.02)
                }
            }
        }
    }

    @Test func gifLZWRoundTripsAcrossCodeWidthsAndDictionaryResets() throws {
        let folder = try ExportTests().directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let width = 320, height = 160
        for colors in [16,32,64,128,256] {
            // Explicit types: older compilers (Swift 6.0 on macOS 14) time out inferring this closure.
            let palette: [UInt8] = (0..<colors).flatMap { (color: Int) -> [UInt8] in [UInt8(color), UInt8(255 - color), UInt8(color / 2)] }
            var state: UInt32 = 42
            let indices: [UInt8] = (0..<(width*height)).map { _ in
                state = state &* 1664525 &+ 1013904223
                return UInt8((state >> 16) % UInt32(colors))
            }
            let url = folder.appendingPathComponent("\(colors).gif")
            let writer = try GIFWriter(url: url, width: width, height: height, palette: palette, loopCount: 0)
            try writer.add(indices, delay: 0.1); try writer.finish()
            let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
            let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
            let bytes = try rgbaBytes(image)
            var mismatches = 0
            for p in indices.indices {
                let expected = Int(indices[p])*3
                if bytes[p*4] != palette[expected] || bytes[p*4+1] != palette[expected+1] || bytes[p*4+2] != palette[expected+2] { mismatches += 1 }
            }
            #expect(mismatches == 0, "\(colors) colors: \(mismatches) mismatches")
        }
    }

    @Test func optimizedPaletteWeightsBinsAndStopsAtFiveIterations() {
        // The red centers start at 155 and 213. They still move after five
        // iterations, so running until convergence would give 46 and 190.
        let reds: [UInt8] = [40, 56, 144, 160, 168, 176, 184, 192, 200, 208, 216, 224]
        let weights = [3, 2, 4, 7, 6, 7, 2, 8, 5, 6, 7, 8]
        var histogram = PaletteHistogram()
        for (red, weight) in zip(reds, weights) {
            for _ in 0..<weight { histogram.add([red, 0, 0, 255]) }
        }
        #expect(histogram.palette(colors: 2) == [90, 0, 0, 193, 0, 0])
    }

    @Test func optimizedPaletteUsesActualBinMeansAndKeepsSparseColors() {
        var histogram = PaletteHistogram()
        histogram.add([0, 1, 2, 255, 7, 2, 4, 255, 255, 255, 255, 255])
        for colors in ExportSettings.colorChoices {
            #expect(histogram.palette(colors: colors) == [4, 2, 3, 255, 255, 255])
        }
    }

    @Test func adjacentBinsStayDistinctWhenBothFitInThePalette() {
        var histogram = PaletteHistogram()
        histogram.add([7, 0, 0, 255])
        for _ in 0..<4 { histogram.add([7, 1, 1, 255]) }
        histogram.add([8, 1, 1, 255])
        // The first mean (7, 0.8, 0.8) is closer to the second bin's
        // seed than its own truncated seed (7, 0, 0).
        for colors in [2, 16] {
            #expect(histogram.palette(colors: colors) == [7, 1, 1, 8, 1, 1])
        }
    }

    @Test func optimizedPaletteReducesErrorAndOrderedDitherChangesMapping() throws {
        var rgba = [UInt8]()
        for y in 0..<64 { for x in 0..<128 {
            rgba += [UInt8(40+x),UInt8(70+y*2),UInt8(100+x/2),255]
        } }
        var histogram = PaletteHistogram(); histogram.add(rgba)
        let optimized = IndexedPalette(rgb: histogram.palette(colors: 64))
        let fixed = IndexedPalette.fixed(colors: 64)
        func error(_ palette: IndexedPalette) -> Int {
            let indices = palette.indices(rgba, width: 128, dither: .none)
            return indices.indices.reduce(0) { sum, p in
                (0..<3).reduce(sum) { value, c in
                    let d = Int(rgba[p*4+c])-Int(palette.rgb[Int(indices[p])*3+c])
                    return value+d*d
                }
            }
        }
        #expect(error(optimized) < error(fixed)/2)
        #expect(optimized.indices(rgba, width: 128, dither: .knoll) != optimized.indices(rgba, width: 128, dither: .none))
        #expect(optimized.rgb.count <= 64*3)
    }

    @Test func animatedWebPAndAPNGRoundTripDimensionsTimingLoopsAndPalindrome() async throws {
        let helper = ExportTests(), folder = try helper.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let info = try await VideoInfo.load(helper.fixture(in: folder, rotated: true))
        for format in [OutputFormat.webp, .apng] {
            for loop in [false,true] {
                let url = folder.appendingPathComponent("\(format)-\(loop).\(format.fileExtension)")
                var settings = ExportSettings(start: 0.1, end: 0.6, fps: 10, width: 24, height: 40,
                                              crop: Crop(), format: format, webpLossless: true,
                                              loopType: .palindrome, loopCount: loop ? 0 : 1)
                if format == .webp && loop {
                    settings.compression.webpMethod = 6
                    settings.compression.webpMinimizeLosslessSize = true
                    settings.compression.webpEffort = 90
                }
                let generator = VideoInfo.frameGenerator(for: AVURLAsset(url: info.url))
                let original = try await generator.image(at: info.time(settings.start)).image
                let expected = try rgbaBytes(FrameProcessor.render(original, crop: settings.crop, width: 24, height: 40))
                try Data("existing".utf8).write(to: url)
                let outcome = try await AnimationExporter().export(info: info, settings: settings, to: url) { _ in }
                #expect(outcome == .asRequested)
                if format == .webp {
                    let data = try Data(contentsOf: url)
                    var w: Int32 = 0, h: Int32 = 0, frames: Int32 = 0, loops: Int32 = -1, duration: Int32 = 0
                    let success = data.withUnsafeBytes { LoopsmithWebPInspect($0.bindMemory(to: UInt8.self).baseAddress, data.count, &w, &h, &frames, &loops, &duration) }
                    #expect(success == 1)
                    var decoded = [UInt8](repeating: 0, count: expected.count)
                    let copied = decoded.withUnsafeMutableBufferPointer { output in
                        data.withUnsafeBytes { input in LoopsmithWebPCopyFrame(input.bindMemory(to: UInt8.self).baseAddress, data.count, 0, output.baseAddress, output.count) }
                    }
                    #expect(copied == 1)
                    #expect(decoded == expected)
                    let turn = settings.sourceFrameCount-2
                    var reverse = [UInt8](repeating: 0, count: expected.count)
                    let firstIndex = settings.frameIndices.firstIndex(of: turn)!
                    let lastIndex = settings.frameIndices.lastIndex(of: turn)!
                    _ = decoded.withUnsafeMutableBufferPointer { out in data.withUnsafeBytes { LoopsmithWebPCopyFrame($0.bindMemory(to: UInt8.self).baseAddress, data.count, Int32(firstIndex), out.baseAddress, out.count) } }
                    _ = reverse.withUnsafeMutableBufferPointer { out in data.withUnsafeBytes { LoopsmithWebPCopyFrame($0.bindMemory(to: UInt8.self).baseAddress, data.count, Int32(lastIndex), out.baseAddress, out.count) } }
                    #expect(decoded == reverse)
                    #expect(w == 24 && h == 40)
                    #expect(frames == Int32(settings.frameCount))
                    #expect(loops == (loop ? 0 : 1))
                    #expect(duration == Int32((settings.outputDuration*1000).rounded()))
                } else {
                    let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
                    #expect(CGImageSourceGetCount(source) == settings.frameCount)
                    let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
                    #expect(image.width == 24 && image.height == 40)
                    #expect(try rgbaBytes(image) == expected)
                    let forward = try #require(CGImageSourceCreateImageAtIndex(source, 1, nil))
                    let reverseIndex = settings.frameIndices.lastIndex(of: 1)!
                    let reverse = try #require(CGImageSourceCreateImageAtIndex(source, reverseIndex, nil))
                    #expect(try rgbaBytes(forward) == rgbaBytes(reverse))
                    let props = CGImageSourceCopyProperties(source, nil)! as NSDictionary
                    let png = try #require(props[kCGImagePropertyPNGDictionary] as? NSDictionary)
                    #expect((png[kCGImagePropertyAPNGLoopCount] as? NSNumber)?.intValue == (loop ? 0 : 1))
                    var duration = 0.0
                    for index in 0..<settings.frameCount {
                        let frame = CGImageSourceCopyPropertiesAtIndex(source, index, nil)! as NSDictionary
                        let timing = frame[kCGImagePropertyPNGDictionary] as! NSDictionary
                        duration += (timing[kCGImagePropertyAPNGUnclampedDelayTime] as! NSNumber).doubleValue
                    }
                    #expect(abs(duration-settings.outputDuration) < 0.002)
                }
            }
        }
    }

    @Test func oneSampleOutcomeMatchesAPNGAndWebPContainers() async throws {
        let helper = ExportTests(), folder = try helper.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let info = try await VideoInfo.load(helper.fixture(in: folder))
        for format in [OutputFormat.apng, .webp] {
            let url = folder.appendingPathComponent("still.\(format.fileExtension)")
            let settings = ExportSettings(start: 0, end: 0.1, fps: 10, width: 40, height: 24,
                                          crop: Crop(), format: format, loopCount: 3, loopDelayMS: 200)
            #expect(settings.frameCount == 1)
            let outcome = try await AnimationExporter().export(info: info, settings: settings, to: url) { _ in }
            let data = try Data(contentsOf: url)
            if format == .apng {
                let chunks = try pngChunks(data).map(\.type)
                #expect(chunks.contains("IDAT"))
                #expect(!chunks.contains("acTL"))
                #expect(outcome == .stillImage)
            } else {
                #expect(outcome == .stillImage)
                #expect(data.dropFirst(8).prefix(4).elementsEqual("WEBP".utf8))
            }
        }
    }

    @Test func pngVerificationRejectsMalformedFramesAndTruncation() async throws {
        let helper = ExportTests(), folder = try helper.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let info = try await VideoInfo.load(helper.fixture(in: folder))
        let url = folder.appendingPathComponent("animation.png")
        var settings = ExportSettings(start: 0, end: 0.3, fps: 10, width: 40, height: 24, crop: Crop(), format: .apng)
        try await AnimationExporter().export(info: info, settings: settings, to: url) { _ in }
        settings.end = 0.4
        #expect(throws: LoopsmithError.self) { try AnimationExporter.verifyPNG(at: url, settings: settings) }
        settings.end = 0.3
        settings.loopCount += 1
        #expect(throws: LoopsmithError.self) { try AnimationExporter.verifyPNG(at: url, settings: settings) }
        settings.loopCount -= 1
        let png = try Data(contentsOf: url)
        let chunks = try pngChunks(png)
        let control = try #require(chunks.first { $0.type == "fcTL" }).payloadOffset
        let image = try #require(chunks.first { $0.type == "fdAT" }).payloadOffset
        // Break the sequence, shrink the default image, or move it beyond the canvas.
        for index in [control + 3, image + 3, control + 7, control + 15] {
            var broken = png
            broken[index] ^= index == control + 7 ? 8 : 1
            try broken.write(to: url)
            #expect(throws: LoopsmithError.self) { try AnimationExporter.verifyPNG(at: url, settings: settings) }
        }
        for prefix in [png.prefix(8), png.prefix(png.count / 2), png.dropLast(12)] {
            try prefix.write(to: url)
            #expect(throws: LoopsmithError.self) { try AnimationExporter.verifyPNG(at: url, settings: settings) }
        }
    }

    @Test func slowTimeLapsePreservesTimingInEachEncoder() async throws {
        let helper = ExportTests(), folder = try helper.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let info = try await VideoInfo.load(helper.fixture(in: folder, frameCount: 3) { index in
            CMTime(value: Int64(index) * 4, timescale: 1)
        })
        #expect(abs(info.frameRate - 0.25) < 1e-6)
        let encoders: [(OutputFormat, GIFColorMode)] = [(.gif, .custom), (.gif, .automatic), (.apng, .custom), (.webp, .custom)]
        for (format, colorMode) in encoders {
            let url = folder.appendingPathComponent("\(format)-\(colorMode).\(format.fileExtension)")
            let settings = ExportSettings(start: 0, end: 12, fps: info.frameRate, width: 80, height: 48, crop: Crop(),
                                          format: format, webpLossless: true, colorMode: colorMode, loopDelayMS: 500, speedPercent: 12.5)
            try await AnimationExporter().export(info: info, settings: settings, to: url) { _ in }
            if format == .webp {
                let data = try Data(contentsOf: url)
                var width: Int32 = 0, height: Int32 = 0, frames: Int32 = 0, loops: Int32 = 0, duration: Int32 = 0
                let success = data.withUnsafeBytes { bytes in
                    LoopsmithWebPInspect(bytes.bindMemory(to: UInt8.self).baseAddress, data.count,
                                         &width, &height, &frames, &loops, &duration)
                }
                #expect(success == 1 && frames == 3 && duration == 96_500)
            } else {
                let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
                try #require(CGImageSourceGetCount(source) == 3)
                let dictionary = format == .gif ? kCGImagePropertyGIFDictionary : kCGImagePropertyPNGDictionary
                let delayKey = format == .gif ? kCGImagePropertyGIFUnclampedDelayTime : kCGImagePropertyAPNGUnclampedDelayTime
                for index in 0..<3 {
                    let properties = try #require(CGImageSourceCopyPropertiesAtIndex(source, index, nil)) as NSDictionary
                    let timing = try #require(properties[dictionary] as? NSDictionary)
                    let delay = try #require(timing[delayKey] as? NSNumber).doubleValue
                    #expect(abs(delay - (index == 2 ? 32.5 : 32)) < 0.001)
                }
            }
        }
    }

    @Test(arguments: [(OutputFormat.gif, 655.35), (.apng, 65.535)])
    func encoderStoresTheLargestAcceptedFrameDelay(format: OutputFormat, limit: Double) async throws {
        let helper = ExportTests(), folder = try helper.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let seconds = limit - 1
        let milliseconds = Int64((seconds * 1000).rounded())
        let info = try await VideoInfo.load(helper.fixture(in: folder, timescale: 1000, frameCount: 2) { index in
            CMTime(value: milliseconds * Int64(index), timescale: 1000)
        })
        let settings = ExportSettings(start: 0, end: seconds * 2, fps: 1 / seconds, width: 80, height: 48, crop: Crop(),
                                      format: format, colorMode: .automatic, loopDelayMS: 1000)
        let url = folder.appendingPathComponent("limit.\(format.fileExtension)")
        try await AnimationExporter().export(info: info, settings: settings, to: url) { _ in }
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        try #require(CGImageSourceGetCount(source) == 2)
        let dictionary = format == .gif ? kCGImagePropertyGIFDictionary : kCGImagePropertyPNGDictionary
        let delayKey = format == .gif ? kCGImagePropertyGIFUnclampedDelayTime : kCGImagePropertyAPNGUnclampedDelayTime
        let frame = try #require(CGImageSourceCopyPropertiesAtIndex(source, 1, nil)) as NSDictionary
        let delay = try #require((frame[dictionary] as? NSDictionary)?[delayKey] as? NSNumber).doubleValue
        #expect(abs(delay - limit) < 0.001)
    }

    @Test func exportStartsOnTheIntendedFrameForSlightlyLowTimes() async throws {
        let helper = ExportTests(), folder = try helper.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let info = try await VideoInfo.load(helper.fixture(in: folder))
        // A Start copied from the player can be a nanosecond below the frame boundary (frame 3 at 10 fps).
        let settings = ExportSettings(start: 0.299999999, end: 0.8, fps: 10, width: 80, height: 48, crop: Crop(),
                                      format: .webp, webpLossless: true)
        let url = folder.appendingPathComponent("boundary.webp")
        try await AnimationExporter().export(info: info, settings: settings, to: url) { _ in }
        let generator = VideoInfo.frameGenerator(for: AVURLAsset(url: info.url))
        let data = try Data(contentsOf: url)
        for (output, sourceFrame) in [(0, 3), (2, 5)] {
            let original = try await generator.image(at: CMTime(value: Int64(sourceFrame), timescale: 10)).image
            let expected = try rgbaBytes(FrameProcessor.render(original, crop: Crop(), width: 80, height: 48))
            var decoded = [UInt8](repeating: 0, count: expected.count)
            #expect(decoded.withUnsafeMutableBufferPointer { out in data.withUnsafeBytes { LoopsmithWebPCopyFrame($0.bindMemory(to: UInt8.self).baseAddress, data.count, Int32(output), out.baseAddress, out.count) } } == 1)
            #expect(decoded == expected, "output \(output) should be source frame \(sourceFrame)")
        }
    }

    /// Exports `settings` (Normal loop) as full-color APNG, which keeps repeated frames, and checks that
    /// output i decodes to source frame `expected[i]`; `frameStarts` are the source frames' actual times.
    func checkSampling(_ info: VideoInfo, _ settings: ExportSettings, frameStarts: [Double], expected: [Int], in folder: URL) async throws {
        let url = folder.appendingPathComponent(UUID().uuidString + ".png")
        try await AnimationExporter().export(info: info, settings: settings, to: url) { _ in }
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        try #require(CGImageSourceGetCount(source) == expected.count, "\(CGImageSourceGetCount(source)) frames")
        let generator = VideoInfo.frameGenerator(for: AVURLAsset(url: info.url))
        for (output, frame) in expected.enumerated() {
            let original = try await generator.image(at: info.frameTime(frameStarts[frame])).image
            let wanted = try rgbaBytes(FrameProcessor.render(original, crop: Crop(), width: settings.width, height: settings.height))
            let decoded = try rgbaBytes(try #require(CGImageSourceCreateImageAtIndex(source, output, nil)))
            #expect(decoded == wanted, "output \(output) at \(settings.start + settings.sourceOffset(output)) s should be source frame \(frame)")
        }
    }

    /// Clips whose frame times are rounded to the track clock (milliseconds, or 23.976 fps on 90 kHz): a
    /// same-rate export takes every source frame once. On the millisecond clock frames 2, 5, 8 and 11 start
    /// a third of a millisecond after their nominal times, which `frameTimeRounding` allows for.
    // rateTolerance separates AVFoundation's nominal rate from the faster shortest-frame rate (30.30 / 23.981).
    // Starts: 0, frame 1 of the millisecond clock (0.033), and frame 1 of 23.976 fps on 90 kHz as AVPlayer
    // reports it (rounded up to the nanosecond).
    @Test(arguments: [(CMTimeScale(1000), 30.0, 0.0, 0.1), (CMTimeScale(1000), 30.0, 0.033, 0.1),
                      (CMTimeScale(90000), 24000.0 / 1001, 0.041711112, 0.002)])
    func sameRateExportsTakeEveryFrameOnceOnRoundedClocks(timescale: CMTimeScale, rate: Double, start: Double, rateTolerance: Double) async throws {
        let helper = ExportTests(), folder = try helper.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        func ticks(_ frame: Int) -> CMTime { CMTime(value: Int64((Double(frame) / rate * Double(timescale)).rounded()), timescale: timescale) }
        let info = try await VideoInfo.load(helper.fixture(in: folder, timescale: timescale, frameTime: ticks))
        #expect(abs(info.fps - rate) < rateTolerance, "fps \(info.fps)")
        #expect(info.frameTimeRounding == 1 / Double(timescale))
        // 12 samples at the nominal rate, one nominal frame apart.
        let settings = ExportSettings(start: start, end: start + 12 / rate, fps: rate, width: 80, height: 48, crop: Crop(),
                                      format: .apng)
        let first = Int((start * rate).rounded())
        try await checkSampling(info, settings, frameStarts: (0..<20).map { ticks($0).seconds }, expected: Array(first..<(first + 12)), in: folder)
    }

    @Test func samplesNeverTakeAFrameThatStartsAfterThem() async throws {
        let helper = ExportTests(), folder = try helper.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        // 24 fps exported at 50 fps: the sample at 0.040 s lies in frame 0, which lasts until 0.0417 s. On a
        // 24,000 Hz clock the frames are exact; on a millisecond clock they are rounded (42, 83, 125 ms, …)
        // and the one-tick allowance still never reaches the next frame.
        let fiftyFromFilm = (0..<20).map { Int(Double($0) * 0.02 * 24 + 1e-9) } // 0, 0, 0, 1, 1, 2, 2, …
        for timescale in [CMTimeScale(24000), 1000] {
            func film(_ frame: Int) -> CMTime { CMTime(value: Int64((Double(frame) * Double(timescale) / 24).rounded()), timescale: timescale) }
            let info = try await VideoInfo.load(helper.fixture(in: folder, timescale: timescale, frameTime: film))
            #expect(info.frameTimeRounding == (timescale == 1000 ? 0.001 : 0))
            let fifty = ExportSettings(start: 0, end: 0.4, fps: 50, width: 80, height: 48, crop: Crop(), format: .apng)
            try await checkSampling(info, fifty, frameStarts: (0..<20).map { film($0).seconds }, expected: fiftyFromFilm, in: folder)
        }
        // Variable rate with a 1 ms first frame (frames at 0, 0.001, 0.101, 0.201, …): Start 0 is frame 0, and
        // the sample at 0.1 s stays in the frame that lasts until 0.101 s.
        func vfr(_ frame: Int) -> CMTime { CMTime(value: frame == 0 ? 0 : Int64(1 + (frame - 1) * 100), timescale: 1000) }
        let variable = try await VideoInfo.load(helper.fixture(in: folder, timescale: 1000, frameTime: vfr))
        #expect(variable.frameTimes == (0..<20).map { vfr($0).seconds })
        let tenths = ExportSettings(start: 0, end: 0.5, fps: 10, width: 80, height: 48, crop: Crop(), format: .apng)
        try await checkSampling(variable, tenths, frameStarts: (0..<20).map { vfr($0).seconds }, expected: [0, 1, 2, 3, 4], in: folder)
    }

    @Test func videoStartingAfterZeroExportsFromItsFirstFrame() async throws {
        let helper = ExportTests(), folder = try helper.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        // The session starts at 0 but the first frame at 0.1 s, so the track begins with an empty edit.
        let info = try await VideoInfo.load(helper.fixture(in: folder) { CMTime(value: Int64($0) + 1, timescale: 10) })
        #expect(abs(info.firstFrameTime - 0.1) < 0.001)
        // A Start inside the empty edit would export the first frame frozen, so it is rejected; the default
        // selection starts at the first frame.
        var inLeadIn = ExportSettings(start: 0, end: 0.6, fps: 10, width: 80, height: 48, crop: Crop(), format: .webp, webpLossless: true)
        #expect(throws: LoopsmithError.self) { try inLeadIn.validate(duration: info.duration, firstFrameTime: info.firstFrameTime) }
        inLeadIn.start = info.firstFrameTime
        let settings = inLeadIn
        let url = folder.appendingPathComponent("late.webp")
        try await AnimationExporter().export(info: info, settings: settings, to: url) { _ in }
        let generator = VideoInfo.frameGenerator(for: AVURLAsset(url: info.url))
        let first = try await generator.image(at: CMTime(value: 1, timescale: 10)).image
        let expected = try rgbaBytes(FrameProcessor.render(first, crop: Crop(), width: 80, height: 48))
        let data = try Data(contentsOf: url)
        var decoded = [UInt8](repeating: 0, count: expected.count)
        #expect(decoded.withUnsafeMutableBufferPointer { out in data.withUnsafeBytes { LoopsmithWebPCopyFrame($0.bindMemory(to: UInt8.self).baseAddress, data.count, 0, out.baseAddress, out.count) } } == 1)
        #expect(decoded == expected)
    }

    @Test func explicitStartJustBeforeAFrameBoundaryExportsTheFrameContainingIt() async throws {
        let helper = ExportTests(), folder = try helper.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        // 0.099 s lies in frame 0 (0–0.1 s) of the 10 fps fixture. A fixed 2 ms aim exported frames 1, 2, 3.
        let info = try await VideoInfo.load(helper.fixture(in: folder))
        let settings = ExportSettings(start: 0.099, end: 0.399, fps: 10, width: 80, height: 48, crop: Crop(), format: .apng)
        try await checkSampling(info, settings, frameStarts: (0..<20).map { Double($0) / 10 }, expected: [0, 1, 2], in: folder)
    }

    @Test func framesPresentedBetweenTrackTicksAreFoundAndExported() async throws {
        let helper = ExportTests(), folder = try helper.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        // Frame k is presented at k/10 + 1/600 s, between two track ticks, so requests rounded to track
        // ticks found frame k - 1.
        let lead = CMTime(value: 1, timescale: 600)
        let info = try await VideoInfo.load(helper.offsetFixture(in: folder))
        #expect(abs(info.firstFrameTime - lead.seconds) < 1e-9)
        func frameStart(_ frame: Int) -> Double { Double(frame) / 10 + lead.seconds }
        for frame in 1...5 {
            // Exactly as stored, and a nanosecond low as AVPlayer can report it.
            #expect(abs(info.frameStart(at: frameStart(frame)) - frameStart(frame)) < 1e-6)
            #expect(abs(info.frameStart(at: frameStart(frame) - 4e-10) - frameStart(frame)) < 1e-6)
        }
        // Export sampling: one sample inside frame 1 just before End, and a selection starting exactly at frame 2.
        let frameStarts = (0..<20).map(frameStart)
        let nearEnd = ExportSettings(start: 0.10175, end: 0.1018, fps: 10, width: 80, height: 48, crop: Crop(), format: .apng)
        try await checkSampling(info, nearEnd, frameStarts: frameStarts, expected: [1], in: folder)
        let fromFrame2 = ExportSettings(start: frameStart(2), end: frameStart(5), fps: 10, width: 80, height: 48, crop: Crop(), format: .apng)
        try await checkSampling(info, fromFrame2, frameStarts: frameStarts, expected: [2, 3, 4], in: folder)
    }

    @Test func undecodableVideoIsRejectedAtImport() async throws {
        let helper = ExportTests(), folder = try helper.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = try await helper.undecodableFixture(in: folder)
        await #expect(throws: LoopsmithError.undecodableVideo) { try await VideoInfo.load(url) }
    }

    @Test func rasterBoundariesAroundTheFrameShown() async throws {
        let helper = ExportTests(), folder = try helper.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        // Constant 10 fps: anywhere inside frame 3 gives its start.
        let constant = try await VideoInfo.load(helper.fixture(in: folder))
        #expect(abs(constant.frameStart(at: 0.35) - 0.3) < 1e-9)
        // Both sides of a frame boundary: 1 ms before frame 1 is still frame 0, and a time rounded to a
        // nanosecond below the boundary (as AVPlayer reports it) is frame 1.
        #expect(constant.frameStart(at: 0.099) == 0)
        #expect(abs(constant.frameStart(at: 0.1 - 4e-10) - 0.1) < 1e-9)
        #expect(abs(constant.frameStart(at: 0.101) - 0.1) < 1e-9)
        // The end of a frame is the next raster boundary, or the end of the clip.
        #expect(abs(constant.frameEnd(at: 0.35) - 0.4) < 1e-9)
        #expect(constant.frameEnd(at: constant.duration - 0.001) == constant.duration)
        // The last frame still supplies the frame start at the clip end.
        #expect(abs(constant.frameStart(at: constant.duration) - 1.9) < 1e-9)
        // 10 frames at 30 fps, then 10 at 60 fps. The raster uses the more common interval.
        let variable = try await VideoInfo.load(helper.fixture(in: folder, timescale: 600) { index in
            CMTime(value: Int64(index < 10 ? index * 20 : 200 + (index - 10) * 10), timescale: 600)
        })
        #expect(abs(variable.frameStart(at: 0.41) - 0.4) < 1e-9) // frame 14 starts at 240/600
        // A dropped frame (one frame lasting 2 intervals) does not shift later frame starts; the raster stays 1/30 s.
        let dropped = try await VideoInfo.load(helper.fixture(in: folder, timescale: 600) { index in
            CMTime(value: Int64(index < 5 ? index * 20 : (index + 1) * 20), timescale: 600)
        })
        // Inside the long frame 4 (0.133–0.2 s), the raster continues: raster frame 5 starts at 5/30 s and shows it.
        #expect(abs(dropped.frameStart(at: 0.18) - 5.0 / 30) < 1e-9)
        #expect(abs(dropped.frameStart(at: 0.21) - 0.2) < 1e-9)        // frame 5 starts at 120/600
    }

    @Test func losslessWebPDoesNotDependOnTheHiddenQualitySlider() async throws {
        let helper = ExportTests(), folder = try helper.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let info = try await VideoInfo.load(helper.fixture(in: folder))
        var outputs = [Data]()
        for quality in [0.0, 100.0] {
            let url = folder.appendingPathComponent("lossless-\(Int(quality)).webp")
            let settings = ExportSettings(start: 0, end: 1, fps: 10, width: 80, height: 48, crop: Crop(), format: .webp,
                                          webpLossless: true, webpQuality: quality)
            try await AnimationExporter().export(info: info, settings: settings, to: url) { _ in }
            outputs.append(try Data(contentsOf: url))
        }
        #expect(outputs[0] == outputs[1])
    }

    @Test func sourceSizeIsTheSizeOfTheDecodedFrames() async throws {
        let helper = ExportTests(), folder = try helper.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        // Anamorphic 40:33 pixels: naturalSize is 80 × 40/33 = 96.97 wide, but the frames the exporter
        // decodes are whole pixels; the crop pixel fields must use those.
        let url = try await helper.fixture(in: folder, pixelAspect: (40, 33))
        let info = try await VideoInfo.load(url)
        let generator = VideoInfo.frameGenerator(for: AVURLAsset(url: url))
        let frame = try await generator.image(at: CMTime(value: 1, timescale: 10)).image
        #expect(info.width == frame.width && info.height == frame.height, "info \(info.width)×\(info.height), frames \(frame.width)×\(frame.height)")
        #expect(info.width != 80) // the pixel aspect is applied
    }

    @Test func exportsWithoutPresentationMetadataUseIndividualSampleTimes() async throws {
        let helper = ExportTests(), folder = try helper.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = try await helper.fixture(in: folder)
        let info = VideoInfo(url: url, duration: 2, width: 80, height: 48, fps: 10, frameTimes: [])
        let settings = ExportSettings(start: 0, end: 0.3, fps: 10, width: 80, height: 48, crop: Crop(), format: .apng)
        try await checkSampling(info, settings, frameStarts: [0, 0.1, 0.2], expected: [0, 1, 2], in: folder)
    }

    @Test func denseRequestsCanRecoverWhenBatchDecodingFails() async throws {
        let helper = ExportTests(), folder = try helper.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = try await helper.fixture(in: folder)
        // Report separate pictures for samples that actually share a frame. This
        // exercises decoders that reject such a batch but accept individual times.
        let times = (0..<40).map { Double($0) / 20 }
        let info = VideoInfo(url: url, duration: 2, width: 80, height: 48, fps: 20, frameTimes: times)
        let settings = ExportSettings(start: 0, end: 0.8, fps: 20, width: 80, height: 48, crop: Crop(), format: .apng)
        try await checkSampling(info, settings, frameStarts: times, expected: (0..<16).map { $0 / 2 * 2 }, in: folder)
    }

    @Test func rotatedHeldPicturesKeepTheirOrderAcrossBatches() async throws {
        let helper = ExportTests(), folder = try helper.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let info = try await VideoInfo.load(helper.fixture(in: folder, rotated: true) { index in
            CMTime(value: Int64(index < 8 ? index : index + 4), timescale: 10)
        })
        // Frame 7 spans five output samples. The turnaround also repeats requests within a batch.
        let settings = ExportSettings(start: 0, end: 2, fps: 10, width: 48, height: 80,
                                      crop: Crop(), format: .apng, loopType: .palindrome)
        let forward = Array(0...7) + [7, 7, 7, 7] + Array(8...15)
        let expected = forward + forward.dropFirst().dropLast().reversed()
        try await checkSampling(info, settings, frameStarts: info.frameTimes, expected: expected, in: folder)
    }

    @Test func denseSamplesStayInsideTheSelection() async throws {
        let helper = ExportTests(), folder = try helper.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let info = try await VideoInfo.load(helper.fixture(in: folder))
        // 240 samples over 0–1 s are 4.2 ms apart; End is exactly the start of source frame 10.
        let settings = ExportSettings(start: 0, end: 1, fps: 240, width: 80, height: 48, crop: Crop(), format: .webp,
                                      webpLossless: true)
        let url = folder.appendingPathComponent("dense.webp")
        try await AnimationExporter().export(info: info, settings: settings, to: url) { _ in }
        let data = try Data(contentsOf: url)
        var w: Int32 = 0, h: Int32 = 0, frames: Int32 = 0, loops: Int32 = 0, duration: Int32 = 0
        #expect(data.withUnsafeBytes { LoopsmithWebPInspect($0.bindMemory(to: UInt8.self).baseAddress, data.count, &w, &h, &frames, &loops, &duration) } == 1)
        let generator = VideoInfo.frameGenerator(for: AVURLAsset(url: info.url))
        let lastInside = try await generator.image(at: CMTime(value: 9, timescale: 10)).image
        let expected = try rgbaBytes(FrameProcessor.render(lastInside, crop: Crop(), width: 80, height: 48))
        var decoded = [UInt8](repeating: 0, count: expected.count)
        #expect(decoded.withUnsafeMutableBufferPointer { out in data.withUnsafeBytes { LoopsmithWebPCopyFrame($0.bindMemory(to: UInt8.self).baseAddress, data.count, frames - 1, out.baseAddress, out.count) } } == 1)
        #expect(decoded == expected, "the last frame must be source frame 9, not frame 10 after End")
    }

    @Test func roundedClockOutlierDoesNotShiftLateExportFrames() async throws {
        let helper = ExportTests(), folder = try helper.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        func frameTime(_ index: Int) -> CMTime {
            let tick = Int64((Double(index) * 1000 / 30).rounded())
            // Shift the first 33 ms timestamp back by 1 ms, making a 32/35 ms pair.
            return CMTime(value: index == 1 ? tick - 1 : tick, timescale: 1000)
        }
        let info = try await VideoInfo.load(helper.fixture(in: folder, timescale: 1000, frameCount: 320, frameTime: frameTime))
        try #require(info.frameTimes.count == 320)
        #expect(abs(info.frameTimes[1] - 0.032) < 1e-9)
        #expect(abs(info.rasterTime(300) - 10.0) < 0.001)

        let start = 298, count = 4
        let settings = ExportSettings(start: info.rasterTime(start), end: info.rasterTime(start + count), fps: info.frameRate,
                                      width: 80, height: 48, crop: Crop(), format: .webp, webpLossless: true)
        let url = folder.appendingPathComponent("late.webp")
        try await AnimationExporter().export(info: info, settings: settings, to: url) { _ in }
        let encoded = try Data(contentsOf: url)
        let generator = VideoInfo.frameGenerator(for: AVURLAsset(url: info.url))
        for index in 0..<count {
            let sourceTime = frameTime(start + index)
            let source = try await generator.image(at: info.frameTime(sourceTime.seconds)).image
            let expected = try rgbaBytes(FrameProcessor.render(source, crop: Crop(), width: 80, height: 48))
            var decoded = [UInt8](repeating: 0, count: expected.count)
            let copied = decoded.withUnsafeMutableBufferPointer { output in
                encoded.withUnsafeBytes { input in
                    LoopsmithWebPCopyFrame(input.bindMemory(to: UInt8.self).baseAddress, encoded.count, Int32(index), output.baseAddress, output.count)
                }
            }
            #expect(copied == 1)
            #expect(decoded == expected, "export sample \(index) should match source frame \(start + index)")
        }
    }

    private actor ExportProgress {
        private(set) var values = [Double]()
        func record(_ progress: Double) { values.append(progress) }
    }

    @Test func progressCompletesOnceAfterTheFileIsPublished() async throws {
        let helper = ExportTests(), folder = try helper.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let info = try await VideoInfo.load(helper.fixture(in: folder))
        for (format, mode) in [(OutputFormat.gif, GIFColorMode.custom), (.gif, .automatic), (.apng, .custom), (.webp, .custom)] {
            let url = folder.appendingPathComponent("\(mode.rawValue).\(format.fileExtension)")
            let settings = ExportSettings(start: 0, end: 0.3, fps: 10, width: 40, height: 24, crop: Crop(),
                                          format: format, colorMode: mode)
            let progress = ExportProgress()
            try await AnimationExporter().export(info: info, settings: settings, to: url) { value in
                #expect(FileManager.default.fileExists(atPath: url.path) == (value == 1))
                await progress.record(value)
            }
            let values = await progress.values
            #expect(values.last == 1)
            #expect(values.dropLast().allSatisfy { $0 < 1 })
            #expect(values == values.sorted())
            if settings.finishesInImageIO {
                #expect(values.dropLast().last == AnimationExporter.finishingProgress)
            }
        }
    }

    @Test func webpByteLimitPreservesAnExistingDestination() async throws {
        let helper = ExportTests(), folder = try helper.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let info = try await VideoInfo.load(helper.fixture(in: folder))
        let url = folder.appendingPathComponent("keep.webp")
        let original = Data("existing export".utf8)
        try original.write(to: url)
        let settings = ExportSettings(start: 0, end: 1.9, fps: 10, width: 40, height: 24, crop: Crop(), format: .webp)
        let progress = ExportProgress()
        await #expect(throws: LoopsmithError.webpSizeLimit) {
            try await AnimationExporter(webpByteLimit: 1024).export(info: info, settings: settings, to: url) {
                await progress.record($0)
            }
        }
        let updates = await progress.values
        #expect(!updates.isEmpty && updates.count < settings.frameCount, "refuse while frames are still being added")
        #expect(try Data(contentsOf: url) == original)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() == [info.url.lastPathComponent, url.lastPathComponent].sorted())
    }

    @Test func webpByteLimitAllowsManyIdenticalSamples() async throws {
        let helper = ExportTests(), folder = try helper.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let info = try await VideoInfo.load(helper.fixture(in: folder))
        let url = folder.appendingPathComponent("held.webp")
        // Sample only the first 10 fps source frame, 24 times. libwebp can retain it once.
        let settings = ExportSettings(start: 0, end: 0.1, fps: 240, width: 40, height: 24, crop: Crop(), format: .webp)
        #expect(settings.sourceFrameCount == 24)
        let outcome = try await AnimationExporter(webpByteLimit: 1024).export(info: info, settings: settings, to: url) { _ in }
        #expect(outcome == .stillImage)
        let data = try Data(contentsOf: url)
        #expect(data.count <= 1024)
        #expect(data.prefix(4) == Data("RIFF".utf8))
    }

    @Test func gifValidationRejectsInvalidLZWWithIntactContainer() throws {
        var gif = Data("GIF89a".utf8)
        gif.append(contentsOf: [2, 0, 1, 0, 128, 0, 0, 0, 0, 0, 255, 255, 255]) // Canvas and two colors.
        gif.append(contentsOf: [0x2C, 0, 0, 0, 0, 2, 0, 1, 0, 0, 2]) // Image descriptor, minimum code size.
        let payload = GIFWriter.lzw([0, 1], minimum: 2)
        gif.append(UInt8(payload.count))
        let payloadStart = gif.count
        gif.append(contentsOf: payload)
        gif.append(contentsOf: [0, 0x3B])
        #expect(try GIFValidation.complete(gif, width: 2, height: 1, frameCount: 1))
        #expect(try !GIFValidation.complete(gif, width: 2, height: 1, frameCount: 2))
        var clippedFrame = gif
        clippedFrame[6] = 1 // The image descriptor still covers two pixels.
        #expect(try !GIFValidation.complete(clippedFrame, width: 1, height: 1, frameCount: 1))
        #expect(try GIFValidation.complete(clippedFrame, width: 1, height: 1, frameCount: 1) { $0 == 0 })
        var wrongCanvas = gif
        wrongCanvas[6] = 3
        let payloadEnd = payloadStart + payload.count
        var extraInBlock = gif
        extraInBlock[payloadStart - 1] += 1
        extraInBlock.insert(0xFF, at: payloadEnd)
        var extraBlock = gif
        extraBlock.insert(contentsOf: [1, 0xFF], at: payloadEnd)
        gif[payloadStart] = (gif[payloadStart] & 0xC0) | 0x3C // Clear followed by undefined code 7.
        let folder = try ExportTests().directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let temporary = folder.appendingPathComponent("temporary.gif"), destination = folder.appendingPathComponent("existing.gif")
        let original = Data("existing export".utf8)
        try original.write(to: destination)
        let settings = ExportSettings(start: 0, end: 0.1, fps: 10, width: 2, height: 1, crop: Crop(), colorMode: .automatic)
        for malformed in [gif, extraInBlock, extraBlock, wrongCanvas] {
            let source = try #require(CGImageSourceCreateWithData(malformed as CFData, nil))
            #expect(CGImageSourceGetCount(source) == 1)
            #expect(try !GIFValidation.complete(malformed, width: 2, height: 1, frameCount: 1))
            try malformed.write(to: temporary)
            #expect(throws: LoopsmithError.incompleteAutomaticGIF) {
                try AnimationExporter.publish(temporary, to: destination, source: temporary, automaticGIF: settings)
            }
            #expect(try Data(contentsOf: destination) == original)
        }
    }

    @Test func automaticGIFAcceptsReadableClippedDeltaFrames() async throws {
        let helper = ExportTests(), folder = try helper.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let info = try await VideoInfo.load(helper.fixture(in: folder))
        let url = folder.appendingPathComponent("narrow.gif")
        let settings = ExportSettings(start: 0, end: 0.1, fps: 30, width: 1, height: 2, crop: Crop(), format: .gif, colorMode: .automatic)
        try await AnimationExporter().export(info: info, settings: settings, to: url) { _ in }
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        #expect(CGImageSourceGetCount(source) == 3)
        for i in 0..<3 {
            let frame = try #require(CGImageSourceCreateImageAtIndex(source, i, nil))
            #expect(frame.width == 1 && frame.height == 2)
        }
    }

    @Test func automaticGIFDoesNotPublishMissingFrames() async throws {
        let helper = ExportTests(), folder = try helper.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let info = try await VideoInfo.load(helper.fixture(in: folder))
        let url = folder.appendingPathComponent("thin.gif")
        let original = Data("existing export".utf8)
        try original.write(to: url)
        let settings = ExportSettings(start: 0, end: 0.1, fps: 30, width: 40, height: 2, crop: Crop(), format: .gif, colorMode: .automatic)
        #expect(settings.frameCount == 3)
        do {
            try await AnimationExporter().export(info: info, settings: settings, to: url) { _ in }
            // ImageIO behavior can vary by OS; accepting a complete output is also correct.
            let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
            #expect(CGImageSourceGetCount(source) == settings.frameCount)
            for i in 0..<settings.frameCount { #expect(CGImageSourceCreateImageAtIndex(source, i, nil) != nil) }
        } catch LoopsmithError.incompleteAutomaticGIF {
            #expect(try Data(contentsOf: url) == original)
        }
        #expect(try !FileManager.default.contentsOfDirectory(atPath: folder.path).contains { $0.hasPrefix(".loopsmith-") })
    }

    @Test func cancellationPreservesDestinationsForNewFormats() async throws {
        let helper = ExportTests(), folder = try helper.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let info = try await VideoInfo.load(helper.fixture(in: folder))
        // Check that cancelling after writing begins also removes staged files.
        for (format, cancelAt) in [(OutputFormat.webp, 0.0), (.apng, 0.0), (.apng, 0.5), (.gif, 0.5)] {
            let url = folder.appendingPathComponent("keep.\(format.fileExtension)")
            let original = Data("keep me".utf8); try original.write(to: url)
            let task = Task {
                try await AnimationExporter().export(info: info, settings: ExportSettings(start: 0, end: 1.9, fps: 10,
                    width: 40, height: 24, crop: Crop(), format: format, colorMode: .automatic), to: url) { progress in
                    if progress > cancelAt { withUnsafeCurrentTask { $0?.cancel() } }
                }
            }
            do { _ = try await task.value; Issue.record("Expected cancellation") } catch is CancellationError {}
            #expect(try Data(contentsOf: url) == original)
            #expect(try !FileManager.default.contentsOfDirectory(atPath: folder.path).contains { $0.contains("loopsmith") })
        }
    }
}
