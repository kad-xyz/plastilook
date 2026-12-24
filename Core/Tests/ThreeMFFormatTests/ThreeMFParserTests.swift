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
        var budget = ThreeMFBudget(limit: 1_000_000)
        let part = try ThreeMFModelParser.parse(Data(root.xml.utf8), budget: &budget, isCancelled: { false })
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

    /// The system checks every attribute of a tag against all the others before it reports the tag.
    func testTagWithThousandsOfAttributesIsRefusedQuickly() throws {
        func document(attributes count: Int) -> Data {
            let attributes = (0..<count).map { " a\($0)='='" }.joined()
            return Data(Writer(.cube()).root.xml
                .replacingOccurrences(of: "<resources>", with: "<resources><x\(attributes)/>").utf8)
        }
        var budget = ThreeMFBudget(limit: 1000)
        XCTAssertNoThrow(try ThreeMFModelParser.parse(document(attributes: 1000), budget: &budget, isCancelled: { false }))
        for count in [1001, 200_000] {
            let data = document(attributes: count)
            let start = Date()
            XCTAssertThrowsError(try ThreeMFModelParser.parse(data, budget: &budget, isCancelled: { false })) {
                XCTAssertEqual($0 as? ModelError, .damaged)
            }
            XCTAssertLessThan(Date().timeIntervalSince(start), 2)
        }
    }

    /// Attributes, comments and the like take time too, not only elements.
    func testAnyContentIsCancelled() throws {
        let attributes = (0..<900).map { " a\($0)=''" }.joined()
        for (content, count) in [
            ("<x\(attributes)/>", 2000), ("<!---->", 60_000), ("<?a?>", 60_000), ("<![CDATA[a]]>", 60_000),
        ] {
            var root = Writer.ModelPart()
            root.resources = String(repeating: content, count: count)
            let data = Data(root.xml.utf8)
            var budget = ThreeMFBudget(limit: 1_000_000)
            // Past the check that is made before the parsing, so that only the parser can stop.
            let before = try countChecks { check in
                try ThreeMFXMLCheck.run(data, isCancelled: { check(); return false })
            }
            var count = 0
            XCTAssertThrowsError(
                try ThreeMFModelParser.parse(data, budget: &budget, isCancelled: { count += 1; return count > before })
            ) { XCTAssertEqual($0 as? ModelError, .cancelled) }
            XCTAssertEqual(count, before + 1, content.prefix(20).description)
            // The work was counted all along, not only at the end.
            XCTAssertGreaterThan(budget.events, 9_900_000, content.prefix(20).description)
        }
    }

    func testTextInCDATA() throws {
        var root = Writer(.cube()).root
        root.application = "A <![CDATA[<B> & C]]>"
        XCTAssertEqual(try parse(root.xml).application, "A <B> & C")
    }

    func testNumberOfEventsIsLimited() throws {
        XCTAssertEqual(ThreeMFBudget(limit: 400_000).events, 4_000_000)
        XCTAssertEqual(ThreeMFBudget(limit: 3_000_000).events, 20_000_000)
        // Ten of them, with the model itself.
        var root = ThreeMFWriter.ModelPart()
        root.raw = """
            <model xmlns="http://schemas.microsoft.com/3dmanufacturing/core/2015/02">\
            <x/><x/><!-- --><?x?><![CDATA[a]]><x>text</x><x/><x/></model>
            """
        var budget = ThreeMFBudget(limit: 1000)
        budget.events = 21
        for left in [11, 1] {
            _ = try ThreeMFModelParser.parse(Data(root.xml.utf8), budget: &budget, isCancelled: { false })
            XCTAssertEqual(budget.events, left)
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

    /// In another encoding the check could see something else than the parser does.
    func testOnlyUTF8AndUTF16AreRead() throws {
        let xml = Writer(.cube()).root.xml
        func isRead(_ declared: String, _ encoding: String.Encoding, mark: [UInt8] = []) throws -> Bool {
            let text = xml.replacingOccurrences(of: "UTF-8", with: declared)
            let data = Data(mark) + (try XCTUnwrap(text.data(using: encoding)))
            var budget = ThreeMFBudget(limit: 1000)
            do {
                return try ThreeMFModelParser.parse(data, budget: &budget, isCancelled: { false }).objects.count == 1
            } catch ModelError.damaged {
                return false
            }
        }
        XCTAssertTrue(try isRead("utf-8", .utf8))
        XCTAssertTrue(try isRead("US-ASCII", .utf8))
        XCTAssertTrue(try isRead("UTF-8", .utf8, mark: [0xEF, 0xBB, 0xBF]))
        XCTAssertTrue(try isRead("UTF-16", .utf16LittleEndian, mark: [0xFF, 0xFE]))
        XCTAssertTrue(try isRead("UTF-16", .utf16BigEndian, mark: [0xFE, 0xFF]))
        for name in ["ISO-8859-1", "UTF-7", "UTF-16", "EBCDIC-CP-US", "", "UTF-8' x='"] {
            XCTAssertFalse(try isRead(name, .utf8), name)
        }
        // The parser would go on in the declared encoding.
        for name in ["ISO-8859-1", "UTF-8", "UTF-16BE"] {
            XCTAssertFalse(try isRead(name, .utf16LittleEndian, mark: [0xFF, 0xFE]), name)
        }
        XCTAssertFalse(try isRead("UTF-32", .utf32LittleEndian, mark: [0xFF, 0xFE, 0, 0]))

        // The declaration may be missing.
        let bare = try XCTUnwrap(xml.components(separatedBy: "?>\n").last)
        XCTAssertEqual(try parse(bare).objects.count, 1)
    }

    /// The parser of the system recognizes these by their first bytes, whatever is declared.
    func testOtherEncodingsAreRefusedQuickly() throws {
        let tag = "<a" + (0..<200_000).map { " a\($0)=''" }.joined() + "/>"
        let ibm037 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.EBCDIC_CP037.rawValue)))
        // In UTF-32 this character has the byte of a quote in it.
        let phantom = "<a>\u{2200}</a>"
        for (text, encoding) in [
            (tag, ibm037), ("<?xml version='1.0' encoding='IBM037'?>" + tag, ibm037),
            (phantom, .utf32BigEndian), (phantom, .utf32LittleEndian), ("<?xml version='1.0'?>" + phantom, .utf32BigEndian),
            ("<?xml version='1.0'?>" + phantom, .utf32LittleEndian),
            // Without a mark and a declaration the parser does not take these for UTF-16.
            ("<a/>", .utf16LittleEndian), ("<a/>", .utf16BigEndian),
        ] {
            let data = try XCTUnwrap(text.data(using: encoding))
            let start = Date()
            XCTAssertThrowsError(
                try ThreeMFXMLCheck.run(data, isCancelled: { false }), "\(text.prefix(12)) \(encoding)"
            ) { XCTAssertEqual($0 as? ModelError, .damaged) }
            XCTAssertLessThan(Date().timeIntervalSince(start), 1)
        }
        for start in ["\u{FEFF}", "\u{FEFF}\n", " ", "\r\n\t"] {
            XCTAssertNoThrow(try ThreeMFXMLCheck.run(Data((start + "<a/>").utf8), isCancelled: { false }))
        }
        XCTAssertThrowsError(try ThreeMFXMLCheck.run(Data("a<a/>".utf8), isCancelled: { false }))
    }

    func testDeclaredASCII() throws {
        var root = Writer(.cube()).root
        root.application = "CAD"
        let ascii = root.xml.replacingOccurrences(of: "UTF-8", with: "US-ASCII")
        XCTAssertEqual(try parse(ascii).application, "CAD")
        // Nothing else is read into it.
        XCTAssertThrowsError(try parse(ascii.replacingOccurrences(of: "CAD", with: "CAD \u{E9}"))) {
            XCTAssertEqual($0 as? ModelError, .damaged)
        }
    }

    /// Only "<?xml" and a space begin a declaration.
    func testInstructionInPlaceOfTheDeclaration() throws {
        let xml = Writer(.cube()).root.xml
        let bare = try XCTUnwrap(xml.components(separatedBy: "?>\n").last)
        XCTAssertEqual(try parse("<?xml-stylesheet href='a.xsl'?>\n" + bare).objects.count, 1)
    }

    /// The parser searches all the declarations in force for every element.
    func testThousandsOfNamespacesAreRefused() throws {
        func document(_ count: Int) -> Data {
            Data(((0..<count).map { "<a xmlns:p\($0) = 'u' x='xmlns' xmlnt=''>" }.joined()
                + String(repeating: "</a>", count: count)).utf8)
        }
        XCTAssertNoThrow(try ThreeMFXMLCheck.run(document(1000), isCancelled: { false }))
        XCTAssertThrowsError(try ThreeMFXMLCheck.run(document(1001), isCancelled: { false })) {
            XCTAssertEqual($0 as? ModelError, .damaged)
        }
    }

    /// Seen as bytes, the comment ends inside of its first character and a tag begins.
    func testDocumentTypeAfterCommentInUTF16IsRefused() throws {
        let xml = "<?xml version=\"1.0\" encoding=\"UTF-16\"?><!--\u{2D2D}\u{3E3C}\u{6161}-->"
            + Self.entityBomb
        let encodings: [(String.Encoding, [UInt8])] = [
            (.utf16LittleEndian, [0xFF, 0xFE]), (.utf16BigEndian, [0xFE, 0xFF]),
        ]
        for (encoding, mark) in encodings {
            let data = Data(mark) + (try XCTUnwrap(xml.data(using: encoding)))
            XCTAssertThrowsError(try ThreeMFXMLCheck.run(data, isCancelled: { false })) {
                XCTAssertEqual($0 as? ModelError, .damaged)
            }
        }
        let harmless = "<!--\u{2D2D}\u{3E3C}\u{6161}--><model/>"
        let data = Data([0xFF, 0xFE]) + (try XCTUnwrap(harmless.data(using: .utf16LittleEndian)))
        XCTAssertNoThrow(try ThreeMFXMLCheck.run(data, isCancelled: { false }))
    }

    /// Should a document type ever get past the check, the first declaration ends the parsing.
    func testEntityDeclarationEndsTheParsing() {
        let reader = ThreeMFXMLReader(maxEvents: 1000)
        let start = Date()
        XCTAssertThrowsError(try reader.parse(Data(Self.entityBomb.utf8), isCancelled: { false })) {
            XCTAssertEqual($0 as? ModelError, .damaged)
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)
        XCTAssertEqual(reader.eventsLeft, 1000, "no element was reached")
    }

    func testCheckKnowsWhereMarkupIs() throws {
        let many = String(repeating: "= ", count: 5000)
        for text in [
            "<a>\(many)</a>", "<a b=\"\(many)\"/>", "<a b='\(many)\">'/>", "<!-- <a \(many) \" ' --><a/>",
            "<a><![CDATA[<a \(many)]] > ]]></a>", "<?a <a \(many) > ?><a/>", "<!----><a/>",
        ] {
            XCTAssertNoThrow(try ThreeMFXMLCheck.run(Data(text.utf8), isCancelled: { false }), text.prefix(20).description)
        }
        for text in [
            "<a \(many)/>", "<!---->\n<a \(many)>", "<a b=\"<\"/>", "<a <b/>", "<!-->--><a \(many)>", "<?><??><a \(many)>",
            "<a><!ELEMENT a></a>",
        ] {
            XCTAssertThrowsError(
                try ThreeMFXMLCheck.run(Data(text.utf8), isCancelled: { false }), text.prefix(20).description
            ) { XCTAssertEqual($0 as? ModelError, .damaged) }
        }
        XCTAssertThrowsError(try ThreeMFXMLCheck.run(Data("<a/>".utf8), isCancelled: { true })) {
            XCTAssertEqual($0 as? ModelError, .cancelled)
        }
    }

    /// Entities that would expand to gigabytes.
    private static var entityBomb: String {
        var declarations = "<!ENTITY a0 \"0123456789\">"
        for level in 1...12 {
            let previous = String(repeating: "&a\(level - 1);", count: 10)
            declarations += "<!ENTITY a\(level) \"\(previous)\">"
        }
        return """
            <!DOCTYPE model [\(declarations)]>
            <model xmlns="http://schemas.microsoft.com/3dmanufacturing/core/2015/02">
            <metadata name="Application">&a12;</metadata></model>
            """
    }

    func testEntityBombIsRefusedQuickly() {
        let start = Date()
        XCTAssertThrowsError(try parse(Self.entityBomb)) { XCTAssertEqual($0 as? ModelError, .damaged) }
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)
    }

    // MARK: - Helpers

    private func countChecks(_ body: (@escaping () -> Void) throws -> Void) rethrows -> Int {
        var count = 0
        try body { count += 1 }
        return count
    }

    private func parse(_ xml: String) throws -> ThreeMFModelPart {
        var budget = ThreeMFBudget(limit: 1000)
        return try ThreeMFModelParser.parse(Data(xml.utf8), budget: &budget, isCancelled: { false })
    }

    private func mesh(_ object: ThreeMFObject) throws -> ThreeMFMesh {
        XCTAssertNil(object.components)
        return object.mesh
    }
}
