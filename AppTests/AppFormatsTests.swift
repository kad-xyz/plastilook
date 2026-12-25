import ModelCore
import StepFormat
import XCTest

/// `AppFormats.swift` is compiled into this bundle, see project.yml.
final class AppFormatsTests: XCTestCase {
    func testFormats() {
        XCTAssertEqual(AppFormats.registry.formats.map(\.id), ["plasticity", "step", "3mf", "dxf", "dwg"])
        XCTAssertEqual(format("a.step", "local.plastilook.step")?.id, "step")
        XCTAssertEqual(format("a.plasticity", "com.plasticity.document")?.id, "plasticity")
        XCTAssertEqual(format("a.PLASTICITY", nil)?.id, "plasticity")
        for type in ["local.plastilook.3mf", "com.bambulab.3mf", "com.shapr3d.3d-manufacturing.3mf", nil] {
            XCTAssertEqual(format("a.3mf", type)?.id, "3mf")
        }
        for type in ["local.plastilook.dxf", "org.libreoffice.dxf-document", "com.shapr3d.dxf", nil] {
            XCTAssertEqual(format("a.dxf", type)?.id, "dxf")
        }
        for type in [
            "local.plastilook.dwg", "com.autodesk.autocad.dwg", "com.autodesk.dwg",
            "ai.storyteller.cadcraft.dwg", nil,
        ] {
            XCTAssertEqual(format("a.dwg", type)?.id, "dwg")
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
            XCTAssertTrue(hint.contains("Plasticity, STEP, 3MF, DXF \(strings.formatsTitle == "Formats" ? "and" : "и") DWG "), hint)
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

    /// Without a declaration a file has no type on a Mac where no other program declares one.
    func testAppDeclaresItsOwnTypes() throws {
        let declarations = try XCTUnwrap(plist("App")["UTImportedTypeDeclarations"] as? [[String: Any]])
        var extensions: [String: [String]] = [:]
        for declaration in declarations {
            let tags = declaration["UTTypeTagSpecification"] as? [String: Any]
            let type = try XCTUnwrap(declaration["UTTypeIdentifier"] as? String)
            extensions[type] = tags?["public.filename-extension"] as? [String]
        }
        var count = 0
        for format in AppFormats.registry.formats {
            for type in format.contentTypes where type.hasPrefix("local.plastilook.") {
                XCTAssertEqual(extensions[type]?.sorted(), format.fileExtensions.sorted(), type)
                count += 1
            }
        }
        XCTAssertEqual(count, extensions.keys.filter { $0.hasPrefix("local.plastilook.") }.count)
        XCTAssertGreaterThan(count, 0)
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

    /// Read from the source folder: neither the app nor the extensions are in this bundle.
    private func plist(_ folder: String) throws -> [String: Any] {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: root.appendingPathComponent("\(folder)/Info.plist"))
        return try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
    }

    private func declaredTypes(_ folder: String) throws -> [String] {
        let attributes = (try plist(folder)["NSExtension"] as? [String: Any])?["NSExtensionAttributes"] as? [String: Any]
        return try XCTUnwrap(attributes?["QLSupportedContentTypes"] as? [String]).sorted()
    }

    private func format(_ name: String, _ contentType: String?) -> ModelFormat? {
        AppFormats.registry.format(for: URL(fileURLWithPath: "/" + name), contentType: contentType)
    }
}
