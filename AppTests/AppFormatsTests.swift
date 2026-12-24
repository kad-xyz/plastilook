import ModelCore
import XCTest

/// `AppFormats.swift` is compiled into this bundle, see project.yml.
final class AppFormatsTests: XCTestCase {
    func testFormats() {
        XCTAssertEqual(AppFormats.registry.formats.map(\.id), ["step", "plasticity"])
        XCTAssertEqual(format("a.step", "local.steplook.step")?.id, "step")
        XCTAssertEqual(format("a.plasticity", "com.plasticity.document")?.id, "plasticity")
        XCTAssertEqual(format("a.PLASTICITY", nil)?.id, "plasticity")
        XCTAssertNil(format("a.stl", "public.standard-tesselated-geometry-format"))
    }

    @MainActor
    func testWrongFileIsReportedByItsReader() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).plasticity")
        try Data("not a model".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let loader = PreviewLoader()
        let done = expectation(description: "done")
        loader.load(url) { result in
            if case .failure(let error) = result {
                XCTAssertEqual(error, .wrongFormat)
            } else {
                XCTFail("this is not a model")
            }
            done.fulfill()
        }
        await fulfillment(of: [done], timeout: 10)
    }

    private func format(_ name: String, _ contentType: String?) -> ModelFormat? {
        AppFormats.registry.format(for: URL(fileURLWithPath: "/" + name), contentType: contentType)
    }
}
