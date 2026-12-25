import Foundation

/// Ends the process of an extension that holds memory it cannot free, as soon as nobody uses it. The system
/// starts a new one for the next file.
final class IdleExit: @unchecked Sendable {
    /// Not `exit`: that would run destructors under the feet of threads that never end.
    static let shared = IdleExit(isWanted: { AppFormats.holdsLostMemory }, end: { _exit(0) })

    /// Something the process is needed for, until nobody has a reference to this. Keep it in the closures and
    /// objects that do the work: then none of them can be forgotten.
    final class Use: Sendable {
        private let owner: IdleExit

        fileprivate init(_ owner: IdleExit) {
            self.owner = owner
        }

        deinit { owner.finish() }
    }

    typealias Instant = ContinuousClock.Instant

    private let delay: Duration
    private let isWanted: @Sendable () -> Bool
    private let end: @Sendable () -> Void
    private let now: @Sendable () -> Instant
    private let queue = DispatchQueue(label: "local.plastilook.app.idle-exit")

    /// Guards the two properties below. Held while the process ends, so that no work can begin after the
    /// decision.
    private let lock = NSLock()
    private var uses = 0
    /// Grows with every beginning and end.
    private var changes = 0

    /// `end` is called if nothing was in use for `delay` and `isWanted` then. The last answer may still be on its
    /// way out in that time. Neither may use this object.
    ///
    /// The delay has to be short: the system stops an extension 0.1 to 0.3 s after its last answer, and lets it
    /// go on when there is a new request. A timer that is due by then runs before the request arrives here, and
    /// a process that ends at that moment leaves the request without an answer for a minute. So a timer that is
    /// late does nothing, and the next chance is after that request.
    init(
        delay: Duration = .milliseconds(50), isWanted: @escaping @Sendable () -> Bool,
        end: @escaping @Sendable () -> Void, now: @escaping @Sendable () -> Instant = { .now }
    ) {
        self.delay = delay
        self.isWanted = isWanted
        self.end = end
        self.now = now
    }

    func use() -> Use {
        lock.withLock {
            uses += 1
            changes += 1
        }
        return Use(self)
    }

    private func finish() {
        let moment: Int? = lock.withLock {
            uses -= 1
            changes += 1
            return uses == 0 ? changes : nil
        }
        guard let moment else { return }
        let latest = now() + delay * 2
        queue.asyncAfter(deadline: .now() + delay / .seconds(1)) { self.endIfIdle(since: moment, latest) }
    }

    private func endIfIdle(since moment: Int, _ latest: Instant) {
        lock.withLock {
            if uses == 0, changes == moment, now() <= latest, isWanted() { end() }
        }
    }
}
