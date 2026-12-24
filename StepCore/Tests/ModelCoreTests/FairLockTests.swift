import XCTest
@testable import ModelCore

final class FairLockTests: XCTestCase {
    /// Quick Look reads a neighbor of the shown file ahead; it must not overtake the shown one.
    func testWaitersGetTheLockInOrder() {
        let lock = FairLock()
        lock.lock(size: 1)
        let order = Order()
        let done = expectation(description: "all had the lock")
        done.expectedFulfillmentCount = 6
        for number in 0..<6 {
            let queued = expectation(description: "\(number) waits")
            queued.assertForOverFulfill = false
            Thread.detachNewThread {
                lock.lock(size: 1, unless: { queued.fulfill(); return false })
                order.add(number)
                lock.unlock()
                done.fulfill()
            }
            wait(for: [queued], timeout: 5)
        }
        lock.unlock()
        wait(for: [done], timeout: 5)
        XCTAssertEqual(order.values, [0, 1, 2, 3, 4, 5])
    }

    func testCancelledWaiterLeavesTheQueue() {
        let lock = FairLock()
        lock.lock(size: 1)
        XCTAssertFalse(lock.lock(size: 1, unless: { true }))
        lock.unlock()
        XCTAssertTrue(lock.lock(size: 1, unless: { false }))
        lock.unlock()
    }

    func testGivesWayOnlyToMuchSmallerWork() {
        XCTAssertFalse(givesWay(100, to: 100))
        XCTAssertFalse(givesWay(100, to: 26))
        XCTAssertTrue(givesWay(100, to: 25))
        XCTAssertFalse(givesWay(25, to: 100))
    }

    func testWaitsForAWholeQuietPeriod() {
        let clock = TestClock()
        let lock = FairLock(now: { clock.time })
        lock.lock(size: 1)
        var polls = 0
        let idle = lock.waitUntilIdle(for: 3) {
            polls += 1
            switch polls {
            case 1: clock.time = 10   // still held
            case 2: lock.unlock()
            case 3: clock.time = 12
            case 4:                   // a read too short to be seen by the polling
                lock.lock(size: 1)
                lock.unlock()
            case 5: clock.time = 14   // 4 s after the first read, 2 s after the second
            case 6: clock.time = 15
            default: return true      // too late: do not hang
            }
            return false
        }
        XCTAssertTrue(idle)
        XCTAssertEqual(polls, 6)
    }

    private func givesWay(_ holder: UInt64, to waiter: UInt64) -> Bool {
        let lock = FairLock()
        lock.lock(size: holder)
        XCTAssertFalse(lock.shouldGiveWay)
        var result = false
        lock.lock(size: waiter, unless: { result = lock.shouldGiveWay; return true })
        lock.unlock()
        return result
    }
}

private final class Order: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [Int] = []
    var values: [Int] { lock.withLock { stored } }
    func add(_ value: Int) { lock.withLock { stored.append(value) } }
}
