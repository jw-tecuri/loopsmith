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
    /// When the first frame appears. Later than 0 when the track begins with an empty edit (video that
    /// starts after the audio, as ffmpeg writes when remuxing many transport streams).
    public let firstFrameTime: Double
    /// How far the file's own clock can put a stored frame time off the regular frame grid: one tick of the
    /// track clock when a frame is not a whole number of ticks (30 fps on a 1,000 Hz clock stores 33, 67,
    /// 100 ms), else 0 (30 fps on 600, 15,360 or 90,000 Hz). Export samples allow for it (`samplingAim`).
    public var frameTimeRounding = 0.0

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
    /// `fps`, or 30 when the container reports no rate.
    public var frameRate: Double { fps > 0 ? fps : 30 }
    /// Number of frames, from the nominal rate (an estimate for variable-frame-rate footage).
    public var frameCount: Int { max(1, Int(ceil((duration - firstFrameTime - Self.timeTolerance) * frameRate))) }
    /// 0-based index of the frame on screen at `seconds`, estimated from the frame rate (no lookup); exact
    /// for constant-rate footage whose frame times lie on the rate's grid.
    public func frameIndex(at seconds: Double) -> Int {
        min(frameCount - 1, max(0, Int(floor((seconds - firstFrameTime + Self.roundingSlack) * frameRate))))
    }
    /// 0-based index of the frame that starts at `frameStart` (an actual frame time, from `frameStart(showing:)`).
    /// Rounding to the nearest frame absorbs frame times that a coarse container clock puts a little off the
    /// rate's grid; for variable-rate footage the index stays an estimate.
    public func frameIndex(ofFrameStartingAt frameStart: Double) -> Int {
        min(frameCount - 1, max(0, Int(((frameStart - firstFrameTime) * frameRate).rounded())))
    }
    /// The start of the frame whose presentation interval contains `shown`, looked up in the file; nil if
    /// no frame decodes there.
    public func frameStart(showing shown: Double) async -> Double? {
        let generator = VideoInfo.frameGenerator(for: AVURLAsset(url: url))
        guard let actual = try? await generator.image(at: frameTime(shown)).actualTime, actual.isNumeric else { return nil }
        return min(duration, max(firstFrameTime, actual.seconds))
    }
    /// The selection time for the frame shown at `shown`, a time the player reports or was sent to: that
    /// frame's actual presentation time, looked up in the file (no frame-rate grid is assumed, so
    /// variable-rate footage and dropped frames work too). Start then includes that frame and End excludes
    /// it. An End at the clip end stays there, so a selection can include the last frame.
    public func selectionTime(showing shown: Double, forEnd: Bool) async -> Double {
        if forEnd && shown >= duration - Self.roundingSlack { return duration }
        return await frameStart(showing: shown) ?? min(duration, max(firstFrameTime, shown))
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
    /// How much later export samples after the first are requested, from where Start lies in its frame
    /// (`phase`, seconds after that frame's actual start). On a clock that rounds frame times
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
        let firstSegment = try await track.load(.segments).first { !$0.isEmpty }
        let firstFrameTime = max(0, firstSegment?.timeMapping.target.start.seconds ?? 0)
        guard duration.isFinite, duration > 0, rect.width > 0, rect.height > 0 else { throw LoopsmithError.invalidVideo }
        let metadata = VideoInfo(url: url, duration: duration, width: Int(abs(rect.width).rounded()),
                                 height: Int(abs(rect.height).rounded()), fps: fps,
                                 firstFrameTime: firstFrameTime.isFinite && firstFrameTime < duration ? firstFrameTime : 0)
        // naturalSize is scaled by the pixel aspect ratio and can differ by a pixel from the frames the
        // exporter actually decodes (anamorphic sources), so measure one decoded frame. Crop pixel fields and
        // "use crop size for output" then match the exported pixels exactly. A file whose metadata reads but
        // whose frames do not decode (an unsupported codec) is rejected here rather than at export.
        let generator = VideoInfo.frameGenerator(for: asset)
        guard let frame = try? await generator.image(at: metadata.frameTime(metadata.firstFrameTime)).image else { throw LoopsmithError.undecodableVideo }
        return VideoInfo(url: url, duration: duration, width: frame.width, height: frame.height, fps: fps,
                         firstFrameTime: metadata.firstFrameTime, frameTimeRounding: frameTimeRounding)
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
