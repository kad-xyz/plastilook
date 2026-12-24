import Foundation
import os
import StepCore

/// Loads one model at a time in the background. Has no UI, so that cancellation can be tested.
@MainActor
final class PreviewLoader {
    private var current: LoadToken?

    /// Cancels the previous load. `completion` is called on the main thread at most once,
    /// and never after `cancel()` or another `load`.
    func load(_ url: URL, completion: @escaping @MainActor (Result<Model, StepError>) -> Void) {
        cancel()
        let token = LoadToken()
        current = token

        // Loading blocks for seconds, which the shared pools are not meant for. The default
        // 512 KB stack of a secondary thread may also be small for the kernel.
        let thread = Thread {
            let result = Self.read(url, token)
            Task { @MainActor in
                // `cancel` also runs on the main thread, so it cannot get in after this check.
                guard !token.isCancelled else { return }
                completion(result)
            }
        }
        thread.stackSize = 8 << 20
        thread.qualityOfService = .userInitiated
        thread.start()
    }

    /// The load stops as soon as the kernel lets it; its result is dropped in any case.
    func cancel() {
        current?.cancel()
        current = nil
    }

    deinit {
        current?.cancel()
    }

    private nonisolated static func read(_ url: URL, _ token: LoadToken) -> Result<Model, StepError> {
        do {
            return .success(try StepLoader.load(url, options: .preview, isCancelled: { token.isCancelled }))
        } catch let error as StepError {
            return .failure(error)
        } catch {
            return .failure(.damaged)
        }
    }
}

/// Set on the main thread, polled by the threads that read the file.
private final class LoadToken: Sendable {
    private let state = OSAllocatedUnfairLock(initialState: false)

    var isCancelled: Bool { state.withLock { $0 } }

    func cancel() { state.withLock { $0 = true } }
}
