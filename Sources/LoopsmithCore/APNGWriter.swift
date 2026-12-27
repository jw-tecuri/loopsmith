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
    private let indexed: Bool
    private var sequence: UInt32 = 0
    private var previous: [UInt8] = []
    private var pixels: [UInt8]
    private var frame = 0

    init(url: URL, settings s: ExportSettings, palette: [UInt8]?, allowKey: Bool) throws {
        self.settings = s
        indexed = palette != nil
        self.allowKey = allowKey && s.frameCount > 1
        let channels = palette == nil && !s.grayscale ? 3 : 1
        delta = PNGDelta(width: s.width, height: s.height, channels: channels)
        pixels = [UInt8](repeating: 0, count: (s.width * channels + 1) * s.height)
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
        if let palette { try file.write(contentsOf: chunk("PLTE", Data(palette))) }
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

    private static func compress(_ rows: [UInt8], level: Int, tryFast: Bool) throws -> Data {
        func encode(level: Int) throws -> Data {
            try Task.checkCancellation()
            var size = compressBound(UInt(rows.count))
            var data = Data(count: Int(size))
            let status = data.withUnsafeMutableBytes { buffer in
                compress2(buffer.bindMemory(to: UInt8.self).baseAddress, &size, rows, UInt(rows.count), Int32(level))
            }
            guard status == Z_OK else { throw LoopsmithError.encoding("APNG compression failed") }
            data.count = Int(size)
            return data
        }
        let first = try encode(level: level)
        // Level 1 can beat higher levels on noisy RGB or grayscale frames.
        if tryFast, level > 1, first.count > rows.count / 2 {
            let fast = try encode(level: 1)
            if fast.count < first.count { return fast }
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
        precondition(!indexed)
        try fillDirect(rgba)
        try writeFrame(milliseconds: milliseconds)
    }

    func addIndices(_ indices: [UInt8], milliseconds: Int) throws {
        let w = settings.width, h = settings.height
        precondition(indexed && indices.count == w * h)
        for y in 0..<h {
            let i = y * (w+1) + 1
            pixels.replaceSubrange(i..<(i+w), with: indices[(y*w)..<(y*w+w)])
        }
        try writeFrame(milliseconds: milliseconds)
    }

    private func writeFrame(milliseconds: Int) throws {
        let w = settings.width, h = settings.height
        try Task.checkCancellation()
        let canvas = PNGDelta.Region(x: 0, y: 0, width: w, height: h, changed: w*h)
        let region = frame == 0 ? canvas : delta.changes(pixels, from: previous)
        let area = region.width * region.height
        let candidate: UInt8?
        if allowKey, region.changed > 0, region.changed < area {
            // Indexed animations reserve zero. Direct images need an unused key.
            candidate = key ?? (indexed ? 0 : usedKeys.lastIndex(of: false).map { UInt8($0) })
        } else { candidate = nil }
        var alpha = Data()
        if let candidate, key == nil {
            let payload: Data
            if indexed { payload = Data([0]) }
            else if settings.grayscale { payload = Data([0, candidate]) }
            else { payload = Data([0, 0, 0, 0, 0, candidate]) }
            alpha = chunk("tRNS", payload)
        }
        let level = settings.compression.pngLevel
        let result = try FrameCandidate.best(
            frameBytes: pixels.count, rectangle: area < w*h, transparent: candidate != nil,
            transparencyCost: alpha.count
        ) { [pixels, previous, delta, indexed] kind in
            let full = kind == .full
            let rows = full && indexed ? pixels : delta.scanlines(
                full ? canvas : region, pixels: pixels, previous: previous,
                transparent: kind == .transparent ? candidate : nil)
            return try Self.compress(rows, level: level, tryFast: full && !indexed)
        }
        let rect = result.kind == .full ? canvas : region
        let blend: UInt8 = result.kind == .transparent ? 1 : 0
        if result.kind == .transparent, !alpha.isEmpty {
            try insertTransparency(alpha)
            key = candidate
        }
        if settings.frameCount > 1 {
            var control = Data()
            for value in [rect.width, rect.height, rect.x, rect.y] { control.put(UInt32(value)) }
            control.put(UInt16(milliseconds)); control.put(UInt16(1000))
            control.append(contentsOf: [0, blend])
            try file.write(contentsOf: chunk("fcTL", control))
        }
        try file.write(contentsOf: chunk(frame == 0 ? "IDAT" : "fdAT", result.bytes))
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
