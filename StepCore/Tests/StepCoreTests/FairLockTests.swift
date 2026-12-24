import XCTest
@testable import StepCore

final class FairLockTests: XCTestCase {
    /// Quick Look reads a neighbor of the shown file ahead; it must not overtake the shown one.
    func testWaitersGetTheLockInOrder() {
        let lock = FairLock()
        lock.lock()
        let order = Order()
        let done = expectation(description: "all had the lock")
        done.expectedFulfillmentCount = 6
        for number in 0..<6 {
            let queued = expectation(description: "\(number) waits")
            queued.assertForOverFulfill = false
            Thread.detachNewThread {
                lock.lock(unless: { queued.fulfill(); return false })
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
        lock.lock()
        XCTAssertFalse(lock.lock(unless: { true }))
        lock.unlock()
        XCTAssertTrue(lock.lock(unless: { false }))
        lock.unlock()
    }

    func testGivesWayOnlyToMuchSmallerWork() {
        XCTAssertFalse(givesWay(100, to: 100))
        XCTAssertFalse(givesWay(100, to: 26))
        XCTAssertTrue(givesWay(100, to: 25))
        XCTAssertFalse(givesWay(25, to: 100))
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
