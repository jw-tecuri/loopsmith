import Foundation
import CoreGraphics

public enum DitherMethod: String, CaseIterable, Sendable {
    case none = "None"
    case knoll = "Ordered 1"
    case twoColor = "Ordered 2"
    case adaptive = "Ordered 3"
    case ordered = "Ordered"
    case floydSteinberg = "Floyd–Steinberg"
    case sierra = "Sierra"

    public func effective(grayscale: Bool) -> Self {
        switch self {
        case .knoll, .twoColor, .adaptive: return grayscale ? .ordered : self
        case .ordered: return grayscale ? .ordered : .knoll
        default: return self
        }
    }

    public static func choices(grayscale: Bool) -> [Self] {
        allCases.filter { $0.effective(grayscale: grayscale) == $0 }
    }

    public var explanation: String {
        switch self {
        case .knoll: return "Can mix several palette colors to smooth gradients. Usually exports faster than \(DitherMethod.twoColor.rawValue)."
        case .twoColor: return "Uses up to two palette colors per input color. Can reduce shimmer and file size but may cause banding."
        case .adaptive: return "Adapts to palette spacing for fast exports and small files. Gradients may show bands."
        case .ordered: return "Ordered dithering reduces banding with a stable pattern."
        case .sierra: return "Sierra spreads color error over nearby pixels for smooth gradients. The grain can shift between frames."
        case .floydSteinberg: return "Floyd–Steinberg spreads color error to adjacent pixels for fine-grained shading. The grain can shift between frames."
        case .none: return "No dithering keeps edges clean but may show banding."
        }
    }
}

func rgbCell(_ r: Int, _ g: Int, _ b: Int) -> Int {
    (r >> 3) << 10 | (g >> 3) << 5 | (b >> 3)
}

// Encoded RGB luma for ordered dithering. Grayscale conversion uses linear sRGB.
func paletteLuma(_ r: Int, _ g: Int, _ b: Int) -> Int {
    299 * r + 587 * g + 114 * b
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

    /// Choose increasing shades including black and white. For a tone x dithered
    /// between a and b, the expected squared error is (x - a) * (b - x).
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

    // Use all eight bits for gray. The RGB lookup would collapse them to 32 shades.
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

    // Ordered 2 and 3 use different metrics and never need this lookup.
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

    private lazy var orderedShades = grayMixes()

    // Compare the fractional position between actual rounded shades to each
    // Bayer threshold. Exact palette values always stay solid.
    private func grayMixes() -> [UInt8] {
        var table = [UInt8](repeating: 0, count: 256 * 64)
        var low = firstOpaqueIndex
        for value in 0...255 {
            while Int(rgb[3 * (low + 1)]) < value { low += 1 }
            let a = Int(rgb[3 * low]), b = Int(rgb[3 * (low + 1)])
            for rank in 0..<64 {
                let higher = (value - a) * 128 > (2 * rank + 1) * (b - a)
                table[value * 64 + rank] = UInt8(higher ? low + 1 : low)
            }
        }
        return table
    }

    // Knoll pattern dithering with unit feedback. Error stays within one
    // mix. When the residual returns to zero the remaining sequence repeats.
    private func knollMix(_ r: Int, _ g: Int, _ b: Int) -> SIMD16<UInt8> {
        var er = 0, eg = 0, eb = 0
        var mix = SIMD16<UInt8>()
        for j in 0..<16 {
            let color = nearestRGB(min(255, max(0, r+er)), min(255, max(0, g+eg)), min(255, max(0, b+eb)))
            mix[j] = color
            let i = Int(color) * 3
            er += r - Int(rgb[i])
            eg += g - Int(rgb[i+1])
            eb += b - Int(rgb[i+2])
            if er == 0 && eg == 0 && eb == 0 {
                for k in (j+1)..<16 { mix[k] = mix[k-j-1] }
                break
            }
        }
        return mix
    }

    private lazy var adaptive = AdaptiveBayer(rgb: rgb, firstOpaqueIndex: firstOpaqueIndex)
    private lazy var twoColor = TwoColorMixer(rgb: rgb, firstOpaqueIndex: firstOpaqueIndex)
    private lazy var luma = stride(from: 0, to: rgb.count, by: 3).map {
        paletteLuma(Int(rgb[$0]), Int(rgb[$0+1]), Int(rgb[$0+2]))
    }

    // One slot per hash, with full RGB and method checked on every hit.
    // Collisions cost a recomputation, never a change in the output.
    private var keys = [UInt32]()
    private var mixes = [SIMD16<UInt8>]()

    private func positionalRGB(_ rgba: [UInt8], width: Int, dither: DitherMethod) -> [UInt8] {
        let mixer = dither == .twoColor ? twoColor : nil
        let tag: UInt32 = mixer == nil ? 0 : 1 << 24
        let light = luma
        let slotBits = 19
        if keys.isEmpty {
            keys = Array(repeating: .max, count: 1 << slotBits)
            mixes = Array(repeating: .zero, count: keys.count)
        }
        var result = [UInt8](repeating: 0, count: rgba.count / 4)
        for pixel in result.indices {
            let i = pixel * 4
            let r = Int(rgba[i]), g = Int(rgba[i+1]), b = Int(rgba[i+2])
            let key = UInt32(r << 16 | g << 8 | b) | tag
            let slot = Int((key &* 0x9E3779B1) >> (32 - slotBits))
            if keys[slot] != key {
                keys[slot] = key
                if let mixer {
                    mixes[slot] = mixer.mix(r, g, b)
                } else {
                    var mix = knollMix(r, g, b)
                    // Stable luma ordering keeps dot positions consistent across frames.
                    for j in 1..<16 {
                        let value = mix[j]
                        var k = j
                        while k > 0 && light[Int(mix[k-1])] > light[Int(value)] {
                            mix[k] = mix[k-1]
                            k -= 1
                        }
                        mix[k] = value
                    }
                    mixes[slot] = mix
                }
            }
            result[pixel] = mixes[slot][Self.bayerRank(pixel, width: width) / 4]
        }
        return result
    }

    private static let bayer: [Int] = [
        0,48,12,60,3,51,15,63,32,16,44,28,35,19,47,31,8,56,4,52,11,59,7,55,40,24,36,20,43,27,39,23,
        2,50,14,62,1,49,13,61,34,18,46,30,33,17,45,29,10,58,6,54,9,57,5,53,42,26,38,22,41,25,37,21
    ]
    private static func bayerRank(_ pixel: Int, width: Int) -> Int {
        bayer[((pixel / width) & 7) * 8 + ((pixel % width) & 7)]
    }

    func indices(_ rgba: [UInt8], width: Int, dither: DitherMethod) -> [UInt8] {
        let dither = dither.effective(grayscale: isGrayscale)
        if !isGrayscale {
            if dither == .adaptive { return adaptive.indices(rgba, width: width) }
            if dither == .twoColor { return positionalRGB(rgba, width: width, dither: dither) }
            if lookup.isEmpty { prepareRGBLookup() }
            if dither == .knoll { return positionalRGB(rgba, width: width, dither: dither) }
        }
        if dither == .sierra || dither == .floydSteinberg {
            return diffusedIndices(rgba, width: width, dither: dither)
        }
        let table = dither == .ordered ? orderedShades : lookup
        var result = [UInt8](repeating: 0, count: rgba.count/4)
        for pixel in result.indices {
            let i = pixel * 4
            if !isGrayscale {
                result[pixel] = nearestRGB(Int(rgba[i]), Int(rgba[i+1]), Int(rgba[i+2]))
            } else if dither == .ordered {
                let rank = Self.bayerRank(pixel, width: width)
                result[pixel] = table[Int(rgba[i]) * 64 + rank]
            } else {
                result[pixel] = table[Int(rgba[i])]
            }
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
                let r = Int(corrected.x.rounded())
                let index = isGrayscale ? lookup[r] : nearestRGB(r, Int(corrected.y.rounded()), Int(corrected.z.rounded()))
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
