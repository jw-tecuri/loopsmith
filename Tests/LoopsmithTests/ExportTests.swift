import Testing
import AVFoundation
import ImageIO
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
        equal(info.width, 80); equal(info.height, 48)
        let output = folder.appendingPathComponent("output.gif")
        let settings = ExportSettings(start: 0.2, end: 1.4, fps: 15, width: 40, height: 12,
                                      crop: Crop(x: 0, y: 0, width: 1, height: 0.5))
        try await AnimationExporter().export(info: info, settings: settings, to: output) { _ in }
        let source = try unwrap(CGImageSourceCreateWithURL(output as CFURL, nil))
        equal(CGImageSourceGetCount(source), 18)
        let first = try unwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        equal(first.width, 40); equal(first.height, 12)
        let props = CGImageSourceCopyProperties(source, nil)! as NSDictionary
        let gif = props[kCGImagePropertyGIFDictionary] as! NSDictionary
        equal((gif[kCGImagePropertyGIFLoopCount] as? NSNumber)?.intValue, 0)
        var duration = 0.0
        for index in 0..<CGImageSourceGetCount(source) {
            let frame = CGImageSourceCopyPropertiesAtIndex(source, index, nil)! as NSDictionary
            let metadata = frame[kCGImagePropertyGIFDictionary] as! NSDictionary
            duration += (metadata[kCGImagePropertyGIFUnclampedDelayTime] as! NSNumber).doubleValue
        }
        equal(duration, 1.2, accuracy: 0.011)
        // Top-half crop must stay top-half: the fixture is red on top, blue on bottom.
        let ctx = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(first, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let bytes = ctx.data!.assumingMemoryBound(to: UInt8.self)
        greater(bytes[0], 180)
        less(bytes[2], 70)
    }

    @Test func testPortraitAndSinglePlayback() async throws {
        let folder = try directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let input = try await fixture(in: folder, rotated: true)
        let info = try await VideoInfo.load(input)
        equal(info.width, 48); equal(info.height, 80)
        let output = folder.appendingPathComponent("portrait.gif")
        // Also exercise successful replacement of an existing destination.
        try Data("previous output".utf8).write(to: output)
        let settings = ExportSettings(start: 0, end: 1, fps: 10, width: 24, height: 40, crop: Crop(), loopCount: 1)
        try await AnimationExporter().export(info: info, settings: settings, to: output) { _ in }
        let source = try unwrap(CGImageSourceCreateWithURL(output as CFURL, nil))
        let image = try unwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        equal(image.width, 24); equal(image.height, 40)
        // ImageIO reports an implicit loop count of 1 even with no loop extension.
        // Inspect the file itself: absent loop extensions mean a single playback.
        let data = try Data(contentsOf: output)
        isNil(data.range(of: Data("NETSCAPE2.0".utf8)))
        isNil(data.range(of: Data("ANIMEXTS1.0".utf8)))
    }

    @Test func testCancellationPreservesExistingFile() async throws {
        let folder = try directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let info = try await VideoInfo.load(fixture(in: folder))
        let output = folder.appendingPathComponent("existing.gif")
        let original = Data("keep me".utf8)
        try original.write(to: output)
        let task = Task {
            try await AnimationExporter().export(info: info, settings: ExportSettings(start: 0, end: 1, fps: 10,
                width: 40, height: 24, crop: Crop()), to: output) { _ in
                    withUnsafeCurrentTask { $0?.cancel() }
                }
        }
        do { _ = try await task.value; fail("Expected cancellation") }
        catch is CancellationError {} catch { fail("Unexpected error: \(error)") }
        equal(try Data(contentsOf: output), original)
        isFalse(try FileManager.default.contentsOfDirectory(atPath: folder.path).contains { $0.contains("loopsmith") })
    }

    @Test func testInvalidSettings() throws {
        for crop in [Crop(x: -0.1), Crop(width: 0), Crop(x: 0.5, width: 0.7)] {
            throwsError { try ExportSettings(start: 0, end: 1, fps: 10, width: 20, height: 20,
                                                   crop: crop).validate(duration: 2) }
        }
        throwsError { try ExportSettings(start: 2, end: 1, fps: 10, width: 20, height: 20,
                                               crop: Crop()).validate(duration: 2) }
    }

    @Test(arguments: [DitherMethod.ordered, .sierra, .floydSteinberg])
    func testPalindromeExportReversesFramesWithoutRepeatedEndpoints(dither: DitherMethod) async throws {
        let folder = try directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let info = try await VideoInfo.load(fixture(in: folder))
        let output = folder.appendingPathComponent("palindrome.gif")
        let settings = ExportSettings(start: 0, end: 1, fps: 5, width: 80, height: 48,
                                      crop: Crop(), dither: dither, loopType: .palindrome)
        #expect(settings.frameIndices == [0, 1, 2, 3, 4, 3, 2, 1])
        #expect(settings.frameCount == 8)
        #expect(abs(settings.outputDuration - 1.6) < 0.001)
        try await AnimationExporter().export(info: info, settings: settings, to: output) { _ in }
        let source = try unwrap(CGImageSourceCreateWithURL(output as CFURL, nil))
        #expect(CGImageSourceGetCount(source) == 8)
        let frames = try (0..<8).map { index -> Data in
            let image = try unwrap(CGImageSourceCreateImageAtIndex(source, index, nil))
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

// Compact assertions for the media checks; each reports failures at the caller's line.
private func equal<T: Equatable>(_ a: T, _ b: T, _ message: String = "", sourceLocation: SourceLocation = #_sourceLocation) {
    #expect(a == b, "\(message): \(a) != \(b)", sourceLocation: sourceLocation)
}
private func equal(_ a: Double, _ b: Double, accuracy: Double, sourceLocation: SourceLocation = #_sourceLocation) {
    #expect(abs(a - b) <= accuracy, sourceLocation: sourceLocation)
}
private func unwrap<T>(_ value: T?, sourceLocation: SourceLocation = #_sourceLocation) throws -> T {
    try #require(value, sourceLocation: sourceLocation)
}
private func greater<T: Comparable>(_ a: T, _ b: T, sourceLocation: SourceLocation = #_sourceLocation) {
    #expect(a > b, sourceLocation: sourceLocation)
}
private func less<T: Comparable>(_ a: T, _ b: T, sourceLocation: SourceLocation = #_sourceLocation) {
    #expect(a < b, sourceLocation: sourceLocation)
}
private func isNil<T>(_ value: T?, sourceLocation: SourceLocation = #_sourceLocation) {
    #expect(value == nil, sourceLocation: sourceLocation)
}
private func isFalse(_ value: Bool, sourceLocation: SourceLocation = #_sourceLocation) {
    #expect(!value, sourceLocation: sourceLocation)
}
private func fail(_ message: String, sourceLocation: SourceLocation = #_sourceLocation) {
    Issue.record("\(message)", sourceLocation: sourceLocation)
}
private func throwsError(sourceLocation: SourceLocation = #_sourceLocation, _ body: () throws -> Void) {
    do { try body(); Issue.record("Expected an error", sourceLocation: sourceLocation) } catch {}
}
