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
    private let webpByteLimit: Int

    public init() { webpByteLimit = Int(ProcessInfo.processInfo.physicalMemory / 4) }
    init(webpByteLimit: Int) { self.webpByteLimit = webpByteLimit }

    /// Budget 96 MiB of source pixels including the retained first frame.
    /// Always allow one more frame, even when a single source image exceeds the budget.
    static func batchSize(bytesPerRow: Int, height: Int, overlapping: Bool = false) -> Int {
        let capacity = (96 * 1024 * 1024) / max(1, bytesPerRow) / max(1, height)
        return min(12, max(1, (capacity - 1) / (overlapping ? 2 : 1)))
    }

    private static let paletteSampleLimit = 60

    // Only keep complete sets of rendered RGBA frames. The palette pass visits
    // every source index in order for these clips, even for reverse and palindrome.
    static func canReusePaletteFrames(_ settings: ExportSettings) -> Bool {
        let count = settings.sourceFrameCount
        return settings.usesOptimizedPalette && count > 1 && count <= paletteSampleLimit
            && settings.width > 0 && settings.height > 0
            && count <= (64 * 1024 * 1024) / 4 / settings.width / settings.height
    }

    /// One child at a time owns decoding. A nil batch requests a serial retry
    /// from its first position. Errors cancel and join the child before returning.
    static func processBatches<Batch: Sendable>(
        count: Int, size: Int, overlapping: Bool,
        decode: @escaping @Sendable (Range<Int>) async throws -> Batch?,
        consume: (Int, Batch) async throws -> Void
    ) async throws -> Int {
        try await withThrowingTaskGroup(of: Batch?.self) { group in
            var position = 0
            while position < count {
                try Task.checkCancellation()
                let range = position..<min(position + size, count)
                let batch: Batch?
                // An empty group means no prefetch. A child returning nil instead
                // signals an incomplete batch and must trigger the serial fallback.
                if let prefetched = try await group.next() {
                    batch = prefetched
                } else {
                    batch = try await decode(range)
                }
                try Task.checkCancellation()
                guard let batch else { break }
                if overlapping && range.upperBound < count {
                    let next = range.upperBound..<min(range.upperBound + size, count)
                    group.addTask { try await decode(next) }
                }
                try await consume(position, batch)
                position = range.upperBound
            }
            return position
        }
    }

    // Each export owns its generator and issues only one request or batch at a time.
    // AVFoundation can report its own error when cancellation interrupts a request.
    private static func decoding<T>(with generator: AVAssetImageGenerator,
                                    _ operation: () async throws -> T) async throws -> T {
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            do {
                let value = try await operation()
                try Task.checkCancellation()
                return value
            } catch {
                try Task.checkCancellation()
                throw error
            }
        } onCancel: {
            generator.cancelAllCGImageGeneration()
        }
    }

    private static func decodeBatch(_ times: [CMTime], info: VideoInfo, generator: AVAssetImageGenerator,
                                    firstPicture: Int, startImage: CGImage) async throws -> [CGImage]? {
        try Task.checkCancellation()
        // Held pictures may cover several requests. Submit each once, in chronological
        // order, then restore output order (including reverse and palindrome).
        let keys = times.map { info.presentationIndex(after: $0.seconds) }
        var requests = [Int: CMTime]()
        for (key, time) in zip(keys, times) where key != firstPicture && requests[key] == nil {
            requests[key] = time
        }
        var images = [firstPicture: startImage]
        if !requests.isEmpty {
            try await decoding(with: generator) {
                for await result in generator.images(for: requests.values.sorted()) {
                    try Task.checkCancellation()
                    if case let .success(requested, frame, _) = result {
                        images[info.presentationIndex(after: requested.seconds)] = frame
                    }
                }
            }
        }
        let frames = keys.compactMap { images[$0] }
        return frames.count == times.count ? frames : nil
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
        try Task.checkCancellation()
        _ = try Self.canReplace(url, source: info.url)
        do {
            return try await encode(info: info, settings: requestedSettings, to: url, allowKey: true, progress: progress)
        } catch APNGWriter.Retry.opaque(let completed) {
            try Task.checkCancellation()
            // The first attempt's staging directory has already been removed.
            return try await encode(info: info, settings: requestedSettings, to: url, allowKey: false) { value in
                await progress(completed + (1 - completed) * value)
            }
        }
    }

    private func encode(info: VideoInfo, settings requestedSettings: ExportSettings, to url: URL,
                        allowKey: Bool, progress: @Sendable (Double) async -> Void) async throws -> AnimationExportOutcome {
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
        @Sendable func requestTime(_ index: Int) -> CMTime {
            info.frameTime(settings.start + settings.sourceOffset(index), before: settings.end, aim: aim)
        }
        func decodeFrame(at time: CMTime) async throws -> CGImage {
            try await Self.decoding(with: generator) { try await generator.image(at: time).image }
        }
        let startTime = requestTime(0)
        let startImage = try await decodeFrame(at: startTime)
        let firstPicture = info.presentationIndex(after: startTime.seconds)
        var useBatches = !info.frameTimes.isEmpty
        func processFrames(_ order: [Int], prefetch: Bool,
                           consume: (Int, CGImage) async throws -> Void) async throws {
            let single = Self.batchSize(bytesPerRow: startImage.bytesPerRow, height: startImage.height)
            let paired = Self.batchSize(bytesPerRow: startImage.bytesPerRow, height: startImage.height, overlapping: true)
            let overlap = prefetch && paired > 1 && order.count > single
            var position = 0
            if useBatches && single > 1 {
                position = try await Self.processBatches(count: order.count, size: overlap ? paired : single,
                                                        overlapping: overlap) { range in
                    try await Self.decodeBatch(order[range].map(requestTime), info: info, generator: generator,
                                               firstPicture: firstPicture, startImage: startImage)
                } consume: { start, frames in
                    for (offset, frame) in frames.enumerated() {
                        try Task.checkCancellation()
                        try await consume(start + offset, frame)
                    }
                }
                if position < order.count { useBatches = false }
            }
            // A rejected batch has fully drained. Retry its exact sample times individually.
            for index in position..<order.count {
                try Task.checkCancellation()
                let time = requestTime(order[index])
                let frame = time == startTime ? startImage : try await decodeFrame(at: time)
                try await consume(index, frame)
            }
        }
        func render(_ frame: CGImage) throws -> CGImage {
            try FrameProcessor.render(frame, crop: settings.crop, width: settings.width,
                                      height: settings.height, grayscale: settings.grayscale)
        }
        var renderedFrames = [[UInt8]]()
        var palette: IndexedPalette?
        var paletteProgress = 0.0
        if settings.usesPalette {
            let reserve = settings.reservesTransparency
            func samplePalette(_ add: ([UInt8]) -> Void) async throws {
                paletteProgress = 0.2
                let samples = min(Self.paletteSampleLimit, settings.sourceFrameCount)
                let reuseFrames = Self.canReusePaletteFrames(settings)
                let scale = min(1, 160.0 / Double(max(settings.width, settings.height)))
                let width = max(1, Int(Double(settings.width) * scale))
                let height = max(1, Int(Double(settings.height) * scale))
                let indices = (0..<samples).map { samples == 1 ? 0 : $0 * (settings.sourceFrameCount - 1) / (samples - 1) }
                try await processFrames(indices, prefetch: false) { sample, frame in
                    try autoreleasepool {
                        let small = try FrameProcessor.render(frame, crop: settings.crop, width: width,
                                                              height: height, grayscale: settings.grayscale)
                        let pixels = try rgbaBytes(small)
                        add(pixels)
                        if reuseFrames {
                            let fullSize = width == settings.width && height == settings.height
                            renderedFrames.append(fullSize ? pixels : try rgbaBytes(render(frame)))
                        }
                    }
                    await progress(paletteProgress * Double(sample + 1) / Double(samples))
                }
                try Task.checkCancellation()
            }
            if settings.usesOptimizedPalette {
                if settings.grayscale {
                    var histogram = GrayscaleHistogram()
                    try await samplePalette { histogram.add($0) }
                    palette = IndexedPalette(grayscale: histogram, colors: settings.colors, reservingTransparency: reserve)
                } else {
                    var histogram = PaletteHistogram()
                    try await samplePalette { histogram.add($0) }
                    let rgb = try histogram.palette(colors: settings.colors - (reserve ? 1 : 0))
                    palette = IndexedPalette(optimizedRGB: rgb, reservingTransparency: reserve)
                }
            } else if settings.grayscale {
                palette = .grayscale(colors: settings.colors, reservingTransparency: reserve)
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
        let png = settings.format == .apng
            ? try APNGWriter(url: temporary, settings: settings, palette: palette, allowKey: allowKey)
            : nil
        var webp: OpaquePointer?
        if settings.format == .webp {
            webp = LoopsmithWebPCreate(Int32(settings.width), Int32(settings.height), Int32(settings.loopCount),
                                      settings.webpLossless ? 1 : 0, Float(settings.webpEncoderQuality),
                                      Int32(settings.compression.webpMethod), settings.webpMinimizeSize ? 1 : 0, webpByteLimit)
            guard webp != nil else { throw LoopsmithError.encoding("libwebp could not start the encoder") }
        }
        defer { if let webp { LoopsmithWebPDestroy(webp) } }
        var timestamp = 0
        let framesDone = settings.finishesInImageIO ? Self.finishingProgress : 1
        let order = settings.frameIndices
        // ImageIO reserves its own finishing phase. The other writers reserve one
        // step for finalization and publication so only a saved file reaches 100%.
        let progressSteps = Double(order.count + (settings.finishesInImageIO ? 0 : 1))
        func encodeFrame(_ outputIndex: Int, _ frame: CGImage?) async throws {
            let sourceIndex = order[outputIndex]
            try Task.checkCancellation()
            let delayTicks = settings.outputDelayTicks(outputIndex: outputIndex, sourceIndex: sourceIndex)
            let delay = delayTicks / settings.delayTicksPerSecond
            try autoreleasepool {
                let bytes: [UInt8]
                if let frame {
                    let rendered = try render(frame)
                    if let automaticGIF {
                        CGImageDestinationAddImage(automaticGIF, rendered, [kCGImagePropertyGIFDictionary: [
                            kCGImagePropertyGIFDelayTime: delay, kCGImagePropertyGIFUnclampedDelayTime: delay
                        ]] as CFDictionary)
                        return
                    }
                    bytes = try rgbaBytes(rendered)
                } else {
                    bytes = renderedFrames[sourceIndex]
                }
                if let palette, let gif {
                    try gif.add(palette.indices(bytes, width: settings.width, dither: settings.effectiveDither), delay: delay)
                } else if let png {
                    try png.add(bytes, milliseconds: Int(delayTicks))
                } else if let webp {
                    guard bytes.withUnsafeBufferPointer({ LoopsmithWebPAdd(webp, $0.baseAddress, Int32(settings.width*4), Int32(timestamp)) }) != 0 else {
                        throw webpError(webp)
                    }
                }
            }
            if webp != nil { timestamp += Int(delayTicks) }
            // Divide first so the last Automatic GIF frame reaches finishingProgress exactly.
            let fraction = Double(outputIndex + 1) / progressSteps
            await progress(paletteProgress + (framesDone - paletteProgress) * fraction)
        }
        if renderedFrames.isEmpty {
            try await processFrames(order, prefetch: true, consume: encodeFrame)
        } else {
            for index in order.indices { try await encodeFrame(index, nil) }
        }
        try Task.checkCancellation()
        try gif?.finish()
        if let destination = automaticGIF {
            let finished = CGImageDestinationFinalize(destination)
            try Task.checkCancellation()
            guard finished else { throw LoopsmithError.incompleteAutomaticGIF }
        }
        let outcome: AnimationExportOutcome
        if let webp {
            var animated: Int32 = 0
            guard LoopsmithWebPFinish(webp, Int32(timestamp), temporary.path, &animated) != 0 else { throw webpError(webp) }
            outcome = animated != 0 ? .asRequested : .stillImage
        } else if let png {
            try png.finish()
            outcome = try Self.verifyPNG(at: temporary, settings: settings)
        } else {
            outcome = .asRequested
        }
        try Self.publish(temporary, to: url, source: info.url, automaticGIF: automaticGIF == nil ? nil : settings)
        await progress(1)
        return outcome
    }

    // Check before doing expensive work and again just before replacing an existing file.
    // Compare file identities so a different spelling or hard link cannot hide the input.
    private static func canReplace(_ url: URL, source: URL) throws -> Bool {
        guard FileManager.default.fileExists(atPath: url.path) else { return false }
        let target = try URL(fileURLWithPath: url.path).resourceValues(forKeys: [.isRegularFileKey, .fileResourceIdentifierKey])
        guard target.isRegularFile == true else {
            throw LoopsmithError.invalidSettings("Choose a regular file as the export destination.")
        }
        let input = try source.resolvingSymlinksInPath().resourceValues(forKeys: [.fileResourceIdentifierKey])
        guard let id = input.fileResourceIdentifier, let other = target.fileResourceIdentifier, !id.isEqual(other) else {
            throw LoopsmithError.invalidSettings("Choose a different file to avoid replacing the source video.")
        }
        return true
    }

    static func publish(_ temporary: URL, to url: URL, source: URL, automaticGIF: ExportSettings?) throws {
        if let automaticGIF {
            try verifyAutomaticGIF(at: temporary, settings: automaticGIF)
        }
        try Task.checkCancellation()
        if try canReplace(url, source: source) {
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

    /// Walk chunk boundaries without decoding or copying the compressed frames. A single
    /// sample is a plain PNG with no timing or loop metadata.
    static func verifyPNG(at url: URL, settings: ExportSettings) throws -> AnimationExportOutcome {
        let data = try Data(contentsOf: url, options: .alwaysMapped)
        let error = LoopsmithError.encoding("The exported PNG is incomplete")
        guard data.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]) else { throw error }
        func word(at index: Int) -> Int {
            data[index..<(index + 4)].reduce(0) { ($0 << 8) | Int($1) }
        }
        var offset = 8
        let order = settings.frameIndices
        let animated = order.count > 1
        let colorType: UInt8 = settings.usesPalette ? 3 : settings.grayscale ? 0 : 2
        var sawPalette = false
        var sawAnimationHeader = false
        var controls = 0, images = 0, sequence = 0
        while data.count - offset >= 12 {
            try Task.checkCancellation()
            let length = word(at: offset)
            guard length <= data.count - offset - 12 else { throw error }
            let type = String(decoding: data[(offset + 4)..<(offset + 8)], as: UTF8.self)
            let payload = offset + 8
            if offset == 8 {
                guard type == "IHDR", length == 13, word(at: payload) == settings.width,
                      word(at: payload + 4) == settings.height, data[payload + 8] == 8,
                      data[payload + 9] == colorType else { throw error }
            } else if type == "IHDR" {
                throw error
            }
            offset += 12 + length // Length, type, data, and CRC.
            // The direct writer emits one data chunk per frame, with the first
            // frame as the default image. Only fcTL and fdAT share a sequence.
            if type == "fcTL" || type == "fdAT" {
                guard length >= 4, word(at: payload) == sequence else { throw error }
                sequence += 1
            }
            switch type {
            case "PLTE":
                guard settings.usesPalette, !sawPalette, images == 0, length > 0,
                      length.isMultiple(of: 3), length / 3 <= settings.colors else { throw error }
                sawPalette = true
            case "acTL":
                guard animated, !sawAnimationHeader, length == 8,
                      word(at: payload) == settings.frameCount,
                      word(at: payload + 4) == settings.loopCount else { throw error }
                sawAnimationHeader = true
            case "fcTL":
                guard sawAnimationHeader, length == 26, controls == images, controls < order.count else { throw error }
                // The direct writer stores each delay as a 16-bit count of milliseconds over 1000.
                let delay = word(at: payload + 20)
                let expected = settings.outputDelayTicks(outputIndex: controls, sourceIndex: order[controls])
                guard Double(delay >> 16) == expected, delay & 0xffff == 1000,
                      data[payload + 24] == 0, data[payload + 25] <= 1 else { throw error }
                let width = word(at: payload + 4), height = word(at: payload + 8)
                guard width > 0, height > 0,
                      width + word(at: payload + 12) <= settings.width,
                      height + word(at: payload + 16) <= settings.height,
                      images > 0 || (width == settings.width && height == settings.height) else { throw error }
                controls += 1
            case "IDAT":
                guard images == 0, length > 0, sawPalette == settings.usesPalette,
                      controls == (animated ? 1 : 0) else { throw error }
                images += 1
            case "fdAT":
                guard images > 0, controls == images + 1, length > 4 else { throw error }
                images += 1
            case "IEND":
                guard length == 0, offset == data.count, images == settings.frameCount,
                      controls == (animated ? images : 0) else { throw error }
                return animated ? .asRequested : .stillImage
            default: break
            }
        }
        throw error
    }
}
