import Foundation
import AVFoundation
import ImageIO
import UniformTypeIdentifiers
import CWebP

public enum BrewError: LocalizedError {
    case invalidVideo, invalidSettings, imageProcessing, encoding
    public var errorDescription: String? {
        switch self {
        case .invalidVideo: return "This file has no readable video track or duration. Try a video supported by QuickTime."
        case .invalidSettings: return "Check the trim range, crop, dimensions, and frame rate."
        case .imageProcessing: return "A video frame could not be cropped or resized."
        case .encoding: return "The animation could not be written. Check the destination and available disk space."
        }
    }
}

public struct VideoInfo: Sendable {
    public let url: URL
    public let duration: Double
    public let width: Int
    public let height: Int
    public let fps: Double

    public static func load(_ url: URL) async throws -> VideoInfo {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw BrewError.invalidVideo }
        let duration = try await asset.load(.duration).seconds
        let size = try await track.load(.naturalSize)
        let transform = try await track.load(.preferredTransform)
        let rect = CGRect(origin: .zero, size: size).applying(transform)
        let fps = try await track.load(.nominalFrameRate)
        guard duration.isFinite, duration > 0, rect.width > 0, rect.height > 0 else { throw BrewError.invalidVideo }
        return VideoInfo(url: url, duration: duration, width: Int(abs(rect.width).rounded()),
                         height: Int(abs(rect.height).rounded()), fps: Double(fps))
    }
}

/// Normalized coordinates in the displayed, orientation-corrected frame; origin at top left.
public struct Crop: Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double
    public init(x: Double = 0, y: Double = 0, width: Double = 1, height: Double = 1) {
        self.x = x; self.y = y; self.width = width; self.height = height
    }
    public var isValid: Bool {
        [x, y, width, height].allSatisfy(\.isFinite) && x >= 0 && y >= 0 && width > 0 && height > 0
        && x + width <= 1.000001 && y + height <= 1.000001
    }
}

public enum OutputFormat: String, CaseIterable, Sendable {
    case gif = "GIF", apng = "APNG", webp = "WebP"
    public var fileExtension: String { self == .apng ? "png" : rawValue.lowercased() }
    public var contentType: UTType { self == .gif ? .gif : self == .webp ? .webP : .png }
}

public enum GIFColorMode: String, CaseIterable, Sendable {
    case custom = "Custom", automatic = "Automatic"
}
public enum LoopType: String, CaseIterable, Sendable {
    case normal = "Normal", reverse = "Reverse", palindrome = "Palindrome"
}

public struct ExportSettings: Sendable {
    public var start: Double
    public var end: Double
    public var fps: Int
    public var width: Int
    public var height: Int
    public var crop: Crop
    public var loop: Bool
    public var loopType: LoopType
    public var loopCount: Int
    public var loopDelayMS: Int
    public var manualFrameCount: Int?
    public var manualFrameDelayMS: Int?
    public var speedPercent: Int
    public var colorMode: GIFColorMode
    public var format: OutputFormat
    public var colors: Int
    public var optimizePalette: Bool
    public var dither: GIFDither
    public var webpLossless: Bool
    public var webpQuality: Double
    public var reduceAPNGColors: Bool
    public init(start: Double, end: Double, fps: Int, width: Int, height: Int, crop: Crop, loop: Bool, palindrome: Bool = false,
                format: OutputFormat = .gif, colors: Int = 256, optimizePalette: Bool = true,
                dither: GIFDither = .ordered, webpLossless: Bool = false, webpQuality: Double = 80,
                colorMode: GIFColorMode = .custom, loopType: LoopType? = nil, loopCount: Int = 0,
                loopDelayMS: Int = 0, manualFrameCount: Int? = nil, manualFrameDelayMS: Int? = nil,
                speedPercent: Int = 100, reduceAPNGColors: Bool = false) {
        self.start = start; self.end = end; self.fps = fps; self.width = width
        self.height = height; self.crop = crop; self.loop = loop
        self.loopType = loopType ?? (palindrome ? .palindrome : .normal)
        self.loopCount = loopCount; self.loopDelayMS = loopDelayMS
        self.manualFrameCount = manualFrameCount; self.manualFrameDelayMS = manualFrameDelayMS
        self.speedPercent = speedPercent; self.colorMode = colorMode
        self.format = format; self.colors = colors
        self.optimizePalette = optimizePalette; self.dither = dither
        self.webpLossless = webpLossless; self.webpQuality = webpQuality
        self.reduceAPNGColors = reduceAPNGColors
    }
    public var usesPalette: Bool { (format == .gif && colorMode == .custom) || (format == .apng && reduceAPNGColors) }
    /// Number of source samples, before reversing or adding a palindrome return path.
    public var sourceFrameCount: Int {
        if let manualFrameCount { return min(15001,max(1,manualFrameCount)) }
        let count = ceil((end-start)*Double(fps)-1e-9)
        return count.isFinite ? Int(min(15001,max(1,count))) : 1
    }
    public var playbackCount: Int { loop ? loopCount : 1 }
    /// Requested frame rate at 100% speed, before format-specific timing rounding.
    public var requestedFrameRate: Double {
        if let delay = manualFrameDelayMS { return delay > 0 ? 1000 / Double(delay) : 0 }
        return Double(fps)
    }
    public var frameCount: Int { loopType == .palindrome && sourceFrameCount > 1 ? 2 * sourceFrameCount - (playbackCount == 1 ? 1 : 2) : sourceFrameCount }
    public var frameIndices: [Int] {
        let forward = Array(0..<sourceFrameCount)
        switch loopType {
        case .normal: return forward
        case .reverse: return forward.reversed()
        case .palindrome:
            guard sourceFrameCount > 1 else { return forward }
            return forward + ((playbackCount == 1 ? 0 : 1)..<(sourceFrameCount-1)).reversed()
        }
    }
    public func sourceOffset(_ index: Int) -> Double {
        manualFrameCount == nil ? Double(index)/Double(fps) : Double(index)*(end-start)/Double(sourceFrameCount)
    }
    public func frameDelay(sourceIndex: Int) -> Double {
        let speed = Double(max(1,speedPercent))/100
        let offset = sourceOffset(sourceIndex)/speed
        let next = min(sourceOffset(sourceIndex+1),end-start)/speed
        let scale = format == .gif ? 100.0 : 1000.0
        let delay = manualFrameDelayMS.map { Double($0)/1000/speed }
        return max(format == .gif ? 0.02 : 0.001,
                   delay.map { round($0*scale)/scale } ?? (round(next*scale)-round(offset*scale))/scale)
    }
    public func outputDelay(outputIndex: Int, sourceIndex: Int) -> Double {
        let scale = format == .gif ? 100.0 : 1000.0
        let pause = outputIndex == frameCount-1 ? round(Double(loopDelayMS)/1000*scale)/scale : 0
        return frameDelay(sourceIndex: sourceIndex)+pause
    }
    public var outputDuration: Double {
        frameIndices.enumerated().reduce(0) { $0 + outputDelay(outputIndex: $1.offset, sourceIndex: $1.element) }
    }
    public func validate(duration: Double) throws {
        guard start.isFinite, end.isFinite, start >= 0, end > start, end <= duration + 0.001,
              (1...50).contains(fps), (1...4096).contains(width), (1...4096).contains(height),
              crop.isValid, (manualFrameCount.map { (1...15000).contains($0) } ?? ((end-start)*Double(fps) <= 15000)),
              (manualFrameDelayMS.map { (1...60000).contains($0) } ?? true),
              (manualFrameCount == nil) == (manualFrameDelayMS == nil),
              (0...65535).contains(loopCount), (0...60000).contains(loopDelayMS), (25...400).contains(speedPercent),
              frameCount <= 15_000, [16,32,64,128,256].contains(colors),
              webpQuality.isFinite, (0...100).contains(webpQuality),
              (format != .webp || outputDuration <= Double(Int32.max)/1000) else { throw BrewError.invalidSettings }
    }
}

public enum FrameProcessor {
    public static func render(_ image: CGImage, crop: Crop, width: Int, height: Int) throws -> CGImage {
        guard crop.isValid, width > 0, height > 0 else { throw BrewError.invalidSettings }
        let rect = CGRect(x: crop.x * Double(image.width), y: crop.y * Double(image.height),
                          width: crop.width * Double(image.width), height: crop.height * Double(image.height))
            .integral.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard let cropped = image.cropping(to: rect),
              let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw BrewError.imageProcessing }
        ctx.interpolationQuality = .high
        ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let result = ctx.makeImage() else { throw BrewError.imageProcessing }
        return result
    }
}

public actor AnimationExporter {
    public init() {}
    public func export(info: VideoInfo, settings: ExportSettings, to url: URL,
                       progress: @Sendable (Double) async -> Void) async throws {
        try settings.validate(duration: info.duration)
        let temporary = url.deletingLastPathComponent().appendingPathComponent(".loopsmith-\(UUID().uuidString).\(settings.format.fileExtension)")
        defer { try? FileManager.default.removeItem(at: temporary) }
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: info.url))
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        defer { generator.cancelAllCGImageGeneration() }
        func image(_ index: Int) async throws -> CGImage {
            try Task.checkCancellation()
            return try await generator.image(at: CMTime(seconds: settings.start + settings.sourceOffset(index), preferredTimescale: 60000)).image
        }
        var palette: GIFPalette?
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
                palette = GIFPalette(rgb: histogram.palette(colors: settings.colors))
            } else { palette = .fixed(colors: settings.colors) }
        }
        let gif: GIFWriter?
        if settings.format == .gif, let palette {
            gif = try GIFWriter(url: temporary, width: settings.width, height: settings.height,
                                palette: palette.rgb, playbackCount: settings.playbackCount)
        } else { gif = nil }
        var automaticGIF: CGImageDestination?
        if settings.format == .gif && settings.colorMode == .automatic {
            guard let destination = CGImageDestinationCreateWithURL(temporary as CFURL, UTType.gif.identifier as CFString, settings.frameCount, nil) else { throw BrewError.encoding }
            automaticGIF = destination
            if settings.playbackCount != 1 {
                CGImageDestinationSetProperties(destination, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: settings.playbackCount]] as CFDictionary)
            }
        }
        var png: CGImageDestination?
        if settings.format == .apng {
            guard let destination = CGImageDestinationCreateWithURL(temporary as CFURL, UTType.png.identifier as CFString, settings.frameCount, nil) else { throw BrewError.encoding }
            png = destination
            CGImageDestinationSetProperties(destination, [kCGImagePropertyPNGDictionary: [kCGImagePropertyAPNGLoopCount: settings.playbackCount]] as CFDictionary)
        }
        var webp: OpaquePointer?
        if settings.format == .webp {
            webp = FBWebPCreate(Int32(settings.width), Int32(settings.height), Int32(settings.playbackCount), settings.webpLossless ? 1 : 0, Float(settings.webpQuality))
            guard webp != nil else { throw BrewError.encoding }
        }
        defer { if let webp { FBWebPDestroy(webp) } }
        var timestamp = 0
        let base = settings.usesPalette && settings.optimizePalette ? 0.2 : 0
        for (outputIndex, sourceIndex) in settings.frameIndices.enumerated() {
            let frame = try await image(sourceIndex)
            try Task.checkCancellation()
            let delay = settings.outputDelay(outputIndex: outputIndex, sourceIndex: sourceIndex)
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
                    guard bytes.withUnsafeBufferPointer({ FBWebPAdd(webp, $0.baseAddress, Int32(settings.width*4), Int32(timestamp)) }) != 0 else { throw BrewError.encoding }
                }
            }
            timestamp += Int((delay*1000).rounded())
            await progress(base + (1-base)*Double(outputIndex+1)/Double(settings.frameCount))
        }
        try Task.checkCancellation()
        try gif?.finish()
        if let automaticGIF, !CGImageDestinationFinalize(automaticGIF) { throw BrewError.encoding }
        if let png, !CGImageDestinationFinalize(png) { throw BrewError.encoding }
        if let webp, FBWebPFinish(webp, Int32(timestamp), temporary.path) == 0 { throw BrewError.encoding }
        try Task.checkCancellation()
        if FileManager.default.fileExists(atPath: url.path) {
            _ = try FileManager.default.replaceItemAt(url, withItemAt: temporary)
        } else { try FileManager.default.moveItem(at: temporary, to: url) }
    }
}
