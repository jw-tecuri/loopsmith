import Foundation

/// Validates the GIF image blocks without retaining decoded frames. ImageIO can
/// report a complete container and return an image even for invalid LZW data.
struct GIFValidation {
    static func complete(_ data: Data, width: Int, height: Int, frameCount: Int,
                         acceptsClippedFrame: (Int) -> Bool = { _ in false }) throws -> Bool {
        try data.withUnsafeBytes { bytes in
            var reader = Reader(bytes: bytes)
            return try reader.validate(width: width, height: height, frameCount: frameCount,
                                       acceptsClippedFrame: acceptsClippedFrame)
        }
    }

    private struct Reader {
        let bytes: UnsafeRawBufferPointer
        var offset = 0

        mutating func byte() -> Int? {
            guard offset < bytes.count else { return nil }
            defer { offset += 1 }
            return Int(bytes[offset])
        }

        mutating func word() -> Int? {
            guard let lo = byte(), let hi = byte() else { return nil }
            return lo | (hi << 8)
        }

        mutating func skip(_ count: Int) -> Bool {
            guard count <= bytes.count - offset else { return false }
            offset += count
            return true
        }

        mutating func skipBlocks() -> Bool {
            while let count = byte() {
                if count == 0 { return true }
                guard skip(count) else { return false }
            }
            return false
        }

        mutating func validate(width canvasWidth: Int, height canvasHeight: Int, frameCount: Int,
                               acceptsClippedFrame: (Int) -> Bool) throws -> Bool {
            let signature = String(decoding: bytes.prefix(6), as: UTF8.self)
            guard signature == "GIF87a" || signature == "GIF89a", skip(6),
                  canvasWidth > 0, canvasHeight > 0, word() == canvasWidth, word() == canvasHeight,
                  let packed = byte(), skip(2) else { return false }
            let globalColors = packed & 128 != 0 ? 2 << (packed & 7) : 0
            guard skip(3 * globalColors) else { return false }
            var frames = 0
            while let marker = byte() {
                try Task.checkCancellation()
                switch marker {
                case 0x3B: return frames == frameCount && offset == bytes.count
                case 0x21: guard byte() != nil, skipBlocks() else { return false }
                case 0x2C:
                    guard frames < frameCount, let left = word(), let top = word(),
                          let width = word(), let height = word(), width > 0, height > 0,
                          left < canvasWidth, top < canvasHeight, let flags = byte() else { return false }
                    let localColors = flags & 128 != 0 ? 2 << (flags & 7) : 0
                    guard skip(3 * localColors), let minimum = byte(), (2...8).contains(minimum),
                          try verifyPixels(count: width * height, colors: localColors == 0 ? globalColors : localColors, minimum: minimum)
                    else { return false }
                    if left + width > canvasWidth || top + height > canvasHeight {
                        // Some ImageIO deltas extend beyond the canvas. Check that the OS can display them.
                        guard acceptsClippedFrame(frames) else { return false }
                    }
                    frames += 1
                default: return false
                }
            }
            return false
        }

        mutating func verifyPixels(count: Int, colors: Int, minimum: Int) throws -> Bool {
            let clear = 1 << minimum, stop = clear + 1
            var width = minimum + 1, next = stop + 1, previousLength = 0
            var lengths = [Int](repeating: 0, count: 4096)
            var output = 0, blockLeft = 0, buffered = 0, bits = 0
            var codes = 0
            while true {
                if codes & 4095 == 0 { try Task.checkCancellation() }
                while bits < width {
                    if blockLeft == 0 {
                        guard let length = byte(), length > 0 else { return false }
                        blockLeft = length
                    }
                    guard let value = byte() else { return false }
                    blockLeft -= 1
                    buffered |= value << bits
                    bits += 8
                }
                let code = buffered & ((1 << width) - 1)
                buffered >>= width
                bits -= width
                guard codes > 0 || code == clear else { return false }
                codes += 1
                if code == clear {
                    width = minimum + 1; next = stop + 1; previousLength = 0
                } else if code == stop {
                    return output == count && blockLeft == 0 && byte() == 0
                } else {
                    let length: Int
                    if code < clear && code < colors { length = 1 }
                    else if code > stop && code < next { length = lengths[code] }
                    else if code == next && previousLength > 0 { length = previousLength + 1 }
                    else { return false }
                    output += length
                    guard output <= count else { return false }
                    if previousLength > 0 && next < 4096 {
                        lengths[next] = previousLength + 1
                        next += 1
                        if next == 1 << width && width < 12 { width += 1 }
                    }
                    previousLength = length
                }
            }
        }
    }
}
