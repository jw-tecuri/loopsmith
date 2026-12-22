import Foundation

// The two-color method and contrast penalty follow Joel Yliluoma's algorithm 1.
// https://bisqwit.iki.fi/story/howto/dither/jy/
// Loopsmith bounds the pair search per RGB cell and projects each target
// onto candidate pairs in SIMD coordinates to select mix ratios.
final class TwoColorMixer {
    // Squared Euclidean distance in these coordinates combines weighted RGB
    // error with luma error. This metric is only used for choosing a mix.
    private typealias Point = SIMD4<Float>
    private static func point(_ r: Int, _ g: Int, _ b: Int) -> Point {
        Point(Float(r) * sqrt(0.75 * 0.299), Float(g) * sqrt(0.75 * 0.587),
              Float(b) * sqrt(0.75 * 0.114), Float(paletteLuma(r, g, b)) / 1000)
    }

    // Keep the search bounds and the scoring function tied to the same penalty.
    private static let contrast: Float = 0.1
    private static let shift = contrast / 2
    private static let roundingSlack: Float = 0.1

    private let points: [Point]
    private let first: Int

    init(rgb: [UInt8], firstOpaqueIndex: Int) {
        first = firstOpaqueIndex
        points = stride(from: 0, to: rgb.count, by: 3).map {
            Self.point(Int(rgb[$0]), Int(rgb[$0+1]), Int(rgb[$0+2]))
        }
    }

    // Equal indices represent a solid shade with no contrast penalty.
    private struct Pair {
        let a, b: UInt8
    }
    private var pairs = [Pair]()
    private var ranges = [Range<Int>?](repeating: nil, count: 32768)

    // Bound the search once per 8×8×8 RGB cell. The square root of the
    // mix cost is a distance in the metric above with an extra coordinate
    // for the contrast penalty. It changes by at most the cell radius.
    private func candidates(_ key: Int) -> Range<Int> {
        // Keep at most 8 MiB of pairs. Leave room for one full 256-color cell.
        if pairs.count > (1 << 22) - 256 * 257 / 2 {
            pairs.removeAll(keepingCapacity: true)
            ranges = Array(repeating: nil, count: ranges.count)
        }
        let start = pairs.count
        let center = Self.point((key >> 10)*8+4, ((key >> 5) & 31)*8+4, (key & 31)*8+4)
        var nearest = Float.infinity, anchor = Point.zero
        for i in first..<points.count {
            let d = center - points[i]
            if (d*d).sum() < nearest { nearest = (d*d).sum(); anchor = points[i] }
        }
        // Every winner has center distance at most nearest + two radii.
        // Each channel differs by <= 4, so the radius is <= 4 * sqrt(1.75).
        let cellRadius: Float = 5.3
        let radius = nearest.squareRoot() + 2 * cellRadius
        let limit = radius * radius
        var nearby = [(Int, Float)]()
        for i in first..<points.count {
            let d = center - points[i], distance = (d*d).sum()
            if distance <= limit { pairs.append(Pair(a: UInt8(i), b: UInt8(i))) }
            // For either endpoint, distance <= error + max(t,1-t) * length.
            // Squaring and applying Cauchy-Schwarz bounds it by 11 * cost.
            if distance <= (1 + 1 / Self.contrast) * limit {
                let v = points[i] - anchor
                // Lower bound on this endpoint's excess cost over the best
                // solid anywhere in the cell. Allow for Float rounding.
                let gap = max(0, distance - nearest - 2 * cellRadius * (v*v).sum().squareRoot() - Self.roundingSlack)
                nearby.append((i, gap.squareRoot()))
            }
        }
        var bound = nearest
        for (u, item) in nearby.enumerated() {
            let (i, left) = item
            let delta = center - points[i]
            for (j, right) in nearby.dropFirst(u + 1) {
                let v = points[j] - points[i], squaredLength = (v*v).sum()
                // A mix can reduce the weighted endpoint cost by at most
                // 0.8 t(1-t) |v|² after the contrast penalty. Dividing by
                // t(1-t) gives a lower bound of (left + right)² on the
                // improvement needed to beat the best solid.
                let required = (left + right) * (left + right)
                guard squaredLength > 0, Self.shift * squaredLength <= limit,
                      required <= (1 - 2 * Self.contrast) * squaredLength else { continue }
                let x = (delta*v).sum() / squaredLength
                let optimum = x < 0.5 ? min(0.5, x + Self.shift) : max(0.5, x - Self.shift)
                let t = min(1, max(0, optimum))
                let d = delta - v*t
                let minimum = (d*d).sum() + Self.contrast * max(t, 1-t) * squaredLength
                if minimum > limit { continue }
                let offset = points[i] + v*t - anchor
                // Compare the continuous optimum to a known discrete mix.
                // Moving the target by R can close the gap by at most
                // 2R |offset| + R², including reoptimizing the fraction.
                let gap = minimum - bound - cellRadius * cellRadius - Self.roundingSlack
                if gap > 0 && gap*gap > 4 * cellRadius * cellRadius * (offset*offset).sum() { continue }
                if minimum < bound {
                    let f = (16*t).rounded() / 16
                    let e = delta - v*f
                    let cost = (e*e).sum() + Self.contrast * max(f, 1-f) * squaredLength
                    if cost < bound { bound = cost; anchor = points[i] + v*f }
                }
                pairs.append(Pair(a: UInt8(i), b: UInt8(j)))
            }
        }
        let range = start..<pairs.count
        ranges[key] = range
        return range
    }

    func mix(_ r: Int, _ g: Int, _ b: Int) -> SIMD16<UInt8> {
        let target = Self.point(r, g, b)
        let key = rgbCell(r, g, b)
        let range = ranges[key] ?? candidates(key)
        var best = Float.infinity, a: UInt8 = 0, b: UInt8 = 0, count = 0
        for i in range {
            let pair = pairs[i]
            let delta = target - points[Int(pair.a)]
            if pair.a == pair.b {
                let cost = (delta*delta).sum()
                if cost < best { best = cost; a = pair.a; count = 0 }
                if best == 0 { break }
                continue
            }
            let v = points[Int(pair.b)] - points[Int(pair.a)], squaredLength = (v*v).sum()
            if Self.shift * squaredLength >= best { continue }
            // Adding 0.1 * max(t, 1-t) * length² shifts the optimum toward
            // the midpoint by 0.05. Test the unpenalized projection first
            // to preserve its priority on a tie.
            let x = (delta*v).sum() / squaredLength
            for fraction in [x, min(0.5, x + Self.shift), max(0.5, x - Self.shift)] {
                let n = Int((16 * fraction).rounded())
                guard n > 0 && n < 16 else { continue }
                let f = Float(n) / 16
                let d = delta - v * f
                let cost = (d*d).sum() + Self.contrast * max(f, 1-f) * squaredLength
                if cost < best {
                    best = cost
                    a = pair.a
                    b = pair.b
                    count = n
                }
            }
        }
        // Order by luma, keeping the second color first on ties.
        if count > 0 && points[Int(a)].w < points[Int(b)].w {
            swap(&a, &b)
            count = 16 - count
        }
        var result = SIMD16<UInt8>(repeating: a)
        for i in 0..<count { result[i] = b }
        return result
    }
}
