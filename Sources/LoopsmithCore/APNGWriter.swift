import Foundation
import zlib

/// Writes rendered sRGB frames directly to the staging file. Only the previous
/// and current uncompressed frames are retained across calls.
final class APNGWriter {
    enum Retry: Error { case opaque(Double) }

    private let allowKey: Bool
    private var usedBlues = [Bool](repeating: false, count: 256)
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
        let channels = palette == nil ? 3 : 1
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
        header.append(contentsOf: [8, palette == nil ? 2 : 3, 0, 0, 0])
        try chunk("IHDR",header)
        try chunk("sRGB",Data([0]))
        if let palette { try chunk("PLTE", Data(palette.rgb)) }
        headerEnd = try file.offset()
        if s.frameCount > 1 {
            var animation = Data()
            animation.put(UInt32(s.frameCount)); animation.put(UInt32(s.loopCount))
            try chunk("acTL",animation)
        }
    }

    private func chunk(_ kind: String, _ payload: Data) throws {
        var bytes = Data()
        let numbered = kind == "fcTL" || kind == "fdAT"
        bytes.put(UInt32(payload.count + (numbered ? 4 : 0)))
        bytes.append(contentsOf: kind.utf8)
        if numbered { bytes.put(sequence); sequence += 1 }
        bytes.append(payload)
        let crc = bytes.withUnsafeBytes { crc32(0, $0.bindMemory(to: UInt8.self).baseAddress! + 4, UInt32($0.count - 4)) }
        bytes.put(UInt32(crc))
        try file.write(contentsOf: bytes)
    }

    /// tRNS must precede all frame data. Insert it once, only when the first
    /// transparent frame pays for the chunk. Move existing bytes back to front.
    private func enableTransparency(_ value: UInt8) throws {
        let payload = palette == nil ? Data([0, 0, 0, 0, 0, value]) : Data([0])
        let gap = UInt64(payload.count + 12)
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
        try chunk("tRNS", payload)
        try file.seek(toOffset: end + gap)
        key = value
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
        // Level 1 can beat higher levels on noisy RGB. Limit the extra work
        // to full images that compressed by less than half.
        if full, palette == nil, level > 1, count > rows.count / 2 {
            let fast = try encode(level: 1)
            if fast < count { return Data(scratch.prefix(fast)) }
        }
        return first
    }

    /// Sample residuals across all three channels and choose one PNG filter per row.
    private func fillRGB(_ rgba: [UInt8]) throws {
        let w = settings.width, stride = w * 3 + 1
        var src = 0
        for y in 0..<settings.height {
            let row = y * stride
            var i = row + 1
            for _ in 0..<w {
                pixels[i] = rgba[src]; pixels[i+1] = rgba[src+1]; pixels[i+2] = rgba[src+2]
                // Track candidate keys (0, 0, blue) across the entire animation.
                if rgba[src] == 0 && rgba[src+1] == 0 { usedBlues[Int(rgba[src+2])] = true }
                src += 4; i += 3
            }
            var none = 0, sub = 0, up = 0, avg = 0, paeth = 0
            i = row + 1
            while i < row + stride {
                let v = pixels[i], a = i > row + 3 ? pixels[i-3] : 0
                let b = y > 0 ? pixels[i-stride] : 0
                let c = y > 0 && i > row + 3 ? pixels[i-stride-3] : 0
                let p = delta.predictor(4, a, b, c)
                func cost(_ byte: UInt8) -> Int { abs(Int(Int8(bitPattern: byte))) }
                none += cost(v)
                sub += cost(v &- a)
                up += cost(v &- b)
                avg += cost(v &- UInt8((Int(a)+Int(b))/2))
                paeth += cost(v &- p)
                i += 7
            }
            let best = min(none,sub,up,avg,paeth)
            if y > 0 && best == up { pixels[row] = 2 }
            else if best == sub { pixels[row] = 1 }
            else if best == paeth { pixels[row] = 4 }
            else if best == avg { pixels[row] = 3 }
            else { pixels[row] = 0 }
        }
        if let key, usedBlues[Int(key)] {
            // A later opaque pixel needs the key already used by earlier deltas.
            throw Retry.opaque(Double(frame) / Double(settings.frameCount + 1))
        }
    }

    func add(_ rgba: [UInt8], milliseconds: Int) throws {
        let w = settings.width, h = settings.height
        if let palette {
            let indices = palette.indices(rgba, width: w, dither: settings.dither)
            for y in 0..<h {
                let i = y * (w+1) + 1
                pixels.replaceSubrange(i..<(i+w), with: indices[(y*w)..<(y*w+w)])
            }
        } else { try fillRGB(rgba) }
        var rect = PNGDelta.Region(x: 0, y: 0, width: w, height: h, changed: w*h)
        var blend: UInt8 = 0
        var best = try compress(palette == nil ? delta.scanlines(rect, pixels: pixels, previous: previous, transparent: nil) : pixels, full: true)
        if frame > 0 {
            let region = delta.changes(pixels, from: previous)
            let area = region.width * region.height
            func consider(_ key: UInt8?) throws {
                let data = try compress(delta.scanlines(region, pixels: pixels, previous: previous, transparent: key))
                let firstKey = key != nil && self.key == nil
                let overhead = firstKey ? (palette == nil ? 18 : 13) : 0
                guard data.count + overhead < best.count else { return }
                if firstKey, let key { try enableTransparency(key) }
                best = data
                rect = region
                blend = key == nil ? 0 : 1
            }
            if area < w*h { try consider(nil) }
            if allowKey, region.changed > 0, region.changed < area {
                // Prefer a saturated blue over black to reduce the chance of a later collision.
                let candidate: UInt8? = palette == nil ? usedBlues.lastIndex(of: false).map { UInt8($0) } : 0
                if let value = key ?? candidate { try consider(value) }
            }
        }
        if settings.frameCount > 1 {
            var control = Data()
            for v in [rect.width,rect.height,rect.x,rect.y] { control.put(UInt32(v)) }
            control.put(UInt16(milliseconds)); control.put(UInt16(1000))
            control.append(contentsOf: [0,blend])
            try chunk("fcTL",control)
        }
        try chunk(frame == 0 ? "IDAT" : "fdAT",best)
        if previous.isEmpty && settings.frameCount > 1 { previous = [UInt8](repeating: 0, count: pixels.count) }
        swap(&previous, &pixels)
        frame += 1
    }
    func finish() throws {
        guard frame == settings.frameCount else { throw LoopsmithError.encoding("Incomplete APNG") }
        try chunk("IEND",Data())
        try file.close()
    }
}
private extension Data {
    mutating func put<T: FixedWidthInteger>(_ x: T) {
        Swift.withUnsafeBytes(of: x.bigEndian) { append(contentsOf: $0) }
    }
}
