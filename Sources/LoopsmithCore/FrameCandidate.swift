import Dispatch
import os

/// A frame's alternatives are independent until the writer selects the smallest payload.
enum FrameCandidate: Sendable {
    case full, rectangle, transparent

    // Budget extra workers per export. Allow one input, up to four input lengths
    // for compressed output and allocation growth, plus dictionary/zlib workspace.
    static func canParallelize(frameBytes: Int, candidates: Int) -> Bool {
        guard frameBytes > 0, candidates == 2 || candidates == 3 else { return false }
        let allowance = (16 * 1024 * 1024) / (candidates - 1)
        return frameBytes <= (allowance - 512 * 1024) / 5
    }

    static func best<Bytes: Collection & Sendable>(
        frameBytes: Int, rectangle: Bool, transparent: Bool, transparencyCost: Int = 0,
        allowParallel: Bool = true, encode: @Sendable (Self) throws -> Bytes
    ) throws -> (kind: Self, bytes: Bytes) {
        try Task.checkCancellation()
        var choices: [Self] = [.full]
        if rectangle { choices.append(.rectangle) }
        if transparent { choices.append(.transparent) }

        // Lock only to publish each result. Dispatch workers don't inherit the
        // caller's cancellation state, so check it again after they join.
        let results: [Self: Result<Bytes, Error>]
        if allowParallel && canParallelize(frameBytes: frameBytes, candidates: choices.count) {
            let completed = OSAllocatedUnfairLock(initialState: [Self: Result<Bytes, Error>]())
            DispatchQueue.concurrentPerform(iterations: choices.count) { [choices] i in
                let kind = choices[i]
                let result = Result { try encode(kind) }
                completed.withLock { $0[kind] = result }
            }
            results = completed.withLock { $0 }
        } else {
            results = [:]
        }

        // In serial mode, encode on demand and retain only the winning payload.
        func payload(_ kind: Self) throws -> Bytes {
            try Task.checkCancellation()
            return try results[kind]?.get() ?? encode(kind)
        }
        var winner = (kind: Self.full, bytes: try payload(.full))
        for kind in choices.dropFirst() {
            let bytes = try payload(kind)
            let cost = bytes.count + (kind == .transparent ? transparencyCost : 0)
            if cost < winner.bytes.count { winner = (kind, bytes) }
        }
        try Task.checkCancellation()
        return winner
    }
}
