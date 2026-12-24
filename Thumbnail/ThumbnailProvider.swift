import CoreGraphics
import Foundation
import os
import QuickLookThumbnailing
import StepCore

final class ThumbnailProvider: QLThumbnailProvider {
    private static let log = Logger(subsystem: "local.steplook.app.thumbnail", category: "thumbnail")
    /// Finder asks for many files at once. The kernel reads one file at a time anyway,
    /// and one model in memory is enough.
    private static let jobs = SerialJobs<CGImage>(timeLimit: 30)

    override func provideThumbnail(
        for request: QLFileThumbnailRequest,
        _ handler: @escaping (QLThumbnailReply?, (any Error)?) -> Void
    ) {
        let url = request.fileURL
        let size = request.maximumSize
        let scale = request.scale
        let completion = ReplyHandler(handler: handler)
        Self.jobs.submit { isAbandoned in
            Self.image(of: url, size: size, scale: scale, isCancelled: isAbandoned)
        } completion: { image in
            // Without a reply and an error Finder keeps the default icon.
            completion.handler(image.map { Self.reply(with: $0, size: size) }, nil)
        }
    }

    private static func image(
        of url: URL, size: CGSize, scale: CGFloat, isCancelled: @Sendable () -> Bool
    ) -> CGImage? {
        guard size.width > 0, size.height > 0, scale > 0 else { return nil }
        do {
            let model = try StepLoader.load(url, options: .thumbnail, isCancelled: isCancelled)
            if isCancelled() { throw StepError.cancelled }
            guard let image = ThumbnailRenderer.render(model, size: size, scale: scale) else {
                log.error("Rendering failed")
                return nil
            }
            return image
        } catch {
            log.notice("No thumbnail: \(String(describing: error), privacy: .public)")
            return nil
        }
    }

    private static func reply(with image: CGImage, size: CGSize) -> QLThumbnailReply {
        QLThumbnailReply(contextSize: size, drawing: { (context: CGContext) -> Bool in
            draw(image, in: context)
        })
    }

    /// Draws the image centered, as large as fits.
    private static func draw(_ image: CGImage, in context: CGContext) -> Bool {
        // The context is `scale` times larger than the requested size. Going through device space
        // gives the whole bitmap whether or not the scale is already in the context's matrix.
        let bounds = context.convertToUserSpace(
            CGRect(x: 0, y: 0, width: context.width, height: context.height))
        let width = CGFloat(image.width), height = CGFloat(image.height)
        guard width > 0, height > 0, bounds.width > 0, bounds.height > 0 else { return false }

        let factor = min(bounds.width / width, bounds.height / height)
        let fitted = CGSize(width: width * factor, height: height * factor)
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(
            x: bounds.midX - fitted.width / 2,
            y: bounds.midY - fitted.height / 2,
            width: fitted.width,
            height: fitted.height))
        return true
    }
}

/// The handler may be called on any thread, but its type does not say so.
private struct ReplyHandler: @unchecked Sendable {
    let handler: (QLThumbnailReply?, (any Error)?) -> Void
}

/// Runs jobs one at a time and answers every one of them exactly once, even if a job never returns.
///
/// A job that overruns the limit cannot be killed. It is answered with nil, and so are the waiting
/// jobs and all new ones until it returns: a second job next to it would only wait for the same
/// kernel lock and take more memory.
final class SerialJobs<Output>: @unchecked Sendable {
    /// `isAbandoned` becomes true at the time limit; the output is not needed after that.
    typealias Work = @Sendable (_ isAbandoned: @escaping @Sendable () -> Bool) -> Output?
    typealias Completion = @Sendable (Output?) -> Void

    private let timeLimit: TimeInterval
    /// Separate from the threads that do the work, so that a stuck job cannot hold the timer.
    private let timer = DispatchQueue(label: "local.steplook.app.thumbnail.timer", qos: .userInitiated)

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
        timer.asyncAfter(deadline: .now() + timeLimit) { self.expire(job) }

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
