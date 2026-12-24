import Foundation

/// Stands still until the test moves it. `StepFormatTests` has a copy:
/// a target shared by both would be more than this class is worth.
final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: TimeInterval = 0

    var time: TimeInterval {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}
