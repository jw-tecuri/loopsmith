import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Immutable and shared by duplicates, player requests and export snapshots.
final class OverlayAnimation: Equatable, Sendable {
    private struct Frame {
        let texture: CIImage
        let end: Double
    }

    private let frames: [Frame]
    let first: CGImage
    let bytes: Int

    init(count: Int, byteLimit: Int, decode: (Int) throws -> (CGImage, Double)) throws {
        // Bound tiny animations too. Bitmap bytes alone do not account for frame metadata.
        guard (2...ExportSettings.maximumFrameCount).contains(count) else {
            throw LoopsmithError.invalidSettings("Choose an animation with at most \(ExportSettings.maximumFrameCount) frames.")
        }
        var frames: [Frame] = []
        var bytes = 0
        var first: CGImage?
        for index in 0..<count {
            try Task.checkCancellation()
            try autoreleasepool {
                let (image, duration) = try decode(index)
                if let first {
                    guard image.width == first.width, image.height == first.height else {
                        throw LoopsmithError.invalidSettings("Animation frames must share a canvas.")
                    }
                } else { first = image }
                bytes += image.bytesPerRow * image.height
                guard bytes <= byteLimit else { throw VideoOverlay.artworkLimitError }
                let end = (frames.last?.end ?? 0) + duration
                frames.append(Frame(texture: CIImage(cgImage: image), end: end))
            }
        }
        try Task.checkCancellation()
        guard let first else { throw LoopsmithError.imageProcessing }
        self.first = first
        self.frames = frames
        self.bytes = bytes
    }

    static func == (lhs: OverlayAnimation, rhs: OverlayAnimation) -> Bool { lhs === rhs }

    func texture(at elapsed: Double) -> CIImage {
        // Match the source clock's tolerance at frame boundaries and loop wraps.
        let time = (max(0, elapsed) + VideoInfo.roundingSlack)
            .truncatingRemainder(dividingBy: frames[frames.count - 1].end)
        var low = 0, high = frames.count - 1
        while low < high {
            let mid = (low + high) / 2
            if time < frames[mid].end { high = mid } else { low = mid + 1 }
        }
        return frames[low].texture
    }
}

private struct FrameTiming {
    let dictionary: CFString
    let unclamped: CFString
    let delay: CFString

    init?(source: CGImageSource) {
        guard let type = CGImageSourceGetType(source) as String? else { return nil }
        switch type {
        case UTType.gif.identifier:
            dictionary = kCGImagePropertyGIFDictionary
            unclamped = kCGImagePropertyGIFUnclampedDelayTime
            delay = kCGImagePropertyGIFDelayTime
        case UTType.png.identifier:
            dictionary = kCGImagePropertyPNGDictionary
            unclamped = kCGImagePropertyAPNGUnclampedDelayTime
            delay = kCGImagePropertyAPNGDelayTime
        case UTType.webP.identifier:
            dictionary = kCGImagePropertyWebPDictionary
            unclamped = kCGImagePropertyWebPUnclampedDelayTime
            delay = kCGImagePropertyWebPDelayTime
        default: return nil
        }
    }

    func duration(_ properties: NSDictionary) -> Double {
        let metadata = properties[dictionary] as? NSDictionary
        for key in [unclamped, delay] {
            if let value = metadata?[key] as? Double, value.isFinite, value > 0 { return value }
        }
        return 0.1
    }
}

extension VideoOverlay {
    public static let artworkLimit = 128 * 1024 * 1024
    public static let artworkLimitError = LoopsmithError.invalidSettings(
        "Overlay images exceed 128 MiB. Remove a layer or use a smaller image.")

    /// Decode off the main actor in the caller's task so cancellation reaches the frame loop.
    @concurrent public static func loadImage(_ url: URL, byteLimit: Int = artworkLimit) async throws -> VideoOverlay {
        try Task.checkCancellation()
        let unreadable = LoopsmithError.invalidSettings("Could not read the selected image.")
        let limit = min(artworkLimit, byteLimit)
        guard limit > 0 else { throw artworkLimitError }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { throw unreadable }
        let count = CGImageSourceGetCount(source)
        guard count > 0 else { throw unreadable }
        // A truncated APNG can expose just its first frame as a complete still.
        // Compare with the declared animation before taking the single-image path.
        if count <= ExportSettings.maximumFrameCount,
           CGImageSourceGetType(source) as String? == UTType.png.identifier,
           let properties = CGImageSourceCopyProperties(source, nil) as NSDictionary?,
           let png = properties[kCGImagePropertyPNGDictionary] as? NSDictionary,
           let frames = png[kCGImagePropertyAPNGFrameInfoArray] as? NSArray,
           frames.count > count {
            throw LoopsmithError.invalidSettings("The animated PNG is incomplete.")
        }
        try Task.checkCancellation()
        let side = ExportSettings.maximumDimension
        let options: CFDictionary = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: side,
            kCGImageSourceShouldCacheImmediately: true
        ] as CFDictionary
        guard count > 1, let timing = FrameTiming(source: source) else {
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { throw unreadable }
            try Task.checkCancellation()
            let art = VideoOverlay(image: image)
            guard art.artworkBytes <= limit else { throw artworkLimitError }
            return art
        }

        let animation = try OverlayAnimation(count: count, byteLimit: limit) { index in
            guard let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as NSDictionary?,
                  let width = properties[kCGImagePropertyPixelWidth] as? Int,
                  let height = properties[kCGImagePropertyPixelHeight] as? Int,
                  width > 0, height > 0 else { throw unreadable }
            guard width <= side, height <= side else {
                throw LoopsmithError.invalidSettings("Choose an animation up to \(side) pixels per side.")
            }
            // Grayscale APNG can decode to just one byte per pixel. Reject only
            // impossible fits here and charge the actual stride as each frame arrives.
            guard width * height <= limit / count else { throw artworkLimitError }
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, index, options),
                  CGImageSourceGetStatusAtIndex(source, index) == .statusComplete else { throw unreadable }
            return (image, timing.duration(properties))
        }
        var art = VideoOverlay(image: animation.first)
        art.animation = animation
        return art
    }
}
