import Foundation
import zlib

/// Recompress ImageIO's filtered scanlines one frame at a time. The caller has
/// verified the PNG structure and canvas dimensions.
enum PNGRecompression {
    private static let incomplete = LoopsmithError.encoding("Incomplete PNG during recompression")

    /// Present each frame's adjacent data chunks as one zlib stream, stripping
    /// sequence numbers. The output will number frame controls and data anew.
    private static func walk(_ data: Data, visit: (String, Data) async throws -> Void) async throws {
        var offset = 8, kind = "IDAT"
        var stream = Data()
        while offset < data.count {
            try Task.checkCancellation()
            guard data.count - offset >= 12 else { throw incomplete }
            let length = data.word(offset)
            let type = String(decoding: data[(offset + 4)..<(offset + 8)], as: UTF8.self)
            let payload = offset + 8, end = payload + length
            guard end <= data.count - 4 else { throw incomplete }
            if type != kind && !stream.isEmpty {
                try await visit(kind, stream)
                stream = Data()
            }
            switch type {
            case "IDAT", "fdAT":
                kind = type
                let start = payload + (type == "fdAT" ? 4 : 0)
                guard start <= end else { throw incomplete }
                stream.append(data[start..<end])
            case "fcTL":
                guard length == 26 else { throw incomplete }
                try await visit(type, data.subdata(in: (payload + 4)..<end))
            default:
                try await visit(type, data.subdata(in: payload..<end))
            }
            offset = end + 4
        }
    }

    private static func inflateFrame(_ stream: Data, into raw: inout [UInt8]) throws -> Int {
        var length = UInt(raw.count)
        let result = stream.withUnsafeBytes { bytes in
            uncompress(&raw, &length, bytes.bindMemory(to: UInt8.self).baseAddress, UInt(bytes.count))
        }
        guard result == Z_OK else { throw LoopsmithError.encoding("Could not read the PNG frame data") }
        return Int(length)
    }

    /// Use delta encoding only for known ImageIO layouts. An animation that
    /// already uses its own disposal, transparency or subframes can still be recompressed.
    private static func plan(_ data: Data, settings: ExportSettings) async throws -> (PNGDelta?, UInt8?) {
        guard settings.frameCount > 1, data[24] == 8, data[28] == 0,
              data[25] == 2 || data[25] == 3 else { return (nil, nil) }
        let delta = PNGDelta(width: settings.width, height: settings.height, channels: data[25] == 3 ? 1 : 3)
        var used = [Bool](repeating: false, count: 256)
        var raw = [UInt8](repeating: 0, count: (delta.width * delta.channels + 1) * delta.height)
        var compatible = true, frames = 0, available = 256
        try await walk(data) { type, payload in
            guard compatible else { return }
            switch type {
            case "tRNS": compatible = false
            case "PLTE":
                if delta.channels == 1 { available = payload.count / 3 }
                else { compatible = false }
            case "fcTL":
                frames += 1
                compatible = payload.word(0) == delta.width && payload.word(4) == delta.height &&
                    payload.word(8) == 0 && payload.word(12) == 0 && payload[20] == 0 && payload[21] == 0
            case "IDAT", "fdAT":
                guard frames > 0 else { compatible = false; return }
                if used.prefix(available).contains(false) {
                    let length = try inflateFrame(payload, into: &raw)
                    try delta.unfilter(&raw, length: length)
                    delta.markUsed(raw, used: &used)
                }
            default: break
            }
        }
        guard compatible else { return (nil, nil) }
        return (delta, used.prefix(available).firstIndex(of: false).map { UInt8($0) })
    }

    static func write(from source: URL, to destination: URL, settings: ExportSettings,
                      progress: (Int) async -> Void = { _ in }) async throws {
        let data = try Data(contentsOf: source, options: .alwaysMapped)
        let (delta, key) = try await plan(data, settings: settings)
        let fits = try await encode(data, to: destination, settings: settings, delta: delta, key: key, progress: progress)
        if !fits {
            // A global transparency key can cost more than all frame savings.
            try Task.checkCancellation()
            _ = try await encode(data, to: destination, settings: settings, delta: delta, key: nil) { _ in }
        }
    }

    private static func encode(_ data: Data, to destination: URL, settings: ExportSettings,
                               delta: PNGDelta?, key: UInt8?, progress: (Int) async -> Void) async throws -> Bool {
        guard FileManager.default.createFile(atPath: destination.path, contents: nil) else {
            throw LoopsmithError.encoding("Could not create the compressed PNG")
        }
        let output = try FileHandle(forUpdating: destination)
        defer { try? output.close() }
        var raw = [UInt8](repeating: 0, count: ((delta?.channels ?? 4) * settings.width + 1) * settings.height)
        var compressed = [UInt8](repeating: 0, count: Int(compressBound(UInt(raw.count))))
        var sequence: UInt32 = 0

        var transparency: Range<UInt64>?
        func writeChunk(_ type: String, _ payload: Data) throws {
            var chunk = Data()
            let numbered = type == "fcTL" || type == "fdAT"
            chunk.appendWord(UInt32(payload.count + (numbered ? 4 : 0)))
            chunk.append(contentsOf: type.utf8)
            if numbered {
                chunk.appendWord(sequence)
                sequence += 1
            }
            chunk.append(payload)
            let checksum = chunk.withUnsafeBytes { bytes in
                crc32(0, bytes.bindMemory(to: UInt8.self).baseAddress! + 4, UInt32(bytes.count - 4))
            }
            chunk.appendWord(UInt32(checksum))
            if type == "tRNS", key != nil {
                let start = try output.offset()
                transparency = start..<(start + UInt64(chunk.count))
            }
            try output.write(contentsOf: chunk)
        }

        func compress(_ bytes: [UInt8], length: Int, beating limit: Int) throws -> Data? {
            try Task.checkCancellation()
            var size = UInt(compressed.count)
            guard compress2(&compressed, &size, bytes, UInt(length), Int32(settings.compression.pngLevel)) == Z_OK else {
                throw LoopsmithError.encoding("Could not compress the PNG frame data")
            }
            return size < limit ? Data(compressed.prefix(Int(size))) : nil
        }

        var framesWritten = 0
        var previous = [UInt8]()
        var control: Data?
        var savings = 0
        try output.write(contentsOf: data.prefix(8))
        try await walk(data) { type, payload in
            switch type {
            case "fcTL":
                control = payload
            case "IDAT", "fdAT":
                let length = try inflateFrame(payload, into: &raw)
                var best = try compress(raw, length: length, beating: payload.count) ?? payload
                if let delta, let original = control {
                    var frame = original
                    try delta.unfilter(&raw, length: length)
                    if !previous.isEmpty {
                        let region = delta.changes(raw, from: previous)
                        let area = region.width * region.height
                        func consider(_ transparent: UInt8?) throws {
                            let lines = delta.scanlines(region, pixels: raw, previous: previous, transparent: transparent)
                            if let smaller = try compress(lines, length: lines.count, beating: best.count) {
                                best = smaller
                                frame = Data()
                                for value in [region.width, region.height, region.x, region.y] {
                                    frame.appendWord(UInt32(value))
                                }
                                frame.append(original[16..<20]) // original delay numerator and denominator
                                frame.append(contentsOf: [0, transparent == nil ? 0 : 1])
                            }
                        }
                        if area < delta.width * delta.height { try consider(nil) }
                        if let key, region.changed > 0, region.changed < area {
                            let opaqueSize = best.count
                            try consider(key)
                            savings += opaqueSize - best.count
                        }
                    }
                    // Rotate the buffers so the next inflate never copies the previous frame.
                    if previous.isEmpty { previous = [UInt8](repeating: 0, count: raw.count) }
                    swap(&previous, &raw)
                    control = frame
                }
                if let control { try writeChunk("fcTL", control) }
                control = nil
                try writeChunk(type, best)
                framesWritten += 1
                await progress(framesWritten)
            default:
                try writeChunk(type, payload)
                if type == "PLTE", delta?.channels == 1, let key {
                    var alpha = Data(repeating: 255, count: Int(key))
                    alpha.append(0)
                    try writeChunk("tRNS", alpha)
                } else if type == "IHDR", delta?.channels == 3, let key {
                    try writeChunk("tRNS", Data([0, 0, 0, 0, 0, key]))
                }
            }
        }
        // When no frame used the key, close the gap without recompressing the animation.
        if savings == 0, let transparency {
            var offset = transparency.lowerBound
            let gap = UInt64(transparency.count)
            let end = try output.offset() - gap
            while offset < end {
                try Task.checkCancellation()
                try output.seek(toOffset: offset + gap)
                guard let block = try output.read(upToCount: min(1 << 20, Int(end - offset))),
                      !block.isEmpty else { throw incomplete }
                try output.seek(toOffset: offset)
                try output.write(contentsOf: block)
                offset += UInt64(block.count)
            }
            try output.truncate(atOffset: end)
        }
        try output.close()
        return savings == 0 || savings >= (transparency?.count ?? 0)
    }
}

private extension Data {
    func word(_ index: Int) -> Int {
        self[index..<(index + 4)].reduce(0) { ($0 << 8) | Int($1) }
    }
    mutating func appendWord(_ value: UInt32) {
        Swift.withUnsafeBytes(of: value.bigEndian) { append(contentsOf: $0) }
    }
}
