import ModelCore
import XCTest

/// `PreviewLoader.swift` and `AppFormats.swift` are compiled into this bundle, see project.yml.
final class PreviewLoaderTests: XCTestCase {
    @MainActor
    func testCancelledLoadDoesNotDeliver() async throws {
        let loader = PreviewLoader()
        var delivered = false
        loader.load(try fixture("assembly")) { _ in delivered = true }
        loader.cancel()
        try await Task.sleep(for: .seconds(2))
        XCTAssertFalse(delivered)
    }

    /// The model is ready and its delivery is already queued when `cancel` is called.
    @MainActor
    func testCancelAfterReadingDoesNotDeliver() async throws {
        let loader = PreviewLoader()
        var delivered = false
        loader.load(try fixture("box")) { _ in delivered = true }
        blockThread(seconds: 2)
        loader.cancel()
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertFalse(delivered)
    }

    @MainActor
    func testLoadDeliversOnMain() async throws {
        let loader = PreviewLoader()
        let done = expectation(description: "done")
        loader.load(try fixture("box")) { result in
            XCTAssertTrue(Thread.isMainThread)
            XCTAssertEqual(try? result.get().partCount, 1)
            done.fulfill()
        }
        await fulfillment(of: [done], timeout: 10)
    }

    @MainActor
    func testNewLoadReplacesPrevious() async throws {
        let loader = PreviewLoader()
        let done = expectation(description: "second")
        var staleDelivered = false
        loader.load(try fixture("assembly")) { _ in staleDelivered = true }
        loader.load(try fixture("box")) { result in
            XCTAssertEqual(try? result.get().partCount, 1)
            done.fulfill()
        }
        await fulfillment(of: [done], timeout: 10)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertFalse(staleDelivered)
    }

    @MainActor
    func testErrorIsDelivered() async throws {
        let loader = PreviewLoader()
        let done = expectation(description: "done")
        loader.load(try fixture("truncated")) { result in
            if case .failure(let error) = result {
                XCTAssertEqual(error, .damaged)
            } else {
                XCTFail("a truncated file must not load")
            }
            done.fulfill()
        }
        await fulfillment(of: [done], timeout: 10)
    }

    @MainActor
    func testFileOfUnknownFormatIsNotRead() async throws {
        let loader = PreviewLoader(registry: FormatRegistry([]))
        let done = expectation(description: "done")
        loader.load(try fixture("box")) { result in
            if case .failure(let error) = result {
                XCTAssertEqual(error, .wrongFormat)
            } else {
                XCTFail("there is no format to read the file with")
            }
            done.fulfill()
        }
        await fulfillment(of: [done], timeout: 10)
    }

    /// Not async: `Thread.sleep` may not be called from an async function directly.
    private func blockThread(seconds: TimeInterval) {
        Thread.sleep(forTimeInterval: seconds)
    }

    private func fixture(_ name: String) throws -> URL {
        try XCTUnwrap(Bundle(for: Self.self).url(
            forResource: name, withExtension: "step", subdirectory: "Fixtures"))
    }
}
