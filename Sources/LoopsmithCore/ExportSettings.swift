import Foundation
import UniformTypeIdentifiers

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

/// The output side the user last chose. Linked sizes are always recomputed from it, so a size
/// that was scaled down at the dimension limit is never remembered as the user's choice.
public enum OutputSizeAnchor: Equatable, Sendable {
    case width(Int), height(Int)
    /// Output size for a crop with the given width / height pixel aspect.
    public func size(aspect: Double) -> (width: Int, height: Int) {
        switch self {
        case .width(let w): return ExportSettings.fittedOutputSize(width: Double(w), height: Double(w) / aspect)
        case .height(let h): return ExportSettings.fittedOutputSize(width: Double(h) * aspect, height: Double(h))
        }
    }
}

public struct ExportSettings: Sendable {
    /// Shortest frame delay in every format (GIF's own minimum). Browsers stretch frames of 10 ms or less
    /// to 100 ms, so shorter WebP/APNG frames would play far slower, not faster.
    public static let minimumFrameDelay = 0.02
    /// Hard limit on encoded frames, after Reverse or Palindrome is applied.
    public static let maximumFrameCount = 15_000
    /// Largest output width or height in pixels.
    public static let maximumDimension = 4096
    public static let fpsRange = 1...50
    public static let frameDelayRangeMS = 1...60_000
    public static let loopCountRange = 0...65_535
    /// ImageIO writes no GIF loop extension (the file plays once) for larger totals; Custom GIF writes
    /// the extension itself and supports the full range.
    public static let maximumAutomaticGIFLoopCount = 32_767
    public static let loopDelayRangeMS = 0...60_000
    public static let speedPercentRange = 25...400
    public static let colorChoices = [16, 32, 64, 128, 256]
    public static let webpQualityRange = 0.0...100.0
    /// libwebp reads `quality` as compression effort for lossless; the hidden Quality slider must not
    /// change lossless output, so lossless uses libwebp's default effort.
    public static let webpLosslessEffort = 75.0
    /// The value passed to libwebp as `quality`: the slider for lossy, a fixed effort for lossless.
    public var webpEncoderQuality: Double { webpLossless ? Self.webpLosslessEffort : webpQuality }
    /// APNG stores each delay as a 16-bit millisecond count; ImageIO silently wraps longer delays.
    public static let maximumAPNGFrameDelay = 65.535
    public var start: Double
    public var end: Double
    public var fps: Int
    public var width: Int
    public var height: Int
    public var crop: Crop
    public var loopType: LoopType
    /// Total plays: 0 = forever, 1 = once. Each encoder translates this into its own loop metadata.
    public var loopCount: Int
    public var loopDelayMS: Int
    public var manualFrameCount: Int?
    public var manualFrameDelayMS: Int?
    public var speedPercent: Int
    public var colorMode: GIFColorMode
    public var format: OutputFormat
    public var colors: Int
    public var optimizePalette: Bool
    public var dither: DitherMethod
    public var webpLossless: Bool
    public var webpQuality: Double
    public var reduceAPNGColors: Bool
    public init(start: Double, end: Double, fps: Int, width: Int, height: Int, crop: Crop,
                format: OutputFormat = .gif, colors: Int = 256, optimizePalette: Bool = true,
                dither: DitherMethod = .ordered, webpLossless: Bool = false, webpQuality: Double = 80,
                colorMode: GIFColorMode = .custom, loopType: LoopType = .normal, loopCount: Int = 0,
                loopDelayMS: Int = 0, manualFrameCount: Int? = nil, manualFrameDelayMS: Int? = nil,
                speedPercent: Int = 100, reduceAPNGColors: Bool = false) {
        self.start = start; self.end = end; self.fps = fps; self.width = width
        self.height = height; self.crop = crop
        self.loopType = loopType; self.loopCount = loopCount; self.loopDelayMS = loopDelayMS
        self.manualFrameCount = manualFrameCount; self.manualFrameDelayMS = manualFrameDelayMS
        self.speedPercent = speedPercent; self.colorMode = colorMode
        self.format = format; self.colors = colors
        self.optimizePalette = optimizePalette; self.dither = dither
        self.webpLossless = webpLossless; self.webpQuality = webpQuality
        self.reduceAPNGColors = reduceAPNGColors
    }
    /// Rounds a requested output size to whole pixels, scaling both sides down together when
    /// either exceeds `maximumDimension` so the proportions survive the limit.
    public static func fittedOutputSize(width: Double, height: Double) -> (width: Int, height: Int) {
        let scale = min(1, Double(maximumDimension) / max(width, height, 1))
        func side(_ value: Double) -> Int { min(maximumDimension, max(1, Int((value * scale).rounded()))) }
        return (side(width), side(height))
    }
    /// APNG and Automatic GIF are assembled by ImageIO, which keeps every frame in memory and does all
    /// of its encoding when the file is finalized; that step cannot be interrupted.
    public var finishesInImageIO: Bool { format == .apng || (format == .gif && colorMode == .automatic) }
    public var usesPalette: Bool { (format == .gif && colorMode == .custom) || (format == .apng && reduceAPNGColors) }
    /// Requested number of source samples, before reversing or adding a palindrome return path.
    /// May exceed the frame limit; use it for display.
    public var requestedSourceFrameCount: Int {
        if let manualFrameCount { return max(1, manualFrameCount) }
        let duration = end - start, rate = Double(fps)
        // One sample per output interval; an End within rounding of an interval boundary adds none.
        let covering = ceil((duration - VideoInfo.timeTolerance) * rate)
        guard covering.isFinite else { return 1 }
        var count = min(1e9, max(1, covering))
        // A final partial interval that would play shorter than minimumFrameDelay (after Speed) joins the
        // previous frame instead of becoming a flash (NTSC sources drift against the output grid). A full
        // interval is never merged.
        let remainder = duration - (count - 1) / rate
        let speed = Double(max(1, speedPercent)) / 100
        if count > 1, remainder < 1 / rate - VideoInfo.timeTolerance, remainder / speed < Self.minimumFrameDelay { count -= 1 }
        return Int(count)
    }
    /// Source samples to export, clamped to one past the frame limit so validation rejects
    /// oversized exports without building huge index arrays.
    public var sourceFrameCount: Int { min(Self.maximumFrameCount + 1, requestedSourceFrameCount) }
    /// Requested frame rate at 100% speed, before format-specific timing rounding.
    public var requestedFrameRate: Double {
        if let delay = manualFrameDelayMS { return delay > 0 ? 1000 / Double(delay) : 0 }
        return Double(fps)
    }
    // A repeating palindrome drops both turnaround duplicates; a single play returns to the first frame.
    public var frameCount: Int { loopType == .palindrome && sourceFrameCount > 1 ? 2 * sourceFrameCount - (loopCount == 1 ? 1 : 2) : sourceFrameCount }
    public var frameIndices: [Int] {
        let forward = Array(0..<sourceFrameCount)
        switch loopType {
        case .normal: return forward
        case .reverse: return forward.reversed()
        case .palindrome:
            guard sourceFrameCount > 1 else { return forward }
            return forward + ((loopCount == 1 ? 0 : 1)..<(sourceFrameCount-1)).reversed()
        }
    }
    public func sourceOffset(_ index: Int) -> Double {
        manualFrameCount == nil ? Double(index)/Double(fps) : Double(index)*(end-start)/Double(sourceFrameCount)
    }
    public func frameDelay(sourceIndex: Int) -> Double {
        let speed = Double(max(1,speedPercent))/100
        let offset = sourceOffset(sourceIndex)/speed
        // The last automatic sample runs to End, absorbing any remainder too short for a frame of its own.
        let isLastAutomatic = manualFrameCount == nil && sourceIndex == sourceFrameCount - 1
        let next = (isLastAutomatic ? end-start : min(sourceOffset(sourceIndex+1),end-start))/speed
        let scale = format == .gif ? 100.0 : 1000.0
        let delay = manualFrameDelayMS.map { Double($0)/1000/speed }
        return max(Self.minimumFrameDelay,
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
    /// Loop counts this format and mode can store; Automatic GIF is limited by ImageIO.
    public var allowedLoopCounts: ClosedRange<Int> {
        format == .gif && colorMode == .automatic ? 0...Self.maximumAutomaticGIFLoopCount : Self.loopCountRange
    }
    /// `firstFrameTime`: a Start before the video's first frame would export that frame, frozen, for the lead-in.
    public func validate(duration: Double, firstFrameTime: Double = 0) throws {
        guard start.isFinite, end.isFinite, start >= max(0, firstFrameTime - VideoInfo.timeTolerance), end > start,
              end <= duration + 0.001,
              Self.fpsRange.contains(fps), (1...Self.maximumDimension).contains(width), (1...Self.maximumDimension).contains(height),
              crop.isValid, (manualFrameCount ?? 1) >= 1,
              (manualFrameDelayMS.map { Self.frameDelayRangeMS.contains($0) } ?? true),
              (manualFrameCount == nil) == (manualFrameDelayMS == nil),
              allowedLoopCounts.contains(loopCount), Self.loopDelayRangeMS.contains(loopDelayMS),
              Self.speedPercentRange.contains(speedPercent),
              frameCount <= Self.maximumFrameCount, Self.colorChoices.contains(colors),
              webpQuality.isFinite, Self.webpQualityRange.contains(webpQuality),
              (format != .webp || outputDuration <= Double(Int32.max)/1000),
              (format != .apng || longestOutputDelay <= Self.maximumAPNGFrameDelay) else { throw LoopsmithError.invalidSettings }
    }
    public var longestOutputDelay: Double {
        frameIndices.enumerated().reduce(0) { max($0, outputDelay(outputIndex: $1.offset, sourceIndex: $1.element)) }
    }
}
