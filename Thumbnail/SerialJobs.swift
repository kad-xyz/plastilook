import Foundation
import os

/// Runs jobs one at a time and answers every one of them exactly once, even if a job never returns.
///
/// A job that overruns the limit cannot be killed. It is answered with nil, and so are the waiting
/// jobs and all new ones until it returns: a second job next to it would only wait for the same
/// kernel lock and take more memory.
final class SerialJobs<Output>: @unchecked Sendable {
    /// `isAbandoned` becomes true at the time limit; the output is not needed after that.
    typealias Work = @Sendable (_ isAbandoned: @escaping @Sendable () -> Bool) -> Output?
    typealias Completion = @Sendable (Output?) -> Void

    private let log = Logger(subsystem: "local.plastilook.app.thumbnail", category: "jobs")
    private let timeLimit: TimeInterval
    /// Separate from the threads that do the work, so that a stuck job cannot hold the timer.
    private let timer = DispatchQueue(label: "local.plastilook.app.thumbnail.timer", qos: .userInitiated)

    /// Guards the three properties below. Never held while a job or a completion runs.
    private let lock = NSLock()
    private var running: Job?
    private var isOverrun = false
    private var waiting: [Job] = []

    /// `timeLimit` is in seconds, for one job, counted from its start and not from `submit`.
    init(timeLimit: TimeInterval) {
        self.timeLimit = timeLimit
    }

    /// `completion` is called once, on any thread, possibly before `submit` returns.
    func submit(_ work: @escaping Work, completion: @escaping Completion) {
        let job = Job(work: work, completion: completion)
        lock.lock()
        if isOverrun {
            lock.unlock()
            job.answer(nil)
        } else if running != nil {
            waiting.append(job)
            lock.unlock()
        } else {
            running = job
            lock.unlock()
            start(job)
        }
    }

    /// `job` must already be `running`.
    private func start(_ job: Job) {
        // Weak: what a job holds must not outlive it until the limit. While it runs, `running` keeps it.
        timer.asyncAfter(deadline: .now() + timeLimit) { [weak job] in
            if let job { self.expire(job) }
        }

        // The work blocks for seconds, which the shared pools are not meant for. The default
        // 512 KB stack of a secondary thread may also be small for the kernel.
        let thread = Thread {
            let output = autoreleasepool { job.work({ job.isAnswered }) }
            self.finish(job, output)
        }
        thread.stackSize = 8 << 20
        thread.qualityOfService = .userInitiated
        thread.start()
    }

    private func expire(_ job: Job) {
        lock.lock()
        guard running === job else {
            lock.unlock()
            return
        }
        isOverrun = true
        let dropped = waiting
        waiting = []
        lock.unlock()

        log.error("Job hit the \(self.timeLimit, privacy: .public) s limit, dropped \(dropped.count, privacy: .public) waiting")
        job.answer(nil)
        for other in dropped { other.answer(nil) }
    }

    private func finish(_ job: Job, _ output: Output?) {
        lock.lock()
        isOverrun = false
        let next = waiting.isEmpty ? nil : waiting.removeFirst()
        running = next
        lock.unlock()

        if let next { start(next) }
        // Does nothing if the time limit has already answered.
        job.answer(output)
    }

    private final class Job: @unchecked Sendable {
        let work: Work
        private let lock = NSLock()
        /// nil once the job is answered.
        private var completion: Completion?

        init(work: @escaping Work, completion: @escaping Completion) {
            self.work = work
            self.completion = completion
        }

        var isAnswered: Bool {
            lock.lock()
            defer { lock.unlock() }
            return completion == nil
        }

        /// Only the first call has an effect.
        func answer(_ output: Output?) {
            lock.lock()
            let completion = self.completion
            self.completion = nil
            lock.unlock()
            completion?(output)
        }
    }
}
