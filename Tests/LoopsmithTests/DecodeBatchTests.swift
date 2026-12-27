import Testing
import os
@testable import LoopsmithCore

struct DecodeBatchTests {
    @Test func overlappingBatchesShareTheSourcePixelBudget() {
        let budget = 96 * 1024 * 1024
        for (stride, height, expected) in [(960 * 4, 540, 12), (1920 * 4, 1080, 5),
                                           (8192, 1080, 5), (3840 * 4, 2160, 1)] {
            let count = AnimationExporter.batchSize(bytesPerRow: stride, height: height, overlapping: true)
            #expect(count == expected)
            #expect((1 + 2 * count) * stride * height <= budget)
        }
    }

    private final class Batch: Sendable {
        let range: Range<Int>
        let live: OSAllocatedUnfairLock<Int>

        init(_ range: Range<Int>, live: OSAllocatedUnfairLock<Int>) {
            self.range = range
            self.live = live
            live.withLock { $0 += 1 }
        }

        deinit { live.withLock { $0 -= 1 } }
    }

    @Test(arguments: [false, true])
    func batchesAreReleasedAsTheyAreConsumed(overlapping: Bool) async throws {
        let live = OSAllocatedUnfairLock(initialState: 0)
        var consumed = [Int]()
        let end = try await AnimationExporter.processBatches(count: 47, size: 5, overlapping: overlapping) { range in
            let batch = Batch(range, live: live)
            #expect(live.withLock { $0 } <= (overlapping ? 2 : 1))
            return batch
        } consume: { position, batch in
            #expect(position == consumed.count)
            consumed.append(contentsOf: batch.range)
        }
        #expect(end == 47)
        #expect(consumed == Array(0..<47))
        #expect(live.withLock { $0 } == 0)
    }

    @Test func rejectedBatchStopsBeforeTheFirstUnencodedPosition() async throws {
        let requests = OSAllocatedUnfairLock(initialState: [Int]())
        var consumed = [Int]()
        let retry = try await AnimationExporter.processBatches(count: 40, size: 8, overlapping: true) { range in
            requests.withLock { $0.append(range.lowerBound) }
            return range.lowerBound == 16 ? nil : range
        } consume: { _, range in
            consumed.append(contentsOf: range)
        }
        #expect(retry == 16)
        #expect(consumed == Array(0..<16))
        #expect(requests.withLock { $0 } == [0, 8, 16])
    }

    @Test(arguments: [false, true])
    func cancellationAndEncoderErrorsReleaseInFlightDecode(encoderFails: Bool) async {
        struct EncodingFailure: Error {}
        let live = OSAllocatedUnfairLock(initialState: 0)
        let stopped = OSAllocatedUnfairLock(initialState: false)
        let task = Task {
            try await AnimationExporter.processBatches(count: 30, size: 10, overlapping: true) { range in
                let batch = Batch(range, live: live)
                if range.lowerBound > 0 {
                    defer { stopped.withLock { $0 = Task.isCancelled } }
                    try await Task.sleep(for: .seconds(10))
                }
                return batch
            } consume: { position, current in
                defer { withExtendedLifetime(current) {} }
                #expect(position == 0)
                let deadline = ContinuousClock.now + .seconds(3)
                while live.withLock({ $0 }) < 2 && ContinuousClock.now < deadline {
                    try await Task.sleep(for: .milliseconds(1))
                }
                try #require(live.withLock { $0 } == 2)
                if encoderFails { throw EncodingFailure() }
                withUnsafeCurrentTask { $0?.cancel() }
                try Task.checkCancellation()
            }
        }
        if encoderFails {
            await #expect(throws: EncodingFailure.self) { try await task.value }
        } else {
            await #expect(throws: CancellationError.self) { try await task.value }
        }
        #expect(stopped.withLock { $0 })
        #expect(live.withLock { $0 } == 0)
    }
}
