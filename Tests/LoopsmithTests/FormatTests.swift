import Testing
import AVFoundation
import ImageIO
import CWebPTestSupport
@testable import LoopsmithCore

struct FormatTests {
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

    @Test func orderedDitherOffsetsAreZeroMeanAndSymmetric() {
        let offsets = IndexedPalette.orderedOffsets
        #expect(offsets.count == 64)
        let total: Int = offsets.reduce(0, +)
        #expect(total == 0)
        #expect(offsets.min() == -16 && offsets.max() == 16)
        #expect(Set(offsets.map(abs)).count == 17) // 0...16
    }

    @Test func orderedDitherPatternIsCanvasAlignedForAnyWidth() {
        let palette = IndexedPalette(rgb: [0,0,0,255,255,255])
        func dithered(width: Int) -> [UInt8] {
            let gray = Array(repeating: [UInt8](arrayLiteral:128,128,128,255), count: width*16).flatMap { $0 }
            return palette.indices(gray, width: width, dither: .ordered)
        }
        let reference = dithered(width: 16)
        for width in [13, 8, 3] {
            let output = dithered(width: width)
            #expect((0..<16).allSatisfy { y in (0..<width).allSatisfy { x in output[y*width+x] == reference[y*16+x] } }, "width \(width)")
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
        #expect(optimized.indices(rgba, width: 128, dither: .ordered) != optimized.indices(rgba, width: 128, dither: .none))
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
                    settings.compression.webpMinimizeSize = true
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
                let chunks = pngChunkTypes(in: data)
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
        let control = try #require(png.range(of: Data("fcTL".utf8))).upperBound
        let image = try #require(png.range(of: Data("fdAT".utf8))).upperBound
        // Break the sequence, shrink the default image, or move it beyond the canvas.
        for index in [control + 3, image + 3, control + 7, control + 15] {
            var broken = png
            broken[index] ^= 1
            try broken.write(to: url)
            #expect(throws: LoopsmithError.self) { try AnimationExporter.verifyPNG(at: url, settings: settings) }
        }
        for prefix in [png.prefix(8), png.prefix(png.count / 2), png.dropLast(12)] {
            try prefix.write(to: url)
            #expect(throws: LoopsmithError.self) { try AnimationExporter.verifyPNG(at: url, settings: settings) }
        }
    }

    private func pngChunkTypes(in data: Data) -> [String] {
        var kinds: [String] = [], offset = 8
        while offset + 12 <= data.count {
            let length = data[offset..<offset+4].reduce(0) { ($0 << 8) | Int($1) }
            kinds.append(String(decoding: data[offset+4..<offset+8], as: UTF8.self))
            offset += 12 + length
        }
        return kinds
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

    private actor WebPProgress {
        private(set) var value = 0.0
        func record(_ progress: Double) { value = progress }
    }

    @Test func webpByteLimitPreservesAnExistingDestination() async throws {
        let helper = ExportTests(), folder = try helper.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let info = try await VideoInfo.load(helper.fixture(in: folder))
        let url = folder.appendingPathComponent("keep.webp")
        let original = Data("existing export".utf8)
        try original.write(to: url)
        let settings = ExportSettings(start: 0, end: 1.9, fps: 10, width: 40, height: 24, crop: Crop(), format: .webp)
        let progress = WebPProgress()
        await #expect(throws: LoopsmithError.webpSizeLimit) {
            try await AnimationExporter(webpByteLimit: 1024).export(info: info, settings: settings, to: url) {
                await progress.record($0)
            }
        }
        let lastProgress = await progress.value
        #expect(lastProgress > 0 && lastProgress < 1, "refuse while frames are still being added")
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
                try AnimationExporter.publish(temporary, to: destination, automaticGIF: settings)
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
