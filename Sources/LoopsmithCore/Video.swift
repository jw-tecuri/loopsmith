import Foundation
import AVFoundation

public extension CMTime {
    /// Media time rounded to the nearest 1/120000 s. `CMTime(seconds:preferredTimescale:)` truncates,
    /// so a time a hair below a frame boundary (double arithmetic, nanosecond-rounded player times)
    /// would select the previous frame. Every common frame duration (24, 25, 30, 48, 50, 60, 120 fps
    /// and their 1000/1001 NTSC variants) is a whole number of 1/120000 s ticks.
    init(frameAccurateSeconds seconds: Double) {
        self.init(value: Int64((seconds * 120_000).rounded()), timescale: 120_000)
    }
}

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
    public let fps: Double

    public static func load(_ url: URL) async throws -> VideoInfo {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw LoopsmithError.invalidVideo }
        // Audio can outlast the video; frames only exist within the video track.
        let range = try await track.load(.timeRange)
        let duration = min(try await asset.load(.duration).seconds, range.end.seconds)
        let size = try await track.load(.naturalSize)
        let transform = try await track.load(.preferredTransform)
        let rect = CGRect(origin: .zero, size: size).applying(transform)
        // nominalFrameRate is a Float (23.976 fps reads as 23.976025), which drifts frame numbers on long
        // clips; prefer the exact frame duration when it agrees with the nominal rate (constant frame rate).
        let nominal = Double(try await track.load(.nominalFrameRate))
        let minimumDuration = try await track.load(.minFrameDuration)
        let exact = minimumDuration.isNumeric && minimumDuration.seconds > 0 ? 1 / minimumDuration.seconds : 0
        let fps = abs(exact - nominal) <= nominal * 0.001 ? exact : nominal
        guard duration.isFinite, duration > 0, rect.width > 0, rect.height > 0 else { throw LoopsmithError.invalidVideo }
        return VideoInfo(url: url, duration: duration, width: Int(abs(rect.width).rounded()),
                         height: Int(abs(rect.height).rounded()), fps: fps)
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
