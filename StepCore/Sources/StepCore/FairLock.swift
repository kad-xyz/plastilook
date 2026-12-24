import Foundation

/// A lock that is given to the waiting threads in the order they asked for it. `NSLock` picks any.
/// Each thread says how large its work is, so that large work can give way to small.
final class FairLock: @unchecked Sendable {
    private let condition = NSCondition()
    /// The first ticket holds the lock, the others wait.
    private var tickets: [(id: Int, size: UInt64)] = []
    private var nextID = 0

    /// Waits for the lock. `isCancelled` is polled at the start and while waiting;
    /// once it returns true, the result is false and the lock is not taken.
    @discardableResult
    func lock(size: UInt64 = 0, unless isCancelled: () -> Bool = { false }) -> Bool {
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

    func unlock() {
        condition.lock()
        tickets.removeFirst()
        condition.broadcast()
        condition.unlock()
    }

    /// For the thread that holds the lock: someone waits with work at least four times smaller.
    var shouldGiveWay: Bool {
        condition.lock()
        defer { condition.unlock() }
        guard let holder = tickets.first else { return false }
        return tickets.dropFirst().contains { $0.size <= holder.size / 4 }
    }
}
