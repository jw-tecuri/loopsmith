import Foundation

/// GIF89a with one explicit global palette and full-canvas, opaque frames.
final class GIFWriter {
    let handle: FileHandle
    let width: Int, height: Int, bits: Int
    init(url: URL, width: Int, height: Int, palette: [UInt8], loopCount: Int) throws {
        self.width = width; self.height = height
        bits = max(1, Int(ceil(log2(Double(max(2,palette.count/3))))))
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else { throw LoopsmithError.encoding("the GIF file could not be created") }
        handle = try FileHandle(forWritingTo: url)
        var header = Data("GIF89a".utf8)
        header.le16(width); header.le16(height)
        header.append(UInt8(0xF0 | (bits-1))); header.append(contentsOf: [0,0])
        header.append(contentsOf: palette)
        header.append(contentsOf: [UInt8](repeating: 0, count: (1<<bits)*3-palette.count))
        // GIF stores additional repeats; a single play omits the extension entirely.
        if loopCount != 1 {
            header.append(contentsOf: [0x21,0xFF,11]); header.append(Data("NETSCAPE2.0".utf8))
            header.append(contentsOf: [3,1]); header.le16(loopCount == 0 ? 0 : loopCount-1); header.append(0)
        }
        try handle.write(contentsOf: header)
    }
    func add(_ indices: [UInt8], delay: Double) throws {
        var frame = Data([0x21,0xF9,4,4]) // retain previous frame; every frame covers the canvas
        frame.le16(Int((delay*100).rounded())); frame.append(contentsOf: [0,0,0x2C])
        frame.le16(0); frame.le16(0); frame.le16(width); frame.le16(height); frame.append(0)
        let minimum = max(2,bits)
        frame.append(UInt8(minimum))
        let encoded = Self.lzw(indices, minimum: minimum)
        frame.reserveCapacity(frame.count + encoded.count + encoded.count / 255 + 2)
        for offset in stride(from: 0, to: encoded.count, by: 255) {
            let end = min(offset+255, encoded.count)
            frame.append(UInt8(end-offset)); frame.append(contentsOf: encoded[offset..<end])
        }
        frame.append(0)
        try handle.write(contentsOf: frame)
    }
    func finish() throws { try handle.write(contentsOf: Data([0x3B])); try handle.synchronize(); try handle.close() }
    deinit { try? handle.close() }
    static func lzw(_ pixels: [UInt8], minimum: Int) -> [UInt8] {
        let clear = 1<<minimum, end = clear+1
        var next = end+1, size = minimum+1
        // GIF codes are at most 12 bits. At most 4096 entries in 8192 slots
        // keep linear probes short. A zero slot is empty (new codes start above 0).
        var dictionary = [UInt32](repeating: 0, count: 8192)
        var data = [UInt8](), buffer: UInt32 = 0, count = 0
        func emit(_ code: Int) {
            buffer |= UInt32(code) << count; count += size
            while count >= 8 { data.append(UInt8(buffer & 255)); buffer >>= 8; count -= 8 }
        }
        emit(clear)
        if let first = pixels.first {
            var prefix = Int(first)
            for byte in pixels.dropFirst() {
                // Pack the 20-bit (prefix, byte) key above the 12-bit code.
                let key = UInt32(prefix << 8 | Int(byte))
                // Use the high 13 bits of a multiplicative hash for the initial slot.
                var slot = Int((key &* 0x9E3779B1) >> 19)
                while dictionary[slot] != 0 && dictionary[slot] >> 12 != key {
                    slot = (slot + 1) & 8191
                }
                if dictionary[slot] != 0 {
                    prefix = Int(dictionary[slot] & 0xFFF)
                    continue
                }
                emit(prefix)
                if next < 4096 {
                    dictionary[slot] = (key << 12) | UInt32(next)
                    next += 1
                    if next > (1<<size), size < 12 { size += 1 }
                } else {
                    emit(clear)
                    dictionary.withUnsafeMutableBufferPointer { $0.update(repeating: 0) }
                    next = end+1; size = minimum+1
                }
                prefix = Int(byte)
            }
            emit(prefix)
            // Decoder adds its last dictionary entry after reading prefix.
            if next == (1<<size), size < 12 { size += 1 }
        }
        emit(end)
        if count > 0 { data.append(UInt8(buffer & 255)) }
        return data
    }
}

private extension Data {
    mutating func le16(_ value: Int) { append(UInt8(value & 255)); append(UInt8((value>>8)&255)) }
}
