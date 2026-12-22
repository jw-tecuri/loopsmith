import Foundation
import zlib

/// Writes rendered sRGB frames directly to the staging file. Only the previous
/// and current uncompressed frames are retained across calls.
final class APNGWriter {
    enum Retry: Error { case opaque(Double) }

    private let allowKey: Bool
    private var usedKeys = [Bool](repeating: false, count: 256)
    private var key: UInt8?
    private var headerEnd: UInt64 = 0
    private let file: FileHandle
    private let settings: ExportSettings
    private let delta: PNGDelta
    private let palette: IndexedPalette?
    private var sequence: UInt32 = 0
    private var previous: [UInt8] = []
    private var pixels: [UInt8]
    private var scratch: [UInt8]
    private var frame = 0

    init(url: URL, settings s: ExportSettings, palette: IndexedPalette?, allowKey: Bool) throws {
        self.settings = s
        self.palette = palette
        self.allowKey = allowKey && s.frameCount > 1
        let channels = palette == nil && !s.grayscale ? 3 : 1
        delta = PNGDelta(width: s.width, height: s.height, channels: channels)
        pixels = [UInt8](repeating: 0, count: (s.width * channels + 1) * s.height)
        scratch = [UInt8](repeating: 0, count: Int(compressBound(UInt(pixels.count))))
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
            throw LoopsmithError.encoding("Cannot create APNG")
        }
        file = try FileHandle(forUpdating: url)
        try file.write(contentsOf: Data([137,80,78,71,13,10,26,10]))
        var header = Data()
        header.put(UInt32(s.width)); header.put(UInt32(s.height))
        let colorType: UInt8 = palette != nil ? 3 : s.grayscale ? 0 : 2
        header.append(contentsOf: [8, colorType, 0, 0, 0])
        try file.write(contentsOf: chunk("IHDR", header))
        try file.write(contentsOf: chunk("sRGB", Data([0])))
        if let palette { try file.write(contentsOf: chunk("PLTE", Data(palette.rgb))) }
        headerEnd = try file.offset()
        if s.frameCount > 1 {
            var animation = Data()
            animation.put(UInt32(s.frameCount)); animation.put(UInt32(s.loopCount))
            try file.write(contentsOf: chunk("acTL", animation))
        }
    }

    private func chunk(_ kind: String, _ payload: Data) -> Data {
        var bytes = Data()
        let numbered = kind == "fcTL" || kind == "fdAT"
        bytes.put(UInt32(payload.count + (numbered ? 4 : 0)))
        bytes.append(contentsOf: kind.utf8)
        if numbered { bytes.put(sequence); sequence += 1 }
        bytes.append(payload)
        let crc = bytes.withUnsafeBytes { crc32(0, $0.bindMemory(to: UInt8.self).baseAddress! + 4, UInt32($0.count - 4)) }
        bytes.put(UInt32(crc))
        return bytes
    }

    /// tRNS must precede all frame data. Insert it once, only when the first
    /// transparent frame pays for the chunk. Move existing bytes back to front.
    private func insertTransparency(_ bytes: Data) throws {
        let gap = UInt64(bytes.count)
        let end = try file.offset()
        var cursor = end
        while cursor > headerEnd {
            try Task.checkCancellation()
            let count = min(Int(cursor - headerEnd), 1 << 20)
            cursor -= UInt64(count)
            try file.seek(toOffset: cursor)
            guard let block = try file.read(upToCount: count), block.count == count else {
                throw LoopsmithError.encoding("Incomplete APNG frame data")
            }
            try file.seek(toOffset: cursor + gap)
            try file.write(contentsOf: block)
        }
        try file.seek(toOffset: headerEnd)
        try file.write(contentsOf: bytes)
        try file.seek(toOffset: end + gap)
    }

    private func compress(_ rows: [UInt8], full: Bool = false) throws -> Data {
        func encode(level: Int) throws -> Int {
            try Task.checkCancellation()
            var size = UInt(scratch.count)
            guard compress2(&scratch, &size, rows, UInt(rows.count), Int32(level)) == Z_OK else {
                throw LoopsmithError.encoding("APNG compression failed")
            }
            return Int(size)
        }
        let level = settings.compression.pngLevel
        let count = try encode(level: level)
        let first = Data(scratch.prefix(count))
        // Level 1 can beat higher levels on noisy RGB or grayscale frames. Limit the extra work
        // to full images that compressed by less than half.
        if full, palette == nil, level > 1, count > rows.count / 2 {
            let fast = try encode(level: 1)
            if fast < count { return Data(scratch.prefix(fast)) }
        }
        return first
    }

    private func fillDirect(_ rgba: [UInt8]) throws {
        let w = settings.width, stride = w * delta.channels + 1
        var src = 0
        for y in 0..<settings.height {
            let row = y * stride
            var i = row + 1
            if settings.grayscale {
                for _ in 0..<w {
                    pixels[i] = rgba[src]
                    usedKeys[Int(rgba[src])] = true
                    src += 4; i += 1
                }
            } else {
                for _ in 0..<w {
                    pixels[i] = rgba[src]; pixels[i+1] = rgba[src+1]; pixels[i+2] = rgba[src+2]
                    // Track candidate keys (0, 0, blue) across the entire animation.
                    if rgba[src] == 0 && rgba[src+1] == 0 { usedKeys[Int(rgba[src+2])] = true }
                    src += 4; i += 3
                }
            }
            pixels[row] = delta.rowFilter(pixels, row: row)
        }
        if let key, usedKeys[Int(key)] {
            // A later opaque pixel needs the key already used by earlier deltas.
            throw Retry.opaque(Double(frame) / Double(settings.frameCount + 1))
        }
    }

    func add(_ rgba: [UInt8], milliseconds: Int) throws {
        let w = settings.width, h = settings.height
        if let palette {
            let indices = palette.indices(rgba, width: w, dither: settings.effectiveDither)
            for y in 0..<h {
                let i = y * (w+1) + 1
                pixels.replaceSubrange(i..<(i+w), with: indices[(y*w)..<(y*w+w)])
            }
        } else { try fillDirect(rgba) }
        var rect = PNGDelta.Region(x: 0, y: 0, width: w, height: h, changed: w*h)
        var blend: UInt8 = 0
        let full = palette == nil
            ? delta.scanlines(rect, pixels: pixels, previous: previous, transparent: nil)
            : pixels
        var best = try compress(full, full: true)
        if frame > 0 {
            let region = delta.changes(pixels, from: previous)
            let area = region.width * region.height
            func consider(_ key: UInt8?) throws {
                let data = try compress(delta.scanlines(region, pixels: pixels, previous: previous, transparent: key))
                guard data.count < best.count else { return }
                if let key, self.key == nil {
                    // Indexed alpha, one 16-bit gray sample, or three 16-bit RGB samples.
                    let payload: Data
                    if palette != nil { payload = Data([0]) }
                    else if settings.grayscale { payload = Data([0, key]) }
                    else { payload = Data([0, 0, 0, 0, 0, key]) }
                    let alpha = chunk("tRNS", payload)
                    guard data.count + alpha.count < best.count else { return }
                    try insertTransparency(alpha)
                    self.key = key
                }
                best = data
                rect = region
                blend = key == nil ? 0 : 1
            }
            if area < w*h { try consider(nil) }
            if allowKey, region.changed > 0, region.changed < area {
                // Use an unused shade or blue value. Indexed animations reserve entry zero.
                let candidate: UInt8? = palette == nil ? usedKeys.lastIndex(of: false).map { UInt8($0) } : 0
                if let value = key ?? candidate { try consider(value) }
            }
        }
        if settings.frameCount > 1 {
            var control = Data()
            for value in [rect.width, rect.height, rect.x, rect.y] { control.put(UInt32(value)) }
            control.put(UInt16(milliseconds)); control.put(UInt16(1000))
            control.append(contentsOf: [0, blend])
            try file.write(contentsOf: chunk("fcTL", control))
        }
        try file.write(contentsOf: chunk(frame == 0 ? "IDAT" : "fdAT", best))
        frame += 1
        if frame < settings.frameCount {
            if previous.isEmpty { previous = [UInt8](repeating: 0, count: pixels.count) }
            swap(&previous, &pixels)
        }
    }
    func finish() throws {
        guard frame == settings.frameCount else { throw LoopsmithError.encoding("Incomplete APNG") }
        try file.write(contentsOf: chunk("IEND", Data()))
        try file.close()
    }
}
private extension Data {
    mutating func put<T: FixedWidthInteger>(_ x: T) {
        Swift.withUnsafeBytes(of: x.bigEndian) { append(contentsOf: $0) }
    }
}
