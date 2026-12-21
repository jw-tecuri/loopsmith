/// RGB, grayscale or indexed scanlines with one filter byte at the start of each row.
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

    /// Score signed residuals at every seventh byte so the sample cycles
    /// through all RGB channels without evaluating five filters for every byte.
    func rowFilter(_ pixels: [UInt8], row: Int) -> UInt8 {
        func cost(_ byte: UInt8) -> Int { abs(Int(Int8(bitPattern: byte))) }
        var none = 0, sub = 0, up = 0, average = 0, paeth = 0
        var i = row + 1
        while i < row + stride {
            let v = pixels[i], a = i > row + channels ? pixels[i - channels] : 0
            let b = row > 0 ? pixels[i - stride] : 0
            let c = row > 0 && i > row + channels ? pixels[i - stride - channels] : 0
            none += cost(v)
            sub += cost(v &- a)
            up += cost(v &- b)
            average += cost(v &- predictor(3, a, b, c))
            paeth += cost(v &- predictor(4, a, b, c))
            i += 7
        }
        let best = min(none, sub, up, average, paeth)
        if row > 0 && best == up { return 2 }
        if best == sub { return 1 }
        if best == paeth { return 4 }
        if best == average { return 3 }
        return 0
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
