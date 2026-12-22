import Testing
import Foundation
import ImageIO
import zlib
@testable import LoopsmithCore

struct PNGChunk {
    let type: String
    let payload: Data
    let payloadOffset: Int
}

func pngChunks(_ data: Data) throws -> [PNGChunk] {
    try #require(data.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]))
    var offset = 8, chunks = [PNGChunk]()
    while offset + 12 <= data.count {
        let length = data[offset..<(offset + 4)].reduce(0) { $0 * 256 + Int($1) }
        let start = offset + 8, end = start + length
        try #require(end + 4 <= data.count)
        let checksum = data[end..<(end + 4)].reduce(0) { $0 * 256 + Int($1) }
        let expected = data.withUnsafeBytes { bytes in
            crc32(0, bytes.bindMemory(to: UInt8.self).baseAddress! + offset + 4, UInt32(length + 4))
        }
        #expect(checksum == Int(expected))
        let type = String(decoding: data[(offset + 4)..<start], as: UTF8.self)
        chunks.append(PNGChunk(type: type, payload: data.subdata(in: start..<end), payloadOffset: start))
        offset = end + 4
    }
    #expect(offset == data.count)
    return chunks
}

struct IndexedAPNGTests {
    @Test(arguments: DitherMethod.choices(grayscale: false), [16,256])
    func indexedAPNGHasOnePaletteAndCorrectDecodedFrames(dither: DitherMethod, colors: Int) async throws {
        let helper = ExportTests(), folder = try helper.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let info = try await VideoInfo.load(helper.fixture(in: folder))
        for optimized in [false,true] {
            let url = folder.appendingPathComponent("indexed.png")
            let settings = ExportSettings(start: 0.2, end: 0.7, fps: 10, width: 40, height: 12,
                crop: Crop(x: 0,y: 0,width: 1,height: 0.5), format: .apng, colors: colors,
                optimizePalette: optimized, dither: dither, colorMode: .automatic, loopType: .palindrome,
                loopCount: 3, loopDelayMS: 125, reduceAPNGColors: true)
            try await AnimationExporter().export(info: info, settings: settings, to: url) { _ in }
            let stored = try pngChunks(Data(contentsOf: url))
            let header = try #require(stored.first { $0.type == "IHDR" })
            #expect(header.payload[9] == 3) // PNG indexed-color type, not RGB with a suggested palette
            let palettes = stored.filter { $0.type == "PLTE" }
            #expect(palettes.count == 1)
            let palette = try #require(palettes.first).payload
            #expect(palette.count <= colors*3)
            var allowed = Set<[UInt8]>()
            for i in stride(from:0,to:palette.count,by:3) { allowed.insert(Array(palette[i..<i+3])) }
            let source = try #require(CGImageSourceCreateWithURL(url as CFURL,nil))
            #expect(CGImageSourceGetCount(source) == settings.frameCount)
            let props = CGImageSourceCopyProperties(source,nil)! as NSDictionary
            #expect(((props[kCGImagePropertyPNGDictionary] as? NSDictionary)?[kCGImagePropertyAPNGLoopCount] as? NSNumber)?.intValue == 3)
            var duration = 0.0, pixels = [[UInt8]]()
            for i in 0..<settings.frameCount {
                let image = try #require(CGImageSourceCreateImageAtIndex(source,i,nil))
                #expect(image.width == 40 && image.height == 12)
                let rgba = try rgbaBytes(image); pixels.append(rgba)
                #expect(stride(from:0,to:rgba.count,by:4).allSatisfy { allowed.contains(Array(rgba[$0..<$0+3])) })
                // Only the red top half of the fixture is included in the crop.
                let red = stride(from:0,to:rgba.count,by:4).reduce(0) { $0+Int(rgba[$1]) }
                let blue = stride(from:0,to:rgba.count,by:4).reduce(0) { $0+Int(rgba[$1+2]) }
                #expect(red > blue)
                let frame = CGImageSourceCopyPropertiesAtIndex(source,i,nil)! as NSDictionary
                let timing = frame[kCGImagePropertyPNGDictionary] as! NSDictionary
                duration += (timing[kCGImagePropertyAPNGUnclampedDelayTime] as! NSNumber).doubleValue
            }
            #expect(abs(duration-settings.outputDuration) < 0.002)
            #expect(pixels[1] == pixels[settings.frameIndices.lastIndex(of:1)!])
        }
    }

    @Test func indexedCancellationPreservesExistingDestination() async throws {
        let helper = ExportTests(), folder = try helper.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let info = try await VideoInfo.load(helper.fixture(in: folder))
        let url = folder.appendingPathComponent("keep.png"), original = Data("keep me".utf8)
        try original.write(to: url)
        let task = Task {
            try await AnimationExporter().export(info: info, settings: ExportSettings(start: 0,end:1,fps:10,
                width:40,height:24,crop:Crop(),format:.apng,reduceAPNGColors:true), to:url) { progress in
                if progress > 0.2 { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        do { _ = try await task.value; Issue.record("Expected cancellation") } catch is CancellationError {}
        #expect(try Data(contentsOf:url) == original)
        #expect(try !FileManager.default.contentsOfDirectory(atPath:folder.path).contains { $0.contains("loopsmith") })
    }
}
