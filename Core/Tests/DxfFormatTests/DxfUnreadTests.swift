import DrawingModel
import XCTest
@testable import DxfFormat

final class DxfUnreadTests: XCTestCase {
    private typealias Pairs = [(Int, String)]

    private func unread(_ kinds: [String]) throws -> Int {
        let result = try readEntities(kinds.flatMap { kind -> Pairs in [(0, kind), (8, "0")] })
        XCTAssertTrue(result.drawing.modelSpace.isEmpty)
        return result.unreadInModelSpace
    }

    func testAcisIsCounted() throws {
        let kinds = [
            "3DSOLID", "REGION", "BODY", "SURFACE", "EXTRUDEDSURFACE", "LOFTEDSURFACE", "REVOLVEDSURFACE",
            "SWEPTSURFACE", "PLANESURFACE", "NURBSURFACE",
        ]
        XCTAssertEqual(try unread(kinds), kinds.count)
    }

    func testProxyIsCounted() throws {
        XCTAssertEqual(try unread(["ACAD_PROXY_ENTITY"]), 1)
    }

    func testUnknownKindIsCounted() throws {
        XCTAssertEqual(try unread(["AEC_WALL", "AEC_WALL"]), 2)
    }

    func testViewportAndWipeoutAreNotCounted() throws {
        XCTAssertEqual(try unread(["VIEWPORT", "WIPEOUT", "OLE2FRAME", "LIGHT", "SUN"]), 0)
    }

    func testStructuralLeftoversAreNotCounted() throws {
        XCTAssertEqual(try unread(["VERTEX", "ATTRIB", "SEQEND", "ENDBLK"]), 0)
    }

    func testUnreadInBlockCountedOnce() throws {
        let insert: Pairs = [(0, "INSERT"), (2, "Part"), (10, "0"), (20, "0")]
        let result = try readEntities(
            insert + insert, blocks: [(0, "BLOCK"), (2, "Part"), (0, "3DSOLID"), (8, "0"), (0, "ENDBLK")])
        XCTAssertEqual(result.unreadInBlocks[Drawing.key("Part")], 1)
        XCTAssertEqual(result.unreadInModelSpace, 0)
        XCTAssertEqual(result.drawing.modelSpace.count, 2)
    }

    func testBadNumberThatIsNotUsedIsIgnored() throws {
        let result = try readEntities([
            (0, "DIMENSION"), (2, "D1"), (10, "nan"), (42, "nan"), (210, "nan"),
            (0, "ACAD_TABLE"), (2, "T1"), (10, "1"), (20, "2"), (30, "0"), (140, "nan"), (40, "nan"),
            (0, "ACAD_TABLE"), (2, "T2"), (10, "1"), (20, "2"), (30, "0"), (11, "1"), (21, "nan"), (31, "0"),
        ])
        XCTAssertEqual(result.drawing.modelSpace.count, 2)
        XCTAssertEqual(result.unreadInModelSpace, 1)
    }

    func testBadCoordinateIsCounted() throws {
        let bad: Pairs = [(10, "NaN"), (20, "0"), (30, "0")]
        for kind in ["TEXT", "MTEXT", "ATTDEF", "TOLERANCE", "INSERT", "ACAD_TABLE", "LEADER", "MULTILEADER"] {
            var pairs: Pairs = [(0, kind), (1, "x"), (2, "x")]
            pairs += bad
            // Another place for the number, where it is not the first of the point.
            pairs += [(0, kind), (1, "x"), (2, "x"), (10, "0"), (20, "1e999"), (30, "0")]
            let result = try readEntities(pairs)
            XCTAssertTrue(result.drawing.modelSpace.isEmpty, kind)
            XCTAssertEqual(result.unreadInModelSpace, 2, kind)
        }
    }
}
