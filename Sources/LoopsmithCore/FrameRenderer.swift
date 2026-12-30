import Accelerate
import CoreGraphics
import CoreImage
import Foundation

/// One serial frame consumer per export. Decoding can overlap, but never touches this buffer.
final class FrameRenderer {
    private static let space = CGColorSpace(name: CGColorSpace.sRGB)!
    private static let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue |
                                                CGBitmapInfo.byteOrder32Big.rawValue)
    private let crop: Crop
    private let width: Int
    private let height: Int
    private let grayscale: Bool
    private let effects: FilterRender?
    private let sampleWidth: Int
    private let sampleHeight: Int
    private var source = [UInt8]()

    init(crop: Crop, width: Int, height: Int, grayscale: Bool, filters: [VideoFilter] = [],
         overlays: [VideoOverlay] = [], canvas: VideoCanvas? = nil) throws {
        guard crop.isValid else { throw LoopsmithError.invalidSettings("The crop must lie inside the video frame.") }
        guard (1...ExportSettings.maximumDimension).contains(width),
              (1...ExportSettings.maximumDimension).contains(height) else {
            throw LoopsmithError.invalidSettings("Invalid output dimensions.")
        }
        let scale = min(1, 160.0 / Double(max(width, height)))
        sampleWidth = max(1, Int(Double(width) * scale))
        sampleHeight = max(1, Int(Double(height) * scale))
        effects = FilterRender(filters: filters, width: width, height: height, crop: crop, overlays: overlays, canvas: canvas)
        self.crop = crop
        self.width = width
        self.height = height
        self.grayscale = grayscale
    }

    func releaseSource() {
        source = []
    }

    /// Keep a separate bound on the single converted source crop, independent of the frame cache.
    static func fitsSourceBuffer(width: Int, height: Int) -> Bool {
        width > 0 && height > 0 && width <= (64 * 1024 * 1024) / 4 / height
    }

    func pixels(_ frame: CGImage, at time: Double = 0) throws -> [UInt8] {
        if let effects {
            try Task.checkCancellation()
            let image = effects.render(try Self.filterInput(frame), time: time)
            try Task.checkCancellation()
            var pixels = [UInt8](repeating: 0, count: width * height * 4)
            pixels.withUnsafeMutableBytes { raw in
                FilterRender.context.render(image, toBitmap: raw.baseAddress!, rowBytes: width * 4,
                                            bounds: image.extent, format: .RGBA8, colorSpace: Self.space)
            }
            try Self.finish(&pixels, grayscale: grayscale)
            return pixels
        }
        let cropped = try cropFrame(frame)
        // Keep the original compositing path for alpha, and skip resampling at 1:1.
        let opaque = frame.alphaInfo == .none || frame.alphaInfo == .noneSkipFirst || frame.alphaInfo == .noneSkipLast
        if opaque, cropped.width != width || cropped.height != height,
           Self.fitsSourceBuffer(width: cropped.width, height: cropped.height),
           let result = try scale(cropped) {
            return result
        }
        return try Self.draw(cropped, width: width, height: height, grayscale: grayscale)
    }

    /// CIImage(cgImage:) can keep a decoded frame resident long after rendering.
    /// Give Core Image its own bitmap, preserving the RGB source profile and
    /// half-float video samples until the final sRGB render.
    static func filterInput(_ frame: CGImage) throws -> CIImage {
        guard let sourceSpace = frame.colorSpace else { throw LoopsmithError.imageProcessing }
        // The destination color space must describe the requested RGBA layout.
        let space = sourceSpace.model == .rgb ? sourceSpace : Self.space
        let useHalfFloat = frame.bitsPerComponent > 8
        let bits: UInt32 = useHalfFloat ? 16 : 8
        let alpha = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        let layout: CGBitmapInfo = useHalfFloat ? [.byteOrder16Little, .floatComponents, alpha] : [.byteOrder32Big, alpha]
        var format = vImage_CGImageFormat(bitsPerComponent: bits, bitsPerPixel: 4 * bits,
            colorSpace: Unmanaged.passUnretained(space), bitmapInfo: layout,
            version: 0, decode: nil, renderingIntent: .defaultIntent)
        var buffer = vImage_Buffer()
        guard vImageBuffer_InitWithCGImage(&buffer, &format, nil, frame, vImage_Flags(kvImageNoFlags)) == kvImageNoError
        else { throw LoopsmithError.imageProcessing }
        let bytes = Data(bytesNoCopy: buffer.data, count: buffer.rowBytes * frame.height, deallocator: .free)
        return CIImage(bitmapData: bytes, bytesPerRow: buffer.rowBytes,
                       size: CGSize(width: frame.width, height: frame.height),
                       format: useHalfFloat ? .RGBAh : .RGBA8, colorSpace: space)
    }

    private func cropFrame(_ frame: CGImage) throws -> CGImage {
        try Task.checkCancellation()
        let rect = crop.pixelRect(width: frame.width, height: frame.height)
        guard let cropped = frame.cropping(to: rect) else { throw LoopsmithError.imageProcessing }
        return cropped
    }

    private func scale(_ cropped: CGImage) throws -> [UInt8]? {
        let w = cropped.width, h = cropped.height
        if source.count != w * h * 4 {
            source = [UInt8](repeating: 0, count: w * h * 4)
        }
        return try source.withUnsafeMutableBytes { raw -> [UInt8]? in
            var input = vImage_Buffer(data: raw.baseAddress, height: UInt(h), width: UInt(w), rowBytes: w * 4)
            var format = vImage_CGImageFormat(bitsPerComponent: 8, bitsPerPixel: 32,
                colorSpace: Unmanaged.passUnretained(Self.space), bitmapInfo: Self.bitmapInfo,
                version: 0, decode: nil, renderingIntent: .defaultIntent)
            guard vImageBuffer_InitWithCGImage(&input, &format, nil, cropped, vImage_Flags(kvImageNoAllocate)) == kvImageNoError
            else { return nil }
            try Task.checkCancellation()
            var pixels = [UInt8](repeating: 0, count: width * height * 4)
            let scaled = pixels.withUnsafeMutableBytes { dst in
                var output = vImage_Buffer(data: dst.baseAddress, height: UInt(height), width: UInt(width), rowBytes: width * 4)
                // The four channels are filtered independently. The fourth byte is padding in the source.
                return vImageScale_ARGB8888(&input, &output, nil, vImage_Flags(kvImageNoFlags))
            }
            guard scaled == kvImageNoError else { return nil }
            try Self.finish(&pixels, grayscale: grayscale)
            return pixels
        }
    }

    /// Draw directly into zeroed storage so translucent pixels composite over black.
    private static func draw(_ image: CGImage, width: Int, height: Int, grayscale: Bool) throws -> [UInt8] {
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        try pixels.withUnsafeMutableBytes { raw in
            guard let context = CGContext(data: raw.baseAddress, width: width, height: height,
                                          bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: space, bitmapInfo: bitmapInfo.rawValue) else {
                throw LoopsmithError.imageProcessing
            }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        try finish(&pixels, grayscale: grayscale)
        return pixels
    }

    private static func finish(_ pixels: inout [UInt8], grayscale: Bool) throws {
        try Task.checkCancellation()
        for i in stride(from: 0, to: pixels.count, by: 4) {
            if grayscale {
                let gray = SRGB.gray(pixels[i], pixels[i+1], pixels[i+2])
                pixels[i] = gray; pixels[i+1] = gray; pixels[i+2] = gray
            }
            pixels[i+3] = 255
        }
    }

    /// Only ImageIO and smaller palette samples need a CGImage of the finished pixels.
    func image(_ pixels: [UInt8]) throws -> CGImage {
        guard pixels.count == width * height * 4,
              let provider = CGDataProvider(data: Data(pixels) as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                  bytesPerRow: width * 4, space: Self.space, bitmapInfo: Self.bitmapInfo, provider: provider,
                  decode: nil, shouldInterpolate: false, intent: .defaultIntent) else { throw LoopsmithError.imageProcessing }
        return image
    }

    /// Reused frames already have the final crop and grayscale conversion.
    func paletteSample(_ pixels: [UInt8]) throws -> [UInt8] {
        if sampleWidth == width && sampleHeight == height { return pixels }
        return try Self.draw(image(pixels), width: sampleWidth, height: sampleHeight, grayscale: false)
    }

    func paletteSample(_ frame: CGImage, at time: Double = 0) throws -> [UInt8] {
        if effects != nil { return try paletteSample(pixels(frame, at: time)) }
        return try Self.draw(cropFrame(frame), width: sampleWidth, height: sampleHeight, grayscale: grayscale)
    }
}

public enum FrameProcessor {
    public static func render(_ image: CGImage, crop: Crop, width: Int, height: Int, grayscale: Bool = false) throws -> CGImage {
        let renderer = try FrameRenderer(crop: crop, width: width, height: height, grayscale: grayscale)
        return try renderer.image(renderer.pixels(image))
    }
}
