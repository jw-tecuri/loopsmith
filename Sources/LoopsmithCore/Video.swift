import Foundation
import AVFoundation

public enum LoopsmithError: LocalizedError, Equatable {
    case invalidVideo, undecodableVideo, imageProcessing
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
    /// The average of the largest group of `durations` that agree within `tolerance` (the clock's rounding:
    /// 33 and 34 ms are both 30 fps on a millisecond clock); the shorter group on a tie.
    static func commonInterval(_ durations: [Double], tolerance: Double) -> Double? {
        var best: ArraySlice<Double> = [], group: ArraySlice<Double> = []
        let sorted = durations.filter { $0 > 0 }.sorted()
        for (index, duration) in sorted.enumerated() {
            if let first = group.first, duration - first > tolerance + roundingSlack {
                if group.count > best.count { best = group }
                group = sorted[index...index]
            } else {
                group = sorted[(index - group.count)...index]
            }
        }
        if group.count > best.count { best = group }
        return best.isEmpty ? nil : best.reduce(0, +) / Double(best.count)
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
    /// Number of raster frames from the first frame to the clip end (a final fraction of a frame within
    /// `timeTolerance`, from a rounded container duration, does not count).
    public var frameCount: Int { max(1, Int(ceil((duration - firstFrameTime - Self.timeTolerance) / frameInterval))) }
    /// 0-based raster frame at `seconds`.
    public func frameIndex(at seconds: Double) -> Int {
        let index = ((seconds - firstFrameTime + Self.roundingSlack) / frameInterval).rounded(.down)
        return index.isFinite ? min(frameCount - 1, max(0, Int(index))) : 0
    }
    private func rasterTime(_ index: Int) -> Double { firstFrameTime + Double(index) * frameInterval }
    /// The start of the raster frame at `seconds`.
    public func frameStart(at seconds: Double) -> Double { rasterTime(frameIndex(at: seconds)) }
    /// The end of the raster frame at `seconds` (the clip end for the last one): a selection's exclusive end
    /// when that frame is its last.
    public func frameEnd(at seconds: Double) -> Double { min(duration, rasterTime(frameIndex(at: seconds) + 1)) }
    /// The raster frame start nearest to `seconds`: where a seek, a click on the timeline, or a typed or
    /// dragged Start or End (as the last frame) lands.
    public func nearestFrameStart(_ seconds: Double) -> Double {
        let index = ((seconds - firstFrameTime) / frameInterval).rounded()
        return rasterTime(index.isFinite ? min(frameCount - 1, max(0, Int(index))) : 0)
    }
    /// How far `seconds` lies into its frame, for `samplingAim`: measured from its raster frame, or from the
    /// real frame when that starts later (a Start taken from a clock-rounded frame time sits just before
    /// its raster point, but at the start of its frame).
    public func framePhase(at seconds: Double) -> Double {
        var low = 0, high = frameTimes.count
        while low < high {
            let middle = (low + high) / 2
            if frameTimes[middle] <= seconds + Self.roundingSlack { low = middle + 1 } else { high = middle }
        }
        let realStart = low > 0 ? frameTimes[low - 1] : firstFrameTime
        return max(0, min(seconds - frameStart(at: seconds), seconds - realStart))
    }
    /// The time to request for the picture at a raster position: just under one tick of rounding later
    /// (`samplingAim`), so a frame its clock stores a little late still shows there.
    public var positionAim: Double { samplingAim(phase: 0) }
    /// The selection edge for the frame shown at `shown` (a position, or a time the player reports): Start
    /// is that frame's start and End that frame's end, so both include it.
    public func selectionTime(showing shown: Double, forEnd: Bool) -> Double {
        forEnd ? frameEnd(at: shown) : frameStart(at: shown)
    }
    /// The one frame-generator configuration, shared by size measurement at load, Set Start/End lookups,
    /// the exporter and the tests, so all of them see exactly the same decoded frames.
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
            repeat { media.append(cursor.presentationTimeStamp) } while cursor.stepInDecodeOrder(byCount: 1) == 1
        } else if let asset = track.asset, let reader = try? AVAssetReader(asset: asset) {
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
            reader.add(output); reader.startReading()
            while let sample = output.copyNextSampleBuffer() {
                if CMSampleBufferGetNumSamples(sample) > 0 { media.append(CMSampleBufferGetPresentationTimeStamp(sample)) }
            }
        }
        media = media.filter(\.isNumeric).sorted()
        var times: [Double] = []
        for segment in segments where !segment.isEmpty {
            let source = segment.timeMapping.source, target = segment.timeMapping.target
            let scale = source.duration.seconds > 0 ? target.duration.seconds / source.duration.seconds : 1
            if media.contains(where: { $0 <= source.start }) { times.append(target.start.seconds) }
            times += media.filter { $0 > source.start && $0 < source.end }
                .map { target.start.seconds + ($0 - source.start).seconds * scale }
        }
        return Array(Set(times.filter(\.isFinite))).sorted()
    }
}

public enum FrameProcessor {
    public static func render(_ image: CGImage, crop: Crop, width: Int, height: Int) throws -> CGImage {
        guard crop.isValid, width > 0, height > 0 else { throw LoopsmithError.invalidSettings("The crop must lie inside the video frame.") }
        let rect = crop.pixelRect(width: image.width, height: image.height)
        guard !rect.isEmpty, let cropped = image.cropping(to: rect),
              let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw LoopsmithError.imageProcessing }
        ctx.interpolationQuality = .high
        ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let result = ctx.makeImage() else { throw LoopsmithError.imageProcessing }
        return result
    }
}
