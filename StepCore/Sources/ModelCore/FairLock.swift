import Foundation

/// A lock that is given to the waiting threads in the order they asked for it. `NSLock` picks any.
/// Each thread says how large its work is, so that large work can give way to small.
package final class FairLock: @unchecked Sendable {
    private let condition = NSCondition()
    /// Seconds on a clock that never goes back. Called with `condition` locked.
    private let now: @Sendable () -> TimeInterval
    /// The first ticket holds the lock, the others wait.
    private var tickets: [(id: Int, size: UInt64)] = [] {
        didSet { if tickets.isEmpty { idleSince = now() } }
    }
    private var nextID = 0
    /// When the last ticket was gone; means nothing while there are tickets.
    private var idleSince = -TimeInterval.infinity

    package init(now: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.now = now
    }

    /// Waits for the lock. `isCancelled` is polled at the start and while waiting;
    /// once it returns true, the result is false and the lock is not taken.
    @discardableResult
    package func lock(size: UInt64, unless isCancelled: () -> Bool = { false }) -> Bool {
        condition.lock()
        defer { condition.unlock() }
        let id = nextID
        nextID += 1
        tickets.append((id, size))
        repeat {
            condition.unlock()
            let cancelled = isCancelled()
            condition.lock()
            if cancelled {
                tickets.removeAll { $0.id == id }
                condition.broadcast()
                return false
            }
            if tickets.first?.id != id {
                _ = condition.wait(until: Date(timeIntervalSinceNow: 0.05))
            }
        } while tickets.first?.id != id
        return true
    }

    package func unlock() {
        condition.lock()
        tickets.removeFirst()
        condition.broadcast()
        condition.unlock()
    }

    /// Waits, without a place in the queue, until nobody has held the lock or waited for it
    /// for `period` seconds. `isCancelled` is polled as in `lock`; false means it returned true.
    package func waitUntilIdle(for period: TimeInterval, unless isCancelled: () -> Bool) -> Bool {
        while true {
            if isCancelled() { return false }
            condition.lock()
            defer { condition.unlock() }
            if tickets.isEmpty, now() - idleSince >= period { return true }
            _ = condition.wait(until: Date(timeIntervalSinceNow: 0.05))
        }
    }

    /// For the thread that holds the lock: someone waits with work at least four times smaller.
    package var shouldGiveWay: Bool {
        condition.lock()
        defer { condition.unlock() }
        guard let holder = tickets.first else { return false }
        return tickets.dropFirst().contains { $0.size <= holder.size / 4 }
    }
}
