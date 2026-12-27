import Testing
import os
@testable import LoopsmithCore

struct FrameCandidateTests {
    @Test func extraWorkersShareOneMemoryBudget() {
        let hd = 1920 * 1080
        #expect(!FrameCandidate.canParallelize(frameBytes: hd, candidates: 1))
        #expect(FrameCandidate.canParallelize(frameBytes: hd, candidates: 2))
        #expect(!FrameCandidate.canParallelize(frameBytes: hd, candidates: 3))
        #expect(FrameCandidate.canParallelize(frameBytes: 960 * 540, candidates: 3))
        #expect(!FrameCandidate.canParallelize(frameBytes: Int.max, candidates: 2))
        for count in [2, 3] {
            let limit = (16 * 1024 * 1024 / (count - 1) - 512 * 1024) / 5
            #expect(FrameCandidate.canParallelize(frameBytes: limit, candidates: count))
            #expect(!FrameCandidate.canParallelize(frameBytes: limit + 1, candidates: count))
        }
    }

    @Test(arguments: [4096, 4096 * 4096])
    func candidateOrderAndTransparencyCostAreStable(frameBytes: Int) throws {
        let tie = try FrameCandidate.best(frameBytes: frameBytes, rectangle: true, transparent: true) { kind in
            [kind == .full ? 1 : 2]
        }
        #expect(tie.kind == .full)
        #expect(tie.bytes == [1])
        for overhead in [0, 13] {
            let result = try FrameCandidate.best(frameBytes: frameBytes, rectangle: true, transparent: true,
                                                 transparencyCost: overhead) { kind in
                switch kind {
                case .full: return [UInt8](repeating: 1, count: 40)
                case .rectangle: return [UInt8](repeating: 2, count: 20)
                case .transparent: return [UInt8](repeating: 3, count: 7)
                }
            }
            #expect(result.kind == (overhead == 0 ? .transparent : .rectangle))
        }
    }

    @Test(arguments: [false, true])
    func onlyEligibleCandidatesRunOnce(allowParallel: Bool) throws {
        for delta in [FrameCandidate.rectangle, .transparent] {
            let calls = OSAllocatedUnfairLock(initialState: [FrameCandidate]())
            let result = try FrameCandidate.best(
                frameBytes: 4096, rectangle: delta == .rectangle, transparent: delta == .transparent,
                allowParallel: allowParallel
            ) { kind in
                calls.withLock { $0.append(kind) }
                return kind == .full ? [1, 2] : [3]
            }
            let recorded = calls.withLock { $0 }
            #expect(recorded.count == 2)
            #expect(Set(recorded) == Set([FrameCandidate.full, delta]))
            #expect(result.kind == delta)
            #expect(result.bytes == [3])
        }
    }

    @Test func cancelledTaskNeverStartsCompression() async {
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            _ = try FrameCandidate.best(frameBytes: 1024, rectangle: true, transparent: true) { _ in
                Issue.record("Unexpected compression after cancellation")
                return [UInt8]()
            }
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @Test(arguments: [4096, 4096 * 4096])
    func cancellationDuringCompressionDiscardsResults(frameBytes: Int) async {
        // Publish the task handle under the lock before the full candidate can cancel it.
        let owner = OSAllocatedUnfairLock<Task<Void, Error>?>(initialState: nil)
        let finished = OSAllocatedUnfairLock(initialState: 0)
        let task = owner.withLock { slot in
            let task = Task<Void, Error> {
                _ = try FrameCandidate.best(frameBytes: frameBytes, rectangle: true, transparent: true) { kind in
                    if kind == .full {
                        let task = owner.withLock { $0 }
                        task?.cancel()
                    }
                    finished.withLock { $0 += 1 }
                    return [UInt8(0)]
                }
            }
            slot = task
            return task
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        // Parallel work joins before returning. Serial work stops before candidate two.
        #expect(finished.withLock { $0 } == (frameBytes == 4096 ? 3 : 1))
    }

    @Test func workerFailureCannotSelectAnotherPayload() {
        struct Failure: Error {}
        #expect(throws: Failure.self) {
            _ = try FrameCandidate.best(frameBytes: 4096, rectangle: true, transparent: true) { kind in
                if kind == .rectangle { throw Failure() }
                return [UInt8(1)]
            }
        }
    }
}
