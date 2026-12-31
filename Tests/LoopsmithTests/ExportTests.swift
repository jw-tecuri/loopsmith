import Testing
import AVFoundation
import ImageIO
import CWebP
@testable import LoopsmithCore

struct ExportTests {
    /// 80 × 48 frames cycling through 20 distinct pictures. `frameTime` and `timescale` set presentation
    /// times and the track clock (default: 20 frames at 10 fps, clock chosen by AVFoundation).
    func fixture(in folder: URL, rotated: Bool = false, timescale: CMTimeScale? = nil, pixelAspect: (Int, Int)? = nil,
                 frameCount: Int = 20, frameTime: (Int) -> CMTime = { CMTime(value: Int64($0), timescale: 10) }) async throws -> URL {
        let url = folder.appendingPathComponent(UUID().uuidString + ".mov")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        var output: [String: Any] = [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 80, AVVideoHeightKey: 48]
        if let (h, v) = pixelAspect {
            output[AVVideoPixelAspectRatioKey] = [AVVideoPixelAspectRatioHorizontalSpacingKey: h, AVVideoPixelAspectRatioVerticalSpacingKey: v]
        }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: output)
        if rotated { input.transform = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 48, ty: 0) }
        if let timescale { input.mediaTimeScale = timescale }
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32ARGB,
            kCVPixelBufferWidthKey as String: 80, kCVPixelBufferHeightKey as String: 48,
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true
        ])
        writer.add(input)
        // Every writer step must succeed before the next one; a failed writer is cancelled, and waiting for
        // it is bounded, so a broken encoder fails the test instead of hanging the suite.
        var written = false
        defer { if !written { writer.cancelWriting() } }
        try #require(writer.startWriting(), "\(String(describing: writer.error))")
        writer.startSession(atSourceTime: .zero)
        for index in 0..<frameCount {
            let deadline = Date().addingTimeInterval(10)
            while !input.isReadyForMoreMediaData {
                try #require(writer.status == .writing, "\(String(describing: writer.error))")
                try #require(Date() < deadline, "AVAssetWriter not ready for frame \(index) within 10 s")
                try await Task.sleep(nanoseconds: 1_000_000)
            }
            // A standalone buffer avoids depending on the writer's shared pool across concurrent tests,
            // and a failure fails this test instead of crashing the test process.
            var buffer: CVPixelBuffer?
            let status = CVPixelBufferCreate(nil, 80, 48, kCVPixelFormatType_32ARGB, [
                kCVPixelBufferCGImageCompatibilityKey: true, kCVPixelBufferCGBitmapContextCompatibilityKey: true
            ] as CFDictionary, &buffer)
            let pixel = try #require(buffer, "CVPixelBufferCreate status \(status)")
            CVPixelBufferLockBaseAddress(pixel, [])
            let ctx = try #require(CGContext(data: CVPixelBufferGetBaseAddress(pixel), width: 80, height: 48,
                                bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(pixel),
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue))
            ctx.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 24, width: 80, height: 24))
            ctx.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: 80, height: 24))
            let pattern = index % 20
            ctx.setFillColor(CGColor(gray: CGFloat(pattern) / 20, alpha: 1))
            ctx.fill(CGRect(x: pattern * 3, y: 20, width: 4, height: 8))
            CVPixelBufferUnlockBaseAddress(pixel, [])
            try #require(adaptor.append(pixel, withPresentationTime: frameTime(index)), "\(String(describing: writer.error))")
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: frameTime(frameCount)) // gives the last frame its full duration
        await writer.finishWriting()
        try #require(writer.status == .completed, "\(String(describing: writer.error))")
        written = true
        return url
    }

    /// The standard fixture on a 1,000 Hz track in a 600 Hz movie behind a 1/600 s empty edit: frame k is
    /// presented at k/10 + 1/600 s, between two track ticks, after a lead-in.
    func offsetFixture(in folder: URL) async throws -> URL {
        let movie = AVMutableMovie(url: try await fixture(in: folder, timescale: 1000))
        movie.timescale = 600
        try #require(movie.tracks(withMediaType: .video).first).insertEmptyTimeRange(CMTimeRange(start: .zero, duration: CMTime(value: 1, timescale: 600)))
        let url = folder.appendingPathComponent(UUID().uuidString + "-offset.mov")
        try movie.writeHeader(to: url, fileType: .mov, options: .addMovieHeaderToDestination)
        return url
    }

    /// The standard fixture with its codec renamed in the sample description: all metadata still reads,
    /// but no frame decodes (as with a codec this Mac does not support).
    func undecodableFixture(in folder: URL) async throws -> URL {
        let url = try await fixture(in: folder)
        var data = try Data(contentsOf: url)
        let codec = Data("avc1".utf8)
        try #require(data.range(of: codec) != nil)
        while let range = data.range(of: codec) { data.replaceSubrange(range, with: Data("zzzz".utf8)) }
        try data.write(to: url)
        return url
    }

    func directory() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    @Test func shortFinalPictureSurvivesClipEndRounding() async throws {
        let folder = try directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let asset = AVURLAsset(url: try await fixture(in: folder, timescale: 1000))
        let movie = AVMutableMovie()
        movie.timescale = 1000
        let end = CMTime(value: 1001, timescale: 1000)
        try movie.insertTimeRange(CMTimeRange(start: .zero, end: end), of: asset, at: .zero, copySampleData: false)
        let input = folder.appendingPathComponent("partial.mov")
        try movie.writeHeader(to: input, fileType: .mov, options: .addMovieHeaderToDestination)
        let info = try await VideoInfo.load(input)
        #expect(abs(info.duration - 1.001) < VideoInfo.roundingSlack, "duration: \(info.duration), frame times: \(info.frameTimes)")
        #expect(info.frameTimes.last == 1)
        #expect(info.frameCount == 11)
        #expect(info.frameIndex(at: info.duration) == 10)
        let settings = ExportSettings(start: 0, end: info.duration, fps: info.frameRate, width: 40, height: 24, crop: Crop())
        #expect(settings.forVideo(info).sourceFrameCount == 11)
        let url = folder.appendingPathComponent("final.gif")
        try await AnimationExporter().export(info: info, settings: settings, to: url) { _ in }
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        #expect(CGImageSourceGetCount(source) == 11)
        var ordinaryTrim = settings.forVideo(info)
        ordinaryTrim.end = 1.0005
        #expect(ordinaryTrim.sourceFrameCount == 10)
        #expect(ordinaryTrim.forVideo(info).sourceFrameCount == 10)
        let roundingOnly = VideoInfo(url: input, duration: info.duration, width: info.width, height: info.height,
                                     fps: 10, frameTimes: Array(info.frameTimes.dropLast()))
        #expect(roundingOnly.frameCount == 10)
        #expect(settings.forVideo(roundingOnly).sourceFrameCount == 10)
        let offRasterTail = VideoInfo(url: input, duration: info.duration, width: info.width, height: info.height,
                                     fps: 10, frameTimes: info.frameTimes + [1.0005])
        #expect(offRasterTail.frameCount == 11)
        #expect(settings.forVideo(offRasterTail).sourceFrameCount == 11)
        var stepped = settings
        stepped.fps /= 2
        #expect(stepped.forVideo(roundingOnly).sourceFrameCount == 5)
        #expect(stepped.forVideo(info).sourceFrameCount == 6)
    }

    @Test func testTrimCropResizeTimingAndLoop() async throws {
        let folder = try directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let input = try await fixture(in: folder)
        let info = try await VideoInfo.load(input)
        #expect(info.width == 80 && info.height == 48)
        let output = folder.appendingPathComponent("output.gif")
        let settings = ExportSettings(start: 0.2, end: 1.4, fps: 15, width: 40, height: 12,
                                      crop: Crop(x: 0, y: 0, width: 1, height: 0.5))
        try await AnimationExporter().export(info: info, settings: settings, to: output) { _ in }
        let source = try #require(CGImageSourceCreateWithURL(output as CFURL, nil))
        #expect(CGImageSourceGetCount(source) == 18)
        let first = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(first.width == 40 && first.height == 12)
        let props = CGImageSourceCopyProperties(source, nil)! as NSDictionary
        let gif = props[kCGImagePropertyGIFDictionary] as! NSDictionary
        #expect((gif[kCGImagePropertyGIFLoopCount] as? NSNumber)?.intValue == 0)
        var duration = 0.0
        for index in 0..<CGImageSourceGetCount(source) {
            let frame = CGImageSourceCopyPropertiesAtIndex(source, index, nil)! as NSDictionary
            let metadata = frame[kCGImagePropertyGIFDictionary] as! NSDictionary
            duration += (metadata[kCGImagePropertyGIFUnclampedDelayTime] as! NSNumber).doubleValue
        }
        #expect(abs(duration - 1.2) <= 0.011)
        // Top-half crop must stay top-half: the fixture is red on top, blue on bottom.
        let ctx = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(first, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let bytes = ctx.data!.assumingMemoryBound(to: UInt8.self)
        #expect(bytes[0] > 180)
        #expect(bytes[2] < 70)
    }

    @Test func testPortraitAndSinglePlayback() async throws {
        let folder = try directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let input = try await fixture(in: folder, rotated: true)
        let info = try await VideoInfo.load(input)
        #expect(info.width == 48 && info.height == 80)
        let output = folder.appendingPathComponent("portrait.gif")
        // Also exercise successful replacement of an existing destination.
        try Data("previous output".utf8).write(to: output)
        let settings = ExportSettings(start: 0, end: 1, fps: 10, width: 24, height: 40, crop: Crop(), loopCount: 1)
        try await AnimationExporter().export(info: info, settings: settings, to: output) { _ in }
        let source = try #require(CGImageSourceCreateWithURL(output as CFURL, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(image.width == 24 && image.height == 40)
        // ImageIO reports an implicit loop count of 1 even with no loop extension.
        // Inspect the file itself: absent loop extensions mean a single playback.
        let data = try Data(contentsOf: output)
        #expect(data.range(of: Data("NETSCAPE2.0".utf8)) == nil)
        #expect(data.range(of: Data("ANIMEXTS1.0".utf8)) == nil)
    }

    @Test func renderedFrameReuseIsLimitedByBytesInsteadOfFrameCount() {
        var settings = ExportSettings(start: 0, end: 2, fps: 30, width: 640, height: 360, crop: Crop())
        #expect(AnimationExporter.samplesRenderedFrames(settings))
        settings.loopType = .palindrome
        #expect(AnimationExporter.canReuseRenderedFrames(settings))
        settings.end = 2.1
        #expect(!AnimationExporter.samplesRenderedFrames(settings))
        #expect(AnimationExporter.canReuseRenderedFrames(settings))
        settings.width = 320
        settings.height = 180
        settings.end = 19.4
        #expect(settings.sourceFrameCount == 582)
        #expect(AnimationExporter.canReuseRenderedFrames(settings))
        settings.end = 19.5
        #expect(!AnimationExporter.canReuseRenderedFrames(settings))

        // Each square frame uses 4 MiB. Source frames count once, including in palindromes.
        settings = ExportSettings(start: 0, end: 1, fps: 16, width: 1024, height: 1024,
                                  crop: Crop(), format: .apng, loopType: .palindrome, reduceAPNGColors: true)
        #expect(AnimationExporter.samplesRenderedFrames(settings))
        #expect(AnimationExporter.canReuseRenderedFrames(settings))
        settings.height += 1
        #expect(!AnimationExporter.samplesRenderedFrames(settings))
        #expect(AnimationExporter.canReuseRenderedFrames(settings))
        settings.height -= 1
        settings.fps = 32
        #expect(!AnimationExporter.samplesRenderedFrames(settings))
        #expect(AnimationExporter.canReuseRenderedFrames(settings))
        settings.height += 1
        #expect(!AnimationExporter.canReuseRenderedFrames(settings))
        settings.height -= 1
        settings.reduceAPNGColors = false
        #expect(!AnimationExporter.canReuseRenderedFrames(settings))
    }

    @Test func onlyGIFAndIndexedPNGCacheReturnFramesWithoutPaletteSampling() {
        var settings = ExportSettings(start: 0, end: 1, fps: 32, width: 1024, height: 1024,
                                      crop: Crop(), optimizePalette: false)
        for format in OutputFormat.allCases {
            settings.format = format
            for loop in LoopType.allCases {
                settings.loopType = loop
                #expect(AnimationExporter.canReuseRenderedFrames(settings) == (format == .gif && loop == .palindrome))
            }
        }
        settings.loopType = .palindrome
        settings.format = .apng
        settings.reduceAPNGColors = true
        #expect(AnimationExporter.canReuseRenderedFrames(settings))
        settings.format = .gif
        settings.colorMode = .automatic
        #expect(AnimationExporter.canReuseRenderedFrames(settings))
        settings.width += 1
        #expect(!AnimationExporter.canReuseRenderedFrames(settings))
        settings.fps = 2
        #expect(!AnimationExporter.canReuseRenderedFrames(settings))
        settings.loopCount = 1
        #expect(AnimationExporter.canReuseRenderedFrames(settings))
    }

    // 17 square frames exceed the sampling budget. The smaller frames exceed the sample count.
    @Test(arguments: [(17, 1024, 1024, false), (72, 40, 24, false), (241, 40, 24, false), (72, 40, 24, true)])
    func extendedCachePreservesPaletteSamplesAndPalindromeLength(frameCount: Int, width: Int, height: Int, filtered: Bool) async throws {
        let folder = try directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let info = try await VideoInfo.load(fixture(in: folder, frameCount: frameCount))
        var settings = ExportSettings(start: 0, end: info.duration, fps: 10, width: width, height: height,
                                      crop: Crop(), format: .gif, colors: 16, loopType: .palindrome)
        if filtered {
            let invert = try #require(VideoFilter.groups.flatMap(\.filters).first { $0.title == "Invert" })
            settings.filters = [VideoFilter(invert)]
        }
        let output = folder.appendingPathComponent("extended.gif")
        try await AnimationExporter().export(info: info, settings: settings, to: output) { _ in }
        let source = try #require(CGImageSourceCreateWithURL(output as CFURL, nil))
        #expect(CGImageSourceGetCount(source) == 2 * frameCount - 2)

        // Independently sample the expected colors at up to 60 positions.
        // Compare the global GIF color table after its header.
        let generator = VideoInfo.frameGenerator(for: AVURLAsset(url: info.url))
        let renderer = try FrameRenderer(crop: settings.crop, width: width, height: height, grayscale: false,
                                         filters: settings.filters)
        var histogram = PaletteHistogram()
        let samples = min(60, frameCount)
        for sample in 0..<samples {
            let time = CMTime(value: Int64(sample * (frameCount - 1) / (samples - 1)), timescale: 10)
            let frame = try await generator.image(at: time).image
            histogram.add(try renderer.paletteSample(frame))
        }
        let rgb = try histogram.palette(colors: 15)
        let expected = IndexedPalette(optimizedRGB: rgb, reservingTransparency: true)
        let bytes = try Data(contentsOf: output)
        let table = Array(bytes.dropFirst(13).prefix(expected.rgb.count))
        #expect(table == expected.rgb)
    }

    @Test func mappingLookaheadRequiresAnAnimationAndAtMostFourMiBOfIndices() {
        var settings = ExportSettings(start: 0, end: 1, fps: 2, width: 2048, height: 2048,
                                      crop: Crop(), format: .gif)
        #expect(AnimationExporter.canOverlapMapping(settings))
        settings.width += 1
        #expect(!AnimationExporter.canOverlapMapping(settings))
        settings.width -= 1
        settings.format = .apng
        #expect(!AnimationExporter.canOverlapMapping(settings))
        settings.reduceAPNGColors = true
        #expect(AnimationExporter.canOverlapMapping(settings))
        settings.fps = 1
        #expect(!AnimationExporter.canOverlapMapping(settings))
    }

    @Test func sourceBatchReservesTheFirstPictureAndAccountsForRowStride() {
        #expect(AnimationExporter.batchSize(bytesPerRow: 960 * 4, height: 540) == 12)
        #expect(AnimationExporter.batchSize(bytesPerRow: 1920 * 4, height: 1080) == 11)
        #expect(AnimationExporter.batchSize(bytesPerRow: 3840 * 4, height: 2160) == 2)
        #expect(AnimationExporter.batchSize(bytesPerRow: 4096 * 4, height: 2160) == 1)
        #expect(AnimationExporter.batchSize(bytesPerRow: 7680 * 4, height: 4320) == 1)
    }

    // Exercise both rendered-frame cache paths and cancellation with a pending indexed write.
    @Test(arguments: [(OutputFormat.gif, false, 0.05, 10.0), (.gif, false, 0.5, 10.0),
                      (.apng, true, 0.05, 10.0), (.apng, true, 0.5, 10.0),
                      (.apng, false, 0.05, 10.0), (.apng, false, 0.90, 10.0),
                      (.gif, false, 0.1, 36.0), (.gif, false, 0.98, 36.0),
                      (.apng, true, 0.1, 36.0), (.apng, true, 0.98, 36.0)])
    func testCancellationPreservesExistingFile(format: OutputFormat, indexedPNG: Bool, cancelAt: Double, fps: Double) async throws {
        let settings = ExportSettings(start: 0, end: 2, fps: fps, width: 40, height: 24,
                                      crop: Crop(), format: format, reduceAPNGColors: indexedPNG)
        try await checkCancellation(settings, cancelAt: cancelAt)
    }

    @Test(arguments: [0.1, 0.2, 0.7])
    func cancellationDuringPalindromePreparationAndReturn(cancelAt: Double) async throws {
        var settings = ExportSettings(start: 0, end: 2, fps: 10, width: 40, height: 24, crop: Crop(),
                                      optimizePalette: false, loopType: .palindrome)
        try await checkCancellation(settings, cancelAt: cancelAt)
        settings.colorMode = .automatic
        try await checkCancellation(settings, cancelAt: cancelAt)
        settings.colorMode = .custom
        settings.format = .apng
        settings.reduceAPNGColors = true
        try await checkCancellation(settings, cancelAt: cancelAt)
        // More than 240 samples, including held pictures.
        settings.optimizePalette = true
        settings.fps = 125
        try await checkCancellation(settings, cancelAt: cancelAt)
    }

    @Test func filteredPaletteCancellationPreservesDestination() async throws {
        let blur = try #require(VideoFilter.groups.flatMap(\.filters).first { $0.title == "Gaussian Blur" })
        var settings = ExportSettings(start: 0, end: 2, fps: 36, width: 40, height: 24,
                                      crop: Crop(), format: .apng, reduceAPNGColors: true)
        settings.filters = [VideoFilter(blur)]
        #expect(AnimationExporter.samplesRenderedFrames(settings))
        try await checkCancellation(settings, cancelAt: 0.1)
        settings.filters[0].enabled = false
        #expect(!AnimationExporter.samplesRenderedFrames(settings))
    }

    @Test func cancellationAfterFillingMoreThan64MiBPreservesDestination() async throws {
        // At 18% progress, 18 of 20 source frames have been cached (72 MiB).
        var settings = ExportSettings(start: 0, end: 2, fps: 10, width: 1024, height: 1024, crop: Crop())
        #expect(AnimationExporter.canReuseRenderedFrames(settings))
        #expect(!AnimationExporter.samplesRenderedFrames(settings))
        try await checkCancellation(settings, cancelAt: 0.18)

        settings.format = .apng
        settings.reduceAPNGColors = true
        settings.optimizePalette = false
        settings.loopType = .palindrome
        #expect(AnimationExporter.canReuseRenderedFrames(settings))
        try await checkCancellation(settings, cancelAt: 0.18)
    }

    private func checkCancellation(_ settings: ExportSettings, cancelAt: Double) async throws {
        let folder = try directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let info = try await VideoInfo.load(fixture(in: folder))
        let output = folder.appendingPathComponent("existing.\(settings.format.fileExtension)")
        let original = Data("keep me".utf8)
        try original.write(to: output)
        let task = Task {
            try await AnimationExporter().export(info: info, settings: settings, to: output) { progress in
                if progress >= cancelAt { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(try Data(contentsOf: output) == original)
        let remaining = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        #expect(!remaining.contains { $0.hasPrefix(".loopsmith-") })
    }

    @Test func exportProtectsSourceAndNonFileDestinations() async throws {
        let folder = try directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let info = try await VideoInfo.load(fixture(in: folder))
        let original = try Data(contentsOf: info.url)
        let link = folder.appendingPathComponent("linked.gif")
        try FileManager.default.linkItem(at: info.url, to: link)
        let settings = ExportSettings(start: 0, end: 1, fps: 10, width: 40, height: 24, crop: Crop())
        let dangling = folder.appendingPathComponent("dangling.gif")
        try FileManager.default.createSymbolicLink(at: dangling, withDestinationURL: folder.appendingPathComponent("missing"))
        for destination in [info.url, link, folder, dangling] {
            await #expect(throws: LoopsmithError.self) {
                try await AnimationExporter().export(info: info, settings: settings, to: destination) { _ in
                    Issue.record("An invalid destination reached the encoder")
                }
            }
        }
        #expect(try Data(contentsOf: info.url) == original)
        #expect(try Data(contentsOf: link) == original)
    }

    @Test func fallbackFileIdentityFollowsLinksAndRejectsUnknownFiles() throws {
        let folder = try directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("source.mov")
        let other = folder.appendingPathComponent("other.gif")
        let hard = folder.appendingPathComponent("hard.gif")
        let symbolic = folder.appendingPathComponent("symbolic.gif")
        try Data([1]).write(to: source)
        try Data([1]).write(to: other)
        try FileManager.default.linkItem(at: source, to: hard)
        try FileManager.default.createSymbolicLink(at: symbolic, withDestinationURL: source)
        #expect(try AnimationExporter.sameFileByStat(source, source))
        #expect(try AnimationExporter.sameFileByStat(source, hard))
        #expect(try AnimationExporter.sameFileByStat(symbolic, hard))
        #expect(try !AnimationExporter.sameFileByStat(source, other))
        #expect(throws: LoopsmithError.self) {
            try AnimationExporter.sameFileByStat(source, folder.appendingPathComponent("missing"))
        }
    }

    @Test func verificationFallbackPreservesEveryByteAfterLocalCopyIsRemoved() throws {
        let folder = try directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("export.png")
        var bytes = Data(repeating: 87, count: (2 << 20) + 1)
        bytes[1 << 20] = 45
        bytes[2 << 20] = 93
        try bytes.write(to: url)
        let direct = try AnimationExporter.unmappableFileData(at: url, readLimit: bytes.count)
        let copied = try AnimationExporter.unmappableFileData(at: url, readLimit: bytes.count - 1)
        try FileManager.default.removeItem(at: url)
        #expect(direct == bytes && copied == bytes)
        #expect(throws: (any Error).self) { try AnimationExporter.unmappableFileData(at: url) }
    }

    @Test func cancelledVerificationStopsBeforeCopyingLargeExports() async throws {
        let folder = try directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("export.png")
        try Data([1]).write(to: url)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try AnimationExporter.unmappableFileData(at: url, readLimit: 0)
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(try Data(contentsOf: url) == Data([1]))
    }

    @Test func publicationRechecksDestinationAfterEncoding() throws {
        let folder = try directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("source.mov")
        let temporary = folder.appendingPathComponent("temporary.gif")
        let destination = folder.appendingPathComponent("output.gif")
        try Data([1]).write(to: source)
        try Data([2]).write(to: temporary)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
        #expect(throws: LoopsmithError.self) {
            try AnimationExporter.publish(temporary, to: destination, source: source, automaticGIF: nil)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: destination.path).isEmpty)
        #expect(try Data(contentsOf: temporary) == Data([2]))
    }

    @Test func webPRefusesToWriteOrPublishASymbolicLink() throws {
        let folder = try directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("source.mov")
        let temporary = folder.appendingPathComponent("export.webp")
        let destination = folder.appendingPathComponent("result.webp")
        try Data([42]).write(to: source)
        try FileManager.default.createSymbolicLink(at: temporary, withDestinationURL: source)
        let encoder = try #require(LoopsmithWebPCreate(2, 2, 0, 1, 50, 4, 0, 1 << 20))
        defer { LoopsmithWebPDestroy(encoder) }
        let frame = [UInt8](repeating: 255, count: 16)
        try #require(LoopsmithWebPAdd(encoder, frame, 8, 0) != 0)
        var animated: Int32 = 0
        #expect(LoopsmithWebPFinish(encoder, 100, temporary.path, &animated) == 0)
        #expect(throws: LoopsmithError.self) {
            try AnimationExporter.publish(temporary, to: destination, source: source, automaticGIF: nil)
        }
        #expect(try Data(contentsOf: source) == Data([42]))
        #expect(!FileManager.default.fileExists(atPath: destination.path))
    }

    @Test func leadInAloneIsNotAnExportableRange() throws {
        var settings = ExportSettings(start: 0.9985, end: 0.999, fps: 10, width: 20, height: 20, crop: Crop())
        for end in [0.999, 1.0] {
            settings.end = end
            #expect(throws: LoopsmithError.self) { try settings.validate(duration: 2, firstFrameTime: 1) }
        }
        settings.end = 1.1
        try settings.validate(duration: 2, firstFrameTime: 1)
    }

    @Test func testInvalidSettings() throws {
        for crop in [Crop(x: -0.1), Crop(width: 0), Crop(x: 0.5, width: 0.7)] {
            let settings = ExportSettings(start: 0, end: 1, fps: 10, width: 20, height: 20, crop: crop)
            #expect(throws: LoopsmithError.self) { try settings.validate(duration: 2) }
        }
        let reversed = ExportSettings(start: 2, end: 1, fps: 10, width: 20, height: 20, crop: Crop())
        #expect(throws: LoopsmithError.self) { try reversed.validate(duration: 2) }
    }

    @Test(arguments: DitherMethod.allCases)
    func testPalindromeExportReversesFramesWithoutRepeatedEndpoints(dither: DitherMethod) async throws {
        try await checkPalindromeGIF(dither: dither, optimizePalette: true, mode: .custom)
    }

    @Test(arguments: GIFColorMode.allCases)
    func palindromeGIFWithoutPaletteSampling(mode: GIFColorMode) async throws {
        try await checkPalindromeGIF(dither: .bayer3, optimizePalette: false, mode: mode)
    }

    private func checkPalindromeGIF(dither: DitherMethod, optimizePalette: Bool, mode: GIFColorMode) async throws {
        let folder = try directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let info = try await VideoInfo.load(fixture(in: folder))
        let output = folder.appendingPathComponent("palindrome.gif")
        let settings = ExportSettings(start: 0, end: 1, fps: 5, width: 80, height: 48,
                                      crop: Crop(), optimizePalette: optimizePalette, dither: dither,
                                      colorMode: mode, loopType: .palindrome)
        #expect(settings.frameIndices == [0, 1, 2, 3, 4, 3, 2, 1])
        #expect(settings.frameCount == 8)
        #expect(abs(settings.outputDuration - 1.6) < 0.001)
        try await AnimationExporter().export(info: info, settings: settings, to: output) { _ in }
        let source = try #require(CGImageSourceCreateWithURL(output as CFURL, nil))
        #expect(CGImageSourceGetCount(source) == 8)
        let frames = try (0..<8).map { index -> Data in
            let image = try #require(CGImageSourceCreateImageAtIndex(source, index, nil))
            let context = CGContext(data: nil, width: 80, height: 48, bitsPerComponent: 8, bytesPerRow: 320,
                                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            context.draw(image, in: CGRect(x: 0, y: 0, width: 80, height: 48))
            return Data(bytes: context.data!, count: 320 * 48)
        }
        #expect(frames[0] != frames[1])
        #expect(frames[1] == frames[7])
        #expect(frames[2] == frames[6])
        #expect(frames[3] == frames[5])
        var duration = 0.0
        for index in 0..<8 {
            let props = CGImageSourceCopyPropertiesAtIndex(source, index, nil)! as NSDictionary
            let gif = props[kCGImagePropertyGIFDictionary] as! NSDictionary
            duration += (gif[kCGImagePropertyGIFUnclampedDelayTime] as! NSNumber).doubleValue
        }
        #expect(abs(duration - 1.6) < 0.011)
    }

    @Test func testShortPalindromeAndOutputFrameLimit() throws {
        var settings = ExportSettings(start: 0, end: 0.1, fps: 10, width: 20, height: 20,
                                      crop: Crop(), loopType: .palindrome, loopCount: 1)
        #expect(settings.frameIndices == [0])
        #expect(settings.frameCount == 1)
        settings.end = 0.2
        #expect(settings.frameIndices == [0, 1, 0])
        #expect(settings.frameCount == 3)
        settings.loopCount = 0
        #expect(settings.frameIndices == [0, 1])
        settings.loopCount = 1
        settings.end = 1000
        #expect(throws: LoopsmithError.self) { try settings.validate(duration: 1000) }
    }
}
