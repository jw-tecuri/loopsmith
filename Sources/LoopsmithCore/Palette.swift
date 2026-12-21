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
    let lookup: [UInt8]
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
        var table = [UInt8](repeating: 0, count: 32768)
        for key in 0..<32768 {
            let r = ((key >> 10) & 31)*8+4, g = ((key >> 5) & 31)*8+4, b = (key & 31)*8+4
            var best = Int.max, index = 0
            for i in 0..<(rgb.count/3) {
                let dr = r-Int(rgb[i*3]), dg = g-Int(rgb[i*3+1]), db = b-Int(rgb[i*3+2])
                let distance = dr*dr + dg*dg + db*db
                if distance < best { best = distance; index = i }
            }
            table[key] = UInt8(index + firstOpaqueIndex)
        }
        // Prefer a color in the cell over an adjacent color closer to its center.
        for i in stride(from: 0, to: rgb.count, by: 3) {
            table[Self.key(rgb, i)] = UInt8(i / 3 + firstOpaqueIndex)
        }
        lookup = table
    }
    private static func key(_ bytes: [UInt8], _ i: Int) -> Int {
        rgbCell(Int(bytes[i]), Int(bytes[i+1]), Int(bytes[i+2]))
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
    // Build the mix table only for Ordered, and share it across frames.
    private lazy var ordered = isGrayscale ? grayMixes() : colorMixes()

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

    // Only used to order colors within a mix. Grayscale conversion uses linear sRGB.
    private static func brightness(_ r: Int, _ g: Int, _ b: Int) -> Int {
        299 * r + 587 * g + 114 * b
    }

    // Approximate unoccupied 5-bit RGB cells with 16 samples (512 KiB per palette).
    // Carry the residual within the mix, never between pixels or frames.
    private func colorMixes() -> [UInt8] {
        let brightness = stride(from: 0, to: rgb.count, by: 3).map { i -> Int in
            Self.brightness(Int(rgb[i]), Int(rgb[i+1]), Int(rgb[i+2]))
        }
        var table = [UInt8](repeating: 0, count: lookup.count * 16)
        var mix = [UInt8](repeating: 0, count: 16)
        for key in lookup.indices {
            let nearest = lookup[key]
            // Cells containing a palette color use the original 8-bit RGB below.
            if Self.key(rgb, Int(nearest) * 3) == key { continue }
            let r = (key >> 10) * 8 + 4, g = ((key >> 5) & 31) * 8 + 4, b = (key & 31) * 8 + 4
            var er = 0, eg = 0, eb = 0
            for i in mix.indices {
                let red = min(255, max(0, r + er)) >> 3
                let green = min(255, max(0, g + eg)) >> 3
                let blue = min(255, max(0, b + eb)) >> 3
                let index = lookup[red << 10 | green << 5 | blue]
                mix[i] = index
                let offset = Int(index) * 3
                er += r - Int(rgb[offset])
                eg += g - Int(rgb[offset+1])
                eb += b - Int(rgb[offset+2])
            }
            // Give brighter entries consistent positions in neighboring cells.
            mix.sort { brightness[Int($0)] < brightness[Int($1)] }
            for i in mix.indices { table[key * 16 + i] = mix[i] }
        }
        return table
    }

    // The 3 low bits of each channel distinguish 512 colors within a lookup cell.
    // Cache only cells with a palette entry, at most 256 * 512 * 3 bytes.
    private struct FineMix {
        var low: UInt8 = 0
        var high: UInt8 = 0
        var split: UInt8 = .max // 0...16 are valid splits. Only .max means uncached.
    }
    private var fineMixes = [FineMix]()

    // Project the source onto each segment from the cell's palette color to a
    // second color. Penalize the variance of the mix to limit high-contrast
    // dots when the improvement in the 16-sample mean is small.
    private func fineMix(_ base: UInt8, _ r: Int, _ g: Int, _ b: Int) -> FineMix {
        let i = Int(base) * 3
        let red = Int(rgb[i]), green = Int(rgb[i+1]), blue = Int(rgb[i+2])
        let dr = r - red, dg = g - green, db = b - blue
        var best = Double(dr*dr + dg*dg + db*db)
        var mix = FineMix(low: base, high: base, split: 16)
        if best == 0 { return mix }
        for j in stride(from: firstOpaqueIndex * 3, to: rgb.count, by: 3) {
            let x = Int(rgb[j]) - red, y = Int(rgb[j+1]) - green, z = Int(rgb[j+2]) - blue
            let dot = dr*x + dg*y + db*z
            guard dot > 0 else { continue }
            let lengthSquared = x*x + y*y + z*z
            let count = min(16, (16*dot + lengthSquared/2) / lengthSquared)
            guard count > 0 else { continue }
            let t = Double(count) / 16
            let er = Double(dr) - t * Double(x)
            let eg = Double(dg) - t * Double(y)
            let eb = Double(db) - t * Double(z)
            let variance = t * (1 - t) * Double(lengthSquared)
            let error = er*er + eg*eg + eb*eb + variance / 16
            if error < best {
                best = error
                let other = UInt8(j / 3)
                let lightness = Self.brightness(x, y, z)
                mix = lightness < 0 || (lightness == 0 && other < base)
                    ? FineMix(low: other, high: base, split: UInt8(count))
                    : FineMix(low: base, high: other, split: UInt8(16 - count))
            }
        }
        return mix
    }

    private func orderedRGB(_ rgba: [UInt8], width: Int) -> [UInt8] {
        let table = ordered
        if fineMixes.isEmpty {
            fineMixes = [FineMix](repeating: FineMix(), count: rgb.count / 3 * 512)
        }
        var result = [UInt8](repeating: 0, count: rgba.count / 4)
        for pixel in result.indices {
            let i = pixel * 4
            let key = Self.key(rgba, i)
            let rank = Self.bayerRank(pixel, width: width) / 4
            let base = lookup[key]
            if Self.key(rgb, Int(base) * 3) != key {
                result[pixel] = table[key * 16 + rank]
                continue
            }
            let r = Int(rgba[i]), g = Int(rgba[i+1]), b = Int(rgba[i+2])
            let slot = Int(base) * 512 + (r & 7) * 64 + (g & 7) * 8 + (b & 7)
            if fineMixes[slot].split == .max {
                fineMixes[slot] = fineMix(base, r, g, b)
            }
            let mix = fineMixes[slot]
            result[pixel] = rank < mix.split ? mix.low : mix.high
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
        if !isGrayscale {
            if dither == .ordered { return orderedRGB(rgba, width: width) }
            // Allocate once per palette. Mutating a lazy array per cell can copy the table.
            if competitorRanges.isEmpty { competitorRanges = Array(repeating: nil, count: lookup.count) }
        }
        if dither == .sierra || dither == .floydSteinberg {
            return diffusedIndices(rgba, width: width, dither: dither)
        }
        let table = dither == .ordered ? ordered : lookup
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
