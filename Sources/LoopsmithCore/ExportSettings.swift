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
    /// Shortest frame delay each format plays as written. Browsers stretch frames of 10 ms or less to
    /// 100 ms; GIF stores hundredths of a second, so its shortest is 20 ms, and WebP and APNG (milliseconds)
    /// can go down to 11 ms. Faster frames are held at this minimum (`framesHeldAtMinimum`).
    public static func minimumFrameDelay(for format: OutputFormat) -> Double { format == .gif ? 0.02 : 0.011 }
    public var minimumFrameDelay: Double { Self.minimumFrameDelay(for: format) }
    /// Hard limit on encoded frames, after Reverse or Palindrome is applied.
    public static let maximumFrameCount = 15_000
    /// Largest output width or height in pixels.
    public static let maximumDimension = 4096
    /// Maximum sampling rate in source time; the encoder's delay fields bound the low end.
    public static let maximumFrameRate = 240.0
    public static let loopCountRange = 0...65_535
    /// ImageIO writes no GIF loop extension (the file plays once) for larger totals; Custom GIF writes
    /// the extension itself and supports the full range.
    public static let maximumAutomaticGIFLoopCount = 32_767
    public static let loopDelayRangeMS = 0...60_000
    /// Playback speed, 12.5–800% (three doublings either way of 100%).
    public static let speedPercentRange = 12.5...800.0
    public static let defaultFormat: OutputFormat = .gif
    public static let defaultColors: Int = 256
    public static let defaultLoopType: LoopType = .normal
    public static let defaultDither: DitherMethod = .bayer3
    public static let defaultAPNGShades = 128
    // Full grayscale APNG already preserves all 256 levels without a palette.
    private static let apngShadeChoices = [16, 32, 64, 128]
    public static let colorChoices = apngShadeChoices + [256]
    public static let defaultWebPQuality = 80.0
    public static let webpQualityRange = 0.0...100.0
    public struct Compression: Sendable {
        public static let pngLevels = 1...9
        public static let webpMethods = 0...6
        public var pngLevel = 6
        public var webpMinimizeLossySize = true
        public var webpMinimizeLosslessSize = false
        public var webpMethod = 4
        public var webpEffort = 50.0
        public init() {}
    }
    public var filters: [VideoFilter] = []
    public var overlays: [VideoOverlay] = []
    public var compression = Compression()
    public var reservesTransparency: Bool {
        usesPalette && frameCount > 1
    }
    public var webpMinimizeSize: Bool {
        webpLossless ? compression.webpMinimizeLosslessSize : compression.webpMinimizeLossySize
    }
    /// libwebp interprets quality as encoding effort in lossless mode.
    public var webpEncoderQuality: Double { webpLossless ? compression.webpEffort : webpQuality }
    /// GIF and APNG use 16-bit delay counts; WebP uses 24-bit millisecond delays.
    private var maximumFrameDelayTicks: Double {
        switch format {
        case .gif, .apng: return Double(UInt16.max)
        case .webp: return Double((1 << 24) - 1)
        }
    }
    var delayTicksPerSecond: Double { format == .gif ? 100 : 1000 }
    public var start: Double { didSet { if start != oldValue { clipSourceFrameCount = nil } } }
    public var end: Double { didSet { if end != oldValue { clipSourceFrameCount = nil } } }
    /// Samples per second of source time; each plays for 1/fps, divided by the speed.
    public var fps: Double { didSet { if fps != oldValue { clipSourceFrameCount = nil } } }
    public var width: Int
    public var height: Int
    public var crop: Crop
    public var canvas: VideoCanvas?
    public var loopType: LoopType
    /// Total plays: 0 = forever, 1 = once. Each encoder translates this into its own loop metadata.
    public var loopCount: Int
    public var loopDelayMS: Int
    public var speedPercent: Double
    public var colorMode: GIFColorMode
    public var format: OutputFormat
    public var usesAPNGShades: Bool { format == .apng && grayscale && reduceAPNGColors }
    public var paletteChoices: [Int] { usesAPNGShades ? Self.apngShadeChoices : Self.colorChoices }
    public var defaultPaletteSize: Int { usesAPNGShades ? Self.defaultAPNGShades : Self.defaultColors }
    private var selectedColors: Int?
    public var colors: Int {
        get { selectedColors ?? defaultPaletteSize }
        set { selectedColors = newValue }
    }
    public var grayscale: Bool
    public var optimizePalette: Bool
    public var optimizeGrayscalePalette = false
    // A 256-entry grayscale palette lacks at most one shade (reserved transparency).
    public var canAdjustPalette: Bool { usesPalette && (!grayscale || colors < 256) }
    public var usesOptimizedPalette: Bool {
        canAdjustPalette && (grayscale ? optimizeGrayscalePalette : optimizePalette)
    }
    public var dither: DitherMethod
    public var effectiveDither: DitherMethod { canAdjustPalette ? dither : .none }
    public var webpLossless: Bool
    public var webpQuality: Double
    public var reduceAPNGColors: Bool
    private var clipSourceFrameCount: Double?
    public init(start: Double, end: Double, fps: Double, width: Int, height: Int, crop: Crop,
                format: OutputFormat = ExportSettings.defaultFormat, colors: Int? = nil, grayscale: Bool = false, optimizePalette: Bool = true,
                dither: DitherMethod = ExportSettings.defaultDither, webpLossless: Bool = false, webpQuality: Double = ExportSettings.defaultWebPQuality,
                colorMode: GIFColorMode = .custom, loopType: LoopType = ExportSettings.defaultLoopType, loopCount: Int = 0,
                loopDelayMS: Int = 0, speedPercent: Double = 100, reduceAPNGColors: Bool = false) {
        self.start = start; self.end = end; self.fps = fps; self.width = width
        self.height = height; self.crop = crop
        self.loopType = loopType; self.loopCount = loopCount; self.loopDelayMS = loopDelayMS
        self.speedPercent = speedPercent; self.colorMode = colorMode
        self.format = format; self.selectedColors = colors; self.grayscale = grayscale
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
    /// Automatic GIF is assembled by ImageIO, which keeps every frame in memory and does all
    /// of its encoding when the file is finalized; that step cannot be interrupted.
    public var finishesInImageIO: Bool { format == .gif && colorMode == .automatic }
    public var usesPalette: Bool { (format == .gif && colorMode == .custom) || (format == .apng && reduceAPNGColors) }
    /// Requested number of source samples, before reversing or adding a palindrome return path.
    /// May exceed the frame limit; use it for display.
    public var requestedSourceFrameCount: Int {
        // One sample per output interval, each played for a whole interval: a selection that is not a whole
        // number of intervals rounds up to the next (so its last frame is never cut short), and an End within
        // rounding of an interval boundary adds none.
        return Int(min(1e9, clipSourceFrameCount ?? VideoInfo.rasterCount(span: end - start, rate: fps)))
    }
    /// Use the source timestamps to distinguish a real last sample from a rounded clip duration.
    public func forVideo(_ info: VideoInfo) -> Self {
        var settings = self
        settings.clipSourceFrameCount = nil
        if end == info.duration, start.isFinite, start >= Self.earliestStart(info.firstFrameTime), start < end,
           fps > 0, fps <= Self.maximumFrameRate {
            let aim = info.samplingAim(phase: info.framePhase(at: start))
            settings.clipSourceFrameCount = info.clipSampleCount(start: start, rate: fps, aim: aim)
        }
        return settings
    }
    /// Source samples to export, clamped to one past the frame limit so validation rejects
    /// oversized exports without building huge index arrays.
    public var sourceFrameCount: Int { min(Self.maximumFrameCount + 1, requestedSourceFrameCount) }
    /// Each frame's delay before the format's rounding and minimum: 1/fps at this speed.
    public var nominalFrameDelay: Double { 1 / fps / (speedPercent / 100) }
    /// Frames are shorter than the format plays (`minimumFrameDelay`), so they are held at the minimum and
    /// the animation plays slower than the speed asks.
    public var framesHeldAtMinimum: Bool { nominalFrameDelay < minimumFrameDelay - VideoInfo.roundingSlack }
    /// Each frame's delay as played: `nominalFrameDelay`, or the minimum when that is shorter.
    public var playedFrameDelay: Double { max(nominalFrameDelay, minimumFrameDelay) }
    /// The speed the animation actually plays at, after holding frames at the minimum.
    public var effectiveSpeedPercent: Double { framesHeldAtMinimum ? speedPercent * nominalFrameDelay / minimumFrameDelay : speedPercent }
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
    public func sourceOffset(_ index: Int) -> Double { Double(index) / fps }
    public func frameDelay(sourceIndex: Int) -> Double {
        frameDelayTicks(sourceIndex: sourceIndex) / delayTicksPerSecond
    }
    private func frameDelayTicks(sourceIndex: Int) -> Double {
        let speed = speedPercent / 100
        // Every frame, the last included, gets the same interval; rounding the running total (not each
        // delay) keeps GIF's 10 ms steps from drifting.
        let offset = sourceOffset(sourceIndex) / speed, next = sourceOffset(sourceIndex + 1) / speed
        let scale = delayTicksPerSecond
        return max(round(minimumFrameDelay * scale), round(next * scale) - round(offset * scale))
    }
    func outputDelayTicks(outputIndex: Int, sourceIndex: Int) -> Double {
        let pause = outputIndex == frameCount-1 ? round(Double(loopDelayMS) * delayTicksPerSecond / 1000) : 0
        return frameDelayTicks(sourceIndex: sourceIndex) + pause
    }
    public func outputDelay(outputIndex: Int, sourceIndex: Int) -> Double {
        outputDelayTicks(outputIndex: outputIndex, sourceIndex: sourceIndex) / delayTicksPerSecond
    }
    public var outputDuration: Double {
        frameIndices.enumerated().reduce(0) { $0 + outputDelay(outputIndex: $1.offset, sourceIndex: $1.element) }
    }
    /// Loop counts this format and mode can store; Automatic GIF is limited by ImageIO.
    public var allowedLoopCounts: ClosedRange<Int> {
        format == .gif && colorMode == .automatic ? 0...Self.maximumAutomaticGIFLoopCount : Self.loopCountRange
    }
    /// The most memory ImageIO may hold for one export (`imageIOMemoryEstimate`): half of this Mac's RAM.
    /// More would swap heavily or exhaust memory before the file is written.
    public static var imageIOMemoryLimit: Int { Int(ProcessInfo.processInfo.physicalMemory / 2) }
    /// Bytes ImageIO keeps before it finalizes (`finishesInImageIO`): every output frame uncompressed at
    /// about 8 bytes per pixel for Automatic GIF. 0 for formats that encode frame by frame.
    public var imageIOMemoryEstimate: Int {
        guard finishesInImageIO else { return 0 }
        return width * height * 8 * frameCount
    }
    /// Why these settings cannot be exported, in words the user can act on; nil when they can.
    /// `firstFrameTime`: a Start before the video's first frame would export that frame, frozen, for the lead-in.
    public func problem(duration: Double, firstFrameTime: Double = 0, memoryLimit: Int = ExportSettings.imageIOMemoryLimit) -> String? {
        let first = max(0, firstFrameTime)
        // The tolerance admits a Start rounded just below a first frame after 0, never a negative one.
        guard start.isFinite, end.isFinite, start >= Self.earliestStart(first), end > start, end <= duration + 0.001 else {
            let seconds = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(3))
            return "Set End on or after Start, both within the video (\(first.formatted(seconds))–\(duration.formatted(seconds)) s)."
        }
        // A rounded Start may precede the first sample, but End is exclusive.
        guard end > first else { return "The selection ends before the first video frame is included." }
        guard fps.isFinite, fps > 0, fps <= Self.maximumFrameRate else {
            return "Set a frame rate above 0 and no higher than \(Self.maximumFrameRate.formatted()) fps."
        }
        guard (1...Self.maximumDimension).contains(width), (1...Self.maximumDimension).contains(height) else {
            return "Set an output size of 1–\(Self.maximumDimension.formatted()) pixels per side."
        }
        guard crop.isValid else { return "The crop must lie inside the video frame." }
        guard allowedLoopCounts.contains(loopCount) else {
            return allowedLoopCounts == Self.loopCountRange ? "Set a loop count of 0–\(Self.loopCountRange.upperBound.formatted())."
                : "Automatic GIF supports up to \(Self.maximumAutomaticGIFLoopCount.formatted()) plays. Lower the loop count, use 0 to loop forever, or turn Automatic off."
        }
        guard Self.loopDelayRangeMS.contains(loopDelayMS) else { return "Set a loop delay of 0–\(Self.loopDelayRangeMS.upperBound.formatted()) ms." }
        guard speedPercent.isFinite, Self.speedPercentRange.contains(speedPercent) else {
            return "Set a speed of \(Self.speedPercentRange.lowerBound.formatted())–\(Self.speedPercentRange.upperBound.formatted())%."
        }
        guard frameCount <= Self.maximumFrameCount else {
            return "This export has more than \(Self.maximumFrameCount.formatted()) output frames. Shorten the selection, use a larger frame step, or use the Normal loop type."
        }
        if usesPalette && !paletteChoices.contains(colors) {
            let unit = grayscale ? "shades" : "colors"
            return "Choose \(paletteChoices.map(String.init).joined(separator: ", ")) \(unit)."
        }
        if format == .webp {
            guard Compression.webpMethods.contains(compression.webpMethod) else { return "Set a WebP method of 0–6." }
            guard Self.webpQualityRange.contains(webpEncoderQuality) else {
                return webpLossless ? "Set WebP effort to 0–100." : "Set a WebP quality of 0–100."
            }
        }
        if format == .apng, !Compression.pngLevels.contains(compression.pngLevel) {
            return "Choose a PNG compression level of 1–9."
        }
        if let timingProblem { return timingProblem }
        guard imageIOMemoryEstimate <= memoryLimit else {
            let needed = ByteCountFormatter.string(fromByteCount: Int64(imageIOMemoryEstimate), countStyle: .memory)
            let limit = ByteCountFormatter.string(fromByteCount: Int64(memoryLimit), countStyle: .memory)
            return "Automatic GIF keeps every frame in memory until the file is written: about \(needed) here, more than the \(limit) allowed (half of this Mac's memory). Reduce the output size or frame count, or export Custom GIF, APNG or WebP, which encode frame by frame."
        }
        return nil
    }
    private static func earliestStart(_ firstFrameTime: Double) -> Double { max(0, firstFrameTime - VideoInfo.timeTolerance) }

    private var timingProblem: String? {
        let limit = maximumFrameDelayTicks, scale = delayTicksPerSecond
        func frameLimitProblem() -> String {
            "A \(format.rawValue) frame, including the loop delay, can last at most \((limit / scale).formatted()) s. Use a smaller frame step, shorten the loop delay, or raise the speed."
        }
        // Anything at least a full tick over the limit cannot round down to a valid delay.
        guard nominalFrameDelay < (limit + 1) / scale else { return frameLimitProblem() }
        var total = 0.0
        for (output, source) in frameIndices.enumerated() {
            let ticks = outputDelayTicks(outputIndex: output, sourceIndex: source)
            if ticks > limit { return frameLimitProblem() }
            total += ticks
        }
        if format == .webp && total > Double(Int32.max) {
            return "This WebP animation is too long for the encoder's timestamps. Shorten the selection or loop delay, or raise the speed."
        }
        return nil
    }
    /// Throws `LoopsmithError.invalidSettings` with the reason from `problem`.
    public func validate(duration: Double, firstFrameTime: Double = 0, memoryLimit: Int = ExportSettings.imageIOMemoryLimit) throws {
        if let problem = problem(duration: duration, firstFrameTime: firstFrameTime, memoryLimit: memoryLimit) {
            throw LoopsmithError.invalidSettings(problem)
        }
    }
    public var longestOutputDelay: Double {
        frameIndices.enumerated().reduce(0) { max($0, outputDelay(outputIndex: $1.offset, sourceIndex: $1.element)) }
    }
}
