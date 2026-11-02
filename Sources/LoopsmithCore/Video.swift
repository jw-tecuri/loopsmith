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
    /// Frames per second: the exact rate for constant-rate tracks, otherwise the nominal rate.
    public let fps: Double
    /// True when frame starts lie on a regular `fps` grid (within the container's rounding).
    public let isConstantFrameRate: Bool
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
    /// The selection time for the frame on screen at `seconds`. For constant-rate video, that frame's
    /// start, so Start includes it and End excludes it wherever in the frame the playhead is. For
    /// variable-rate video frame starts are not on a grid, so the time itself (limited to the clip) is
    /// used. At the clip end, the clip end, so a selection can include the last frame.
    public func selectionTime(at seconds: Double) -> Double {
        if seconds >= duration - Self.timeTolerance { return duration }
        guard isConstantFrameRate else { return min(duration, max(firstFrameTime, seconds)) }
        return firstFrameTime + Double(frameIndex(at: seconds)) / frameRate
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
        // Frame starts lie on the nominal grid (within container rounding) when the shortest frame is within
        // about a tick of the nominal duration: millisecond or 90 kHz clocks alternate durations by one
        // tick, while variable-rate footage has much shorter frames.
        let tick = timescale > 0 ? 1 / Double(timescale) : 0.001
        let constantRate = nominal > 0 && minimumDuration.isNumeric && abs(minimumDuration.seconds - 1 / nominal) <= 1.5 * tick
        let firstSegment = try await track.load(.segments).first { !$0.isEmpty }
        let firstFrameTime = max(0, firstSegment?.timeMapping.target.start.seconds ?? 0)
        guard duration.isFinite, duration > 0, rect.width > 0, rect.height > 0 else { throw LoopsmithError.invalidVideo }
        return VideoInfo(url: url, duration: duration, width: Int(abs(rect.width).rounded()),
                         height: Int(abs(rect.height).rounded()), fps: fps, isConstantFrameRate: constantRate,
                         timescale: timescale > 0 ? timescale : 600,
                         firstFrameTime: firstFrameTime.isFinite && firstFrameTime < duration ? firstFrameTime : 0)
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
