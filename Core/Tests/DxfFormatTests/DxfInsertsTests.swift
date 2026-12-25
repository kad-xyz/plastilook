import DrawingModel
import XCTest
@testable import DxfFormat

final class DxfInsertsTests: XCTestCase {
    private typealias Pairs = [(Int, String)]

    private func inserts(_ entities: [Entity]) -> [Insert] {
        entities.compactMap { entity in
            if case .insert(let insert) = entity.geometry { return insert }
            return nil
        }
    }

    private func leaders(_ entities: [Entity]) -> [MultiLeader] {
        entities.compactMap { entity in
            if case .leader(let leader) = entity.geometry { return leader }
            return nil
        }
    }

    // MARK: INSERT

    func testInsertWithAttributes() throws {
        let result = try readEntities([
            (0, "INSERT"), (8, "Doors"), (66, "1"), (2, "Door"), (10, "1"), (20, "2"), (30, "3"),
            (41, "2"), (42, "-1"), (50, "180"),
            (0, "ATTRIB"), (8, "Tags"), (10, "4"), (20, "5"), (40, "1"), (1, "D-12"), (2, "NUMBER"), (70, "0"),
            (74, "2"), (11, "6"), (21, "7"),
            (0, "ATTRIB"), (10, "4"), (20, "5"), (40, "1"), (1, "secret"), (2, "COST"), (70, "1"),
            (0, "SEQEND"),
        ])
        let insert = try XCTUnwrap(inserts(result.drawing.modelSpace).first)
        XCTAssertEqual(insert.block, "Door")
        XCTAssertEqual(insert.position, SIMD3(1, 2, 3))
        XCTAssertEqual(insert.scale, SIMD3(2, -1, 1))
        XCTAssertEqual(insert.rotation, .pi, accuracy: 1e-12)
        XCTAssertEqual(insert.columns, 1)
        XCTAssertEqual(insert.rows, 1)
        XCTAssertEqual(insert.attributes.count, 1)
        let attribute = try XCTUnwrap(insert.attributes.first)
        XCTAssertEqual(attribute.properties.layer, "Tags")
        guard case .text(let text) = attribute.geometry else { return XCTFail("not a text") }
        XCTAssertEqual(text.string, "D-12")
        XCTAssertEqual(text.vertical, .middle)
        XCTAssertEqual(text.alignmentPoint, SIMD3(6, 7, 0))
        XCTAssertEqual(result.unreadInModelSpace, 0)
    }

    func testAttributeTypeIsNotTextFlags() throws {
        let result = try readEntities([
            (0, "INSERT"), (66, "1"), (2, "Door"), (10, "0"), (20, "0"),
            (0, "ATTRIB"), (100, "AcDbEntity"), (8, "0"), (100, "AcDbText"), (10, "1"), (20, "2"), (40, "3"),
            (1, "D-12"), (100, "AcDbAttribute"), (280, "0"), (2, "NUMBER"), (70, "0"), (280, "1"),
            (71, "2"), (72, "0"), (101, "Embedded Object"), (70, "1"), (10, "1"), (20, "0"), (71, "6"),
            (0, "SEQEND"),
        ])
        let insert = try XCTUnwrap(inserts(result.drawing.modelSpace).first)
        guard case .text(let text)? = insert.attributes.first?.geometry else { return XCTFail("no text") }
        XCTAssertEqual(text.string, "D-12")
        XCTAssertFalse(text.isBackward)
        XCTAssertFalse(text.isUpsideDown)
    }

    func testAttributesCountAsEntities() throws {
        var limits = DxfLimits()
        limits.maxEntities = 4
        var insert: Pairs = [(0, "INSERT"), (66, "1"), (2, "Door"), (10, "0"), (20, "0")]
        for _ in 0..<2 { insert += [(0, "ATTRIB"), (10, "0"), (20, "0"), (40, "1"), (1, "x")] }
        insert += [(0, "SEQEND")]
        let result = try readEntities(insert + insert, limits: limits)
        XCTAssertEqual(inserts(result.drawing.modelSpace).map(\.attributes.count), [2])
        XCTAssertEqual(result.unreadInModelSpace, 1)
    }

    func testBadAttributeDoesNotHideInsert() throws {
        let result = try readEntities([
            (0, "INSERT"), (66, "1"), (2, "Door"), (10, "0"), (20, "0"),
            (0, "ATTRIB"), (10, "nan"), (20, "5"), (40, "1"), (1, "D-12"), (0, "SEQEND"),
        ])
        XCTAssertEqual(inserts(result.drawing.modelSpace).map(\.attributes.count), [0])
        XCTAssertEqual(result.unreadInModelSpace, 1)
    }

    func testInsertArray() throws {
        let all = inserts(try readEntities([
            (0, "INSERT"), (2, "Seat"), (10, "0"), (20, "0"), (70, "3"), (71, "2"), (44, "10"), (45, "-20"),
            (0, "INSERT"), (2, "Seat"), (10, "0"), (20, "0"), (70, "0"), (71, "-5"),
            (0, "INSERT"), (2, "Seat"), (10, "0"), (20, "0"), (70, "9223372036854775807"), (71, "1"),
        ]).drawing.modelSpace)
        XCTAssertEqual(all.map(\.columns), [3, 1, 32767])
        XCTAssertEqual(all.map(\.rows), [2, 1, 1])
        XCTAssertEqual(all.first?.columnSpacing, 10)
        XCTAssertEqual(all.first?.rowSpacing, -20)
    }

    // MARK: DIMENSION and ACAD_TABLE

    func testDimensionUsesItsBlockWhateverTheName() throws {
        for kind in ["DIMENSION", "ARC_DIMENSION", "LARGE_RADIAL_DIMENSION"] {
            let result = try readEntities([
                (0, kind), (8, "Dims"), (2, "Размер 7"), (10, "5"), (20, "6"), (30, "7"), (70, "32"),
                (3, "ISO-25"), (50, "90"), (210, "0"), (220, "0"), (230, "-1"),
            ], blocks: [(0, "BLOCK"), (2, "Размер 7"), (10, "0"), (20, "0"), (0, "ENDBLK")])
            let insert = try XCTUnwrap(inserts(result.drawing.modelSpace).first)
            XCTAssertEqual(insert.block, "Размер 7")
            XCTAssertNotNil(result.drawing.blocks[Drawing.key(insert.block)])
            XCTAssertEqual(insert.position, .zero)
            XCTAssertEqual(insert.scale, SIMD3(1, 1, 1))
            XCTAssertEqual(insert.rotation, 0)
            // The block is in place already, also if the dimension is in another plane.
            XCTAssertEqual(result.drawing.modelSpace.first?.properties.extrusion, SIMD3(0, 0, 1))
            XCTAssertEqual(result.drawing.modelSpace.first?.properties.layer, "Dims")
        }
    }

    func testDimensionWithoutBlockIsUnsupported() throws {
        let result = try readEntities([(0, "DIMENSION"), (10, "5"), (20, "6"), (70, "32")])
        XCTAssertTrue(result.drawing.modelSpace.isEmpty)
        XCTAssertEqual(result.unreadInModelSpace, 1)
    }

    func testTableBlock() throws {
        let result = try readEntities([
            (0, "ACAD_TABLE"), (2, "*T5"), (10, "1"), (20, "2"), (30, "0"), (11, "0"), (21, "1"), (31, "0"),
            (0, "ACAD_TABLE"), (2, "*T6"), (10, "3"), (20, "4"), (30, "0"),
            (0, "ACAD_TABLE"), (10, "3"), (20, "4"), (30, "0"),
        ])
        let all = inserts(result.drawing.modelSpace)
        XCTAssertEqual(all.map(\.block), ["*T5", "*T6"])
        let positions: [SIMD3<Double>] = [SIMD3(1, 2, 0), SIMD3(3, 4, 0)]
        XCTAssertEqual(all.map(\.position), positions)
        XCTAssertEqual(try XCTUnwrap(all.first).rotation, .pi / 2, accuracy: 1e-12)
        XCTAssertEqual(all.last?.rotation, 0)
        XCTAssertEqual(result.unreadInModelSpace, 1)
    }

    // MARK: LEADER

    func testLeaderVertices() throws {
        let result = try readEntities([
            (0, "LEADER"), (3, "ISO-25"), (71, "1"), (76, "3"), (10, "1"), (20, "2"), (30, "3"),
            (10, "4"), (20, "5"), (10, "6"), (20, "7"), (30, "0"), (211, "1"), (221, "0"), (231, "0"),
            (0, "LEADER"), (71, "0"), (10, "0"), (20, "0"), (10, "1"), (20, "0"),
            (0, "LEADER"), (10, "0"), (20, "0"),
        ])
        let all = leaders(result.drawing.modelSpace)
        let line: [SIMD3<Double>] = [SIMD3(1, 2, 3), SIMD3(4, 5, 0), SIMD3(6, 7, 0)]
        XCTAssertEqual(all.first?.lines, [line])
        XCTAssertEqual(all.map(\.hasArrow), [true, false])
        XCTAssertEqual(result.unreadInModelSpace, 1)
    }

    func testLeaderVertexLimit() throws {
        var limits = DxfLimits()
        limits.maxVerticesPerEntity = 2
        let result = try readEntities(
            [(0, "LEADER"), (10, "0"), (20, "0"), (10, "1"), (20, "0"), (10, "2"), (20, "0")], limits: limits)
        XCTAssertTrue(result.drawing.modelSpace.isEmpty)
        XCTAssertEqual(result.unreadInModelSpace, 1)
    }

    // MARK: MULTILEADER

    private func context(_ text: Pairs) -> Pairs {
        var pairs: Pairs = [
            (300, "CONTEXT_DATA{"), (40, "1"), (10, "50"), (20, "50"), (30, "0"), (41, "2.5"), (140, "4"),
        ]
        pairs += text
        pairs += [
            (302, "LEADER{"), (290, "1"), (291, "1"), (10, "10"), (20, "10"), (30, "0"),
            // Only the direction counts, not the length.
            (11, "2"), (21, "0"), (31, "0"), (90, "0"), (40, "8"),
            (304, "LEADER_LINE{"), (10, "0"), (20, "0"), (30, "0"), (10, "5"), (20, "9"), (30, "0"),
            (91, "0"), (305, "}"),
            (304, "LEADER_LINE{"), (10, "0"), (20, "20"), (30, "0"), (91, "1"), (305, "}"),
            (303, "}"), (301, "}"),
        ]
        return pairs
    }

    private let lines: [[SIMD3<Double>]] = [
        // The last piece leads to the note.
        [SIMD3(0, 0, 0), SIMD3(5, 9, 0), SIMD3(10, 10, 0), SIMD3(18, 10, 0)],
        [SIMD3(0, 20, 0), SIMD3(10, 10, 0), SIMD3(18, 10, 0)],
    ]

    func testMultileaderLanding() throws {
        func lines(_ own: Pairs, _ leader: Pairs) throws -> [[SIMD3<Double>]] {
            var pairs: Pairs = [(0, "MULTILEADER"), (300, "CONTEXT_DATA{"), (302, "LEADER{"), (10, "10"), (20, "10")]
            pairs += leader
            pairs += [(304, "LEADER_LINE{"), (10, "0"), (20, "0"), (305, "}"), (303, "}"), (301, "}")]
            return leaders(try readEntities(pairs + own).drawing.modelSpace).flatMap(\.lines)
        }
        let start = SIMD3<Double>(0, 0, 0), last = SIMD3<Double>(10, 10, 0)
        let right: Pairs = [(291, "1"), (11, "1"), (21, "0"), (40, "5")]
        XCTAssertEqual(try lines([(170, "1"), (291, "1")], right), [[start, last, SIMD3(15, 10, 0)]])
        // Both are on if the file does not say.
        XCTAssertEqual(try lines([], right), [[start, last, SIMD3(15, 10, 0)]])
        // Without a landing, and for a spline, there is no bend.
        XCTAssertEqual(try lines([(291, "0")], right), [[start, SIMD3(15, 10, 0)]])
        XCTAssertEqual(try lines([(170, "2"), (291, "1")], right), [[start, SIMD3(15, 10, 0)]])
        // The note is attached from above or below.
        XCTAssertEqual(try lines([], right + [(271, "1")]), [[start, last]])
        XCTAssertEqual(try lines([], right + [(271, "0")]), [[start, last, SIMD3(15, 10, 0)]])
        // Any length of the direction, or none.
        for (x, y, end) in [
            ("-0.5", "0", SIMD3<Double>(5, 10, 0)), ("0", "1e200", SIMD3(10, 15, 0)), ("0", "0", SIMD3(15, 10, 0)),
        ] {
            XCTAssertEqual(try lines([], [(291, "1"), (11, x), (21, y), (40, "5")]), [[start, last, end]], x + " " + y)
        }
        XCTAssertEqual(try lines([], [(291, "0"), (11, "0"), (21, "1"), (40, "5")]), [[start, last, SIMD3(15, 10, 0)]])
        // Nothing to add.
        XCTAssertEqual(try lines([], [(291, "1"), (11, "1"), (21, "0"), (40, "0")]), [[start, last]])
        XCTAssertEqual(try lines([], []), [[start, last]])
    }

    func testMultileaderText() throws {
        var pairs: Pairs = [(0, "MULTILEADER"), (8, "Notes"), (270, "2")]
        pairs += context([
            (290, "1"), (304, "LEADER_LINE{ see\\Pnote"),
            (11, "0"), (21, "0"), (31, "1"), (12, "19"), (22, "11"), (32, "0"),
            (13, "0"), (23, "1"), (33, "0"), (42, "1.5"), (43, "30"), (45, "1.2"), (171, "3"),
        ])
        pairs += [(340, "6D"), (170, "1"), (41, "8"), (42, "3"), (172, "2"), (10, "1"), (20, "1"), (30, "1")]
        let result = try readEntities(pairs)
        let leader = try XCTUnwrap(leaders(result.drawing.modelSpace).first)
        XCTAssertEqual(leader.lines, lines)
        XCTAssertEqual(leader.arrowSize, 3)
        XCTAssertTrue(leader.hasArrow)
        XCTAssertNil(leader.block)
        let text = try XCTUnwrap(leader.text)
        XCTAssertEqual(text.string, "LEADER_LINE{ see\\Pnote")
        XCTAssertEqual(text.position, SIMD3(19, 11, 0))
        XCTAssertEqual(text.height, 2.5)
        XCTAssertEqual(text.width, 30)
        XCTAssertEqual(text.attachment, 3)
        XCTAssertEqual(text.lineSpacing, 1.2)
        XCTAssertEqual(text.direction, SIMD3(0, 1, 0))
    }

    func testMultileaderTextRotation() throws {
        let pairs = context([(304, "x"), (12, "0"), (22, "0"), (42, "1.5707963267948966")])
        let result = try readEntities([(0, "MULTILEADER")] + pairs)
        let text = try XCTUnwrap(leaders(result.drawing.modelSpace).first?.text)
        XCTAssertEqual(text.direction.x, 0, accuracy: 1e-12)
        XCTAssertEqual(text.direction.y, 1, accuracy: 1e-12)
    }

    func testMultileaderWithBlock() throws {
        let pairs = context([(290, "0"), (296, "1"), (341, "2F"), (15, "19"), (25, "11"), (35, "0")])
        let result = try readEntities([(0, "MULTILEADER")] + pairs + [(42, "0"), (172, "1")])
        let leader = try XCTUnwrap(leaders(result.drawing.modelSpace).first)
        XCTAssertEqual(leader.lines, lines)
        XCTAssertFalse(leader.hasArrow)
        XCTAssertNil(leader.text)
        XCTAssertNil(leader.block)
    }

    func testMultileaderWithInvisibleLines() throws {
        let pairs = context([(304, "x"), (12, "0"), (22, "0")])
        let result = try readEntities([(0, "MULTILEADER")] + pairs + [(170, "0")])
        let leader = try XCTUnwrap(leaders(result.drawing.modelSpace).first)
        XCTAssertEqual(leader.lines.count, 0)
        XCTAssertNotNil(leader.text)
    }

    func testMultileaderWithoutClosingBraces() throws {
        let result = try readEntities([
            (0, "MULTILEADER"), (300, "CONTEXT_DATA{"),
            (302, "LEADER{"), (10, "1"), (20, "1"), (304, "LEADER_LINE{"), (10, "0"), (20, "0"),
            (304, "LEADER_LINE{"), (10, "0"), (20, "2"),
            (302, "LEADER{"), (10, "5"), (20, "5"), (304, "LEADER_LINE{"), (10, "4"), (20, "4"),
            (0, "MULTILEADER"), (301, "}"), (303, "}"), (305, "}"), (304, "x"), (20, "1"),
        ])
        let expected: [[SIMD3<Double>]] = [
            [SIMD3(0, 0, 0), SIMD3(1, 1, 0)],
            [SIMD3(0, 2, 0), SIMD3(1, 1, 0)],
            [SIMD3(4, 4, 0), SIMD3(5, 5, 0)],
        ]
        XCTAssertEqual(leaders(result.drawing.modelSpace).map(\.lines), [expected])
        XCTAssertEqual(result.unreadInModelSpace, 1)
    }
}
