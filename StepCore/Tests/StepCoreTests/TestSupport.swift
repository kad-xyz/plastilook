import XCTest
@testable import StepCore

/// Polls may come from several threads.
final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    var value: Int { lock.withLock { count } }

    @discardableResult
    func next() -> Int { lock.withLock { count += 1; return count } }
}

/// Stands still until the test moves it.
final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: TimeInterval = 0

    var time: TimeInterval {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

/// Returns when another thread waits for the lock. That thread takes it, lets it go
/// and signals `done`.
func enqueue(on lock: FairLock, size: UInt64, done: DispatchSemaphore? = nil) {
    let queued = DispatchSemaphore(value: 0)
    let polls = Counter()
    Thread.detachNewThread {
        lock.lock(size: size, unless: {
            if polls.next() == 1 { queued.signal() }
            return false
        })
        lock.unlock()
        done?.signal()
    }
    XCTAssertEqual(queued.wait(timeout: .now() + 5), .success)
}
