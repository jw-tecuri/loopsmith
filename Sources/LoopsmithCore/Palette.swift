import Foundation
import CoreGraphics

public enum DitherMethod: String, CaseIterable, Sendable {
    case none = "None", ordered = "Ordered", floydSteinberg = "Floyd–Steinberg", sierra = "Sierra"

    public var explanation: String {
        switch self {
        case .ordered: return "Ordered dithering reduces banding with a stable pattern."
        case .sierra: return "Sierra spreads color error over nearby pixels for smooth gradients. The grain can shift between frames."
        case .floydSteinberg: return "Floyd–Steinberg spreads color error to adjacent pixels for fine-grained shading. The grain can shift between frames."
        case .none: return "No dithering keeps edges clean but may show banding."
        }
    }
}

/// A bounded 5-bit RGB histogram sampled across the selected clip.
struct PaletteHistogram {
    var count = [Int](repeating: 0, count: 32768)
    var red = [Int](repeating: 0, count: 32768)
    var green = [Int](repeating: 0, count: 32768)
    var blue = [Int](repeating: 0, count: 32768)
    mutating func add(_ rgba: [UInt8]) {
        for i in stride(from: 0, to: rgba.count, by: 4) {
            let r = Int(rgba[i]), g = Int(rgba[i+1]), b = Int(rgba[i+2])
            let key = (r >> 3) << 10 | (g >> 3) << 5 | (b >> 3)
            count[key] += 1; red[key] += r; green[key] += g; blue[key] += b
        }
    }
    func palette(colors: Int) -> [UInt8] {
        struct Box {
            var keys: [Int]
            var population: Int
            var channel: Int
            var range: Int
        }
        func box(_ keys: [Int]) -> Box {
            var ranges = [Int](repeating: 0, count: 3)
            for c in 0..<3 {
                let values = keys.map { ($0 >> ((2-c)*5)) & 31 }
                ranges[c] = (values.max() ?? 0) - (values.min() ?? 0)
            }
            let channel = (0..<3).max { ranges[$0] < ranges[$1] }!
            return Box(keys: keys, population: keys.reduce(0) { $0 + count[$1] }, channel: channel, range: ranges[channel])
        }
        var boxes = [box(count.indices.filter { count[$0] > 0 })]
        while boxes.count < colors {
            guard let index = boxes.indices.filter({ boxes[$0].keys.count > 1 }).max(by: {
                Double(boxes[$0].range) * Double(boxes[$0].population).squareRoot() < Double(boxes[$1].range) * Double(boxes[$1].population).squareRoot()
            }) else { break }
            let old = boxes.remove(at: index)
            let shift = (2-old.channel)*5
            let sorted = old.keys.sorted { a, b in
                let x = (a >> shift) & 31, y = (b >> shift) & 31
                return x == y ? a < b : x < y
            }
            var sum = 0, split = 1
            for i in 0..<(sorted.count-1) {
                sum += count[sorted[i]]; split = i+1
                if sum >= old.population/2 { break }
            }
            boxes.append(box(Array(sorted[..<split])))
            boxes.append(box(Array(sorted[split...])))
        }
        return boxes.flatMap { b -> [UInt8] in
            guard b.population > 0 else { return [0,0,0] }
            return [red, green, blue].map { channel in UInt8(channelValue(channel, b.keys, b.population)) }
        }
    }
    private func channelValue(_ channel: [Int], _ keys: [Int], _ population: Int) -> Int {
        keys.reduce(0) { $0 + channel[$1] } / population
    }
}

struct IndexedPalette {
    let rgb: [UInt8]
    let lookup: [UInt8]
    init(rgb: [UInt8], reservingTransparency: Bool = false) {
        // Keep index zero out of the color search. A leading key also minimizes PNG tRNS.
        self.rgb = reservingTransparency ? [0, 0, 0] + rgb : rgb
        var table = [UInt8](repeating: 0, count: 32768)
        for key in 0..<32768 {
            let r = ((key >> 10) & 31)*8+4, g = ((key >> 5) & 31)*8+4, b = (key & 31)*8+4
            var best = Int.max, index = 0
            for i in 0..<(rgb.count/3) {
                let dr = r-Int(rgb[i*3]), dg = g-Int(rgb[i*3+1]), db = b-Int(rgb[i*3+2])
                let distance = dr*dr + dg*dg + db*db
                if distance < best { best = distance; index = i }
            }
            table[key] = UInt8(index + (reservingTransparency ? 1 : 0))
        }
        lookup = table
    }
    static func fixed(colors: Int, reservingTransparency: Bool = false) -> IndexedPalette {
        let bits = Int(log2(Double(colors)))
        let rb = (bits+2)/3, gb = (bits+1)/3, bb = bits/3
        var rgb = [UInt8]()
        for r in 0..<(1<<rb) { for g in 0..<(1<<gb) { for b in 0..<(1<<bb) {
            rgb += [UInt8(r*255/max(1,(1<<rb)-1)), UInt8(g*255/max(1,(1<<gb)-1)), UInt8(b*255/max(1,(1<<bb)-1))]
        } } }
        if reservingTransparency {
            // Omit an intermediate red level, preserving all eight RGB corners.
            let offset = colors / 2 * 3
            rgb.removeSubrange(offset..<(offset + 3))
        }
        return IndexedPalette(rgb: rgb, reservingTransparency: reservingTransparency)
    }
    func indexedImage(_ rgba: [UInt8], width: Int, height: Int, dither: DitherMethod) throws -> CGImage {
        let pixels = indices(rgba, width: width, dither: dither)
        let space = rgb.withUnsafeBufferPointer {
            CGColorSpace(indexedBaseSpace: CGColorSpace(name: CGColorSpace.sRGB)!, last: rgb.count/3-1, colorTable: $0.baseAddress!)
        }
        guard let space, let provider = CGDataProvider(data: Data(pixels) as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8,
                                  bytesPerRow: width, space: space, bitmapInfo: CGBitmapInfo(rawValue: 0),
                                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else { throw LoopsmithError.imageProcessing }
        return image
    }
    /// Bayer 8×8 threshold map (fixed in canvas space to avoid temporal shimmer) as signed offsets
    /// of about ±16 levels, centered on zero so Ordered dithering does not shift average brightness.
    static let orderedOffsets: [Int] = bayer.map { (level: Int) -> Int in Int(((Double(level) - 31.5) / 2).rounded()) }
    private static let bayer: [Int] = [
        0,48,12,60,3,51,15,63,32,16,44,28,35,19,47,31,8,56,4,52,11,59,7,55,40,24,36,20,43,27,39,23,
        2,50,14,62,1,49,13,61,34,18,46,30,33,17,45,29,10,58,6,54,9,57,5,53,42,26,38,22,41,25,37,21
    ]
    func indices(_ rgba: [UInt8], width: Int, dither: DitherMethod) -> [UInt8] {
        if dither == .sierra || dither == .floydSteinberg {
            return diffusedIndices(rgba, width: width, dither: dither)
        }
        let offsets = Self.orderedOffsets
        var result = [UInt8](repeating: 0, count: rgba.count/4)
        for pixel in result.indices {
            let delta = dither == .ordered ? offsets[((pixel/width)&7)*8 + ((pixel%width)&7)] : 0
            let r = max(0,min(255,Int(rgba[pixel*4])+delta)) >> 3
            let g = max(0,min(255,Int(rgba[pixel*4+1])+delta)) >> 3
            let b = max(0,min(255,Int(rgba[pixel*4+2])+delta)) >> 3
            result[pixel] = lookup[r<<10 | g<<5 | b]
        }
        return result
    }

    private func diffusedIndices(_ rgba: [UInt8], width: Int, dither: DitherMethod) -> [UInt8] {
        // Standard three-row Sierra (weights / 32) and Floyd–Steinberg (/ 16).
        // Alternate scan direction each row; reset error for every frame so that
        // identical frames (including palindrome returns) map identically.
        let kernel: [(x: Int, y: Int, weight: Float)] = dither == .sierra
            ? [(1,0,5), (2,0,3), (-2,1,2), (-1,1,4), (0,1,5), (1,1,4), (2,1,2), (-1,2,2), (0,2,3), (1,2,2)]
            : [(1,0,7), (-1,1,3), (0,1,5), (1,1,1)]
        let divisor: Float = dither == .sierra ? 32 : 16
        let height = rgba.count / 4 / width
        var errors = [SIMD3<Float>](repeating: .zero, count: width * 3)
        var result = [UInt8](repeating: 0, count: width * height)
        for y in 0..<height {
            let direction = y.isMultiple(of: 2) ? 1 : -1
            for column in 0..<width {
                let x = direction == 1 ? column : width - 1 - column
                let pixel = y * width + x, slot = (y % 3) * width + x
                let input = SIMD3(Float(rgba[pixel*4]), Float(rgba[pixel*4+1]), Float(rgba[pixel*4+2])) + errors[slot]
                errors[slot] = .zero
                let corrected = SIMD3(max(0,min(255,input.x)), max(0,min(255,input.y)), max(0,min(255,input.z)))
                let r = Int(corrected.x.rounded()) >> 3
                let g = Int(corrected.y.rounded()) >> 3
                let b = Int(corrected.z.rounded()) >> 3
                let index = lookup[r << 10 | g << 5 | b]
                result[pixel] = index
                let offset = Int(index) * 3
                let error = corrected - SIMD3(Float(rgb[offset]), Float(rgb[offset+1]), Float(rgb[offset+2]))
                for neighbor in kernel {
                    let nx = x + neighbor.x * direction, ny = y + neighbor.y
                    guard nx >= 0, nx < width, ny < height else { continue }
                    errors[(ny % 3) * width + nx] += error * (neighbor.weight / divisor)
                }
            }
        }
        return result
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
