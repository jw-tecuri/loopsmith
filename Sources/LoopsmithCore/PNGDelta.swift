import Foundation

/// ImageIO emits opaque, full-canvas RGB or palette frames. Decode PNG filters
/// directly so palette indices and RGB bytes never pass through color conversion.
struct PNGDelta {
    let width: Int
    let height: Int
    let channels: Int
    private var stride: Int { width * channels + 1 }

    private func predictor(_ filter: UInt8, _ a: UInt8, _ b: UInt8, _ c: UInt8) -> UInt8 {
        switch filter {
        case 1: return a
        case 2: return b
        case 3: return UInt8((Int(a) + Int(b)) / 2)
        case 4:
            let x = Int(b) - Int(c), y = Int(a) - Int(c)
            let pa = abs(x), pb = abs(y), pc = abs(x + y)
            if pa <= pb && pa <= pc { return a }
            return pb <= pc ? b : c
        default: return 0
        }
    }

    /// Retain the filter byte at the start of each row for reuse on cropped rows.
    func unfilter(_ bytes: inout [UInt8], length: Int) throws {
        guard length == stride * height else { throw LoopsmithError.encoding("Unexpected PNG scanline size") }
        for y in 0..<height {
            let row = y * stride, filter = bytes[row]
            if filter == 0 { continue }
            guard filter <= 4 else { throw LoopsmithError.encoding("Unknown PNG filter") }
            for i in (row + 1)..<(row + stride) {
                let left = i > row + channels
                let a = left ? bytes[i - channels] : 0
                let b = y > 0 ? bytes[i - stride] : 0
                let c = y > 0 && left ? bytes[i - stride - channels] : 0
                bytes[i] &+= predictor(filter, a, b, c)
            }
        }
    }

    // PNG transparency applies to the whole animation. For RGB, try the 256
    // colors (0, 0, blue). If none are free, use only opaque rectangles.
    func markUsed(_ bytes: [UInt8], used: inout [Bool]) {
        for y in 0..<height {
            var i = y * stride + 1
            for _ in 0..<width {
                if channels == 1 || (bytes[i] == 0 && bytes[i + 1] == 0) {
                    used[Int(bytes[i + channels - 1])] = true
                }
                i += channels
            }
        }
    }

    struct Region {
        var x, y, width, height: Int
        var changed: Int
    }

    private func differs(_ a: [UInt8], _ b: [UInt8], _ i: Int) -> Bool {
        a[i] != b[i] || (channels == 3 && (a[i+1] != b[i+1] || a[i+2] != b[i+2]))
    }

    func changes(_ pixels: [UInt8], from previous: [UInt8]) -> Region {
        var left = width, top = height, right = 0, bottom = 0, count = 0
        for y in 0..<height {
            var i = y * stride + 1
            for x in 0..<width {
                if differs(pixels, previous, i) {
                    count += 1
                    left = min(left, x); right = max(right, x)
                    top = min(top, y); bottom = y
                }
                i += channels
            }
        }
        // Keep a timed one-pixel frame even when nothing changed.
        if count == 0 { left = 0; top = 0 }
        return Region(x: left, y: top, width: right-left+1, height: bottom-top+1, changed: count)
    }

    func scanlines(_ region: Region, pixels: [UInt8], previous: [UInt8], transparent: UInt8?) -> [UInt8] {
        let rowLength = region.width * channels + 1
        var result = [UInt8](repeating: 0, count: rowLength * region.height)
        for y in 0..<region.height {
            let row = (region.y + y) * stride
            let start = row + 1 + region.x * channels
            let dest = y * rowLength
            // Sparse transparent differences compress well without filtering.
            let filter = transparent == nil ? pixels[row] : 0
            result[dest] = filter
            for x in 0..<region.width {
                let i = start + x * channels, j = dest + 1 + x * channels
                if let transparent, !differs(pixels, previous, i) {
                    result[j + channels - 1] = transparent
                } else {
                    for channel in 0..<channels {
                        let k = i + channel
                        let a = x > 0 ? pixels[k - channels] : 0
                        let b = y > 0 ? pixels[k - stride] : 0
                        let c = x > 0 && y > 0 ? pixels[k - stride - channels] : 0
                        result[j + channel] = pixels[k] &- predictor(filter, a, b, c)
                    }
                }
            }
        }
        return result
    }
}
