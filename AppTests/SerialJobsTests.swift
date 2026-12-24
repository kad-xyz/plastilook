import XCTest

/// `SerialJobs.swift` is compiled into this bundle, see project.yml.
final class SerialJobsTests: XCTestCase {
    private let limit = 0.1

    func testSuccessDeliversOnce() {
        let jobs = SerialJobs<Int>(timeLimit: limit)
        let answers = Answers()
        jobs.submit { _ in 7 } completion: { answers.add($0) }
        XCTAssertTrue(answers.wait(for: 1))
        // The timer of the finished job fires in the meantime.
        Thread.sleep(forTimeInterval: limit * 2)
        XCTAssertEqual(answers.values, [7])
    }

    func testJobsRunOneAtATimeInOrder() {
        let jobs = SerialJobs<Int>(timeLimit: 5)
        let answers = Answers()
        let order = Answers()
        let active = Counter()
        for number in 0..<5 {
            jobs.submit { _ in
                let running = active.change(by: 1)
                order.add(number)
                Thread.sleep(forTimeInterval: 0.01)
                _ = active.change(by: -1)
                return running == 1 ? number : -1
            } completion: { answers.add($0) }
        }
        XCTAssertTrue(answers.wait(for: 5))
        XCTAssertEqual(order.values, [0, 1, 2, 3, 4])
        // Answers may come in any order, the jobs themselves may not overlap.
        XCTAssertEqual(answers.values.compactMap { $0 }.sorted(), [0, 1, 2, 3, 4])
    }

    func testOverrunIsAnsweredAtTheLimitAndItsLateResultIsDropped() {
        let jobs = SerialJobs<Int>(timeLimit: limit)
        let answers = Answers()
        let release = Answers()
        let abandoned = Answers()
        let returned = Answers()
        let start = Date()
        jobs.submit { isAbandoned in
            abandoned.add(isAbandoned() ? 1 : 0)
            release.poll()
            abandoned.add(isAbandoned() ? 1 : 0)
            defer { returned.add(1) }
            return 7
        } completion: { answers.add($0) }

        XCTAssertTrue(answers.wait(for: 1))
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(start), limit * 0.9)
        XCTAssertEqual(answers.values, [nil])

        release.add(1)
        XCTAssertTrue(returned.wait(for: 1))
        Thread.sleep(forTimeInterval: 0.05)
        XCTAssertEqual(answers.values, [nil])
        XCTAssertEqual(abandoned.values, [0, 1])
    }

    func testWaitingAndNewJobsAreDroppedDuringAnOverrunAndWorkResumesAfterIt() {
        let jobs = SerialJobs<Int>(timeLimit: limit)
        let stuck = Answers(), waiting = Answers(), new = Answers(), next = Answers()
        let ranDropped = Counter()
        let release = Answers()
        jobs.submit { _ in release.poll(); return 1 } completion: { stuck.add($0) }
        for _ in 0..<2 {
            jobs.submit { _ in ranDropped.change(by: 1) } completion: { waiting.add($0) }
        }
        XCTAssertTrue(waiting.wait(for: 2))
        XCTAssertEqual(waiting.values, [nil, nil])
        XCTAssertTrue(stuck.wait(for: 1))

        jobs.submit { _ in ranDropped.change(by: 1) } completion: { new.add($0) }
        // Answered before `submit` returned.
        XCTAssertEqual(new.values, [nil])

        release.add(1)
        // The stuck job's thread needs a moment to report that it is done.
        let deadline = Date().addingTimeInterval(2)
        repeat {
            let attempt = Answers()
            jobs.submit { _ in 9 } completion: { attempt.add($0); next.add($0) }
            XCTAssertTrue(attempt.wait(for: 1))
            if attempt.values == [9] { break }
            Thread.sleep(forTimeInterval: 0.01)
        } while Date() < deadline

        XCTAssertEqual(next.values.last, 9)
        XCTAssertEqual(stuck.values, [nil])
        XCTAssertEqual(ranDropped.change(by: 0), 0)
    }
}

/// Collects answers that arrive on any thread.
private final class Answers: @unchecked Sendable {
    private let condition = NSCondition()
    private var stored: [Int?] = []

    var values: [Int?] {
        condition.lock()
        defer { condition.unlock() }
        return stored
    }

    func add(_ value: Int?) {
        condition.lock()
        stored.append(value)
        condition.broadcast()
        condition.unlock()
    }

    /// Blocks until the first answer. Sleeps instead of waiting on the condition, or Xcode warns
    /// about a job thread that waits for a thread of lower priority.
    func poll() {
        while values.isEmpty { Thread.sleep(forTimeInterval: 0.002) }
    }

    /// Whether at least `count` answers arrived within two seconds.
    func wait(for count: Int) -> Bool {
        let deadline = Date().addingTimeInterval(2)
        condition.lock()
        defer { condition.unlock() }
        while stored.count < count {
            if !condition.wait(until: deadline) { return stored.count >= count }
        }
        return true
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    func change(by delta: Int) -> Int {
        lock.lock()
        defer { lock.unlock() }
        value += delta
        return value
    }
}
