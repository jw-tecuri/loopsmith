import Foundation
import AVFoundation
import ImageIO
import UniformTypeIdentifiers
import CWebP

public enum AnimationExportOutcome: Sendable {
    case asRequested
    case stillImage
}

public actor AnimationExporter {
    /// Progress reported once every frame is added when ImageIO still has to encode them all
    /// (`ExportSettings.finishesInImageIO`); 1.0 follows when the file is complete.
    public static let finishingProgress = 0.8
    public static let recompressionProgress = 0.9
    private let webpByteLimit: Int

    public init() { webpByteLimit = Int(ProcessInfo.processInfo.physicalMemory / 4) }
    init(webpByteLimit: Int) { self.webpByteLimit = webpByteLimit }

    /// Budget 96 MiB of source pixels including the retained first frame.
    /// Always allow one more frame, even when a single source image exceeds the budget.
    static func batchSize(bytesPerRow: Int, height: Int) -> Int {
        let capacity = (96 * 1024 * 1024) / max(1, bytesPerRow) / max(1, height)
        return min(12, max(1, capacity - 1))
    }

    /// Submit in chronological order even on reverse and palindrome passes.
    /// Drain the entire sequence before retrying so requests never overlap.
    private func decodeBatch(_ requests: [Int: CMTime], info: VideoInfo,
                             generator: AVAssetImageGenerator) async throws -> [Int: CGImage] {
        var images = [Int: CGImage]()
        for await result in generator.images(for: requests.values.sorted()) {
            try Task.checkCancellation()
            if case let .success(requested, frame, _) = result {
                images[info.presentationIndex(after: requested.seconds)] = frame
            }
        }
        try Task.checkCancellation()
        // Discard partial results. The caller retries at the original sample times.
        return images.count == requests.count ? images : [:]
    }

    private func webpError(_ encoder: OpaquePointer) -> LoopsmithError {
        if LoopsmithWebPOutputLimitExceeded(encoder) != 0 { return .webpSizeLimit }
        return .encoding("WebP: " + String(cString: LoopsmithWebPError(encoder)))
    }
    /// Encodes inside a hidden folder beside `url` and replaces `url` after encoding and any verification succeed.
    /// Removing the whole folder also removes ImageIO's own scratch files after a cancel or error.
    @discardableResult
    public func export(info: VideoInfo, settings requestedSettings: ExportSettings, to url: URL,
                       progress: @Sendable (Double) async -> Void) async throws -> AnimationExportOutcome {
        let settings = requestedSettings.forVideo(info)
        try settings.validate(duration: info.duration, firstFrameTime: info.firstFrameTime)
        let workspace = url.deletingLastPathComponent().appendingPathComponent(".loopsmith-\(UUID().uuidString)", isDirectory: true)
        // Its own error names the folder and the reason (permissions, a read-only volume, a full disk).
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: workspace) }
        let temporary = workspace.appendingPathComponent("export.\(settings.format.fileExtension)")
        let generator = VideoInfo.frameGenerator(for: AVURLAsset(url: info.url))
        defer { generator.cancelAllCGImageGeneration() }
        // Every sample takes the frame containing its time, aimed only by the file's own frame-time rounding,
        // measured from Start's raster frame (`VideoInfo.samplingAim`). Sample 0 is decoded once.
        let aim = info.samplingAim(phase: info.framePhase(at: settings.start))
        func requestTime(_ index: Int) -> CMTime {
            info.frameTime(settings.start + settings.sourceOffset(index), before: settings.end, aim: aim)
        }
        try Task.checkCancellation()
        let startTime = requestTime(0)
        let startImage = try await generator.image(at: startTime).image
        let firstPicture = info.presentationIndex(after: startTime.seconds)
        var batchSize = info.frameTimes.isEmpty ? 1 : Self.batchSize(bytesPerRow: startImage.bytesPerRow, height: startImage.height)
        var batch = [Int: CGImage]()
        // Multiple requests in the same held picture can fail in AVFoundation's
        // batch decoder. Request it once, then reuse it in the original sample order.
        func image(at position: Int, in order: [Int]) async throws -> CGImage {
            try Task.checkCancellation()
            let time = requestTime(order[position])
            if time == startTime { return startImage }
            if batchSize == 1 {
                return try await generator.image(at: time).image
            }
            let picture = info.presentationIndex(after: time.seconds)
            if picture == firstPicture { return startImage }
            if let cached = batch[picture] { return cached }

            // Release the previous batch before allocating the next one.
            batch.removeAll()
            var requests = [Int: CMTime]()
            for index in order[position...].prefix(batchSize) {
                let request = requestTime(index)
                let key = info.presentationIndex(after: request.seconds)
                if key != firstPicture && requests[key] == nil { requests[key] = request }
            }
            batch = try await decodeBatch(requests, info: info, generator: generator)
            if let frame = batch[picture] { return frame }
            // A decoder may reject overlapping requests even after grouping by
            // timestamp. Finish this export with individual exact requests. A
            // failure at an individual time still propagates to the caller.
            batchSize = 1
            return try await generator.image(at: time).image
        }
        var palette: IndexedPalette?
        if settings.usesPalette {
            let reserve = settings.reservesTransparency
            if settings.optimizePalette {
                var histogram = PaletteHistogram()
                let samples = min(60, settings.sourceFrameCount)
                let scale = min(1, 160.0/Double(max(settings.width,settings.height)))
                let indices = (0..<samples).map { samples == 1 ? 0 : $0 * (settings.sourceFrameCount - 1) / (samples - 1) }
                for sample in indices.indices {
                    let frame = try await image(at: sample, in: indices)
                    try autoreleasepool {
                        let small = try FrameProcessor.render(frame, crop: settings.crop,
                            width: max(1,Int(Double(settings.width)*scale)), height: max(1,Int(Double(settings.height)*scale)))
                        histogram.add(try rgbaBytes(small))
                    }
                    await progress(0.2*Double(sample+1)/Double(samples))
                }
                try Task.checkCancellation()
                let rgb = histogram.palette(colors: settings.colors - (reserve ? 1 : 0))
                palette = IndexedPalette(rgb: rgb, reservingTransparency: reserve)
            } else { palette = .fixed(colors: settings.colors, reservingTransparency: reserve) }
        }
        let gif: GIFWriter?
        if settings.format == .gif, let palette {
            gif = try GIFWriter(url: temporary, width: settings.width, height: settings.height,
                                palette: palette.rgb, loopCount: settings.loopCount)
        } else { gif = nil }
        var automaticGIF: CGImageDestination?
        if settings.format == .gif && settings.colorMode == .automatic {
            guard let destination = CGImageDestinationCreateWithURL(temporary as CFURL, UTType.gif.identifier as CFString, settings.frameCount, nil) else { throw LoopsmithError.encoding("ImageIO could not create the GIF") }
            automaticGIF = destination
            // ImageIO takes total plays here and writes the GIF repeat count itself.
            if settings.loopCount != 1 {
                CGImageDestinationSetProperties(destination, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: settings.loopCount]] as CFDictionary)
            }
        }
        var png: CGImageDestination?
        if settings.format == .apng {
            guard let destination = CGImageDestinationCreateWithURL(temporary as CFURL, UTType.png.identifier as CFString, settings.frameCount, nil) else { throw LoopsmithError.encoding("ImageIO could not create the APNG") }
            png = destination
            CGImageDestinationSetProperties(destination, [kCGImagePropertyPNGDictionary: [kCGImagePropertyAPNGLoopCount: settings.loopCount]] as CFDictionary)
        }
        var webp: OpaquePointer?
        if settings.format == .webp {
            webp = LoopsmithWebPCreate(Int32(settings.width), Int32(settings.height), Int32(settings.loopCount),
                                      settings.webpLossless ? 1 : 0, Float(settings.webpEncoderQuality),
                                      Int32(settings.compression.webpMethod), settings.compression.webpMinimizeSize ? 1 : 0, webpByteLimit)
            guard webp != nil else { throw LoopsmithError.encoding("libwebp could not start the encoder") }
        }
        defer { if let webp { LoopsmithWebPDestroy(webp) } }
        var timestamp = 0
        let base = settings.usesPalette && settings.optimizePalette ? 0.2 : 0
        let framesDone = settings.finishesInImageIO ? Self.finishingProgress : 1
        let order = settings.frameIndices
        for (outputIndex, sourceIndex) in order.enumerated() {
            let frame = try await image(at: outputIndex, in: order)
            try Task.checkCancellation()
            let delayTicks = settings.outputDelayTicks(outputIndex: outputIndex, sourceIndex: sourceIndex)
            let delay = delayTicks / settings.delayTicksPerSecond
            try autoreleasepool {
                let rendered = try FrameProcessor.render(frame, crop: settings.crop, width: settings.width, height: settings.height)
                if let palette, let gif {
                    try gif.add(palette.indices(rgbaBytes(rendered), width: settings.width, dither: settings.dither), delay: delay)
                } else if let automaticGIF {
                    CGImageDestinationAddImage(automaticGIF, rendered, [kCGImagePropertyGIFDictionary: [
                        kCGImagePropertyGIFDelayTime: delay, kCGImagePropertyGIFUnclampedDelayTime: delay
                    ]] as CFDictionary)
                } else if let png {
                    let output = try palette.map { try $0.indexedImage(rgbaBytes(rendered), width: settings.width, height: settings.height, dither: settings.dither) } ?? rendered
                    CGImageDestinationAddImage(png, output, [kCGImagePropertyPNGDictionary: [
                        kCGImagePropertyAPNGDelayTime: delay, kCGImagePropertyAPNGUnclampedDelayTime: delay
                    ]] as CFDictionary)
                } else if let webp {
                    let bytes = try rgbaBytes(rendered)
                    guard bytes.withUnsafeBufferPointer({ LoopsmithWebPAdd(webp, $0.baseAddress, Int32(settings.width*4), Int32(timestamp)) }) != 0 else {
                        throw webpError(webp)
                    }
                }
            }
            if webp != nil { timestamp += Int(delayTicks) }
            await progress(base + (framesDone-base)*Double(outputIndex+1)/Double(order.count))
        }
        batch.removeAll()
        try Task.checkCancellation()
        try gif?.finish()
        if let destination = automaticGIF ?? png {
            let finished = CGImageDestinationFinalize(destination)
            try Task.checkCancellation()
            if !finished {
                if automaticGIF != nil { throw LoopsmithError.incompleteAutomaticGIF }
                throw LoopsmithError.encoding("ImageIO could not finish the APNG")
            }
        }
        var result = temporary
        let outcome: AnimationExportOutcome
        if let webp {
            var animated: Int32 = 0
            guard LoopsmithWebPFinish(webp, Int32(timestamp), temporary.path, &animated) != 0 else { throw webpError(webp) }
            outcome = animated != 0 ? .asRequested : .stillImage
        } else if png != nil {
            outcome = try Self.verifyPNG(at: temporary, settings: settings)
            if settings.compression.pngLevel > 0 {
                result = workspace.appendingPathComponent("compressed.png")
                await progress(Self.recompressionProgress)
                try await PNGRecompression.write(from: temporary, to: result, settings: settings) { written in
                    // Reserve the final step for verification and publication.
                    let fraction = Double(written) / Double(settings.frameCount + 1)
                    await progress(Self.recompressionProgress + (1 - Self.recompressionProgress) * fraction)
                }
                _ = try Self.verifyPNG(at: result, settings: settings)
            }
        } else {
            outcome = .asRequested
        }
        try Self.publish(result, to: url, automaticGIF: automaticGIF == nil ? nil : settings)
        await progress(1)
        return outcome
    }

    static func publish(_ temporary: URL, to url: URL, automaticGIF: ExportSettings?) throws {
        if let automaticGIF {
            try verifyAutomaticGIF(at: temporary, settings: automaticGIF)
        }
        try Task.checkCancellation()
        if FileManager.default.fileExists(atPath: url.path) {
            _ = try FileManager.default.replaceItemAt(url, withItemAt: temporary)
        } else { try FileManager.default.moveItem(at: temporary, to: url) }
    }

    private static func verifyAutomaticGIF(at url: URL, settings: ExportSettings) throws {
        try Task.checkCancellation()
        let bytes = try Data(contentsOf: url, options: .alwaysMapped)
        let frameCount = settings.frameCount
        var source: CGImageSource?
        let complete = try GIFValidation.complete(bytes, width: settings.width, height: settings.height, frameCount: frameCount) { index in
            if source == nil {
                source = CGImageSourceCreateWithData(bytes as CFData, [kCGImageSourceShouldCache: false] as CFDictionary)
            }
            guard let source, CGImageSourceGetCount(source) == frameCount else { return false }
            return autoreleasepool {
                CGImageSourceCreateImageAtIndex(source, index, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) != nil &&
                    CGImageSourceGetStatusAtIndex(source, index) == .statusComplete
            }
        }
        guard complete else { throw LoopsmithError.incompleteAutomaticGIF }
    }

    /// Walk chunk boundaries without decoding or copying the compressed frames. ImageIO can
    /// finalize a single sample as a plain PNG, which has no timing or loop metadata.
    static func verifyPNG(at url: URL, settings: ExportSettings) throws -> AnimationExportOutcome {
        let data = try Data(contentsOf: url, options: .alwaysMapped)
        let error = LoopsmithError.encoding("ImageIO wrote an incomplete PNG")
        guard data.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]) else { throw error }
        func word(at index: Int) -> Int {
            data[index..<(index + 4)].reduce(0) { ($0 << 8) | Int($1) }
        }
        var offset = 8
        var animated = false, hasImage = false, frameHasData = false
        var defaultImageIsFrame = false
        var frames = 0
        while data.count - offset >= 12 {
            try Task.checkCancellation()
            let length = word(at: offset)
            guard length <= data.count - offset - 12 else { throw error }
            let type = String(decoding: data[(offset + 4)..<(offset + 8)], as: UTF8.self)
            let payload = offset + 8
            if offset == 8 {
                guard type == "IHDR", length == 13, word(at: payload) == settings.width,
                      word(at: payload + 4) == settings.height else { throw error }
            }
            offset += 12 + length // Length, type, data, and CRC.
            switch type {
            case "acTL":
                guard !animated, !hasImage, length == 8, word(at: payload) == settings.frameCount else { throw error }
                animated = true
            case "fcTL":
                guard animated, length == 26, frames == 0 || frameHasData else { throw error }
                // The first fcTL may follow IDAT when the default image is a separate poster.
                if frames == 0 { defaultImageIsFrame = !hasImage }
                frames += 1
                frameHasData = false
            case "IDAT":
                guard frames == 0 || (frames == 1 && defaultImageIsFrame) else { throw error }
                if length > 0 { hasImage = true; frameHasData = true }
            case "fdAT":
                guard hasImage, frames > (defaultImageIsFrame ? 1 : 0), length >= 4 else { throw error }
                if length > 4 { frameHasData = true }
            case "IEND":
                guard length == 0, offset == data.count, hasImage, frameHasData,
                      (animated ? frames : 1) == settings.frameCount else { throw error }
                return animated ? .asRequested : .stillImage
            default: break
            }
        }
        throw error
    }
}
