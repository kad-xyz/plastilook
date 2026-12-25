import Foundation
import ModelCore
import os

/// Loads one model at a time in the background. Has no UI, so that cancellation can be tested.
@MainActor
final class PreviewLoader {
    typealias Read = @Sendable (_ url: URL, _ isCancelled: @escaping @Sendable () -> Bool) -> Result<Model, ModelError>

    private let idleExit: IdleExit
    private let read: Read
    private var current: LoadToken?

    /// `read` is for tests. So is `idleExit`: `shared` ends the process, with status 0, after a load that loses
    /// memory. A test with such a file must give its own, or the test run ends there and looks passed.
    init(registry: FormatRegistry = AppFormats.registry, idleExit: IdleExit = .shared, read: Read? = nil) {
        self.idleExit = idleExit
        self.read = read ?? { Self.read($0, registry, isCancelled: $1) }
    }

    /// Cancels the previous load. `completion` is called on the main thread at most once,
    /// and never after `cancel()` or another `load`.
    func load(_ url: URL, completion: @escaping @MainActor (Result<Model, ModelError>) -> Void) {
        cancel()
        let token = LoadToken()
        current = token

        // Loading blocks for seconds, which the shared pools are not meant for. The default
        // 512 KB stack of a secondary thread may also be small for the kernel.
        // It may go on after a cancellation, when the view is gone.
        let thread = Thread { [read, use = idleExit.use()] in
            let result = withExtendedLifetime(use) { read(url, { token.isCancelled }) }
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

    private nonisolated static func read(
        _ url: URL, _ registry: FormatRegistry, isCancelled: @escaping @Sendable () -> Bool
    ) -> Result<Model, ModelError> {
        // The system chooses the extension by the type of the file, so this should not happen.
        guard let format = registry.format(for: url) else { return .failure(.wrongFormat) }
        do {
            return .success(try format.reader.load(url, options: .preview, isCancelled: isCancelled))
        } catch let error as ModelError {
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
