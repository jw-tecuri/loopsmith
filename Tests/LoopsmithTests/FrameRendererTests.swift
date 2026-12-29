import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import LoopsmithCore

struct FrameRendererTests {
    @Test func filterInputReleasesDecodedStorageBeforeRendering() throws {
        weak var decoded: CGImage?
        let input = try autoreleasepool {
            // Padded BGRX rows with zero padding must still render opaque.
            var bytes = Data(count: 128)
            bytes[2] = 255
            bytes[64] = 255
            let provider = try #require(CGDataProvider(data: bytes as CFData))
            let frame = try #require(CGImage(width: 1, height: 2, bitsPerComponent: 8, bitsPerPixel: 32,
                bytesPerRow: 64, space: FilterRender.space,
                bitmapInfo: [.byteOrder32Little, CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue)],
                provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
            decoded = frame
            return try FrameRenderer.filterInput(frame)
        }
        #expect(decoded == nil)
        let output = try #require(FilterRender.context.createCGImage(input, from: input.extent))
        #expect(try rgbaBytes(output) == [255, 0, 0, 255, 0, 0, 255, 255])
    }

    @Test func filterInputConvertsGraySourcesToRGB() throws {
        let gray = try #require(CGColorSpace(name: CGColorSpace.genericGrayGamma2_2))
        let provider = try #require(CGDataProvider(data: Data([0, 255]) as CFData))
        let frame = try #require(CGImage(width: 2, height: 1, bitsPerComponent: 8, bitsPerPixel: 8,
            bytesPerRow: 2, space: gray, bitmapInfo: [], provider: provider,
            decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let input = try FrameRenderer.filterInput(frame)
        let output = try #require(FilterRender.context.createCGImage(input, from: input.extent))
        #expect(try rgbaBytes(output) == [0, 0, 0, 255, 255, 255, 255, 255])
    }

    @Test func filterInputPreservesExtendedRangeUntilRendering() throws {
        let space = try #require(CGColorSpace(name: CGColorSpace.extendedLinearSRGB))
        let values: [Float16] = [1.5, 0.5, 0.25, 1]
        let provider = try #require(CGDataProvider(data: values.withUnsafeBytes { Data($0) } as CFData))
        let frame = try #require(CGImage(width: 1, height: 1, bitsPerComponent: 16, bitsPerPixel: 64,
            bytesPerRow: 8, space: space, bitmapInfo: [.floatComponents, .byteOrder16Little,
                CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue)],
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let input = try FrameRenderer.filterInput(frame)
        var pixel = [Float](repeating: 0, count: 4)
        pixel.withUnsafeMutableBytes { raw in
            FilterRender.context.render(input, toBitmap: raw.baseAddress!, rowBytes: 16,
                                        bounds: input.extent, format: .RGBAf, colorSpace: space)
        }
        #expect(pixel == values.map(Float.init))
    }

    private func image(_ width: Int, _ height: Int, alpha: CGImageAlphaInfo = .noneSkipLast,
                       pixel: (Int, Int) -> [UInt8]) throws -> CGImage {
        var bytes = [UInt8]()
        for y in 0..<height {
            for x in 0..<width { bytes += pixel(x, y) }
        }
        let provider = try #require(CGDataProvider(data: Data(bytes) as CFData))
        return try #require(CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
            bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGBitmapInfo(rawValue: alpha.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
    }

    @Test func reductionSuppressesSinglePixelStripesAndSetsOpaqueAlpha() throws {
        let stripes = try image(192, 18) { x, _ in
            let value: UInt8 = x.isMultiple(of: 2) ? 0 : 255
            return [value, value, value, 0]
        }
        let renderer = try FrameRenderer(crop: Crop(), width: 128, height: 12, grayscale: false)
        let bytes = try renderer.pixels(stripes)
        let interior = (8..<120).map { Int(bytes[4 * (128 * 6 + $0)]) }
        // 3:2 reduction should suppress the source Nyquist frequency away from the boundary.
        #expect(interior.allSatisfy { (123...132).contains($0) })
        #expect(stride(from: 3, to: bytes.count, by: 4).allSatisfy { bytes[$0] == 255 })
        #expect(try rgbaBytes(renderer.image(bytes)) == bytes)
        #expect(try renderer.paletteSample(bytes) == bytes)
    }

    @Test func oddCropRejectsSurroundingPixelsAndReusedStorageDoesNotAliasOutput() throws {
        let crop = Crop(x: 3/17, y: 2/13, width: 11/17, height: 9/13)
        let renderer = try FrameRenderer(crop: crop, width: 7, height: 15, grayscale: false)
        func frame(_ color: [UInt8]) throws -> CGImage {
            try image(17, 13) { x, y in
                (3..<14).contains(x) && (2..<11).contains(y) ? color : [255, 255, 255, 255]
            }
        }
        let red: [UInt8] = [255, 0, 0, 255], blue: [UInt8] = [0, 0, 255, 255]
        let first = try renderer.pixels(frame(red))
        let second = try renderer.pixels(frame(blue))
        #expect(first == Array(repeating: red, count: 105).flatMap { $0 })
        #expect(second == Array(repeating: blue, count: 105).flatMap { $0 })
    }

    @Test func grayscaleFollowsScalingAndPaletteUsesFinishedOutput() throws {
        let source = try image(384, 32) { x, _ in
            x.isMultiple(of: 2) ? [255, 0, 0, 255] : [0, 255, 0, 255]
        }
        let rgb = try FrameRenderer(crop: Crop(), width: 256, height: 16, grayscale: false)
        let gray = try FrameRenderer(crop: Crop(), width: 256, height: 16, grayscale: true)
        let color = try rgb.pixels(source)
        let pixels = try gray.pixels(source)
        var expected = [UInt8]()
        for i in stride(from: 0, to: color.count, by: 4) {
            let shade = SRGB.gray(color[i], color[i+1], color[i+2])
            expected.append(contentsOf: [shade, shade, shade, 255])
        }
        #expect(pixels == expected)
        let small = try gray.paletteSample(pixels)
        #expect(small.count == 160 * 10 * 4)
        let fromSource = try gray.paletteSample(source)
        #expect(small != fromSource)
    }

    @Test func alphaUsesOriginalCompositingAndScratchSpaceIsBounded() throws {
        let source = try image(17, 9, alpha: .premultipliedLast) { _, _ in [96, 32, 16, 128] }
        let renderer = try FrameRenderer(crop: Crop(), width: 11, height: 7, grayscale: false)
        #expect(try renderer.pixels(source) == Array(repeating: [UInt8(96), 32, 16, 255], count: 77).flatMap { $0 })
        #expect(FrameRenderer.fitsSourceBuffer(width: 4096, height: 4096))
        #expect(!FrameRenderer.fitsSourceBuffer(width: 4097, height: 4096))
        #expect(!FrameRenderer.fitsSourceBuffer(width: Int.max, height: Int.max))
    }

    @Test func onePixelOutputHandlesChangingSourceDimensions() throws {
        let renderer = try FrameRenderer(crop: Crop(), width: 1, height: 7, grayscale: false)
        for (width, height) in [(19, 13), (13, 19), (1, 7), (1, 1)] {
            let color: [UInt8] = [UInt8(width), UInt8(height), 80, 255]
            let source = try image(width, height) { _, _ in color }
            let pixels = try renderer.pixels(source)
            #expect(pixels == Array(repeating: color, count: 7).flatMap { $0 })
            #expect(try renderer.paletteSample(source) == pixels)
        }
    }

    @Test func invalidDimensionsAndPixelCountsAreRejectedBeforeDrawing() throws {
        for width in [0, -1, ExportSettings.maximumDimension + 1, Int.max] {
            #expect(throws: LoopsmithError.self) {
                try FrameRenderer(crop: Crop(), width: width, height: 1, grayscale: false)
            }
        }
        let renderer = try FrameRenderer(crop: Crop(), width: 2, height: 2, grayscale: false)
        #expect(throws: LoopsmithError.imageProcessing) { try renderer.image([0, 0, 0, 255]) }
    }

    @Test(arguments: [false, true]) func cancelledRenderStopsBeforeConversion(filtered: Bool) async throws {
        let task = Task {
            let frame = try image(8, 8) { _, _ in [1, 2, 3, 255] }
            let kind = try #require(VideoFilter.groups.flatMap(\.filters).first)
            let filters = filtered ? [VideoFilter(kind)] : []
            withUnsafeCurrentTask { $0?.cancel() }
            return try FrameRenderer(crop: Crop(), width: 4, height: 4, grayscale: false, filters: filters).pixels(frame)
        }
        do {
            _ = try await task.value
            Issue.record("Expected cancellation")
        } catch is CancellationError {}
    }
}

func rgbaBytes(_ image: CGImage) throws -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: image.width*image.height*4)
    try bytes.withUnsafeMutableBytes { buffer in
        guard let ctx = CGContext(data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                                  bytesPerRow: image.width*4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { throw LoopsmithError.imageProcessing }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    }
    return bytes
}
