import Foundation
import CoreGraphics

/// Raw values increase with dithering strength. Bayer scale zero is the strongest setting.
public enum DitherMethod: Int, CaseIterable, Sendable {
    case none, bayer5, bayer4, bayer3, bayer2, bayer1, bayer0

    public var bayerScale: Int? {
        self == .none ? nil : Self.bayer0.rawValue - rawValue
    }
}

private func rgbCell(_ r: Int, _ g: Int, _ b: Int) -> Int {
    (r >> 3) << 10 | (g >> 3) << 5 | (b >> 3)
}

/// A bounded 5-bit RGB histogram sampled across the selected clip.
struct PaletteHistogram {
    private var count = [Int](repeating: 0, count: 32768)
    private var red = [Int](repeating: 0, count: 32768)
    private var green = [Int](repeating: 0, count: 32768)
    private var blue = [Int](repeating: 0, count: 32768)
    mutating func add(_ rgba: [UInt8]) {
        for i in stride(from: 0, to: rgba.count, by: 4) {
            let r = Int(rgba[i]), g = Int(rgba[i+1]), b = Int(rgba[i+2])
            let key = rgbCell(r, g, b)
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
        let keys = count.indices.filter { count[$0] > 0 }
        guard !keys.isEmpty else { return [0, 0, 0] }
        // When each bin fits, its mean is already optimal. Reassigning bins
        // to truncated seeds could merge neighbors and waste a palette entry.
        if keys.count <= colors {
            return keys.flatMap { bytes(channelSums($0) / Double(count[$0])) }
        }
        var boxes = [box(keys)]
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
        // Start from the same whole-byte colors as median cut.
        let seeds = boxes.map { box in
            let sum = box.keys.reduce(RGB.zero) { $0 + channelSums($1) }
            return (sum / Double(box.population)).rounded(.down)
        }
        return refinedPalette(seeds, keys: keys)
    }

    private typealias RGB = SIMD3<Double>

    private func channelSums(_ key: Int) -> RGB {
        RGB(Double(red[key]), Double(green[key]), Double(blue[key]))
    }

    private func bytes(_ color: RGB) -> [UInt8] {
        [UInt8(color.x.rounded()), UInt8(color.y.rounded()), UInt8(color.z.rounded())]
    }

    /// Weighted K-means on occupied histogram bins, without decoding more frames.
    private func refinedPalette(_ seeds: [RGB], keys: [Int]) -> [UInt8] {
        var centers = seeds
        var assignments = [Int](repeating: -1, count: keys.count)
        for _ in 0..<5 {
            var sums = [RGB](repeating: .zero, count: centers.count)
            var weights = [Int](repeating: 0, count: centers.count)
            var changed = false
            for (i, key) in keys.enumerated() {
                let total = channelSums(key)
                let mean = total / Double(count[key])
                var nearest = 0, best = Double.infinity
                for j in centers.indices {
                    let delta = centers[j] - mean
                    let distance = (delta * delta).sum()
                    if distance < best { best = distance; nearest = j }
                }
                if assignments[i] != nearest {
                    assignments[i] = nearest
                    changed = true
                }
                sums[nearest] += total
                weights[nearest] += count[key]
            }
            guard changed else { break }
            // Leave empty clusters at their previous colors.
            for j in centers.indices where weights[j] > 0 {
                centers[j] = sums[j] / Double(weights[j])
            }
        }
        return centers.flatMap(bytes)
    }
}

/// A full 8-bit histogram of rendered grayscale samples.
struct GrayscaleHistogram {
    // Give unseen tones a small weight so spare shades cover unsampled parts of the clip.
    private var counts = [Int](repeating: 1, count: 256)

    mutating func add(_ rgba: [UInt8]) {
        for i in stride(from: 0, to: rgba.count, by: 4) {
            counts[Int(rgba[i])] += 1
        }
    }

    /// Choose increasing shades including black and white. Score a tone x by the
    /// expected squared error of an unbiased mix of a and b. This palette
    /// objective is independent of the Bayer strength used for rendering.
    func shades(count: Int) -> [Int] {
        // Extending the upper endpoint by one adds (x - a) per sample in the interval.
        var cost = [[Int]](repeating: [Int](repeating: 0, count: 256), count: 256)
        for a in 0..<255 {
            var slope = 0
            for b in (a + 1)...255 {
                cost[b][a] = cost[b - 1][a] + slope
                slope += counts[b] * (b - a)
            }
        }

        // Best error ending at b after adding each shade. Leave room for the rest.
        var previous = cost.map { $0[0] }
        var parent = [[Int]](repeating: [Int](repeating: 0, count: 256), count: count)
        for index in 2..<count {
            var next = [Int](repeating: Int.max, count: 256)
            for b in index...(256 - count + index) {
                for a in (index - 1)..<b {
                    let error = previous[a] + cost[b][a]
                    if error < next[b] {
                        next[b] = error
                        parent[index][b] = a
                    }
                }
            }
            previous = next
        }
        var result = [Int](repeating: 255, count: count)
        for index in (1..<count).reversed() {
            result[index - 1] = parent[index][result[index]]
        }
        return result
    }
}

/// Owned by one export, which maps its frames sequentially.
final class IndexedPalette {
    let rgb: [UInt8]
    private var lookup = [UInt8]()
    private let isGrayscale: Bool
    private let firstOpaqueIndex: Int

    // A direct lookup covers all 256 gray values without an RGB search.
    private init(grayLevels: Int, reserve: Bool) {
        firstOpaqueIndex = reserve ? 1 : 0
        isGrayscale = true
        var entries: [UInt8] = reserve ? [0, 0, 0] : []
        for i in 0..<grayLevels {
            let value = UInt8((i * 255 + (grayLevels - 1) / 2) / (grayLevels - 1))
            entries += [value, value, value]
        }
        rgb = entries
        lookup = (0..<256).map { [firstOpaqueIndex] value in
            UInt8((value * (grayLevels - 1) + 127) / 255 + firstOpaqueIndex)
        }
    }

    static func grayscale(colors: Int, reservingTransparency reserve: Bool) -> IndexedPalette {
        IndexedPalette(grayLevels: colors - (reserve ? 1 : 0), reserve: reserve)
    }

    init(grayscale histogram: GrayscaleHistogram, colors: Int, reservingTransparency reserve: Bool) {
        firstOpaqueIndex = reserve ? 1 : 0
        isGrayscale = true
        let shades = histogram.shades(count: colors - firstOpaqueIndex)
        rgb = (reserve ? [0, 0, 0] : []) + shades.flatMap { [UInt8](repeating: UInt8($0), count: 3) }
        // Each midpoint separates the input tones nearest to its two neighboring shades.
        var index = 0
        lookup = (0..<256).map { [firstOpaqueIndex] value in
            if index + 1 < shades.count && 2 * value > shades[index] + shades[index + 1] {
                index += 1
            }
            return UInt8(index + firstOpaqueIndex)
        }
    }

    init(rgb: [UInt8], reservingTransparency: Bool = false) {
        isGrayscale = false
        firstOpaqueIndex = reservingTransparency ? 1 : 0
        // Keep index zero out of the color search. A leading key also minimizes PNG tRNS.
        self.rgb = reservingTransparency ? [0, 0, 0] + rgb : rgb
    }

    private func prepareRGBLookup() {
        var table = [UInt8](repeating: 0, count: 32768)
        let opaque = stride(from: firstOpaqueIndex * 3, to: rgb.count, by: 3)
        for key in table.indices {
            let r = (key >> 10)*8+4, g = ((key >> 5) & 31)*8+4, b = (key & 31)*8+4
            var best = Int.max, index = firstOpaqueIndex
            for i in opaque {
                let dr = r-Int(rgb[i]), dg = g-Int(rgb[i+1]), db = b-Int(rgb[i+2])
                let distance = dr*dr + dg*dg + db*db
                if distance < best { best = distance; index = i / 3 }
            }
            table[key] = UInt8(index)
        }
        // Prefer a color in the cell over an adjacent color closer to its center.
        for i in opaque {
            let key = rgbCell(Int(rgb[i]), Int(rgb[i+1]), Int(rgb[i+2]))
            table[key] = UInt8(i / 3)
        }
        lookup = table
        competitorRanges = Array(repeating: nil, count: table.count)
    }

    // Cache only competitors that can beat the lookup color somewhere in a
    // visited cell. Squared distance differences are linear, so the corner
    // furthest towards a competitor is its best case.
    private var competitors = [UInt8]()
    private var competitorRanges = [Range<Int>?]()

    private func findCompetitors(_ key: Int, base: Int) -> Range<Int> {
        let start = competitors.count
        let r = Int(rgb[base]), g = Int(rgb[base+1]), b = Int(rgb[base+2])
        let dr = (key >> 10) * 8 - r
        let dg = ((key >> 5) & 31) * 8 - g
        let db = (key & 31) * 8 - b
        for i in stride(from: firstOpaqueIndex * 3, to: rgb.count, by: 3) {
            let x = Int(rgb[i]) - r, y = Int(rgb[i+1]) - g, z = Int(rgb[i+2]) - b
            // For a pixel offset p and competitor offset v from the base,
            // |p-v|² < |p|² iff 2p·v > |v|². Each channel spans offsets 0...7.
            let dot = dr*x + dg*y + db*z + 7 * (max(0, x) + max(0, y) + max(0, z))
            if 2 * dot > x*x + y*y + z*z { competitors.append(UInt8(i / 3)) }
        }
        let range = start..<competitors.count
        competitorRanges[key] = range
        return range
    }

    private func nearestRGB(_ r: Int, _ g: Int, _ b: Int) -> UInt8 {
        let key = rgbCell(r, g, b)
        let index = lookup[key]
        let base = Int(index) * 3
        let range = competitorRanges[key] ?? findCompetitors(key, base: base)
        if range.isEmpty { return index }
        func distance(_ i: Int) -> Int {
            let dr = r - Int(rgb[i]), dg = g - Int(rgb[i+1]), db = b - Int(rgb[i+2])
            return dr*dr + dg*dg + db*db
        }
        var best = distance(base), nearest = index
        for j in range {
            let candidate = competitors[j]
            let d = distance(Int(candidate) * 3)
            if d < best { best = d; nearest = candidate }
        }
        return nearest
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

    // Each scale halves the offset range, from −32…31 down to −1…0.
    private static let bayerOffsets: [[Int]?] = {
        let ranks = [
             0, 48, 12, 60,  3, 51, 15, 63,
            32, 16, 44, 28, 35, 19, 47, 31,
             8, 56,  4, 52, 11, 59,  7, 55,
            40, 24, 36, 20, 43, 27, 39, 23,
             2, 50, 14, 62,  1, 49, 13, 61,
            34, 18, 46, 30, 33, 17, 45, 29,
            10, 58,  6, 54,  9, 57,  5, 53,
            42, 26, 38, 22, 41, 25, 37, 21
        ]
        return DitherMethod.allCases.map { method in
            guard let scale = method.bayerScale else { return nil }
            return ranks.map { ($0 >> scale) - (32 >> scale) }
        }
    }()

    func indices(_ rgba: [UInt8], width: Int, dither: DitherMethod) -> [UInt8] {
        if lookup.isEmpty { prepareRGBLookup() }
        let offsets = Self.bayerOffsets[dither.rawValue]
        var result = [UInt8](repeating: 0, count: rgba.count / 4)
        for pixel in result.indices {
            let i = pixel * 4
            let offset = offsets?[((pixel / width) & 7) * 8 + ((pixel % width) & 7)] ?? 0
            let r = min(255, max(0, Int(rgba[i]) + offset))
            if isGrayscale {
                result[pixel] = lookup[r]
            } else {
                let g = min(255, max(0, Int(rgba[i+1]) + offset))
                let b = min(255, max(0, Int(rgba[i+2]) + offset))
                result[pixel] = nearestRGB(r, g, b)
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
