import XCTest
import ModelCore

final class FormatRegistryTests: XCTestCase {
    private let registry = FormatRegistry([
        FormatRegistryTests.format("one", types: ["test.one", "test.one.other"], extensions: ["one", "uno"]),
        FormatRegistryTests.format("two", types: ["test.two"], extensions: ["two"]),
    ])

    func testLookupByContentTypeThenExtension() {
        XCTAssertEqual(id("a.one", "test.one"), "one")
        XCTAssertEqual(id("a.two", nil), "two")
        XCTAssertEqual(id("a.uno", nil), "one")
        // The content type wins over the extension.
        XCTAssertEqual(id("a.one", "test.two"), "two")
        XCTAssertEqual(id("a", "test.one.other"), "one")
        // A type nobody knows does not hide the extension.
        XCTAssertEqual(id("a.two", "test.unknown"), "two")
    }

    func testUnknownFileReturnsNil() {
        XCTAssertNil(id("a.txt", "public.plain-text"))
        XCTAssertNil(id("a.txt", nil))
        XCTAssertNil(id("one", nil))
        XCTAssertNil(FormatRegistry([]).format(for: URL(fileURLWithPath: "/a.one"), contentType: "test.one"))
    }

    func testUppercaseExtensionMatches() {
        XCTAssertEqual(id("A.ONE", nil), "one")
        XCTAssertEqual(id("A.Two", nil), "two")
    }

    func testHintListsShortNames() {
        var formats = [Self.format("One (.one, .uno)", types: [], extensions: [])]
        XCTAssertEqual(formats[0].shortName, "One")
        XCTAssertTrue(UIStrings.english.appHint(for: formats).hasPrefix("To preview One files with Space"))
        formats.append(Self.format("Two", types: [], extensions: []))
        XCTAssertTrue(UIStrings.english.appHint(for: formats).hasPrefix("To preview One and Two files"))
        formats.append(Self.format("Three", types: [], extensions: []))
        XCTAssertTrue(UIStrings.russian.appHint(for: formats).hasPrefix("Чтобы файлы One, Two и Three открывались"))
    }

    private func id(_ file: String, _ contentType: String?) -> String? {
        registry.format(for: URL(fileURLWithPath: "/folder/" + file), contentType: contentType)?.id
    }

    private static func format(_ id: String, types: [String], extensions: [String]) -> ModelFormat {
        ModelFormat(
            id: id, displayName: id, contentTypes: types, fileExtensions: extensions,
            providesThumbnails: true, enabledByDefault: true, reader: NoReader())
    }
}

private struct NoReader: ModelReader {
    func load(_ url: URL, options: MeshOptions, isCancelled: @Sendable () -> Bool) throws -> Model {
        throw ModelError.empty
    }
}
