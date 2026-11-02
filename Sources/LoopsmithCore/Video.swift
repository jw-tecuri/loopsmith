import Foundation
import AVFoundation

public enum LoopsmithError: LocalizedError {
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
    /// Frames per second: the exact frame-duration rate when it matches the nominal rate to Float
    /// precision, otherwise the nominal rate.
    public let fps: Double
    /// The video track's own clock (ticks per second).
    public let timescale: CMTimeScale
    /// When the first frame appears. Later than 0 when the track begins with an empty edit (video that
    /// starts after the audio, as ffmpeg writes when remuxing many transport streams).
    public let firstFrameTime: Double

    /// Frame times arrive rounded: to the container's ticks (as coarse as 1 ms), by edit-list offsets,
    /// and to nanoseconds by AVPlayer. Times within this many seconds of a frame boundary count as on it.
    public static let timeTolerance = 0.002
    /// `fps`, or 30 when the container reports no rate.
    public var frameRate: Double { fps > 0 ? fps : 30 }
    /// Number of frames, from the nominal rate (an estimate for variable-frame-rate footage).
    public var frameCount: Int { max(1, Int(ceil((duration - firstFrameTime - Self.timeTolerance) * frameRate))) }
    /// 0-based index of the frame on screen at `seconds`, from the nominal rate.
    public func frameIndex(at seconds: Double) -> Int {
        min(frameCount - 1, max(0, Int(floor((seconds - firstFrameTime + Self.timeTolerance) * frameRate))))
    }
    /// The selection time for the frame on screen at `seconds`: that frame's actual presentation time,
    /// looked up in the file (no frame-rate grid is assumed, so variable-rate footage and dropped frames
    /// work too). Start then includes that frame and End excludes it. For an End at the clip end, the clip
    /// end, so a selection can include the last frame (a Start there gets the last frame's start).
    public func selectionTime(at seconds: Double, forEnd: Bool) async -> Double {
        if forEnd && seconds >= duration - Self.timeTolerance { return duration }
        let fallback = min(duration, max(firstFrameTime, seconds))
        let generator = VideoInfo.frameGenerator(for: AVURLAsset(url: url))
        guard let actual = try? await generator.image(at: frameTime(seconds)).actualTime, actual.isNumeric else { return fallback }
        return min(duration, max(firstFrameTime, actual.seconds))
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
    /// A media time on the track's own clock, rounded to the nearest tick.
    public func time(_ seconds: Double) -> CMTime {
        CMTime(value: Int64((seconds * Double(timescale)).rounded()), timescale: timescale)
    }
    /// The time to request (zero tolerance) for the frame on screen at `seconds`. Aiming `timeTolerance`
    /// later means a time a rounding error below a frame boundary still selects that frame instead of the
    /// previous one; near `limit` (the selection end, or the clip end) the aim shrinks so the request
    /// never reaches the next frame there, and it always stays inside the clip.
    public func frameTime(_ seconds: Double, before limit: Double? = nil) -> CMTime {
        let upper = min(duration, limit ?? duration)
        let request = time(min(seconds + Self.timeTolerance, max(seconds, upper - Self.timeTolerance)))
        let lastTick = Int64((duration * Double(timescale)).rounded(.up)) - 1
        let firstTick = Int64((firstFrameTime * Double(timescale)).rounded(.up))
        return CMTime(value: max(firstTick, min(request.value, lastTick)), timescale: timescale)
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
        let timescale = try await track.load(.naturalTimeScale)
        let firstSegment = try await track.load(.segments).first { !$0.isEmpty }
        let firstFrameTime = max(0, firstSegment?.timeMapping.target.start.seconds ?? 0)
        guard duration.isFinite, duration > 0, rect.width > 0, rect.height > 0 else { throw LoopsmithError.invalidVideo }
        let estimate = VideoInfo(url: url, duration: duration, width: Int(abs(rect.width).rounded()),
                                 height: Int(abs(rect.height).rounded()), fps: fps,
                                 timescale: timescale > 0 ? timescale : 600,
                                 firstFrameTime: firstFrameTime.isFinite && firstFrameTime < duration ? firstFrameTime : 0)
        // naturalSize is scaled by the pixel aspect ratio and can differ by a pixel from the frames the
        // exporter actually decodes (anamorphic sources), so measure one decoded frame. Crop pixel fields and
        // "use crop size for output" then match the exported pixels exactly.
        let generator = VideoInfo.frameGenerator(for: asset)
        guard let frame = try? await generator.image(at: estimate.frameTime(estimate.firstFrameTime)).image else { return estimate }
        return VideoInfo(url: url, duration: duration, width: frame.width, height: frame.height, fps: fps,
                         timescale: estimate.timescale, firstFrameTime: estimate.firstFrameTime)
    }
}

public enum FrameProcessor {
    public static func render(_ image: CGImage, crop: Crop, width: Int, height: Int) throws -> CGImage {
        guard crop.isValid, width > 0, height > 0 else { throw LoopsmithError.invalidSettings }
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
