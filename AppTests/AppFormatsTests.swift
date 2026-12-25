import ModelCore
import StepFormat
import XCTest

/// `AppFormats.swift` is compiled into this bundle, see project.yml.
final class AppFormatsTests: XCTestCase {
    func testFormats() {
        XCTAssertEqual(AppFormats.registry.formats.map(\.id), ["plasticity", "step", "3mf", "dxf"])
        XCTAssertEqual(format("a.step", "local.plastilook.step")?.id, "step")
        XCTAssertEqual(format("a.plasticity", "com.plasticity.document")?.id, "plasticity")
        XCTAssertEqual(format("a.PLASTICITY", nil)?.id, "plasticity")
        for type in ["local.plastilook.3mf", "com.bambulab.3mf", "com.shapr3d.3d-manufacturing.3mf", nil] {
            XCTAssertEqual(format("a.3mf", type)?.id, "3mf")
        }
        for type in ["local.plastilook.dxf", "org.libreoffice.dxf-document", "com.shapr3d.dxf", nil] {
            XCTAssertEqual(format("a.dxf", type)?.id, "dxf")
        }
        XCTAssertNil(format("a.stl", "public.standard-tesselated-geometry-format"))
    }

    func testStepKeepsTheCommonThumbnailLimits() {
        XCTAssertEqual(ModelFormat.step.thumbnailOptions.maxFileBytes, MeshOptions.thumbnail.maxFileBytes)
        XCTAssertEqual(ModelFormat.step.thumbnailOptions.maxTriangles, MeshOptions.thumbnail.maxTriangles)
        XCTAssertNil(ModelFormat.step.thumbnailTimeLimit)
    }

    func testLookupByName() {
        for name in ["a.stp", "A.STP", "a.step"] {
            XCTAssertEqual(format(name, nil)?.id, "step", name)
        }
        XCTAssertEqual(format("a.plasticity", nil)?.id, "plasticity")
    }

    func testHintNamesTheFormats() {
        for strings in [UIStrings.english, .russian] {
            let hint = strings.appHint(for: AppFormats.registry.formats)
            XCTAssertTrue(hint.contains("Plasticity, STEP, 3MF \(strings.formatsTitle == "Formats" ? "and" : "и") DXF "), hint)
        }
    }

    /// The system asks an extension only about the types in its Info.plist, and a type that no
    /// format names is found by the file extension at best.
    func testExtensionsDeclareTheTypesOfTheRegistry() throws {
        let formats = AppFormats.registry.formats
        XCTAssertEqual(try declaredTypes("Preview"), formats.flatMap(\.contentTypes).sorted())
        XCTAssertEqual(
            try declaredTypes("Thumbnail"),
            formats.filter(\.providesThumbnails).flatMap(\.contentTypes).sorted())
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

    /// Read from the source folder: the extensions are not in this bundle.
    private func declaredTypes(_ folder: String) throws -> [String] {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: root.appendingPathComponent("\(folder)/Info.plist"))
        let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        let attributes = (plist?["NSExtension"] as? [String: Any])?["NSExtensionAttributes"] as? [String: Any]
        return try XCTUnwrap(attributes?["QLSupportedContentTypes"] as? [String]).sorted()
    }

    private func format(_ name: String, _ contentType: String?) -> ModelFormat? {
        AppFormats.registry.format(for: URL(fileURLWithPath: "/" + name), contentType: contentType)
    }
}
