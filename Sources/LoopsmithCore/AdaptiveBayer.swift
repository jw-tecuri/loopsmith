/// Ordered 3 scales a centered 4×4 pattern to the local palette spacing.
/// The palette and both lookup caches belong to a single export.
final class AdaptiveBayer {
    private struct RGB {
        let r, g, b: Double

        // Preserve fractional highlights while keeping the cell index below 32.
        static let ceiling = 255.9
        static let redDivisor = 1.3
        static let blueDivisor = 1.5

        // Redmean distance squared. Keep fractional offsets through the search.
        func distanceSquared(to other: RGB) -> Double {
            let mean = (r + other.r) / (2 * Self.ceiling)
            let x = r - other.r, y = g - other.g, z = b - other.b
            return (2 + mean)*x*x + 4*y*y + (3 - mean)*z*z
        }

        func shifted(by t: Double) -> RGB {
            func clamp(_ value: Double) -> Double { min(Self.ceiling, max(0, value)) }
            return RGB(r: clamp(r - t/Self.redDivisor), g: clamp(g - t), b: clamp(b - t/Self.blueDivisor))
        }
    }

    private static let ranks = [5,13,7,15, 9,1,11,3, 6,14,4,12, 10,2,8,0]
    private let palette: [RGB]
    private let opaque: Range<Int>
    private let steps: [Double]

    init(rgb: [UInt8], firstOpaqueIndex: Int) {
        let colors = stride(from: 0, to: rgb.count, by: 3).map {
            RGB(r: Double(rgb[$0]), g: Double(rgb[$0+1]), b: Double(rgb[$0+2]))
        }
        let indices = firstOpaqueIndex..<colors.count
        palette = colors
        opaque = indices
        steps = colors.map { color in
            var gap = Double.infinity
            for i in indices {
                let distance = color.distanceSquared(to: colors[i])
                if distance > 0 { gap = min(gap, distance) }
            }
            // Sixteen steps along the shift vector span one nearest-neighbor gap.
            let mean = color.r / RGB.ceiling
            let red = (2 + mean) / (RGB.redDivisor * RGB.redDivisor)
            let blue = (3 - mean) / (RGB.blueDivisor * RGB.blueDivisor)
            let length = (red + 4 + blue).squareRoot()
            return gap.isFinite ? gap.squareRoot() / (16 * length) : 0
        }
    }

    private var ranges = [Range<Int>?](repeating: nil, count: 32768)
    private var candidates = [UInt8]()

    // Bound the distance over the entire 8×8×8 cell. Red and blue weights
    // are between 2 and 3, green is always 4. Keep ties in palette order.
    private func findCandidates(_ key: Int) -> Range<Int> {
        let r = Double((key >> 10)*8 + 4)
        let g = Double(((key >> 5) & 31)*8 + 4)
        let b = Double((key & 31)*8 + 4)
        var upper = Double.infinity
        for i in opaque {
            let p = palette[i]
            let x = abs(p.r-r)+4, y = abs(p.g-g)+4, z = abs(p.b-b)+4
            upper = min(upper, 3*(x*x + z*z) + 4*y*y)
        }
        let start = candidates.count
        for i in opaque {
            let p = palette[i]
            let x = max(0, abs(p.r-r)-4), y = max(0, abs(p.g-g)-4), z = max(0, abs(p.b-b)-4)
            if 2*(x*x + z*z) + 4*y*y <= upper { candidates.append(UInt8(i)) }
        }
        let range = start..<candidates.count
        ranges[key] = range
        return range
    }

    private func nearest(_ color: RGB) -> UInt8 {
        let key = rgbCell(Int(color.r), Int(color.g), Int(color.b))
        let range = ranges[key] ?? findCandidates(key)
        var best = Double.infinity, index = UInt8(opaque.lowerBound)
        for j in range {
            let candidate = candidates[j]
            let distance = color.distanceSquared(to: palette[Int(candidate)])
            if distance < best { best = distance; index = candidate }
        }
        return index
    }

    // Cache the unshifted index by RGB and the final index by RGB plus rank.
    // Always check the full key so collisions only cost a recomputation.
    private struct Cache {
        let bits: Int
        var keys: [UInt32]
        var values: [UInt8]

        init(bits: Int) {
            self.bits = bits
            keys = Array(repeating: .max, count: 1 << bits)
            values = Array(repeating: 0, count: keys.count)
        }

        mutating func index(_ key: UInt32, compute: () -> UInt8) -> UInt8 {
            let slot = Int((key &* 0x9E3779B1) >> (32 - bits))
            if keys[slot] != key {
                values[slot] = compute()
                keys[slot] = key
            }
            return values[slot]
        }
    }

    private var base = Cache(bits: 19)
    private var shifted = Cache(bits: 20)

    func indices(_ rgba: [UInt8], width: Int) -> [UInt8] {
        var result = [UInt8](repeating: 0, count: rgba.count / 4)
        for pixel in result.indices {
            let i = pixel * 4
            let r = Int(rgba[i]), g = Int(rgba[i+1]), b = Int(rgba[i+2])
            let key = UInt32(r << 16 | g << 8 | b)
            let rank = Self.ranks[((pixel / width) & 3)*4 + ((pixel % width) & 3)]
            result[pixel] = shifted.index(key << 4 | UInt32(rank)) {
                let color = RGB(r: Double(r), g: Double(g), b: Double(b))
                let index = base.index(key) { nearest(color) }
                let offset = (Double(rank) - 7.5) * steps[Int(index)]
                return nearest(color.shifted(by: offset))
            }
        }
        return result
    }
}
