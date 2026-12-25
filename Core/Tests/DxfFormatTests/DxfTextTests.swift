import DrawingModel
import XCTest
@testable import DxfFormat

private struct MissingEntity: Error {}

final class DxfTextTests: XCTestCase {
    private typealias Pairs = [(Int, String)]

    private func texts(_ entities: [Entity]) -> [Text] {
        entities.compactMap { entity in
            if case .text(let text) = entity.geometry { return text }
            return nil
        }
    }

    private func multilineText(_ pairs: Pairs) throws -> MultilineText {
        let entities = try readEntities(pairs).drawing.modelSpace
        XCTAssertEqual(entities.count, 1)
        guard case .multilineText(let text)? = entities.first?.geometry else {
            throw MissingEntity()
        }
        return text
    }

    private func assertEqual(
        _ a: SIMD3<Double>, _ b: SIMD3<Double>, file: StaticString = #filePath, line: UInt = #line
    ) {
        for axis in 0..<3 { XCTAssertEqual(a[axis], b[axis], accuracy: 1e-12, file: file, line: line) }
    }

    // MARK: TEXT

    func testTextAlignment() throws {
        let entities = try readEntities([
            (0, "TEXT"), (8, "Notes"), (10, "1"), (20, "2"), (30, "3"), (40, "2.5"), (1, " %%c20 "), (50, "90"),
            (41, "0.8"), (51, "15"), (7, "Roman"), (71, "6"), (72, "1"), (11, "4"), (21, "5"), (31, "6"), (73, "2"),
            (0, "TEXT"), (10, "0"), (20, "0"), (40, "1"), (1, "Fit"), (72, "5"), (11, "9"), (21, "0"),
            (0, "TEXT"), (10, "7"), (20, "0"), (40, "1"), (1, "Plain"), (11, "0"), (21, "0"),
        ]).drawing.modelSpace
        let all = texts(entities)
        XCTAssertEqual(all.count, 3)
        guard all.count == 3 else { return }
        XCTAssertEqual(entities[0].properties.layer, "Notes")
        XCTAssertEqual(all[0].string, " %%c20 ")
        XCTAssertEqual(all[0].position, SIMD3(1, 2, 3))
        XCTAssertEqual(all[0].alignmentPoint, SIMD3(4, 5, 6))
        XCTAssertEqual(all[0].height, 2.5)
        XCTAssertEqual(all[0].rotation, .pi / 2, accuracy: 1e-12)
        XCTAssertEqual(all[0].widthFactor, 0.8)
        XCTAssertEqual(all[0].oblique, .pi / 12, accuracy: 1e-12)
        XCTAssertEqual(all[0].style, "Roman")
        XCTAssertEqual(all[0].horizontal, .center)
        XCTAssertEqual(all[0].vertical, .middle)
        XCTAssertTrue(all[0].isBackward)
        XCTAssertTrue(all[0].isUpsideDown)
        XCTAssertEqual(all[1].horizontal, .fit)
        XCTAssertEqual(all[1].vertical, .baseline)
        XCTAssertEqual(all[1].alignmentPoint, SIMD3(9, 0, 0))
        XCTAssertEqual(all[2].horizontal, .left)
        XCTAssertNil(all[2].alignmentPoint)
        XCTAssertEqual(all[2].widthFactor, 1)
        XCTAssertEqual(all[2].style, "STANDARD")
        XCTAssertFalse(all[2].isBackward)
    }

    func testEmptyTextIsNotCounted() throws {
        let result = try readEntities([(0, "TEXT"), (10, "0"), (20, "0"), (40, "1"), (1, "")])
        XCTAssertTrue(result.drawing.modelSpace.isEmpty)
        XCTAssertEqual(result.unreadInModelSpace, 0)
    }

    func testTextTakesOnlyFixedHeightFromStyle() throws {
        let styles: Pairs = [
            (0, "STYLE"), (2, "Narrow"), (40, "3.5"), (41, "0.7"), (50, "345"), (71, "6"), (3, "txt"),
        ]
        let start: Pairs = [(10, "0"), (20, "0"), (1, "x"), (2, "TAG")]
        var pairs: Pairs = [(0, "TEXT"), (7, "NARROW")]
        pairs += start
        pairs += [(0, "TEXT"), (7, "Narrow"), (40, "2"), (41, "0.8"), (51, "345"), (71, "2")]
        pairs += start
        pairs += [(0, "TEXT"), (7, "Missing")]
        pairs += start
        pairs += [(0, "INSERT"), (2, "Door"), (66, "1"), (10, "0"), (20, "0"), (0, "ATTRIB"), (7, "Narrow")]
        pairs += start
        pairs += [(0, "SEQEND")]
        let entities = try readEntities(pairs, tables: styles).drawing.modelSpace
        var all = texts(entities)
        XCTAssertEqual(all.count, 3)
        guard all.count == 3, case .insert(let insert)? = entities.last?.geometry else { return XCTFail("no insert") }
        all += texts(insert.attributes)
        XCTAssertEqual(all.map(\.height), [3.5, 2, 0, 3.5])
        XCTAssertEqual(all.map(\.widthFactor), [1, 0.8, 1, 1])
        // As in the file, not turned into a negative angle.
        let oblique = 345 * Double.pi / 180
        XCTAssertEqual(all.map(\.oblique), [0, oblique, 0, 0])
        XCTAssertEqual(all.map(\.isBackward), [false, true, false, false])
        XCTAssertEqual(all.map(\.isUpsideDown), [false, false, false, false])
    }

    // MARK: ATTDEF

    private let attdef: [(Int, String)] = [
        (0, "ATTDEF"), (10, "1"), (20, "2"), (40, "3"), (1, "default"), (3, "Prompt"), (2, "NUMBER"), (70, "0"),
        (72, "2"), (11, "5"), (21, "2"), (73, "0"), (74, "3"),
    ]

    func testAttdefInModelSpaceShowsTag() throws {
        let all = texts(try readEntities(attdef).drawing.modelSpace)
        XCTAssertEqual(all.map(\.string), ["NUMBER"])
        XCTAssertEqual(all.first?.horizontal, .right)
        XCTAssertEqual(all.first?.vertical, .top)
    }

    func testTextValuesAfterAttributeMarker() throws {
        let start: Pairs = [
            (0, "ATTDEF"), (100, "AcDbText"), (10, "1"), (20, "2"), (40, "3"), (1, "default"),
            (100, "AcDbAttributeDefinition"), (280, "0"), (2, "NUMBER"), (70, "0"), (50, "90"), (41, "0.8"),
            (51, "15"), (7, "Narrow"), (71, "2"), (72, "1"), (11, "5"), (21, "6"), (74, "2"), (280, "1"),
        ]
        let text = try XCTUnwrap(texts(try readEntities(start).drawing.modelSpace).first)
        XCTAssertEqual(text.rotation, .pi / 2, accuracy: 1e-12)
        XCTAssertEqual(text.widthFactor, 0.8)
        XCTAssertEqual(text.oblique, .pi / 12, accuracy: 1e-12)
        XCTAssertEqual(text.style.uppercased(), "NARROW")
        XCTAssertEqual(text.horizontal, .center)
        XCTAssertEqual(text.vertical, .middle)
        XCTAssertEqual(text.alignmentPoint, SIMD3(5, 6, 0))
        XCTAssertFalse(text.isBackward)

        // The text section is stronger, and what comes after the lock does not count.
        var pairs = start
        pairs.insert((50, "0"), at: 6)
        XCTAssertEqual(texts(try readEntities(pairs).drawing.modelSpace).first?.rotation, 0)
        pairs = start.filter { $0.0 != 72 } + [(71, "1"), (72, "1")]
        XCTAssertEqual(texts(try readEntities(pairs).drawing.modelSpace).first?.horizontal, .left)
    }

    func testAttdefTypeIsNotTextFlags() throws {
        let start: Pairs = [
            (0, "ATTDEF"), (100, "AcDbEntity"), (8, "0"), (100, "AcDbText"), (10, "1"), (20, "2"), (40, "3"),
            (1, "default"),
        ]
        // As written since AC1032: 71 and 72 come again and mean other things.
        let end: Pairs = [
            (100, "AcDbAttributeDefinition"), (280, "0"), (3, "Prompt"), (2, "NUMBER"), (70, "0"), (74, "2"),
            (280, "1"), (71, "4"), (72, "0"), (11, "5"), (21, "6"), (100, "AcDbXrecord"), (280, "1"), (70, "1"),
            (101, "Embedded Object"), (70, "1"), (10, "1"), (20, "0"), (71, "6"),
        ]
        let multiline = try XCTUnwrap(texts(try readEntities(start + end).drawing.modelSpace).first)
        XCTAssertEqual(multiline.string, "NUMBER")
        XCTAssertEqual(multiline.vertical, .middle)
        XCTAssertFalse(multiline.isBackward)
        XCTAssertFalse(multiline.isUpsideDown)

        let own: Pairs = [(71, "2"), (72, "1"), (11, "8"), (21, "9")]
        let backward = try XCTUnwrap(texts(try readEntities(start + own + end).drawing.modelSpace).first)
        XCTAssertTrue(backward.isBackward)
        XCTAssertFalse(backward.isUpsideDown)
        XCTAssertEqual(backward.horizontal, .center)
        XCTAssertEqual(backward.alignmentPoint, SIMD3(8, 9, 0))
    }

    func testAttdefInBlockIsSkipped() throws {
        var blocks: Pairs = [(0, "BLOCK"), (2, "Door"), (10, "0"), (20, "0")]
        blocks += attdef
        blocks += [(0, "ENDBLK")]
        let result = try readEntities([], blocks: blocks)
        XCTAssertEqual(result.drawing.blocks["DOOR"]?.entities.count, 0)
        XCTAssertEqual(result.unreadInBlocks, [:])
    }

    // MARK: MTEXT

    func testMtextJoinsChunks() throws {
        // A chunk may end between words, or in the middle of an escape.
        let text = try multilineText([
            (0, "MTEXT"), (10, "1"), (20, "2"), (30, "3"), (40, "2.5"), (41, "50"), (71, "5"), (72, "1"),
            (3, "{\\fArial|b1;one "), (3, " two\\P\\U+04"), (1, "16 three} "), (7, "Notes"),
            (11, "0"), (21, "2"), (31, "0"), (50, "45"), (44, "1.5"),
        ])
        XCTAssertEqual(text.string, "{\\fArial|b1;one  two\\PЖ three} ")
        XCTAssertEqual(text.position, SIMD3(1, 2, 3))
        XCTAssertEqual(text.height, 2.5)
        XCTAssertEqual(text.width, 50)
        XCTAssertEqual(text.attachment, 5)
        XCTAssertEqual(text.lineSpacing, 1.5)
        XCTAssertEqual(text.style, "Notes")
        XCTAssertEqual(text.direction, SIMD3(0, 2, 0))
    }

    func testMtextJoinsBytesOfOneCharacter() throws {
        // The two bytes of a letter in UTF-8 are in different chunks. In a file with a code page,
        // chunks decoded one by one would fall back to it.
        var data = dxf([
            (0, "SECTION"), (2, "HEADER"), (9, "$ACADVER"), (1, "AC1027"), (9, "$DWGCODEPAGE"), (3, "ANSI_1251"),
            (0, "ENDSEC"), (0, "SECTION"), (2, "ENTITIES"), (0, "MTEXT"), (10, "0"), (20, "0"), (40, "1"),
        ])
        let letter = Array("Ж".utf8)
        data += Data("3\r\nТекст ".utf8) + Data([letter[0]]) + Data("\r\n1\r\n".utf8) + Data([letter[1]])
        data += Data("К\r\n".utf8) + dxf([(0, "ENDSEC"), (0, "EOF")])
        let entities = try DxfParser.read(data, isCancelled: { false }).drawing.modelSpace
        guard case .multilineText(let text)? = entities.first?.geometry else { return XCTFail("no MTEXT") }
        XCTAssertEqual(text.string, "Текст ЖК")
    }

    func testMtextJoinsSplitEscape() throws {
        let text = try multilineText([(0, "MTEXT"), (10, "0"), (20, "0"), (3, "a\\U+0"), (1, "416b")])
        XCTAssertEqual(text.string, "aЖb")
    }

    func testMtextDirectionFromAngle() throws {
        let start: Pairs = [(0, "MTEXT"), (10, "0"), (20, "0"), (40, "1"), (1, "x")]
        assertEqual(try multilineText(start + [(50, "90")]).direction, SIMD3(0, 1, 0))
        XCTAssertEqual(try multilineText(start).direction, SIMD3(1, 0, 0))
        // Seen from below, X of the entity goes the other way.
        let flipped: Pairs = [(210, "0"), (220, "0"), (230, "-1"), (50, "0")]
        assertEqual(try multilineText(start + flipped).direction, SIMD3(-1, 0, 0))
    }

    func testMtextIgnoresEmbeddedObject() throws {
        let text = try multilineText([
            (0, "MTEXT"), (10, "1"), (20, "2"), (40, "1"), (1, "x"), (50, "90"),
            (101, "Embedded Object"), (70, "1"), (10, "1"), (20, "0"), (30, "0"), (11, "7"), (21, "8"), (31, "0"),
            (44, "12"),
        ])
        assertEqual(text.direction, SIMD3(0, 1, 0))
        XCTAssertEqual(text.lineSpacing, 1)
    }

    // MARK: TOLERANCE

    func testTolerance() throws {
        let entities = try readEntities([
            (0, "TOLERANCE"), (3, "ISO-25"), (10, "1"), (20, "2"), (30, "0"),
            (1, "{\\Fgdt;j}%%v0.1%%vA"), (11, "0"), (21, "1"), (31, "0"),
        ]).drawing.modelSpace
        guard case .tolerance(let tolerance)? = entities.first?.geometry else { return XCTFail("no tolerance") }
        XCTAssertEqual(tolerance.string, "{\\Fgdt;j}%%v0.1%%vA")
        XCTAssertEqual(tolerance.position, SIMD3(1, 2, 0))
        XCTAssertEqual(tolerance.direction, SIMD3(0, 1, 0))
        XCTAssertEqual(tolerance.style, "ISO-25")
        XCTAssertEqual(tolerance.height, 0)
    }
}
