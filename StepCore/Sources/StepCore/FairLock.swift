import Foundation

/// A lock that is given to the waiting threads in the order they asked for it. `NSLock` picks any.
final class FairLock: @unchecked Sendable {
    private let condition = NSCondition()
    /// The first ticket holds the lock, the others wait.
    private var tickets: [Int] = []
    private var nextTicket = 0

    /// Waits for the lock. `isCancelled` is polled at the start and while waiting;
    /// once it returns true, the result is false and the lock is not taken.
    @discardableResult
    func lock(unless isCancelled: () -> Bool = { false }) -> Bool {
        condition.lock()
        defer { condition.unlock() }
        let ticket = nextTicket
        nextTicket += 1
        tickets.append(ticket)
        repeat {
            condition.unlock()
            let cancelled = isCancelled()
            condition.lock()
            if cancelled {
                tickets.removeAll { $0 == ticket }
                condition.broadcast()
                return false
            }
            if tickets.first != ticket {
                _ = condition.wait(until: Date(timeIntervalSinceNow: 0.05))
            }
        } while tickets.first != ticket
        return true
    }

    func unlock() {
        condition.lock()
        tickets.removeFirst()
        condition.broadcast()
        condition.unlock()
    }
}
