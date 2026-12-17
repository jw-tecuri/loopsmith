import Foundation
import AVFoundation
import ImageIO
import UniformTypeIdentifiers
import CWebP

public actor AnimationExporter {
    /// Progress reported once every frame is added when ImageIO still has to encode them all
    /// (`ExportSettings.finishesInImageIO`); 1.0 follows when the file is complete.
    public static let finishingProgress = 0.8
    private let webpByteLimit: Int

    public init() { webpByteLimit = Int(ProcessInfo.processInfo.physicalMemory / 4) }
    init(webpByteLimit: Int) { self.webpByteLimit = webpByteLimit }

    private func webpError(_ encoder: OpaquePointer) -> LoopsmithError {
        if LoopsmithWebPOutputLimitExceeded(encoder) != 0 { return .webpSizeLimit }
        return .encoding("WebP: " + String(cString: LoopsmithWebPError(encoder)))
    }
    /// Encodes inside a hidden folder beside `url` and replaces `url` only after encoding succeeds.
    /// Removing the whole folder also removes ImageIO's own scratch files after a cancel or error.
    public func export(info: VideoInfo, settings: ExportSettings, to url: URL,
                       progress: @Sendable (Double) async -> Void) async throws {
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
        let startImage = try await generator.image(at: info.frameTime(settings.start, before: settings.end, aim: aim)).image
        func image(_ index: Int) async throws -> CGImage {
            try Task.checkCancellation()
            if index == 0 { return startImage }
            return try await generator.image(at: info.frameTime(settings.start + settings.sourceOffset(index), before: settings.end, aim: aim)).image
        }
        var palette: IndexedPalette?
        if settings.usesPalette {
            if settings.optimizePalette {
                var histogram = PaletteHistogram()
                let samples = min(60, settings.sourceFrameCount)
                let scale = min(1, 160.0/Double(max(settings.width,settings.height)))
                for sample in 0..<samples {
                    let index = samples == 1 ? 0 : sample*(settings.sourceFrameCount-1)/(samples-1)
                    let frame = try await image(index)
                    try autoreleasepool {
                        let small = try FrameProcessor.render(frame, crop: settings.crop,
                            width: max(1,Int(Double(settings.width)*scale)), height: max(1,Int(Double(settings.height)*scale)))
                        histogram.add(try rgbaBytes(small))
                    }
                    await progress(0.2*Double(sample+1)/Double(samples))
                }
                try Task.checkCancellation()
                palette = IndexedPalette(rgb: histogram.palette(colors: settings.colors))
            } else { palette = .fixed(colors: settings.colors) }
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
                                      settings.webpLossless ? 1 : 0, Float(settings.webpEncoderQuality), webpByteLimit)
            guard webp != nil else { throw LoopsmithError.encoding("libwebp could not start the encoder") }
        }
        defer { if let webp { LoopsmithWebPDestroy(webp) } }
        var timestamp = 0
        let base = settings.usesPalette && settings.optimizePalette ? 0.2 : 0
        let framesDone = settings.finishesInImageIO ? Self.finishingProgress : 1
        for (outputIndex, sourceIndex) in settings.frameIndices.enumerated() {
            let frame = try await image(sourceIndex)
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
            await progress(base + (framesDone-base)*Double(outputIndex+1)/Double(settings.frameCount))
        }
        try Task.checkCancellation()
        try gif?.finish()
        if let automaticGIF, !CGImageDestinationFinalize(automaticGIF) { throw LoopsmithError.encoding("ImageIO could not finish the GIF") }
        if let png, !CGImageDestinationFinalize(png) { throw LoopsmithError.encoding("ImageIO could not finish the APNG") }
        if let webp, LoopsmithWebPFinish(webp, Int32(timestamp), temporary.path) == 0 {
            throw webpError(webp)
        }
        try Task.checkCancellation()
        if FileManager.default.fileExists(atPath: url.path) {
            _ = try FileManager.default.replaceItemAt(url, withItemAt: temporary)
        } else { try FileManager.default.moveItem(at: temporary, to: url) }
        await progress(1)
    }
}
