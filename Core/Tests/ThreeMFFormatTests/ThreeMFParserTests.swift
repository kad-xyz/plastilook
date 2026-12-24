import Foundation
import ModelCore
import simd
@testable import ThreeMFFormat
import XCTest

final class ThreeMFParserTests: XCTestCase {
    private typealias Writer = ThreeMFWriter

    func testMeshIsRead() throws {
        var writer = Writer(.cube())
        writer.root.unit = "inch"
        writer.root.application = "Some CAD 1.2"
        writer.root.objects[0].pid = 5
        writer.root.objects[0].pindex = 2
        let part = try parse(writer.root.xml)
        XCTAssertEqual(part.millimetersInUnit, 25.4)
        XCTAssertEqual(part.application, "Some CAD 1.2")
        XCTAssertEqual(part.items.map(\.objectID), [1])
        let object = try XCTUnwrap(part.objects[1])
        XCTAssertEqual(object.name, "body")
        XCTAssertTrue(object.isDrawn)
        XCTAssertEqual(object.color, ThreeMFColorReference(group: 5, index: 2))
        let mesh = try mesh(object)
        XCTAssertEqual(mesh.vertices.count, 8)
        XCTAssertEqual(mesh.vertices[1], [10, 0, 0])
        XCTAssertEqual(mesh.indices.count, 36)
        XCTAssertEqual(Array(mesh.indices.prefix(3)), [0, 2, 1])
        XCTAssertTrue(mesh.triangleColors.isEmpty)
    }

    func testNumbers() {
        XCTAssertEqual(ThreeMFModelParser.number("-1.5e2"), -150)
        XCTAssertEqual(ThreeMFModelParser.number("+.5"), 0.5)
        for text in [nil, "", "nan", "inf", "-infinity", "0x10", "1,5", "1 2", "1e999", "abc"] {
            XCTAssertNil(ThreeMFModelParser.number(text), text ?? "nil")
        }
    }

    func testColors() {
        XCTAssertEqual(ThreeMFModelParser.color("#FF0033")?.rgba, [1, 0, 0.2, 1])
        // The alpha is not used.
        XCTAssertEqual(ThreeMFModelParser.color("#ff003380")?.rgba, [1, 0, 0.2, 1])
        XCTAssertEqual(ThreeMFModelParser.color("#000000")?.rgba, [0, 0, 0, 1])
        for text in [nil, "", "#", "FF0033", "#FF003", "#FF00334", "#GG0033", "red"] {
            XCTAssertNil(ThreeMFModelParser.color(text), text ?? "nil")
        }
    }

    /// The last three numbers are the shift, the three before each are the image of an axis.
    func testTransformLayout() throws {
        let transform = try XCTUnwrap(ThreeMFModelParser.transform("1 2 3  4 5 6\n7 8 9 10 11 12"))
        XCTAssertEqual(transform * SIMD4<Double>(1, 0, 0, 0), [1, 2, 3, 0])
        XCTAssertEqual(transform * SIMD4<Double>(0, 1, 0, 0), [4, 5, 6, 0])
        XCTAssertEqual(transform * SIMD4<Double>(0, 0, 0, 1), [10, 11, 12, 1])
        XCTAssertEqual(ThreeMFModelParser.transform(nil), matrix_identity_double4x4)
        XCTAssertEqual(ThreeMFModelParser.transform(" 1 2  3\t4 5 6 7 8 9 10 11 12  "), transform)
        for text in ["", "1 0 0", "1 0 0 0 1 0 0 0 1 0 0 nan", "1 0 0 0 1 0 0 0 1 0 0 0 0", "1 0 0 0 1 0 0 0 1 0 0  "] {
            XCTAssertNil(ThreeMFModelParser.transform(text), text)
        }
    }

    func testPaths() {
        XCTAssertEqual(ThreeMFPath.normalized("/3D/Objects/a.model"), "3D/Objects/a.model")
        XCTAssertEqual(ThreeMFPath.normalized("3D/a.model"), "3D/a.model")
        XCTAssertNotNil(ThreeMFPath.normalized(String(repeating: "a", count: 1024)))
        XCTAssertNil(ThreeMFPath.normalized(String(repeating: "a", count: 1025)))
        for path in ["", "/", "//a", "../a", "/3D/../../a", "./a", "3D\\a"] {
            XCTAssertNil(ThreeMFPath.normalized(path), path)
        }
    }

    /// Triangles without colors before the first one with a color still have a place in the list.
    func testTriangleColorsStayAligned() throws {
        var writer = Writer(.cube())
        writer.editMesh {
            $0.triangles[2].pid = 7
            $0.triangles[2].p1 = 3
            $0.triangles[4].p1 = 1
            // Without an index the group means nothing.
            $0.triangles[5].pid = 7
        }
        let mesh = try mesh(XCTUnwrap(parse(writer.root.xml).objects[1]))
        XCTAssertEqual(mesh.triangleColors.count, 12)
        XCTAssertEqual(mesh.triangleColors[0], ThreeMFColorReference())
        XCTAssertEqual(mesh.triangleColors[2], ThreeMFColorReference(group: 7, index: 3))
        XCTAssertEqual(mesh.triangleColors[4].index, 1)
        XCTAssertEqual(mesh.triangleColors[4].group, ThreeMFColorReference.missing)
        XCTAssertEqual(mesh.triangleColors[5].index, ThreeMFColorReference.missing)
    }

    func testUnknownNamespacesAreIgnored() throws {
        let xml = """
            <c:model xmlns:c="http://schemas.microsoft.com/3dmanufacturing/core/2015/02" xmlns:x="urn:other">
            <c:resources><c:object id="1" x:type="support" x:id="9"><c:mesh>
            <c:vertices><x:vertex x="1" y="1" z="1"/><c:vertex x="0" y="0" z="0" x:x="5"/></c:vertices>
            <c:triangles/></c:mesh></c:object></c:resources>
            <c:build><c:item objectid="1" x:path="/other.model"/></c:build></c:model>
            """
        let part = try parse(xml)
        XCTAssertEqual(try mesh(XCTUnwrap(part.objects[1])).vertices, [[0, 0, 0]])
        XCTAssertEqual(part.items.map(\.path), [.same])
    }

    func testOtherDocumentsAreDamaged() {
        for xml in ["", " ", "<!-- no model -->", "text", "<model/>", "<html><body/></html>", "<model"] {
            XCTAssertThrowsError(try parse(xml), xml) { XCTAssertEqual($0 as? ModelError, .damaged, xml) }
        }
    }

    func testMeshesOfSupportsAreNotKept() throws {
        var writer = Writer(.cube())
        writer.root.objects[0].type = "support"
        let object = try XCTUnwrap(parse(writer.root.xml).objects[1])
        XCTAssertFalse(object.isDrawn)
        XCTAssertTrue(try mesh(object).vertices.isEmpty)
    }

    func testBudgetIsSharedByParts() throws {
        let xml = Writer(.cube()).root.xml
        var budget = ThreeMFBudget(limit: 24)
        for _ in 0..<2 { _ = try ThreeMFModelParser.parse(Data(xml.utf8), budget: &budget, isCancelled: { false }) }
        XCTAssertEqual(budget.triangles, 0)
        XCTAssertThrowsError(
            try ThreeMFModelParser.parse(Data(xml.utf8), budget: &budget, isCancelled: { false })
        ) { XCTAssertEqual($0 as? ModelError, .tooLarge) }
    }

    func testReferencesKeepThePathReadyForLookup() throws {
        var root = Writer(.cube()).root
        root.items = [.init(1), .init(1, path: "/3D/Objects/A.model"), .init(1, path: "../a")]
        XCTAssertEqual(try parse(root.xml).items.map(\.path), [.same, .part("3d/objects/a.model"), .unreadable])
    }

    /// A letter with any number of combining marks is one `Character`.
    func testTextsAreLimitedInBytes() throws {
        let marks = "e" + String(repeating: "\u{301}", count: 2_000_000)
        var root = Writer(.cube()).root
        root.application = marks
        root.objects[0].name = marks
        let start = Date()
        let part = try parse(root.xml)
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
        for text in [part.application, part.objects[1]?.name] {
            let text = try XCTUnwrap(text)
            XCTAssertTrue(text.hasPrefix("e\u{301}") || text.unicodeScalars.starts(with: ["e", "\u{301}"]))
            XCTAssertLessThanOrEqual(text.utf8.count, 320)
            XCTAssertGreaterThan(text.utf8.count, 300)
        }
    }

    /// Every entity is reported on its own.
    func testLongTextIsCancelled() {
        var root = ThreeMFWriter.ModelPart()
        root.application = String(repeating: "&amp;", count: 200_000)
        var budget = ThreeMFBudget(limit: 1000)
        XCTAssertThrowsError(
            try ThreeMFModelParser.parse(Data(root.xml.utf8), budget: &budget, isCancelled: { true })
        ) { XCTAssertEqual($0 as? ModelError, .cancelled) }
    }

    func testNumberOfElementsIsLimited() throws {
        // The model, its two sections, and an unknown element many times.
        var root = ThreeMFWriter.ModelPart()
        root.resources = String(repeating: "<x/>", count: 7)
        var budget = ThreeMFBudget(limit: 1000)
        budget.xmlElements = 21
        for left in [11, 1] {
            _ = try ThreeMFModelParser.parse(Data(root.xml.utf8), budget: &budget, isCancelled: { false })
            XCTAssertEqual(budget.xmlElements, left)
        }
        XCTAssertThrowsError(
            try ThreeMFModelParser.parse(Data(root.xml.utf8), budget: &budget, isCancelled: { false })
        ) { XCTAssertEqual($0 as? ModelError, .tooLarge) }
    }

    /// Too many colors are no reason to refuse the model.
    func testColorsAboveTheLimitAreIgnored() throws {
        var root = Writer(.cube()).root
        root.resources = """
            <m:colorgroup id="5"><m:color color="#FF0000"/><m:color color="#00FF00"/></m:colorgroup>
            <basematerials id="6"><base name="a" displaycolor="#0000FF"/></basematerials>
            """
        var budget = ThreeMFBudget(limit: 1000)
        XCTAssertEqual(budget.colors, 200_000)
        budget.colors = 1
        let part = try ThreeMFModelParser.parse(Data(root.xml.utf8), budget: &budget, isCancelled: { false })
        XCTAssertEqual(part.color(.init(group: 5, index: 0))?.rgba, [1, 0, 0, 1])
        XCTAssertNil(part.color(.init(group: 5, index: 1)))
        XCTAssertNil(part.color(.init(group: 6, index: 0)))
        XCTAssertEqual(part.objects.count, 1)
    }

    /// 3MF forbids them, whatever is in them.
    func testDocumentTypeIsRefused() throws {
        let xml = Writer(.cube()).root.xml
        for declaration in [
            "<!DOCTYPE model>", "<!DOCTYPE model [<!ENTITY a SYSTEM \"file:///etc/hosts\">]>",
            "<!-- > --><?x > ?><!DOCTYPE model SYSTEM \"file:///a.dtd\">",
        ] {
            let text = xml.replacingOccurrences(of: "<model", with: declaration + "\n<model")
            XCTAssertThrowsError(try parse(text), declaration) { XCTAssertEqual($0 as? ModelError, .damaged) }
            // The same in another encoding.
            var budget = ThreeMFBudget(limit: 1000)
            let wide = try XCTUnwrap(text.replacingOccurrences(of: "UTF-8", with: "UTF-16").data(using: .utf16))
            XCTAssertThrowsError(
                try ThreeMFModelParser.parse(wide, budget: &budget, isCancelled: { false }), declaration
            ) { XCTAssertEqual($0 as? ModelError, .damaged) }
        }
        let harmless = xml.replacingOccurrences(of: "<model", with: "<!-- <!DOCTYPE model> -->\n<model")
        XCTAssertEqual(try parse(harmless).objects.count, 1)
    }

    /// Entities that would expand to gigabytes.
    func testEntityBombIsRefusedQuickly() {
        var declarations = "<!ENTITY a0 \"0123456789\">"
        for level in 1...12 {
            let previous = String(repeating: "&a\(level - 1);", count: 10)
            declarations += "<!ENTITY a\(level) \"\(previous)\">"
        }
        let xml = """
            <!DOCTYPE model [\(declarations)]>
            <model xmlns="http://schemas.microsoft.com/3dmanufacturing/core/2015/02">
            <metadata name="Application">&a12;</metadata></model>
            """
        let start = Date()
        XCTAssertThrowsError(try parse(xml)) { XCTAssertEqual($0 as? ModelError, .damaged) }
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)
    }

    // MARK: - Helpers

    private func parse(_ xml: String) throws -> ThreeMFModelPart {
        var budget = ThreeMFBudget(limit: 1000)
        return try ThreeMFModelParser.parse(Data(xml.utf8), budget: &budget, isCancelled: { false })
    }

    private func mesh(_ object: ThreeMFObject) throws -> ThreeMFMesh {
        guard case .mesh(let mesh) = object.content else {
            XCTFail("not a mesh")
            return ThreeMFMesh()
        }
        return mesh
    }
}
