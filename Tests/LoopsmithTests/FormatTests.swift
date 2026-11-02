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
                let settings = ExportSettings(start: 0.1, end: 0.6, fps: 10, width: 24, height: 40,
                                              crop: Crop(), format: format, webpLossless: true,
                                              loopType: .palindrome, loopCount: loop ? 0 : 1)
                let generator = VideoInfo.frameGenerator(for: AVURLAsset(url: info.url))
                let original = try await generator.image(at: info.time(settings.start)).image
                let expected = try rgbaBytes(FrameProcessor.render(original, crop: settings.crop, width: 24, height: 40))
                try Data("existing".utf8).write(to: url)
                try await AnimationExporter().export(info: info, settings: settings, to: url) { _ in }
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

    /// Exports every source frame of clips whose frame times are rounded to the track clock (milliseconds,
    /// or 23.976 fps on 90 kHz) and checks each decoded frame against the exact source frame.
    // rateTolerance separates AVFoundation's nominal rate from the faster shortest-frame rate (30.30 / 23.981).
    // Starts: 0, frame 1 of a millisecond clock as AVPlayer reports it (0.033, rounded down), and frame 1 of
    // 23.976 fps on 90 kHz as AVPlayer reports it.
    @Test(arguments: [(CMTimeScale(1000), 30.0, 0.0, 0.1), (CMTimeScale(1000), 30.0, 0.033, 0.1),
                      (CMTimeScale(90000), 24000.0 / 1001, 0.041711112, 0.002)])
    func exportFollowsRoundedFrameTimes(timescale: CMTimeScale, rate: Double, start: Double, rateTolerance: Double) async throws {
        let helper = ExportTests(), folder = try helper.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        func ticks(_ frame: Int) -> CMTime { CMTime(value: Int64((Double(frame) / rate * Double(timescale)).rounded()), timescale: timescale) }
        let info = try await VideoInfo.load(helper.fixture(in: folder, timescale: timescale, frameTime: ticks))
        #expect(abs(info.fps - rate) < rateTolerance, "fps \(info.fps)")
        // `start` is a player-reported (nanosecond-rounded) frame time, so the export starts on that frame.
        let first = Int((start * rate).rounded())
        // Manual timing samples exactly one source frame apart, so output i should be source frame first + i.
        let settings = ExportSettings(start: start, end: start + 12 / rate, fps: 10, width: 80, height: 48, crop: Crop(),
                                      format: .webp, webpLossless: true, manualFrameCount: 12, manualFrameDelayMS: 42)
        let url = folder.appendingPathComponent("rounded.webp")
        try await AnimationExporter().export(info: info, settings: settings, to: url) { _ in }
        let generator = VideoInfo.frameGenerator(for: AVURLAsset(url: info.url))
        let data = try Data(contentsOf: url)
        for output in 0..<settings.frameCount {
            let original = try await generator.image(at: ticks(first + output)).image
            let expected = try rgbaBytes(FrameProcessor.render(original, crop: Crop(), width: 80, height: 48))
            var decoded = [UInt8](repeating: 0, count: expected.count)
            #expect(decoded.withUnsafeMutableBufferPointer { out in data.withUnsafeBytes { LoopsmithWebPCopyFrame($0.bindMemory(to: UInt8.self).baseAddress, data.count, Int32(output), out.baseAddress, out.count) } } == 1)
            #expect(decoded == expected, "timescale \(timescale): output \(output) should be source frame \(first + output)")
        }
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
        let settings = ExportSettings(start: 0.099, end: 0.399, fps: 10, width: 80, height: 48, crop: Crop(),
                                      format: .webp, webpLossless: true)
        let url = folder.appendingPathComponent("early.webp")
        try await AnimationExporter().export(info: info, settings: settings, to: url) { _ in }
        let generator = VideoInfo.frameGenerator(for: AVURLAsset(url: info.url))
        let data = try Data(contentsOf: url)
        #expect(settings.frameCount == 3)
        for frame in 0..<3 {
            let original = try await generator.image(at: info.time(Double(frame) / 10 + 0.05)).image
            let expected = try rgbaBytes(FrameProcessor.render(original, crop: Crop(), width: 80, height: 48))
            var decoded = [UInt8](repeating: 0, count: expected.count)
            #expect(decoded.withUnsafeMutableBufferPointer { out in data.withUnsafeBytes { LoopsmithWebPCopyFrame($0.bindMemory(to: UInt8.self).baseAddress, data.count, Int32(frame), out.baseAddress, out.count) } } == 1)
            #expect(decoded == expected, "output \(frame) should be source frame \(frame)")
        }
    }

    @Test func framesPresentedBetweenTrackTicksAreFoundAndExported() async throws {
        let helper = ExportTests(), folder = try helper.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        // A 1,000 Hz track in a 600 Hz movie behind a 1/600 s empty edit: frame k is presented at
        // k/10 + 1/600 s, between two track ticks, so requests rounded to track ticks found frame k - 1.
        let movie = AVMutableMovie(url: try await helper.fixture(in: folder, timescale: 1000))
        movie.timescale = 600
        let lead = CMTime(value: 1, timescale: 600)
        try #require(movie.tracks(withMediaType: .video).first).insertEmptyTimeRange(CMTimeRange(start: .zero, duration: lead))
        let url = folder.appendingPathComponent("offset.mov")
        try movie.writeHeader(to: url, fileType: .mov, options: .addMovieHeaderToDestination)
        let info = try await VideoInfo.load(url)
        #expect(abs(info.firstFrameTime - lead.seconds) < 1e-9)
        func frameStart(_ frame: Int) -> Double { Double(frame) / 10 + lead.seconds }
        for frame in 1...5 {
            // Exactly as stored, and a nanosecond low as AVPlayer can report it.
            #expect(abs(await info.selectionTime(showing: frameStart(frame), forEnd: false) - frameStart(frame)) < 1e-6)
            #expect(abs(await info.selectionTime(showing: frameStart(frame) - 4e-10, forEnd: false) - frameStart(frame)) < 1e-6)
        }
        // Export sampling: one sample inside frame 1 just before End, and a selection starting exactly at frame 2.
        let generator = VideoInfo.frameGenerator(for: AVURLAsset(url: url))
        let cases = [(ExportSettings(start: 0.10175, end: 0.1018, fps: 10, width: 80, height: 48, crop: Crop(), format: .webp,
                                     webpLossless: true, manualFrameCount: 1, manualFrameDelayMS: 100), [1]),
                     (ExportSettings(start: frameStart(2), end: frameStart(5), fps: 10, width: 80, height: 48, crop: Crop(),
                                     format: .webp, webpLossless: true), [2, 3, 4])]
        for (index, (settings, frames)) in cases.enumerated() {
            let output = folder.appendingPathComponent("offset-\(index).webp")
            try await AnimationExporter().export(info: info, settings: settings, to: output) { _ in }
            let data = try Data(contentsOf: output)
            #expect(settings.frameCount == frames.count)
            for (position, frame) in frames.enumerated() {
                let original = try await generator.image(at: info.time(frameStart(frame) + 0.05)).image
                let expected = try rgbaBytes(FrameProcessor.render(original, crop: Crop(), width: 80, height: 48))
                var decoded = [UInt8](repeating: 0, count: expected.count)
                #expect(decoded.withUnsafeMutableBufferPointer { out in data.withUnsafeBytes { LoopsmithWebPCopyFrame($0.bindMemory(to: UInt8.self).baseAddress, data.count, Int32(position), out.baseAddress, out.count) } } == 1)
                #expect(decoded == expected, "case \(index): output \(position) should be source frame \(frame)")
            }
        }
    }

    @Test func undecodableVideoIsRejectedAtImport() async throws {
        let helper = ExportTests(), folder = try helper.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = try await helper.undecodableFixture(in: folder)
        await #expect(throws: LoopsmithError.undecodableVideo) { try await VideoInfo.load(url) }
    }

    @Test func selectionTimeIsTheStartOfTheFrameShown() async throws {
        let helper = ExportTests(), folder = try helper.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        // Constant 10 fps: anywhere inside frame 3 gives its start; the clip end gives the clip end.
        let constant = try await VideoInfo.load(helper.fixture(in: folder))
        #expect(abs(await constant.selectionTime(showing: 0.35, forEnd: false) - 0.3) < 1e-9)
        // Both sides of a frame boundary: 1 ms before frame 1 is still frame 0, and a time rounded to a
        // nanosecond below the boundary (as AVPlayer reports it) is frame 1.
        #expect(await constant.selectionTime(showing: 0.099, forEnd: false) == 0)
        #expect(abs(await constant.selectionTime(showing: 0.1 - 4e-10, forEnd: false) - 0.1) < 1e-9)
        #expect(abs(await constant.selectionTime(showing: 0.101, forEnd: false) - 0.1) < 1e-9)
        // Inside the last frame, End excludes it; only the clip end itself includes it.
        #expect(abs(await constant.selectionTime(showing: constant.duration - 0.001, forEnd: true) - 1.9) < 1e-9)
        #expect(await constant.selectionTime(showing: constant.duration, forEnd: true) == constant.duration)
        // A Start at the clip end is the last frame's start, not an empty selection.
        #expect(abs(await constant.selectionTime(showing: constant.duration, forEnd: false) - 1.9) < 1e-9)
        // 10 frames at 30 fps, then 10 at 60 fps: no regular grid, but the real frame start is found.
        let variable = try await VideoInfo.load(helper.fixture(in: folder, timescale: 600) { index in
            CMTime(value: Int64(index < 10 ? index * 20 : 200 + (index - 10) * 10), timescale: 600)
        })
        #expect(abs(await variable.selectionTime(showing: 0.41, forEnd: false) - 0.4) < 1e-9) // frame 14 starts at 240/600
        // A dropped frame (one frame lasting 2 intervals) does not shift later frame starts.
        let dropped = try await VideoInfo.load(helper.fixture(in: folder, timescale: 600) { index in
            CMTime(value: Int64(index < 5 ? index * 20 : (index + 1) * 20), timescale: 600)
        })
        #expect(abs(await dropped.selectionTime(showing: 0.18, forEnd: false) - 80.0 / 600) < 1e-9) // inside the long frame 4
        #expect(abs(await dropped.selectionTime(showing: 0.21, forEnd: false) - 0.2) < 1e-9)        // frame 5 starts at 120/600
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

    @Test func denseManualSamplesStayInsideTheSelection() async throws {
        let helper = ExportTests(), folder = try helper.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let info = try await VideoInfo.load(helper.fixture(in: folder))
        // 600 samples over 0–1 s are 1.67 ms apart; End is exactly the start of source frame 10.
        let settings = ExportSettings(start: 0, end: 1, fps: 10, width: 80, height: 48, crop: Crop(), format: .webp,
                                      webpLossless: true, manualFrameCount: 600, manualFrameDelayMS: 1)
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

    @Test func cancellationPreservesDestinationsForNewFormats() async throws {
        let helper = ExportTests(), folder = try helper.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let info = try await VideoInfo.load(helper.fixture(in: folder))
        // Cancel after ImageIO has started writing, too: its scratch files must not be left behind.
        for (format, cancelAt) in [(OutputFormat.webp, 0.0), (.apng, 0.0), (.apng, 0.5), (.gif, 0.5)] {
            let url = folder.appendingPathComponent("keep.\(format.fileExtension)")
            let original = Data("keep me".utf8); try original.write(to: url)
            let task = Task {
                try await AnimationExporter().export(info: info, settings: ExportSettings(start: 0, end: 1.9, fps: 10,
                    width: 40, height: 24, crop: Crop(), format: format, colorMode: .automatic), to: url) { progress in
                    if progress > cancelAt { withUnsafeCurrentTask { $0?.cancel() } }
                }
            }
            do { try await task.value; Issue.record("Expected cancellation") } catch is CancellationError {}
            #expect(try Data(contentsOf: url) == original)
            #expect(try !FileManager.default.contentsOfDirectory(atPath: folder.path).contains { $0.contains("loopsmith") })
        }
    }
}
