import Foundation

enum SRGB {
    private static func linear(_ value: Double) -> Double {
        let v = value / 255
        return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
    }

    static let channels = (0...255).map { linear(Double($0)) }
    // A gray level rounds up at the linear equivalent of its encoded half-step.
    // The final threshold lies above white, so 255 never rounds up.
    private static let thresholds = (0...255).map { linear(Double($0) + 0.5) }
    private static let bins = 4096
    private static let lowerLevels: [UInt8] = {
        var level = 0
        return (0...bins).map { index in
            let lower = Double(index) / Double(bins)
            while lower >= thresholds[level] { level += 1 }
            return UInt8(level)
        }
    }()

    /// Convert encoded sRGB to linear-light luminance, then round back to 8-bit sRGB.
    static func gray(_ red: UInt8, _ green: UInt8, _ blue: UInt8) -> UInt8 {
        let luminance = 0.2126 * channels[Int(red)] + 0.7152 * channels[Int(green)] + 0.0722 * channels[Int(blue)]
        // A bin is narrower than the smallest sRGB step (1 / (255 * 12.92)).
        // One comparison gives exact rounding without a per-pixel power function.
        let level = lowerLevels[Int(luminance * Double(bins))]
        return luminance >= thresholds[Int(level)] ? level + 1 : level
    }
}

// Björn Ottosson’s Oklab linear RGB → LMS and cube-root LMS → Lab matrices.
private let matrix = [
    [0.4122214708, 0.5363325363, 0.0514459929],
    [0.2119034982, 0.6806995451, 0.1073969566],
    [0.0883024619, 0.2817188376, 0.6299787005],
    [0.2104542553, 0.7936177850, -0.0040720468],
    [1.9779984951, -2.4285922050, 0.4505937099],
    [0.0259040371, 0.7827717662, -0.8086757660],
]
private let linearFixed = SRGB.channels.map { Int64(($0 * 65536).rounded()) }
private let roots: [Int64] = (0...65536).map { Int64((cbrt(Double($0) / 65536) * 65536).rounded()) }
private let fixedMatrix = matrix.map { row in row.map { Int64(($0 * 65536).rounded()) } }

struct FixedOklab {
    let l: Int64, a: Int64, b: Int64
    subscript(axis: Int) -> Int64 { axis == 0 ? l : axis == 1 ? a : b }
    func squaredDistance(_ q: Self) -> Int64 {
        let x = l - q.l
        let y = a - q.a
        let z = b - q.b
        return (x * x + y * y) + z * z
    }
}

// Q16 conversion for the per-pixel search. Palette construction uses Double below.
func fixedOklab(_ r: Int, _ g: Int, _ b: Int) -> FixedOklab {
    func dot(_ i: Int, _ x: Int64, _ y: Int64, _ z: Int64) -> Int64 {
        let row = fixedMatrix[i]
        let n = row[0] * x + row[1] * y + row[2] * z
        return (n + 32768) >> 16
    }
    let x = linearFixed[r]
    let y = linearFixed[g]
    let z = linearFixed[b]
    func root(_ i: Int) -> Int64 { roots[min(65536, Int(dot(i, x, y, z)))] }
    let u = root(0)
    let v = root(1)
    let w = root(2)
    return FixedOklab(l: dot(3, u, v, w), a: dot(4, u, v, w), b: dot(5, u, v, w))
}

final class OklabMatcher {
    private static let maxBands = 4
    private static let slotsPerBand = Int(UInt16.max) + 1
    private let tree: OklabTree
    private var memo = [Int](repeating: -1, count: maxBands * slotsPerBand)

    init(rgb: [UInt8], firstOpaqueIndex: Int) {
        tree = OklabTree(rgb: rgb, firstOpaqueIndex: firstOpaqueIndex)
    }

    func indices(_ rgba: [UInt8], width: Int, offsets: [Int]?) -> [UInt8] {
        let count = rgba.count / 4
        guard count > 0 else { return [] }
        let height = (count - 1) / width + 1
        let bands = min(Self.maxBands, height)
        var result = [UInt8](repeating: 0, count: count)
        memo.withUnsafeMutableBufferPointer { table in
            result.withUnsafeMutableBufferPointer { output in
                // Each band owns disjoint rows and cache slots. concurrentPerform
                // joins all workers before either borrowed buffer leaves scope.
                nonisolated(unsafe) let slots = table
                nonisolated(unsafe) let pixels = output
                DispatchQueue.concurrentPerform(iterations: bands) { [tree] band in
                    let start = band * Self.slotsPerBand
                    let cache = UnsafeMutableBufferPointer(rebasing: slots[start..<(start + Self.slotsPerBand)])
                    let rows = (band * height / bands)..<((band + 1) * height / bands)
                    mapPaletteRows(rgba, width: width, offsets: offsets, rows: rows, output: pixels) { r, g, b in
                        let key = (r << 16) | (g << 8) | b
                        // High 16 bits of the multiplicative hash. Check the full key on hits.
                        let slot = Int(UInt16(truncatingIfNeeded: (key &* 2_654_435_761) >> 16))
                        let cached = cache[slot]
                        if cached >> 8 == key { return UInt8(truncatingIfNeeded: cached) }
                        let index = tree.nearest(r, g, b)
                        cache[slot] = (key << 8) | Int(index)
                        return index
                    }
                }
            }
        }
        return result
    }
}

// Balanced median tree. A split plane bounds the distance to the far branch.
private struct OklabTree: Sendable {
    private struct Node { let point: FixedOklab, index: Int, axis: Int }
    private let nodes: [Node]

    init(rgb: [UInt8], firstOpaqueIndex: Int) {
        var list = (firstOpaqueIndex..<(rgb.count / 3)).map { i in
            Node(point: fixedOklab(Int(rgb[3 * i]), Int(rgb[3 * i + 1]), Int(rgb[3 * i + 2])), index: i, axis: 0)
        }
        func build(_ lo: Int, _ hi: Int) {
            guard lo < hi else { return }
            var axis = 0
            var span: Int64 = 0
            for k in 0..<3 {
                let v = list[lo..<hi].map { $0.point[k] }
                let range = v.max()! - v.min()!
                if range > span {
                    axis = k
                    span = range
                }
            }
            list[lo..<hi].sort { $0.point[axis] < $1.point[axis] }
            let mid = (lo + hi) / 2
            let n = list[mid]
            list[mid] = Node(point: n.point, index: n.index, axis: axis)
            build(lo, mid)
            build(mid + 1, hi)
        }
        build(0, list.count)
        nodes = list
    }

    private func visit(_ q: FixedOklab, _ lo: Int, _ hi: Int, _ best: inout Int64, _ idx: inout Int) {
        guard lo < hi else { return }
        let mid = (lo + hi) / 2
        let node = nodes[mid]
        let d = q.squaredDistance(node.point)
        if d < best || (d == best && node.index < idx) {
            best = d
            idx = node.index
        }
        let gap = q[node.axis] - node.point[node.axis]
        let left = gap < 0
        visit(q, left ? lo : mid + 1, left ? mid : hi, &best, &idx)
        if gap * gap <= best { visit(q, left ? mid + 1 : lo, left ? hi : mid, &best, &idx) }
    }

    func nearest(_ r: Int, _ g: Int, _ b: Int) -> UInt8 {
        let q = fixedOklab(r, g, b)
        var best = Int64.max
        var idx = 0
        visit(q, 0, nodes.count, &best, &idx)
        return UInt8(idx)
    }
}

func oklab(_ rgb: Int) -> SIMD3<Double> {
    func dot(_ i: Int, _ t: SIMD3<Double>) -> Double {
        let m = matrix[i]
        return m[0] * t.x + m[1] * t.y + m[2] * t.z
    }
    let a = SIMD3<Double>(SRGB.channels[rgb >> 16], SRGB.channels[(rgb >> 8) & 255], SRGB.channels[rgb & 255])
    let b = SIMD3<Double>(cbrt(dot(0, a)), cbrt(dot(1, a)), cbrt(dot(2, a)))
    return SIMD3<Double>(dot(3, b), dot(4, b), dot(5, b))
}

func oklabToSRGB(_ t: SIMD3<Double>) -> [UInt8] {
    func cub(_ n: Double) -> Double { n * n * n }
    let l = cub(t.x + 0.3963377774 * t.y + 0.2158037573 * t.z)
    let m = cub(t.x - 0.1055613458 * t.y - 0.0638541728 * t.z)
    let s = cub(t.x - 0.0894841775 * t.y - 1.2914855480 * t.z)
    func byte(_ c: Double) -> UInt8 {
        let v = c <= 0.0031308 ? 12.92 * c : 1.055 * pow(c, 1 / 2.4) - 0.055
        return UInt8((max(0, min(1, v)) * 255).rounded())
    }
    return [
        byte(4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s),
        byte(-1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s),
        byte(-0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s),
    ]
}
