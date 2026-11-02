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

public struct ExportSettings: Sendable {
    /// Hard limit on encoded frames, after Reverse or Palindrome is applied.
    public static let maximumFrameCount = 15_000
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
    public var usesPalette: Bool { (format == .gif && colorMode == .custom) || (format == .apng && reduceAPNGColors) }
    /// Number of source samples, before reversing or adding a palindrome return path.
    /// Clamped to one past the frame limit so validation rejects oversized exports cheaply.
    public var sourceFrameCount: Int {
        let limit = Self.maximumFrameCount + 1
        if let manualFrameCount { return min(limit, max(1, manualFrameCount)) }
        let count = ceil((end-start)*Double(fps)-1e-9)
        return count.isFinite ? Int(min(Double(limit), max(1, count))) : 1
    }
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
              crop.isValid, (manualFrameCount ?? 1) >= 1,
              (manualFrameDelayMS.map { (1...60000).contains($0) } ?? true),
              (manualFrameCount == nil) == (manualFrameDelayMS == nil),
              (0...65535).contains(loopCount), (0...60000).contains(loopDelayMS), (25...400).contains(speedPercent),
              frameCount <= Self.maximumFrameCount, [16,32,64,128,256].contains(colors),
              webpQuality.isFinite, (0...100).contains(webpQuality),
              (format != .webp || outputDuration <= Double(Int32.max)/1000) else { throw LoopsmithError.invalidSettings }
    }
}
