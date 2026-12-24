import XCTest
import ModelCore
@testable import StepFormat

/// How loads share the kernel, without the kernel.
final class TakeTurnTests: XCTestCase {
    func testInterruptionsAreLimited() throws {
        let lock = FairLock()
        let limit = StepLoader.maxInterruptions
        var reads = 0
        try StepLoader.takeTurn(on: lock, size: 100, quietPeriod: 0, isCancelled: { false }) { shouldStop in
            reads += 1
            if reads > limit + 1 { return }   // one too many: do not go on forever
            enqueue(on: lock, size: 1)
            if shouldStop() { throw ModelError.cancelled }
        }
        XCTAssertEqual(reads, limit + 1)
    }

    func testInterruptedReadStartsAgainAfterQuietPeriod() throws {
        let clock = TestClock()
        let lock = FairLock(now: { clock.time })
        let reads = Counter(), interruptions = Counter(), polls = Counter()
        let smallDone = DispatchSemaphore(value: 0)
        var restartedAt: TimeInterval?
        try StepLoader.takeTurn(on: lock, size: 100, quietPeriod: 5, isCancelled: {
            guard interruptions.value == 1 else { return false }
            let poll = polls.next()
            if poll == 5 {
                XCTAssertEqual(smallDone.wait(timeout: .now() + 5), .success)
                XCTAssertEqual(reads.value, 1)
                clock.time = 5
            }
            return poll > 100   // do not hang
        }, read: { shouldStop in
            guard reads.next() == 1 else {
                restartedAt = clock.time
                return
            }
            enqueue(on: lock, size: 1, done: smallDone)
            XCTAssertTrue(shouldStop())
            interruptions.next()
            throw ModelError.cancelled
        })
        XCTAssertEqual(reads.value, 2)
        XCTAssertEqual(restartedAt, 5, "started again before the quiet period was over")
    }

    func testCancelledDuringQuietPeriod() {
        let clock = TestClock()   // stands still: the period never ends
        let lock = FairLock(now: { clock.time })
        let reads = Counter(), interruptions = Counter(), polls = Counter()
        let smallDone = DispatchSemaphore(value: 0)
        XCTAssertThrowsError(try StepLoader.takeTurn(on: lock, size: 100, quietPeriod: 5, isCancelled: {
            guard interruptions.value == 1, polls.next() == 4 else { return false }
            XCTAssertEqual(smallDone.wait(timeout: .now() + 5), .success)
            return true
        }, read: { shouldStop in
            guard reads.next() == 1 else { return }
            enqueue(on: lock, size: 1, done: smallDone)
            XCTAssertTrue(shouldStop())
            interruptions.next()
            throw ModelError.cancelled
        })) { XCTAssertEqual($0 as? ModelError, .cancelled) }
        XCTAssertEqual(reads.value, 1)
        XCTAssertEqual(polls.value, 4)
    }

    /// The queue is: a large file being read, another large one, a small one.
    func testLargeReadDoesNotStartWhileSmallOneWaits() {
        let lock = FairLock()
        lock.lock(size: 100)
        let queued = DispatchSemaphore(value: 0), smallDone = DispatchSemaphore(value: 0)
        let largeDone = DispatchSemaphore(value: 0)
        let polls = Counter()
        Thread.detachNewThread {
            try? StepLoader.takeTurn(on: lock, size: 100, quietPeriod: 0, isCancelled: {
                // The first poll is made by a load that is already in the queue.
                if polls.next() == 1 { queued.signal() }
                return false
            }, read: { _ in
                // Possible only if the small file has had the lock before.
                XCTAssertEqual(smallDone.wait(timeout: .now() + 2), .success)
            })
            largeDone.signal()
        }
        XCTAssertEqual(queued.wait(timeout: .now() + 5), .success)
        enqueue(on: lock, size: 1, done: smallDone)
        lock.unlock()
        XCTAssertEqual(largeDone.wait(timeout: .now() + 10), .success)
    }
}
