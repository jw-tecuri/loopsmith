import Foundation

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

/// Count exact sRGB colors in the bounded set of sampled pixels.
struct PaletteHistogram {
    private var counts = [Int: Int]()

    mutating func add(_ rgba: [UInt8]) {
        for i in stride(from: 0, to: rgba.count, by: 4) {
            let key = Int(rgba[i]) << 16 | Int(rgba[i+1]) << 8 | Int(rgba[i+2])
            counts[key, default: 0] += 1
        }
    }

    /// Partition at the first key reaching half the weight, keeping both sides nonempty.
    /// The caller orders equal channel values by their original packed RGB key.
    static func weightedSplit(_ keys: inout [Int], weights: [Int], population: Int,
                              less: (Int, Int) -> Bool) throws -> Int {
        var low = 0, high = keys.count, target = population / 2
        // Bound partition work even on hostile pivot sequences. Sort the remaining
        // range for small boxes or after six full passes' worth of comparisons.
        var budget = keys.count * 6
        while high - low > 24 && budget >= high - low {
            try Task.checkCancellation()
            budget -= high - low
            let middle = (low + high) / 2
            let last = high - 1
            if less(keys[middle], keys[low]) { keys.swapAt(middle, low) }
            if less(keys[last], keys[low]) { keys.swapAt(last, low) }
            if less(keys[middle], keys[last]) { keys.swapAt(middle, last) }
            let pivot = keys[last]
            var split = low, weight = 0
            for i in low..<last where less(keys[i], pivot) {
                weight += weights[keys[i]]
                keys.swapAt(split, i)
                split += 1
            }
            keys.swapAt(split, last)
            if target <= weight {
                high = split
            } else {
                target -= weight + weights[pivot]
                if target <= 0 { return min(split + 1, keys.count - 1) }
                low = split + 1
            }
        }
        try Task.checkCancellation()
        keys[low..<high].sort(by: less)
        for i in low..<high {
            target -= weights[keys[i]]
            if target <= 0 { return min(i + 1, keys.count - 1) }
        }
        preconditionFailure("Inconsistent palette weights")
    }

    func palette(colors: Int) throws -> [UInt8] {
        try Task.checkCancellation()
        // Stable key order resolves split ties and keeps floating-point sums reproducible.
        let packed = counts.keys.sorted()
        guard !packed.isEmpty else { return [0, 0, 0] }
        if packed.count <= colors {
            return packed.flatMap { [UInt8($0 >> 16), UInt8(($0 >> 8) & 255), UInt8($0 & 255)] }
        }
        let weights = packed.map { counts[$0]! }
        let labs = packed.map(oklab)

        struct Box {
            let keys: [Int]
            let population: Int
            let channel: Int
            let priority: Double
            let parentChannel: Int
        }

        // Scan once per box without allocating a temporary array for each axis.
        func box(_ keys: [Int], parentChannel: Int = 0) -> Box {
            var low = labs[keys[0]], high = low
            var population = 0
            for key in keys {
                let point = labs[key]
                population += weights[key]
                for axis in 0..<3 {
                    low[axis] = min(low[axis], point[axis])
                    high[axis] = max(high[axis], point[axis])
                }
            }
            let spans = high - low
            let channel = (0..<3).max { spans[$0] < spans[$1] }!
            return Box(keys: keys, population: population, channel: channel,
                       priority: spans[channel] * Double(population).squareRoot(), parentChannel: parentChannel)
        }

        func less(_ a: Int, _ b: Int, on channel: Int) -> Bool {
            let x = labs[a][channel], y = labs[b][channel]
            return x == y ? a < b : x < y
        }

        var boxes = [box(Array(labs.indices))]
        while boxes.count < colors {
            try Task.checkCancellation()
            let candidates = boxes.indices.filter { boxes[$0].keys.count > 1 }
            guard let index = candidates.max(by: { boxes[$0].priority < boxes[$1].priority }) else { break }
            let old = boxes.remove(at: index)
            var keys = old.keys
            let split = try Self.weightedSplit(&keys, weights: weights, population: old.population) {
                less($0, $1, on: old.channel)
            }
            boxes.append(box(Array(keys[..<split]), parentChannel: old.channel))
            boxes.append(box(Array(keys[split...]), parentChannel: old.channel))
        }
        // Seed both the centers and the first search from the median-cut boxes.
        var assignments = [Int](repeating: 0, count: labs.count)
        var centers = try boxes.enumerated().map { index, box in
            try Task.checkCancellation()
            // Restore the parent split's order only at leaves, so floating-point
            // sums match a full sort at every split.
            let keys = box.keys.sorted { less($0, $1, on: box.parentChannel) }
            var sum = SIMD3<Double>.zero
            for key in keys {
                assignments[key] = index
                sum += labs[key] * Double(weights[key])
            }
            return sum / Double(box.population)
        }
        for step in 0..<5 {
            try Task.checkCancellation()
            let search = CenterSearch(centers, distinctColorCount: labs.count)
            var sums = [SIMD3<Double>](repeating: .zero, count: centers.count)
            var clusterWeights = [Int](repeating: 0, count: centers.count)
            var changed = false
            for i in labs.indices {
                if i % 4096 == 0 { try Task.checkCancellation() }
                let point = labs[i]
                let nearest = search.nearest(to: point, startingAt: assignments[i])
                if assignments[i] != nearest {
                    assignments[i] = nearest
                    changed = true
                }
                sums[nearest] += point * Double(weights[i])
                clusterWeights[nearest] += weights[i]
            }
            // The first pass recomputes means in stable sample order, even if
            // the assignments already match the median-cut boxes.
            guard step == 0 || changed else { break }
            // Leave empty clusters at their previous colors.
            for j in centers.indices where clusterWeights[j] > 0 {
                centers[j] = sums[j] / Double(clusterWeights[j])
            }
        }
        return centers.flatMap(oklabToSRGB)
    }
}

/// K-means centers move after every step, so each step builds its own search.
struct CenterSearch {
    private let centers: [SIMD3<Double>]
    private let neighbors: [[(index: Int, squaredDistance: Double)]]

    init(_ centers: [SIMD3<Double>], distinctColorCount: Int) {
        self.centers = centers
        // Sorting a list per center costs more than a full scan for sparse samples.
        guard distinctColorCount > centers.count * 8 else {
            neighbors = []
            return
        }
        neighbors = centers.indices.map { i in
            var row = [(index: Int, squaredDistance: Double)]()
            row.reserveCapacity(centers.count - 1)
            for j in centers.indices where i != j {
                let delta = centers[i] - centers[j]
                row.append((j, (delta * delta).sum()))
            }
            row.sort { $0.squaredDistance < $1.squaredDistance }
            return row
        }
    }

    func nearest(to point: SIMD3<Double>, startingAt previous: Int) -> Int {
        var nearest = previous
        let delta = centers[previous] - point
        var best = (delta * delta).sum()
        func consider(_ j: Int) {
            let difference = centers[j] - point
            let distance = (difference * difference).sum()
            if distance < best || (distance == best && j < nearest) {
                best = distance
                nearest = j
            }
        }
        if neighbors.isEmpty {
            for j in centers.indices where j != previous { consider(j) }
        } else {
            // A center more than twice the initial distance from the previous
            // center cannot win. Keep ties and allow for rounding in the squared bound.
            let bound = 4 * best * (1 + 1e-12)
            for candidate in neighbors[previous] {
                if candidate.squaredDistance > bound { break }
                consider(candidate.index)
            }
        }
        return nearest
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
    private var matcher: OklabMatcher?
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

    convenience init(optimizedRGB: [UInt8], reservingTransparency: Bool = false) {
        self.init(rgb: optimizedRGB, reservingTransparency: reservingTransparency)
        matcher = OklabMatcher(rgb: rgb, firstOpaqueIndex: firstOpaqueIndex)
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
        let offsets = Self.bayerOffsets[dither.rawValue]
        if let matcher { return matcher.indices(rgba, width: width, offsets: offsets) }
        if lookup.isEmpty { prepareRGBLookup() }
        if isGrayscale {
            return mapPalettePixels(rgba, width: width, offsets: offsets) { r, _, _ in lookup[r] }
        }
        return mapPalettePixels(rgba, width: width, offsets: offsets, index: nearestRGB)
    }
}

private func mapPalettePixels(_ rgba: [UInt8], width: Int, offsets: [Int]?,
                              index: (Int, Int, Int) -> UInt8) -> [UInt8] {
    var result = [UInt8](repeating: 0, count: rgba.count / 4)
    guard !result.isEmpty else { return [] }
    let height = (result.count - 1) / width + 1
    result.withUnsafeMutableBufferPointer { output in
        mapPaletteRows(rgba, width: width, offsets: offsets, rows: 0..<height,
                       output: output, index: index)
    }
    return result
}

/// Absolute rows keep the Bayer pattern anchored across band boundaries.
func mapPaletteRows(_ rgba: [UInt8], width: Int, offsets: [Int]?, rows: Range<Int>,
                    output: UnsafeMutableBufferPointer<UInt8>, index: (Int, Int, Int) -> UInt8) {
    for y in rows {
        let row = y * width
        let base = (y & 7) * 8
        for x in 0..<min(width, output.count - row) {
            let offset = offsets?[base + (x & 7)] ?? 0
            let i = (row + x) * 4
            let r = min(255, max(0, Int(rgba[i]) + offset))
            let g = min(255, max(0, Int(rgba[i+1]) + offset))
            let b = min(255, max(0, Int(rgba[i+2]) + offset))
            output[row + x] = index(r, g, b)
        }
    }
}
