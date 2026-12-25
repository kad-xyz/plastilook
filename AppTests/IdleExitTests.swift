import ModelCore
import QuickLookThumbnailing
import XCTest

/// `IdleExit.swift` and `ThumbnailProvider.swift` are compiled into this bundle, see project.yml.
///
/// `IdleExit.shared` is real here too: it ends the process of the tests, with status 0, if a DWG conversion was
/// abandoned in it. Never convert a file here that can lose memory, nor give `shared` to what does.
final class IdleExitTests: XCTestCase {
    private let delay = 0.1

    private func make(isWanted: Bool = true) -> (exit: IdleExit, ends: Count, wanted: Count) {
        let (ends, wanted) = (Count(), Count())
        if isWanted { wanted.add() }
        return (IdleExit(delay: .seconds(delay), isWanted: { wanted.value > 0 }, end: { ends.add() }), ends, wanted)
    }

    private func wait(_ delays: Double) { Thread.sleep(forTimeInterval: delay * delays) }

    func testEndsOnceAfterTheLastUse() {
        let (exit, ends, _) = make()
        var first: IdleExit.Use? = exit.use()
        var second: IdleExit.Use? = exit.use()
        withExtendedLifetime(first) { first = nil }
        wait(3)
        XCTAssertEqual(ends.value, 0)
        withExtendedLifetime(second) { second = nil }
        XCTAssertEqual(ends.value, 0, "the answer needs time to get out")
        wait(3)
        XCTAssertEqual(ends.value, 1)
    }

    func testStaysIfNothingIsLost() {
        let (exit, ends, wanted) = make(isWanted: false)
        _ = exit.use()
        wait(3)
        XCTAssertEqual(ends.value, 0)
        // Lost during a later use.
        var use: IdleExit.Use? = exit.use()
        wanted.add()
        wait(3)
        XCTAssertEqual(ends.value, 0)
        withExtendedLifetime(use) { use = nil }
        wait(3)
        XCTAssertEqual(ends.value, 1)
    }

    func testUnusedProcessStays() {
        let (exit, ends, _) = make()
        wait(3)
        withExtendedLifetime(exit) { XCTAssertEqual(ends.value, 0) }
    }

    /// Work that begins in the delay keeps the process, also if it is over before the first delay is.
    func testNewUseStartsTheDelayAgain() {
        let exit: IdleExit, ends: Count
        (exit, ends, _) = make()
        let start = ContinuousClock.now
        while ContinuousClock.now - start < .seconds(delay * 5) {
            _ = exit.use()
            Thread.sleep(forTimeInterval: delay / 20)
        }
        XCTAssertEqual(ends.value, 0)
        wait(3)
        XCTAssertEqual(ends.value, 1)
    }

    /// A request that comes at the moment of the decision gets nowhere: the process ends under the lock.
    func testNothingBeginsAfterTheDecision() {
        let (deciding, decided, begun) = (DispatchSemaphore(value: 0), DispatchSemaphore(value: 0), Count())
        let exit = IdleExit(delay: .milliseconds(10), isWanted: { true }, end: {
            deciding.signal()
            decided.wait()
        })
        _ = exit.use()
        deciding.wait()
        let done = expectation(description: "begun")
        Thread.detachNewThread {
            let use = exit.use()
            begun.add()
            done.fulfill()
            // Not the end of another use while `decided` is waited for.
            withExtendedLifetime(use) { Thread.sleep(forTimeInterval: 0.5) }
        }
        wait(2)
        XCTAssertEqual(begun.value, 0)
        decided.signal()
        wait(for: [done], timeout: 5)
        decided.signal()
    }

    /// The system had stopped the process, and lets it go on for a new request.
    func testLateTimerDoesNothing() {
        let (ends, stopped) = (Count(), Count())
        let exit = IdleExit(delay: .seconds(delay), isWanted: { true }, end: { ends.add() }, now: {
            .now + .seconds(60 * stopped.value)
        })
        _ = exit.use()
        stopped.add()
        wait(3)
        XCTAssertEqual(ends.value, 0)
        // The next chance.
        _ = exit.use()
        wait(3)
        XCTAssertEqual(ends.value, 1)
    }

    func testUsesOfManyThreadsAreCounted() {
        let (exit, ends, _) = make()
        let last = exit.use()
        DispatchQueue.concurrentPerform(iterations: 1000) { _ in _ = exit.use() }
        wait(3)
        withExtendedLifetime(last) { XCTAssertEqual(ends.value, 0) }
    }

    /// A job over its time limit is answered, but still runs. Closures as in `ThumbnailProvider`.
    func testOverrunJobKeepsTheProcess() {
        let (exit, ends, _) = make()
        let jobs = SerialJobs<Int>(timeLimit: delay)
        let release = DispatchSemaphore(value: 0)
        let answered = expectation(description: "answered")
        do {
            let use = exit.use()
            jobs.submit { _ in
                withExtendedLifetime(use) { release.wait() }
                return nil
            } completion: { _ in withExtendedLifetime(use) { answered.fulfill() } }
        }
        wait(for: [answered], timeout: 5)
        wait(3)
        XCTAssertEqual(ends.value, 0)
        release.signal()
        wait(5)
        XCTAssertEqual(ends.value, 1)
    }

    /// Not only when the time limit of the job is over.
    func testFinishedJobDoesNotKeepTheProcess() {
        let (exit, ends, _) = make()
        let jobs = SerialJobs<Int>(timeLimit: 60)
        do {
            let use = exit.use()
            jobs.submit { _ in withExtendedLifetime(use) { 1 } } completion: { _ in withExtendedLifetime(use) {} }
        }
        wait(5)
        XCTAssertEqual(ends.value, 1)
    }

    /// A format that is switched off, or of no interest.
    func testRequestWithoutAFormatIsCountedUntilItsAnswer() {
        let (exit, ends, _) = make()
        let answers = Count()
        let isSwitchedOff = { [self] (_: URL) -> ModelFormat? in
            wait(3)
            return nil
        }
        ThumbnailProvider.provide(
            exit.use(), URL(fileURLWithPath: "/a.dwg"), size: CGSize(width: 64, height: 64), scale: 1,
            format: isSwitchedOff
        ) { [self] reply, error in
            XCTAssertNil(reply)
            XCTAssertNil(error)
            wait(3)
            XCTAssertEqual(ends.value, 0)
            answers.add()
        }
        XCTAssertEqual(answers.value, 1)
        XCTAssertEqual(ends.value, 0)
        wait(3)
        XCTAssertEqual(ends.value, 1)
    }

    /// The system draws after the handler has returned.
    func testReplyThatIsNotDrawnYetKeepsTheProcess() throws {
        let (exit, ends, _) = make()
        let url = try XCTUnwrap(
            Bundle(for: Self.self).url(forResource: "box", withExtension: "step", subdirectory: "Fixtures"))
        let answered = expectation(description: "answered")
        nonisolated(unsafe) var reply: QLThumbnailReply?
        ThumbnailProvider.provide(
            exit.use(), url, size: CGSize(width: 64, height: 64), scale: 1, format: { _ in .step }
        ) { given, _ in
            reply = given
            answered.fulfill()
        }
        wait(for: [answered], timeout: 30)
        wait(5)
        XCTAssertNotNil(reply)
        XCTAssertEqual(ends.value, 0)
        reply = nil
        wait(5)
        XCTAssertEqual(ends.value, 1)
    }

    /// The view is gone, but its file is still being read.
    @MainActor
    func testCancelledLoadKeepsTheProcess() {
        let (exit, ends, _) = make()
        let (began, release) = (DispatchSemaphore(value: 0), DispatchSemaphore(value: 0))
        var loader: PreviewLoader? = PreviewLoader(idleExit: exit) { _, _ in
            began.signal()
            release.wait()
            return .failure(.cancelled)
        }
        loader?.load(URL(fileURLWithPath: "/a.dwg")) { _ in }
        began.wait()
        loader = nil
        wait(3)
        XCTAssertEqual(ends.value, 0)
        release.signal()
        wait(5)
        XCTAssertEqual(ends.value, 1)
    }

    private final class Count: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0

        var value: Int { lock.withLock { count } }

        func add() { lock.withLock { count += 1 } }
    }
}
