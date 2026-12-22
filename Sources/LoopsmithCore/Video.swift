import Foundation
import AVFoundation

public enum LoopsmithError: LocalizedError, Equatable {
    case invalidVideo, undecodableVideo, imageProcessing, webpSizeLimit, incompleteAutomaticGIF
    /// Settings that cannot be exported, with the reason in words the user can act on (`ExportSettings.problem`).
    case invalidSettings(String)
    /// The file system or an encoder refused; the detail names the step and the underlying reason.
    case encoding(String)
    public var errorDescription: String? {
        switch self {
        case .invalidVideo: return "This file has no readable video track or duration. Try a video supported by QuickTime."
        case .undecodableVideo: return "This video's frames cannot be decoded on this Mac; its codec may not be supported. Try converting it with QuickTime Player."
        case .invalidSettings(let reason): return reason
        case .imageProcessing: return "A video frame could not be cropped or resized."
        case .webpSizeLimit: return "The WebP export exceeds the size limit. Try smaller dimensions, fewer frames, or lossy WebP at lower quality."
        case .incompleteAutomaticGIF: return "ImageIO could not write a complete Automatic GIF. Try Custom GIF instead."
        case .encoding(let detail): return "The animation could not be written: \(detail). Check the destination and available disk space."
        }
    }
}

public struct VideoInfo: Sendable {
    public let url: URL
    public let duration: Double
    public let width: Int
    public let height: Int
    /// Frames per second: the exact frame-duration rate when it matches the nominal rate to Float
    /// precision, otherwise the nominal rate.
    public let fps: Double
    /// Every frame's presentation start, ascending, on the movie timeline (`frameTimes(of:segments:)`).
    public let frameTimes: [Double]
    /// How far the file's own clock can put a stored frame time off the regular frame grid: one tick of the
    /// track clock when a frame is not a whole number of ticks (30 fps on a 1,000 Hz clock stores 33, 67,
    /// 100 ms), else 0 (30 fps on 600, 15,360 or 90,000 Hz). Positions and export samples allow for it
    /// (`samplingAim`).
    public let frameTimeRounding: Double
    /// The raster positions, the selection and frame numbers use: a regular grid from the first frame. For
    /// constant-rate footage it is the frame duration, so raster frames are the real frames. For variable
    /// rate (screen recordings write a frame only when the screen changes) it is the most common frame
    /// duration (`commonInterval`), so a long frame spans several raster frames showing the same picture
    /// and a burst of shorter ones is thinned to the raster. A few odd frames cannot skew it.
    public let frameInterval: Double

    public init(url: URL, duration: Double, width: Int, height: Int, fps: Double, frameTimes: [Double], frameTimeRounding: Double = 0) {
        self.url = url; self.duration = duration; self.width = width; self.height = height; self.fps = fps
        self.frameTimes = frameTimes; self.frameTimeRounding = frameTimeRounding
        let durations = zip(frameTimes.dropFirst(), frameTimes).map { $0 - $1 }
        let nominal = fps > 0 ? 1 / fps : durations.min() ?? 1.0 / 30
        // Constant rate, allowing for the clock's rounding of each frame time.
        let constant = durations.allSatisfy { abs($0 - nominal) <= frameTimeRounding + Self.roundingSlack }
        frameInterval = constant ? nominal : max(1.0 / 240, Self.commonInterval(durations, tolerance: max(frameTimeRounding, 1e-4)) ?? nominal)
    }
    /// The average of the largest window of `durations` whose endpoints agree within the clock tolerance;
    /// ties favor shorter durations. Overlapping windows keep outliers from splitting the common cadence.
    static func commonInterval(_ durations: [Double], tolerance: Double) -> Double? {
        let sorted = durations.filter { $0 > 0 }.sorted()
        let limit = tolerance + roundingSlack
        var start = 0, bestStart = 0, bestCount = 0
        for (end, duration) in sorted.enumerated() {
            while start < end, duration - sorted[start] > limit { start += 1 }
            let count = end - start + 1
            if count > bestCount {
                bestStart = start
                bestCount = count
            }
        }
        guard bestCount > 0 else { return nil }
        return sorted[bestStart..<(bestStart + bestCount)].reduce(0, +) / Double(bestCount)
    }

    /// Durations and selection lengths within this many seconds of a whole number of frames count as that
    /// number (container durations are rounded to their ticks, as coarse as 1 ms). Frame lookups never use
    /// it: they select the frame whose presentation interval contains the time.
    public static let timeTolerance = 0.002
    /// Slack for a time that differs from a frame's own time only by AVPlayer's nanosecond rounding or a
    /// floating-point conversion: far shorter than any frame, so it never crosses one.
    public static let roundingSlack = 1e-6
    /// The clock frame requests use: nanoseconds, not the track's own ticks. Frames are presented on the
    /// movie timeline, where an edit list can offset them by a fraction of a track tick (a 1/600 s lead-in
    /// before a 1,000 Hz track), so a time rounded to track ticks can land just before its frame.
    public static let requestTimescale: CMTimeScale = 1_000_000_000
    /// Raster frames per second (`frameInterval`).
    public var frameRate: Double { 1 / frameInterval }
    /// When the first frame appears. Later than 0 when the track begins with an empty edit (video that
    /// starts after the audio, as ffmpeg writes when remuxing many transport streams).
    public var firstFrameTime: Double { frameTimes.first ?? 0 }
    /// Number of raster frames from the first frame to the clip end, ignoring a container rounding tail
    /// unless it contains a raster sample that would show a new picture.
    public var frameCount: Int {
        Int(clipSampleCount(start: firstFrameTime, rate: frameRate, aim: positionAim))
    }

    private static let roundedEndTolerance = timeTolerance + 1 / Double(requestTimescale)
    /// Whether the raster boundary immediately after the final position can snap to the actual clip end.
    public var hasRasterEndTick: Bool { abs(rasterTime(frameCount) - duration) <= Self.roundedEndTolerance }

    static func rasterCount(span: Double, rate: Double) -> Double {
        guard rate.isFinite, rate > 0 else { return 1 }
        // Even at very high source rates, the rounding allowance can drop at most one sample.
        let tolerance = min(roundedEndTolerance, 1 / rate)
        let count = ceil((span - tolerance) * rate)
        return count.isFinite ? max(1, count) : 1
    }

    func clipSampleCount(start: Double, rate: Double, aim: Double) -> Double {
        let count = Self.rasterCount(span: duration - start, rate: rate)
        guard rate.isFinite, rate > 0, !frameTimes.isEmpty else { return count }
        let next = start + count / rate
        guard next < duration - Self.roundingSlack else { return count }
        // A larger frame step can land in the tail while a skipped source picture is still held.
        // Keep the sample only when its picture starts near this tick, allowing for the source clock.
        let previous = start + (count - 1) / rate
        let previousPicture = presentationIndex(after: frameTime(previous, aim: aim).seconds)
        let nextPicture = presentationIndex(after: frameTime(next, aim: aim).seconds)
        let tolerance = max(Self.timeTolerance, min(frameTimeRounding, frameInterval / 2))
        guard nextPicture > previousPicture,
              frameTimes[nextPicture - 1] >= next - tolerance - Self.roundingSlack else { return count }
        return count + 1
    }
    /// 0-based raster frame at `seconds`.
    public func frameIndex(at seconds: Double) -> Int {
        let index = ((seconds - firstFrameTime + Self.roundingSlack) / frameInterval).rounded(.down)
        return index.isFinite ? min(frameCount - 1, max(0, Int(index))) : 0
    }
    /// Time of an index on the raster. The index after its last frame gives the next tick.
    public func rasterTime(_ index: Int) -> Double { firstFrameTime + Double(index) * frameInterval }
    /// The start of the raster frame at `seconds`.
    public func frameStart(at seconds: Double) -> Double { rasterTime(frameIndex(at: seconds)) }
    /// The end of the raster frame at `seconds`, capped at the clip end.
    public func frameEnd(at seconds: Double) -> Double { min(duration, rasterTime(frameIndex(at: seconds) + 1)) }
    /// The raster frame start nearest to `seconds`, clamped to the first and last frames.
    public func nearestFrameStart(_ seconds: Double) -> Double {
        let index = ((seconds - firstFrameTime) / frameInterval).rounded()
        return rasterTime(index.isFinite ? min(frameCount - 1, max(0, Int(index))) : 0)
    }
    /// Upper bound in the sorted presentation timestamps. Times in one held picture share a bound.
    func presentationIndex(after seconds: Double) -> Int {
        Self.upperBound(seconds, in: frameTimes)
    }

    /// First index strictly after the given time, or endIndex for the last picture.
    private static func upperBound<Time: Comparable>(_ time: Time, in sorted: [Time]) -> Int {
        var low = 0, high = sorted.count
        while low < high {
            let middle = (low + high) / 2
            if sorted[middle] <= time { low = middle + 1 } else { high = middle }
        }
        return low
    }
    /// A playback cut follows a nearby rounded presentation boundary, but stays inside a held picture
    /// when there is no corresponding boundary. The actual clip end remains exclusive.
    public func playbackBoundary(at seconds: Double) -> Double {
        guard seconds < duration else { return duration }
        let next = presentationIndex(after: seconds)
        let earlier = next > 0 ? frameTimes[next - 1] : -.infinity
        let later = next < frameTimes.count ? frameTimes[next] : .infinity
        let nearest = seconds - earlier <= later - seconds ? earlier : later
        let tolerance = min(frameTimeRounding + Self.roundingSlack, frameInterval / 2 - Self.roundingSlack)
        return abs(nearest - seconds) <= tolerance ? nearest : seconds
    }
    /// Raster frame on the playback clock, accounting for boundaries rounded by the source clock.
    /// A looper item's clock may run beyond the selection just before it wraps.
    public func playbackFrameStart(at seconds: Double, in selection: Range<Double>) -> Double {
        let first = frameIndex(at: selection.lowerBound)
        let last = frameIndex(at: selection.upperBound - 2 * Self.roundingSlack)
        var index = min(last, max(first, frameIndex(at: seconds)))
        if index > first, seconds < playbackBoundary(at: rasterTime(index)) - Self.roundingSlack {
            index -= 1
        } else if index < last, seconds >= playbackBoundary(at: rasterTime(index + 1)) - Self.roundingSlack {
            index += 1
        }
        return rasterTime(index)
    }
    /// How far `seconds` lies into its frame, for `samplingAim`: measured from its raster frame, or from the
    /// real frame when that starts later (a Start taken from a clock-rounded frame time sits just before
    /// its raster point, but at the start of its frame).
    public func framePhase(at seconds: Double) -> Double {
        let next = presentationIndex(after: seconds + Self.roundingSlack)
        let realStart = next > 0 ? frameTimes[next - 1] : firstFrameTime
        return max(0, min(seconds - frameStart(at: seconds), seconds - realStart))
    }
    /// The time to request for the picture at a raster position: just under one tick of rounding later
    /// (`samplingAim`), so a frame its clock stores a little late still shows there.
    public var positionAim: Double { samplingAim(phase: 0) }
    /// The frame-generator configuration shared by import, the exporter and the tests.
    public static func frameGenerator(for asset: AVAsset) -> AVAssetImageGenerator {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        return generator
    }
    /// A time on `requestTimescale`, rounded to the nearest nanosecond (`CMTime(seconds:preferredTimescale:)`
    /// truncates instead).
    public func time(_ seconds: Double) -> CMTime {
        CMTime(value: Int64((seconds * Double(Self.requestTimescale)).rounded()), timescale: Self.requestTimescale)
    }
    /// The time to request (zero tolerance) for the frame whose presentation interval contains `seconds`:
    /// that time plus rounding slack (for times converted from nanosecond or floating-point values), kept
    /// inside the clip and strictly before `limit` (the selection end, or the clip end), so it never
    /// reaches the frame there.
    /// `aim` requests that much later (`samplingAim`).
    public func frameTime(_ seconds: Double, before limit: Double? = nil, aim: Double = 0) -> CMTime {
        clamped(Int64(((seconds + aim + Self.roundingSlack) * Double(Self.requestTimescale)).rounded(.down)),
                before: min(duration, limit ?? duration))
    }
    /// How much later export samples are requested, from where Start lies in its raster frame (`phase`,
    /// seconds after that frame's start). On a clock that rounds frame times
    /// (`frameTimeRounding`), a frame can start up to a tick after its place on the grid that begins at
    /// Start's frame; aiming that grid just under a tick late takes every frame once at the source rate
    /// instead of repeating one and skipping the next. A Start that is already a tick or more into its
    /// frame needs no aim, and a frame starting a full tick or more after a sample is never taken.
    public func samplingAim(phase: Double) -> Double {
        max(0, frameTimeRounding - 2 * Self.roundingSlack - max(0, phase))
    }
    /// `tick` on `requestTimescale`, kept between the first frame and `limit` (less the rounding slack, so
    /// a limit reported a nanosecond late still excludes the frame there). The bound applies after rounding.
    private func clamped(_ tick: Int64, before limit: Double) -> CMTime {
        let ticksPerSecond = Double(Self.requestTimescale)
        let first = Int64((firstFrameTime * ticksPerSecond).rounded(.up))
        let last = Int64(((limit - Self.roundingSlack) * ticksPerSecond).rounded(.down))
        return CMTime(value: max(first, min(tick, last)), timescale: Self.requestTimescale)
    }

    public static func load(_ url: URL) async throws -> VideoInfo {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw LoopsmithError.invalidVideo }
        // Audio can outlast the video; frames only exist within the video track.
        let range = try await track.load(.timeRange)
        let duration = min(try await asset.load(.duration).seconds, range.end.seconds)
        let size = try await track.load(.naturalSize)
        let transform = try await track.load(.preferredTransform)
        let rect = CGRect(origin: .zero, size: size).applying(transform)
        // nominalFrameRate is a Float (23.976 fps reads as 23.976025). Use the exact frame duration only
        // when it matches to Float precision: alternating durations (23.976 fps on a 90 kHz clock) make the
        // shortest frame a little faster than the real rate.
        let nominal = Double(try await track.load(.nominalFrameRate))
        let minimumDuration = try await track.load(.minFrameDuration)
        let exact = minimumDuration.isNumeric && minimumDuration.seconds > 0 ? 1 / minimumDuration.seconds : 0
        let fps = abs(exact - nominal) <= nominal * 1e-5 ? exact : nominal
        let ticks = Double(try await track.load(.naturalTimeScale))
        let ticksPerFrame = fps > 0 ? ticks / fps : 0
        let frameTimeRounding = ticks > 0 && abs(ticksPerFrame - ticksPerFrame.rounded()) > 1e-3 ? 1 / ticks : 0
        guard duration.isFinite, duration > 0, rect.width > 0, rect.height > 0 else { throw LoopsmithError.invalidVideo }
        let frameTimes = try await Self.frameTimes(of: track, segments: track.load(.segments)).filter { $0 < duration - roundingSlack }
        guard !frameTimes.isEmpty else { throw LoopsmithError.undecodableVideo }
        let metadata = VideoInfo(url: url, duration: duration, width: Int(abs(rect.width).rounded()),
                                 height: Int(abs(rect.height).rounded()), fps: fps, frameTimes: frameTimes)
        // naturalSize is scaled by the pixel aspect ratio and can differ by a pixel from the frames the
        // exporter actually decodes (anamorphic sources), so measure one decoded frame. Crop pixel fields and
        // "use crop size for output" then match the exported pixels exactly. A file whose metadata reads but
        // whose frames do not decode (an unsupported codec) is rejected here rather than at export.
        let generator = VideoInfo.frameGenerator(for: asset)
        guard let frame = try? await generator.image(at: metadata.frameTime(metadata.firstFrameTime)).image else { throw LoopsmithError.undecodableVideo }
        return VideoInfo(url: url, duration: duration, width: frame.width, height: frame.height, fps: fps,
                         frameTimes: frameTimes, frameTimeRounding: frameTimeRounding)
    }
    /// Every frame's presentation start, ascending: the track's sample times, read from its sample tables
    /// without decoding (or from its compressed samples where the format has no tables), mapped through
    /// the edit list onto the movie timeline. A segment that begins inside a frame shows that frame from
    /// the segment's start; frames edited out are dropped.
    static func frameTimes(of track: AVAssetTrack, segments: [AVAssetTrackSegment]) async throws -> [Double] {
        var media: [CMTime] = []
        if try await track.load(.canProvideSampleCursors), let cursor = track.makeSampleCursorAtFirstSampleInDecodeOrder() {
            repeat {
                try Task.checkCancellation()
                media.append(cursor.presentationTimeStamp)
            } while cursor.stepInDecodeOrder(byCount: 1) == 1
        } else if let asset = track.asset, let reader = try? AVAssetReader(asset: asset) {
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
            guard reader.canAdd(output) else { throw LoopsmithError.undecodableVideo }
            reader.add(output)
            guard reader.startReading() else { throw reader.error ?? LoopsmithError.undecodableVideo }
            defer { reader.cancelReading() }
            while let sample = output.copyNextSampleBuffer() {
                try Task.checkCancellation()
                if CMSampleBufferGetNumSamples(sample) > 0 { media.append(CMSampleBufferGetPresentationTimeStamp(sample)) }
            }
            guard reader.status == .completed else { throw reader.error ?? LoopsmithError.undecodableVideo }
        }
        return try presentationTimes(media: media, edits: segments.compactMap { $0.isEmpty ? nil : $0.timeMapping })
    }

    static func presentationTimes(media: [CMTime], edits: [CMTimeMapping]) throws -> [Double] {
        let sorted = media.filter(\.isNumeric).sorted()
        var times = Set<Double>()
        for edit in edits {
            try Task.checkCancellation()
            let source = edit.source, target = edit.target
            let scale = source.duration.seconds > 0 ? target.duration.seconds / source.duration.seconds : 1
            // Edits can repeat or reorder media. Locate each cut independently and
            // include the picture already on screen there, even for a cut mid-frame.
            let first = upperBound(source.start, in: sorted)
            if first > 0 { times.insert(target.start.seconds) }
            let end = source.end
            for index in first..<sorted.count {
                let time = sorted[index]
                guard time < end else { break }
                if index.isMultiple(of: 4096) { try Task.checkCancellation() }
                times.insert(target.start.seconds + (time - source.start).seconds * scale)
            }
        }
        return times.filter(\.isFinite).sorted()
    }
}

/// Convert encoded sRGB to linear-light luminance, then round back to 8-bit sRGB.
private enum SRGBGray {
    private static func linear(_ value: Double) -> Double {
        let v = value / 255
        return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
    }

    private static let channels = (0...255).map { linear(Double($0)) }
    // A gray level rounds up at the linear equivalent of its encoded half-step.
    // The final threshold lies above white, so 255 never rounds up.
    private static let thresholds = (0...255).map { linear(Double($0) + 0.5) }
    private static let bins = 4096
    private static let lowerLevels: [UInt8] = {
        var level = 0
        return (0...bins).map { index in
            let lower = Double(index) / Double(bins)
            while lower >= thresholds[level] { level += 1 }
            return UInt8(level)
        }
    }()

    static func value(_ red: UInt8, _ green: UInt8, _ blue: UInt8) -> UInt8 {
        let luminance = 0.2126 * channels[Int(red)] + 0.7152 * channels[Int(green)] + 0.0722 * channels[Int(blue)]
        // A bin is narrower than the smallest sRGB step (1 / (255 * 12.92)).
        // One comparison gives exact rounding without a per-pixel power function.
        let level = lowerLevels[Int(luminance * Double(bins))]
        return luminance >= thresholds[Int(level)] ? level + 1 : level
    }
}

public enum FrameProcessor {
    public static func render(_ image: CGImage, crop: Crop, width: Int, height: Int, grayscale: Bool = false) throws -> CGImage {
        guard crop.isValid, width > 0, height > 0 else { throw LoopsmithError.invalidSettings("The crop must lie inside the video frame.") }
        let rect = crop.pixelRect(width: image.width, height: image.height)
        guard !rect.isEmpty, let cropped = image.cropping(to: rect),
              let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { throw LoopsmithError.imageProcessing }
        ctx.interpolationQuality = .high
        ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: width, height: height))
        if grayscale {
            guard let data = ctx.data else { throw LoopsmithError.imageProcessing }
            for y in 0..<height {
                let row = data.advanced(by: y * ctx.bytesPerRow).assumingMemoryBound(to: UInt8.self)
                for i in stride(from: 0, to: width * 4, by: 4) {
                    let gray = SRGBGray.value(row[i], row[i+1], row[i+2])
                    row[i] = gray; row[i+1] = gray; row[i+2] = gray
                }
            }
        }
        guard let result = ctx.makeImage() else { throw LoopsmithError.imageProcessing }
        return result
    }
}
