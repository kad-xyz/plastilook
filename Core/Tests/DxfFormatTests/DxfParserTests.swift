import DrawingModel
import XCTest
@testable import DxfFormat

/// Stands in for the decoders of real entities.
private struct StubDecoder: DxfEntityDecoder {
    var body: @Sendable (DxfEntityRecord, DxfEncoding) -> [EntityGeometry]?

    func decode(_ record: DxfEntityRecord, _ encoding: DxfEncoding) -> [EntityGeometry]? {
        body(record, encoding)
    }

    static let line = StubDecoder { record, _ in
        guard record.kind == "LINE" else { return nil }
        return [.line(record.point(10) ?? .zero, record.point(11) ?? .zero)]
    }

    /// A circle whose radius is the number of subentities.
    static let children = StubDecoder { record, _ in
        guard record.kind == "POLYLINE" || record.kind == "INSERT" else { return nil }
        return [.circle(center: .zero, radius: Double(record.children.count))]
    }
}

final class DxfParserTests: XCTestCase {
    private typealias Pairs = [(Int, String)]

    private func section(_ name: String, _ pairs: Pairs) -> Pairs {
        [(0, "SECTION"), (2, name)] + pairs + [(0, "ENDSEC")]
    }

    private func table(_ name: String, _ entries: Pairs) -> Pairs {
        section("TABLES", [(0, "TABLE"), (2, name), (70, "1")] + entries + [(0, "ENDTAB")])
    }

    private func line(_ x: Int, _ extra: Pairs = []) -> Pairs {
        [(0, "LINE"), (8, "0")] + extra
            + [(10, "\(x)"), (20, "0"), (30, "0"), (11, "\(x)"), (21, "5"), (31, "0")]
    }

    private func read(
        _ data: Data, limits: DxfLimits = DxfLimits(), decoders: [any DxfEntityDecoder] = [StubDecoder.line]
    ) throws -> DxfReadResult {
        try DxfParser.read(data, limits: limits, decoders: decoders, isCancelled: { false })
    }

    private func read(
        _ pairs: Pairs, limits: DxfLimits = DxfLimits(), decoders: [any DxfEntityDecoder] = [StubDecoder.line]
    ) throws -> DxfReadResult {
        try read(dxf(pairs + [(0, "EOF")]), limits: limits, decoders: decoders)
    }

    /// The X coordinates where the lines start.
    private func starts(_ entities: [Entity]) -> [Double] {
        entities.compactMap { entity in
            if case .line(let start, _) = entity.geometry { return start.x }
            return nil
        }
    }

    private func assertThrows(
        _ expected: DxfError, file: StaticString = #filePath, line: UInt = #line, _ body: () throws -> Void
    ) {
        XCTAssertThrowsError(try body(), file: file, line: line) {
            XCTAssertEqual($0 as? DxfError, expected, file: file, line: line)
        }
    }

    // MARK: Header and tables

    func testHeader() throws {
        let result = try read(section("HEADER", [
            (9, "$ACADVER"), (1, "AC1027"), (9, "$DWGCODEPAGE"), (3, "ANSI_1251"),
            (9, "$EXTMIN"), (10, "1"), (20, "2"), (30, "3"),
            (9, "$INSUNITS"), (70, "4"), (9, "$MEASUREMENT"), (70, "0"), (9, "$LTSCALE"), (40, "2.5"),
        ]))
        let header = result.drawing.header
        XCTAssertEqual(header.formatVersion, "AC1027")
        XCTAssertEqual(header.units, .millimeters)
        XCTAssertFalse(header.isMetric)
        XCTAssertEqual(header.lineTypeScale, 2.5)
        XCTAssertFalse(result.isTruncated)
    }

    func testHeaderDefaults() throws {
        let header = try read(section("ENTITIES", [])).drawing.header
        XCTAssertNil(header.formatVersion)
        XCTAssertEqual(header.units, .unitless)
        XCTAssertTrue(header.isMetric)
        XCTAssertEqual(header.lineTypeScale, 1)
    }

    func testCodePageOfHeaderIsUsed() throws {
        var data = dxf(section("HEADER", [(9, "$ACADVER"), (1, "AC1015"), (9, "$DWGCODEPAGE"), (3, "ANSI_1251")]))
        data += dxf([(0, "SECTION"), (2, "TABLES"), (0, "LAYER")])
        data += Data("2\r\n".utf8) + Data([0xCA, 0xEE, 0xED, 0xF2, 0xF3, 0xF0]) + Data("\r\n".utf8)
        data += dxf([(0, "ENDSEC"), (0, "EOF")])
        XCTAssertEqual(try read(data).drawing.layers["КОНТУР"]?.name, "Контур")
    }

    func testLayers() throws {
        let layers = try read(table("LAYER", [
            (0, "LAYER"), (2, "Walls"), (70, "0"), (62, "3"), (6, "DASHED"),
            (0, "LAYER"), (2, "Off"), (70, "0"), (62, "-5"), (6, "Continuous"),
            (0, "LAYER"), (2, "Frozen"), (70, "65"), (62, "7"),
            (0, "LAYER"), (2, "True"), (70, "0"), (62, "1"), (420, "1122867"),
        ])).drawing.layers
        XCTAssertEqual(layers.count, 4)
        let walls = try XCTUnwrap(layers[Drawing.key("walls")])
        XCTAssertEqual(walls.name, "Walls")
        XCTAssertEqual(walls.color, .index(3))
        XCTAssertEqual(walls.lineType, "DASHED")
        XCTAssertTrue(walls.isVisible)
        let off = try XCTUnwrap(layers["OFF"])
        XCTAssertEqual(off.color, .index(5))
        XCTAssertFalse(off.isVisible)
        XCTAssertEqual(layers["FROZEN"]?.isVisible, false)
        XCTAssertEqual(layers["TRUE"]?.color, .rgb(0x11, 0x22, 0x33))
    }

    func testLineTypePattern() throws {
        let lineTypes = try read(table("LTYPE", [
            (0, "LTYPE"), (2, "DashDot"), (70, "0"), (3, "Dash dot __ . __"), (72, "65"), (73, "4"), (40, "2"),
            (49, "1.25"), (74, "0"), (49, "-0.25"), (74, "0"), (49, "0"), (74, "0"), (49, "-0.5"), (74, "0"),
        ])).drawing.lineTypes
        XCTAssertEqual(lineTypes["DASHDOT"]?.name, "DashDot")
        XCTAssertEqual(lineTypes["DASHDOT"]?.pattern, [1.25, -0.25, 0, -0.5])
    }

    func testTextStyle() throws {
        let styles = try read(table("STYLE", [
            (0, "STYLE"), (2, "Notes"), (70, "0"), (40, "2.5"), (41, "0.8"), (50, "15"), (71, "6"), (42, "3"),
            (3, "arial.ttf"), (4, ""), (1001, "OTHER"), (1000, "wrong"), (1001, "ACAD"), (1000, "Arial"), (1071, "34"),
            (0, "STYLE"), (2, "Plain"), (3, "txt"),
        ])).drawing.textStyles
        let notes = try XCTUnwrap(styles["NOTES"])
        XCTAssertEqual(notes.fontFile, "arial.ttf")
        XCTAssertEqual(notes.fontFamily, "Arial")
        XCTAssertEqual(notes.fixedHeight, 2.5)
        XCTAssertEqual(notes.widthFactor, 0.8)
        XCTAssertEqual(notes.oblique, .pi / 12, accuracy: 1e-12)
        XCTAssertTrue(notes.isBackward)
        XCTAssertTrue(notes.isUpsideDown)
        let plain = try XCTUnwrap(styles["PLAIN"])
        XCTAssertNil(plain.fontFamily)
        XCTAssertEqual(plain.widthFactor, 1)
        XCTAssertFalse(plain.isBackward)
    }

    // MARK: Blocks and entities

    func testBlocksAndModelSpace() throws {
        var blocks: Pairs = [
            (0, "BLOCK"), (8, "0"), (2, "Door"), (70, "0"), (10, "1"), (20, "2"), (30, "3"), (3, "Door"), (1, ""),
        ]
        blocks += line(7)
        blocks += [
            (0, "3DSOLID"), (8, "0"), (0, "ENDBLK"), (5, "1F"), (8, "0"),
            (0, "BLOCK"), (2, "Site"), (70, "4"), (1, "site.dwg"), (0, "ENDBLK"),
            (0, "BLOCK"), (2, "*Paper_Space0"), (70, "0"),
        ]
        blocks += line(8)
        blocks += [(0, "ENDBLK")]
        var pairs = section("CLASSES", [(0, "CLASS"), (1, "X")])
        pairs += section("BLOCKS", blocks)
        pairs += section("ENTITIES", line(9))
        pairs += section("OBJECTS", [(0, "DICTIONARY"), (5, "C")])
        let result = try read(pairs)
        let door = try XCTUnwrap(result.drawing.blocks["DOOR"])
        XCTAssertEqual(door.name, "Door")
        XCTAssertEqual(door.basePoint, SIMD3(1, 2, 3))
        XCTAssertEqual(starts(door.entities), [7])
        XCTAssertFalse(door.isExternalReference)
        XCTAssertEqual(result.drawing.blocks["SITE"]?.isExternalReference, true)
        XCTAssertEqual(result.drawing.blocks.count, 2)
        XCTAssertEqual(starts(result.drawing.modelSpace), [9])
        XCTAssertEqual(result.unreadInBlocks, ["DOOR": 1])
        XCTAssertEqual(result.unreadInModelSpace, 0)
        XCTAssertFalse(result.isTruncated)
    }

    func testPaperSpaceIsCountedNotRead() throws {
        let result = try read(section("ENTITIES", line(1) + line(2, [(67, "1")]) + line(3, [(67, "0")])
            + [(0, "VIEWPORT"), (67, "1")]))
        XCTAssertEqual(starts(result.drawing.modelSpace), [1, 3])
        XCTAssertEqual(result.drawing.paperSpaceEntityCount, 2)
        XCTAssertEqual(result.unreadInModelSpace, 0)
    }

    func testCommonProperties() throws {
        let pairs: Pairs = [
            (0, "LINE"), (5, "1aF"), (100, "AcDbEntity"), (8, "Walls"), (6, "Dashed"), (62, "3"), (48, "0.5"),
            (60, "1"), (440, "33554559"), (420, "16711935"), (39, "2"), (10, "0"),
            (210, "0"), (220, "0"), (230, "-1"),
            (0, "LINE"), (62, "0"), (6, "ByLayer"), (440, "0"),
            (0, "LINE"), (62, "5"), (210, "0"), (220, "0"), (230, "0"),
            (0, "LINE"), (62, "256"),
        ]
        let all = try read(section("ENTITIES", pairs)).drawing.modelSpace.map(\.properties)
        XCTAssertEqual(all.count, 4)
        guard all.count == 4 else { return }
        XCTAssertEqual(all[0].handle, 0x1AF)
        XCTAssertEqual(all[0].layer, "Walls")
        XCTAssertEqual(all[0].lineType, "Dashed")
        XCTAssertEqual(all[0].color, .rgb(255, 0, 255))
        XCTAssertEqual(all[0].lineTypeScale, 0.5)
        XCTAssertFalse(all[0].isVisible)
        XCTAssertEqual(try XCTUnwrap(all[0].transparency), 127.0 / 255, accuracy: 1e-12)
        XCTAssertEqual(all[0].thickness, 2)
        XCTAssertEqual(all[0].extrusion, SIMD3(0, 0, -1))
        XCTAssertNil(all[1].handle)
        XCTAssertEqual(all[1].layer, "0")
        XCTAssertEqual(all[1].color, .byBlock)
        XCTAssertNil(all[1].lineType)
        XCTAssertNil(all[1].transparency)
        XCTAssertTrue(all[1].isVisible)
        XCTAssertEqual(all[2].color, .index(5))
        XCTAssertEqual(all[2].extrusion, SIMD3(0, 0, 1))
        XCTAssertEqual(all[3].color, .byLayer)
    }

    func testSubentitiesBelongToTheirOwner() throws {
        let result = try read(section("ENTITIES", [
            (0, "POLYLINE"), (66, "1"), (0, "VERTEX"), (10, "1"), (0, "VERTEX"), (10, "2"), (0, "SEQEND"), (8, "0"),
            (0, "INSERT"), (66, "1"), (2, "Door"), (0, "ATTRIB"), (1, "12"), (0, "SEQEND"),
            (0, "INSERT"), (2, "Door"),
        ] + line(4)), decoders: [StubDecoder.children, StubDecoder.line])
        let counts = result.drawing.modelSpace.compactMap { entity -> Double? in
            if case .circle(_, let radius) = entity.geometry { return radius }
            return nil
        }
        XCTAssertEqual(counts, [2, 1, 0])
        XCTAssertEqual(starts(result.drawing.modelSpace), [4])
        XCTAssertEqual(result.unreadInModelSpace, 0)
    }

    func testBinaryFile() throws {
        let data = binaryDxf([
            (0, .text("SECTION")), (2, .text("ENTITIES")), (0, .text("LINE")), (8, .text("0")), (62, .int16(2)),
            (10, .real(6)), (20, .real(0)), (0, .text("ENDSEC")), (0, .text("EOF")),
        ])
        let entities = try read(data).drawing.modelSpace
        XCTAssertEqual(starts(entities), [6])
        XCTAssertEqual(entities.first?.properties.color, .index(2))
    }

    // MARK: Broken files

    func testTruncatedFile() throws {
        let whole = dxf([(0, "SECTION"), (2, "ENTITIES")] + line(1) + line(2))
        let result = try read(whole + dxf([(0, "LINE"), (10, "3")]) + Data("20\r\n".utf8))
        XCTAssertTrue(result.isTruncated)
        XCTAssertEqual(starts(result.drawing.modelSpace), [1, 2])
        // Half a line would be drawn in the wrong place.
        XCTAssertEqual(result.unreadInModelSpace, 1)
    }

    func testTruncatedBlock() throws {
        let data = dxf([(0, "SECTION"), (2, "BLOCKS"), (0, "BLOCK"), (2, "A")] + line(1) + [(0, "LINE")])
        let result = try read(data)
        XCTAssertTrue(result.isTruncated)
        XCTAssertEqual(starts(result.drawing.blocks["A"]?.entities ?? []), [1])
    }

    func testDamageAfterEntities() throws {
        let start: Pairs = [(0, "SECTION"), (2, "ENTITIES")]
        let result = try read(dxf(start + line(1) + line(2)) + Data("garbage\r\nmore\r\n".utf8))
        XCTAssertTrue(result.isTruncated)
        XCTAssertEqual(starts(result.drawing.modelSpace), [1])
        assertThrows(.damaged) { _ = try self.read(dxf(start) + Data("garbage\r\nmore\r\n".utf8)) }
    }

    func testNoEof() throws {
        let result = try read(dxf(section("ENTITIES", line(1))))
        XCTAssertEqual(starts(result.drawing.modelSpace), [1])
        XCTAssertFalse(result.isTruncated)
    }

    func testEmptyData() {
        assertThrows(.wrongFormat) { _ = try self.read(Data()) }
    }

    func testOnlyGarbageSections() {
        assertThrows(.damaged) {
            _ = try self.read(self.section("FOO", [(0, "BAR"), (1, "x")]) + self.section("BAZ", []))
        }
        assertThrows(.damaged) { _ = try self.read([(5, "1"), (1, "x")]) }
    }

    // MARK: Limits

    func testEntityLimit() throws {
        var limits = DxfLimits()
        limits.maxEntities = 10
        let result = try read(section("ENTITIES", (0..<50).flatMap { line($0) }), limits: limits)
        XCTAssertEqual(starts(result.drawing.modelSpace), (0..<10).map(Double.init))
        XCTAssertEqual(result.unreadInModelSpace, 40)
    }

    func testLimitsOfABinaryFile() throws {
        var limits = DxfLimits()
        limits.maxEntities = 3
        limits.maxVerticesPerEntity = 10
        func polyline(_ count: Int) -> [(Int, DxfTestValue)] {
            [(0, .text("LWPOLYLINE"))] + (0..<count).flatMap { [(10, .real(Double($0))), (20, .real(0))] }
        }
        for oneByteCodes in [false, true] {
            let pairs = [(0, DxfTestValue.text("SECTION")), (2, .text("ENTITIES"))] + polyline(11) + polyline(10)
                + polyline(2) + polyline(2) + polyline(2) + [(0, .text("ENDSEC")), (0, .text("EOF"))]
            let result = try DxfParser.read(
                binaryDxf(pairs, oneByteCodes: oneByteCodes), limits: limits, isCancelled: { false })
            XCTAssertEqual(result.drawing.modelSpace.count, 3)
            XCTAssertEqual(result.unreadInModelSpace, 2)
        }
    }

    /// Names of the format are short. Longer ones are not decoded, wherever they are.
    func testLongNames() throws {
        for (length, isKept) in [(256, true), (257, false), (5_000_000, false)] {
            let long = String(repeating: "x", count: length)
            let header: Pairs = [(9, long), (1, long), (9, "$ACADVER"), (1, long), (9, "$DWGCODEPAGE"), (3, long)]
            let pairs = section("HEADER", header) + section(long, [(0, long)])
                + section("ENTITIES", [(0, long), (8, "0")] + line(1))
            var binary: [(Int, DxfTestValue)] = []
            for (code, value) in pairs + [(0, "EOF")] {
                binary.append((code, Double(value).flatMap { (10...39).contains(code) ? .real($0) : nil } ?? .text(value)))
            }
            for data in [dxf(pairs + [(0, "EOF")]), binaryDxf(binary)] {
                let result = try read(data)
                XCTAssertEqual(result.drawing.header.formatVersion, isKept ? long : nil)
                XCTAssertEqual(starts(result.drawing.modelSpace), [1])
                // Still an entity, of an unknown kind.
                XCTAssertEqual(result.unreadInModelSpace, 1)
                XCTAssertFalse(result.isTruncated)
            }
        }
    }

    func testBlockLimit() throws {
        var limits = DxfLimits()
        limits.maxBlocks = 1
        var blocks: Pairs = [(0, "BLOCK"), (2, "A")]
        blocks += line(1)
        blocks += [(0, "ENDBLK"), (0, "BLOCK"), (2, "B")]
        blocks += line(2)
        blocks += [(0, "ENDBLK")]
        let result = try read(section("BLOCKS", blocks), limits: limits)
        XCTAssertEqual(Array(result.drawing.blocks.keys), ["A"])
    }

    func testPairTakesLittleMemory() {
        XCTAssertEqual(MemoryLayout<DxfPair>.stride, 24)
    }

    /// Above 65,536 pairs, where the rest is counted first.
    func testPairLimit() throws {
        var limits = DxfLimits()
        limits.maxVerticesPerEntity = 5000
        let limit = limits.maxPairsPerEntity
        XCTAssertGreaterThan(limit, 1 << 16)
        for (count, isRead) in [(limit - 1, true), (limit, false), (2 * limit, false)] {
            // The pair that starts the entity counts too.
            var pairs = line(1)
            pairs += Pairs(repeating: (70, "0"), count: count - pairs.count)
            pairs += line(2)
            let result = try readEntities(pairs, limits: limits)
            XCTAssertEqual(starts(result.drawing.modelSpace), isRead ? [1, 2] : [2], "\(count)")
            XCTAssertEqual(result.unreadInModelSpace, isRead ? 0 : 1, "\(count)")
        }
    }

    /// Above 4,096 subentities, where the rest is counted first.
    func testSubentityLimit() throws {
        var limits = DxfLimits()
        limits.maxVerticesPerEntity = 5000
        // The last has too many pairs in all, though not too many vertices.
        for (count, size, isRead) in [(5000, 2, true), (5001, 2, false), (20_000, 2, false), (4500, 20, false)] {
            var pairs: Pairs = [(0, "POLYLINE")]
            for i in 0..<count {
                pairs += [(0, "VERTEX"), (10, "\(i)")]
                pairs += Pairs(repeating: (70, "0"), count: size - 1)
            }
            pairs += [(0, "SEQEND")]
            pairs += line(2)
            let result = try readEntities(pairs, limits: limits)
            XCTAssertEqual(result.drawing.modelSpace.count, isRead ? 2 : 1, "\(count)")
            XCTAssertEqual(result.unreadInModelSpace, isRead ? 0 : 1, "\(count)")
            guard isRead, case .polyline(let polyline)? = result.drawing.modelSpace.first?.geometry else { continue }
            XCTAssertEqual(polyline.vertices.map(\.position.x), (0..<count).map(Double.init))
        }
    }

    func testTextBytesLimit() throws {
        var limits = DxfLimits()
        limits.maxTextBytesPerEntity = 100
        for (count, isRead) in [(49, true), (51, false)] {
            let chunk = String(repeating: "a", count: count)
            let pairs: Pairs = [(0, "MTEXT"), (10, "0"), (20, "0"), (40, "1"), (3, chunk), (1, chunk)] + line(1)
            let result = try readEntities(pairs, limits: limits)
            XCTAssertEqual(result.drawing.modelSpace.count, isRead ? 2 : 1)
            XCTAssertEqual(result.unreadInModelSpace, isRead ? 0 : 1)
        }
    }

    /// Many entities, each just below the limits of one, and a line after them.
    private func manyLarge(_ limits: DxfLimits) -> [(name: String, pairs: Pairs)] {
        // The least a file needs for a vertex.
        let polyline: Pairs = [(0, "LWPOLYLINE")]
            + Pairs(repeating: (10, "1"), count: limits.maxVerticesPerEntity - 1)
        let faces = limits.maxTrianglesPerMesh - 1
        var mesh: Pairs = [(0, "MESH"), (93, "\(faces * 4)")]
        for _ in 0..<faces { mesh += [(90, "3"), (90, "0"), (90, "1"), (90, "2")] }
        return [polyline, mesh].map { entity in
            var pairs: Pairs = []
            for _ in 0..<10 { pairs += entity }
            pairs += line(1)
            return (entity[0].1, pairs)
        }
    }

    private var smallLimits: DxfLimits {
        var limits = DxfLimits()
        limits.maxVerticesPerEntity = 1000
        limits.maxTrianglesPerMesh = 1000
        limits.maxKeptBytes = 200_000
        return limits
    }

    /// 48 bytes for a vertex, 72 for a triangle, and what is smaller fits after them.
    private let keptOfLarge = ["LWPOLYLINE": 4, "MESH": 2]

    func testKeptBytesLimit() throws {
        for (name, pairs) in manyLarge(smallLimits) {
            let result = try readEntities(pairs, limits: smallLimits)
            let kept = try XCTUnwrap(keptOfLarge[name])
            XCTAssertEqual(result.drawing.modelSpace.count, kept + 1, name)
            XCTAssertEqual(starts(result.drawing.modelSpace), [1], name)
            XCTAssertEqual(result.unreadInModelSpace, 10 - kept, name)

            var limits = smallLimits
            limits.maxKeptBytes = DxfLimits().maxKeptBytes
            XCTAssertEqual(try readEntities(pairs, limits: limits).unreadInModelSpace, 0, name)
        }
    }

    func testKeptBytesLimitInAnUnusedBlock() throws {
        for (name, pairs) in manyLarge(smallLimits) {
            let block: Pairs = [(0, "BLOCK"), (2, "A")] + pairs + [(0, "ENDBLK")]
            let result = try readEntities(line(2), blocks: block, limits: smallLimits)
            let kept = try XCTUnwrap(keptOfLarge[name])
            XCTAssertEqual(result.drawing.blocks["A"]?.entities.count, kept + 1, name)
            XCTAssertEqual(result.unreadInBlocks, ["A": 10 - kept], name)
            // The rest of the drawing is still there, and nothing visible is missing.
            XCTAssertEqual(starts(result.drawing.modelSpace), [2], name)
            XCTAssertEqual(result.unreadInModelSpace, 0, name)
        }
    }

    func testKeptBytesLimitCountsNames() throws {
        var limits = DxfLimits()
        limits.maxKeptBytes = 40_000
        func unread(_ layer: (Int) -> String) throws -> Int {
            let lines = (0..<100).flatMap { i in line(i, [(8, layer(i))]).filter { $0.1 != "0" || $0.0 != 8 } }
            return try readEntities(lines, limits: limits).unreadInModelSpace
        }
        let name = String(repeating: "a", count: 1000)
        XCTAssertEqual(try unread { _ in "a" }, 0)
        // Kept once for all.
        XCTAssertEqual(try unread { _ in name }, 0)
        XCTAssertGreaterThan(try unread { name + "\($0)" }, 50)
    }

    func testKeptBytesLimitCountsTablesAndBlocks() throws {
        var limits = DxfLimits()
        limits.maxKeptBytes = 10_000
        var layers: Pairs = [], blocks: Pairs = []
        for i in 0..<10 {
            let name = String(repeating: "a", count: 1000) + "\(i)"
            layers += [(0, "LAYER"), (2, name)]
            blocks += [(0, "BLOCK"), (2, name), (0, "ENDBLK")]
        }
        // Each name is there twice, once as the key.
        let withLayers = try readEntities(line(1), tables: layers, limits: limits)
        XCTAssertEqual(withLayers.drawing.layers.count, 4)
        let withBlocks = try readEntities(line(1), blocks: blocks, limits: limits)
        XCTAssertEqual(withBlocks.drawing.blocks.count, 4)
        for result in [withLayers, withBlocks] { XCTAssertEqual(starts(result.drawing.modelSpace), [1]) }
    }

    func testTooLargeEntityIsUnread() throws {
        var limits = DxfLimits()
        limits.maxVerticesPerEntity = 1
        var pairs: Pairs = [(0, "POLYLINE")]
        pairs += Pairs(repeating: (0, "VERTEX"), count: 5000)
        pairs += [(0, "SEQEND")]
        pairs += line(1)
        let result = try read(
            section("ENTITIES", pairs),
            limits: limits, decoders: [StubDecoder.children, StubDecoder.line])
        XCTAssertEqual(result.drawing.modelSpace.count, 1)
        XCTAssertEqual(starts(result.drawing.modelSpace), [1])
        XCTAssertEqual(result.unreadInModelSpace, 1)
    }

    func testCancelled() {
        let small = dxf(section("ENTITIES", line(1)))
        assertThrows(.cancelled) { _ = try DxfParser.read(small, isCancelled: { true }) }
        let large = dxf(section("ENTITIES", (0..<5000).flatMap { line($0) }))
        var calls = 0
        assertThrows(.cancelled) {
            _ = try DxfParser.read(large, isCancelled: {
                calls += 1
                return calls == 3
            })
        }
    }

    // MARK: Thumbnail

    func testThumbnailOnly() throws {
        let picture = Data([0x28, 0, 0, 0, 0xFF])
        let thumbnail = section("THUMBNAILIMAGE", [(90, "5"), (310, "28000000"), (310, "FF")])
        let intact = dxf(section("ENTITIES", line(1)) + thumbnail + [(0, "EOF")])
        XCTAssertEqual(DxfParser.thumbnail(in: intact), picture)

        let broken = dxf([(0, "SECTION"), (2, "ENTITIES")] + line(1)) + Data("garbage\r\nmore\r\n".utf8)
            + dxf(thumbnail)
        XCTAssertEqual(DxfParser.thumbnail(in: broken), picture)

        let named = dxf(thumbnail + section("ENTITIES", [(0, "TEXT"), (1, "THUMBNAILIMAGE"), (8, "0")]))
        XCTAssertEqual(DxfParser.thumbnail(in: named), picture)

        XCTAssertNil(DxfParser.thumbnail(in: dxf(section("ENTITIES", line(1)))))
        XCTAssertNil(DxfParser.thumbnail(in: Data()))
    }

    func testThumbnailIsLimited() {
        let line = String(repeating: "28", count: 1 << 20)
        func file(_ megabytes: Int) -> Data {
            // In front, and with much behind it.
            dxf(section("THUMBNAILIMAGE", Pairs(repeating: (310, line), count: megabytes))
                + [(999, String(repeating: "x", count: 40 << 20))])
        }
        XCTAssertEqual(DxfParser.thumbnail(in: file(16))?.count, DxfParser.maxPictureBytes)
        XCTAssertNil(DxfParser.thumbnail(in: file(17)))

        let chunk = [(310, DxfTestValue.chunk(Data(repeating: 1, count: 255)))]
        for (count, isRead) in [(DxfParser.maxPictureBytes / 255, true), (DxfParser.maxPictureBytes / 255 + 1, false)] {
            let pairs = [(0, DxfTestValue.text("SECTION")), (2, .text("THUMBNAILIMAGE"))]
                + Array(repeating: chunk[0], count: count) + [(0, .text("ENDSEC")), (0, .text("EOF"))]
            XCTAssertEqual(DxfParser.thumbnail(in: binaryDxf(pairs))?.count, isRead ? count * 255 : nil)
        }
    }

    func testBinaryThumbnail() {
        let picture = Data([0x28, 0, 0, 0])
        for oneByteCodes in [false, true] {
            let data = binaryDxf([
                (0, .text("SECTION")), (2, .text("ENTITIES")), (0, .text("ENDSEC")),
                (0, .text("SECTION")), (2, .text("THUMBNAILIMAGE")), (90, .int32(4)), (310, .chunk(picture)),
                (0, .text("ENDSEC")), (0, .text("EOF")),
            ], oneByteCodes: oneByteCodes)
            XCTAssertEqual(DxfParser.thumbnail(in: data), picture)
        }
    }
}
