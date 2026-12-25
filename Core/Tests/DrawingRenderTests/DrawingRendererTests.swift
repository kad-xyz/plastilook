import DrawingModel
import DrawingRender
import Foundation
import ModelCore
import simd
import XCTest

final class DrawingRendererTests: XCTestCase {
    private let metric = DrawingHeader(isMetric: true)

    // MARK: - Parts

    func testLineBecomesEdgePart() throws {
        let drawing = Drawing(
            header: metric, layers: ["WALLS": Layer(name: "Walls", color: .index(1))],
            modelSpace: [line(Point(0, 0, 0), Point(10, 0, 0), EntityProperties(layer: "walls"))])
        let model = try render(drawing)
        XCTAssertEqual(model.parts.count, 1)
        let part = try XCTUnwrap(model.parts.first)
        XCTAssertTrue(part.indices.isEmpty)
        XCTAssertEqual(part.edgeColor, SIMD4(1, 0, 0, 1))
        XCTAssertNil(part.color)
        XCTAssertEqual(part.edges, [[SIMD3(-5, 0, 0), SIMD3(5, 0, 0)]])
        XCTAssertFalse(model.isApproximate)
        XCTAssertNil(model.fallbackReason)
    }

    func testPartsGroupedByColor() throws {
        let entities = (0..<1000).map { i in
            let color = EntityColor.index(i % 2 == 0 ? 1 : 5)
            return line(Point(0, Double(i), 0), Point(10, Double(i), 0), EntityProperties(color: color))
        }
        let model = try render(entities)
        XCTAssertEqual(model.parts.map(\.edges.count), [500, 500])
        XCTAssertEqual(model.parts.map(\.edgeColor), [SIMD4(1, 0, 0, 1), SIMD4(0, 0, 1, 1)])
    }

    func testManyColorsStayFewParts() throws {
        let entities = (0..<5000).map { i in
            let color = EntityColor.rgb(UInt8(i % 256), UInt8(i / 256), UInt8(i * 7 % 256))
            return line(Point(0, Double(i), 0), Point(10, Double(i), 0), EntityProperties(color: color))
        }
        let model = try render(entities)
        XCTAssertLessThan(model.parts.count, 600)
        XCTAssertEqual(model.lines.count, 5000)
    }

    func testManyColorsKeepWhatIsHardlyOpaque() throws {
        let entities = (0..<2000).map { i in
            let color = EntityColor.rgb(UInt8(i % 256), UInt8(i / 256), 0)
            return line(
                Point(0, Double(i), 0), Point(10, Double(i), 0), EntityProperties(color: color, transparency: 0.05))
        }
        let model = try render(entities)
        XCTAssertLessThan(model.parts.count, 600)
        XCTAssertTrue(model.parts.allSatisfy { ($0.edgeColor?.w ?? 0) > 0 })
    }

    func testPartOrder() throws {
        let square = [Point(0, 0, 0), Point(10, 0, 0), Point(10, 10, 0), Point(0, 10, 0)]
        let loop = HatchLoop(edges: [
            .polyline(Polyline(vertices: square.map { PolylineVertex(position: $0) }, isClosed: true)),
        ])
        let family = HatchPatternLine(angle: 0, offset: SIMD2(0, 1))
        let model = try render([
            Entity(geometry: .hatch(Hatch(loops: [loop], isSolid: false, pattern: [family]))),
            Entity(geometry: .hatch(Hatch(loops: [loop]))),
            line(Point(0, 0, 0), Point(100, 0, 0)),
            Entity(geometry: .text(Text(string: "Н", position: .zero, height: 10))),
            Entity(geometry: .fill([Point(0, 0, 0), Point(10, 0, 0), Point(0, 10, 0), Point(10, 10, 0)])),
        ])
        XCTAssertEqual(model.parts.map(\.name), ["hatches", "patterns", "fills", "lines", "text"])
        XCTAssertEqual(model.parts.map(\.indices.isEmpty), [false, true, false, true, false])
        XCTAssertEqual(model.parts.map(\.isArea), [true, false, false, false, false])
        XCTAssertTrue(model.parts.allSatisfy { $0.positions.count == $0.normals.count })
        XCTAssertEqual(model.drawing?.objectCount, 5)
    }

    func testTransparency() throws {
        let corners = [Point(0, 0, 0), Point(10, 0, 0), Point(0, 10, 0), Point(10, 10, 0)]
        let model = try render([
            Entity(properties: EntityProperties(color: .index(1), transparency: 0.5), geometry: .fill(corners)),
            Entity(properties: EntityProperties(color: .index(1)), geometry: .fill(corners)),
            Entity(properties: EntityProperties(transparency: 0.5), geometry: .fill(corners)),
            Entity(geometry: .fill(corners)),
        ])
        XCTAssertEqual(model.parts.map(\.color), [SIMD4(1, 0, 0, 0.5), SIMD4(1, 0, 0, 1), nil])
    }

    // MARK: - What is drawn

    func testLayerOffIsNotDrawn() throws {
        let drawing = Drawing(
            header: metric, layers: ["OFF": Layer(name: "Off", isVisible: false)],
            modelSpace: [
                line(.zero, Point(10, 0, 0)), line(.zero, Point(0, 500, 0), EntityProperties(layer: "off")),
                line(.zero, Point(.nan, 0, 0), EntityProperties(layer: "off")),
            ])
        let model = try render(drawing)
        assertEqual(model.size, Point(10, 0, 0))
        XCTAssertEqual(model.unreadPartCount, 0)
        XCTAssertEqual(model.drawing?.objectCount, 1)
    }

    func testDenseMeshHasNoEdges() throws {
        for (count, lineCount) in [(100_000, 3), (100_001, 0)] {
            let mesh = PolygonMesh(
                vertices: [.zero, Point(1, 0, 0), Point(0, 1, 0)], faces: Array(repeating: [0, 1, 2], count: count))
            let model = try render([Entity(geometry: .mesh(mesh))])
            XCTAssertEqual(model.triangleCount, count)
            XCTAssertEqual(model.lines.count, lineCount)
        }
    }

    func testPointsOfDimensionsAreLeftOut() throws {
        let point = EntityGeometry.point(Point(5, 5, 0))
        let model = try render([
            line(.zero, Point(10, 0, 0), EntityProperties(layer: "Defpoints")),
            Entity(properties: EntityProperties(layer: "DEFPOINTS"), geometry: point),
            Entity(geometry: point),
        ])
        // The line, and a cross for the other point.
        XCTAssertEqual(model.lines.count, 3)
        XCTAssertEqual(model.drawing?.objectCount, 2)
        XCTAssertEqual(model.unreadPartCount, 0)
    }

    func testInvisibleEntity() throws {
        let hidden = EntityProperties(isVisible: false)
        let model = try render([line(.zero, Point(10, 0, 0)), line(.zero, Point(0, 500, 0), hidden)])
        XCTAssertEqual(model.lines.count, 1)
        XCTAssertEqual(model.unreadPartCount, 0)
    }

    func testBadCoordinatesAreCounted() throws {
        let model = try render([
            line(.zero, Point(10, 0, 0)), line(.zero, Point(1e300, 0, 0)),
            Entity(geometry: .circle(center: Point(.nan, 0, 0), radius: 1)),
            Entity(geometry: .unsupported(kind: "BODY")),
            // Nothing to see here: not counted.
            line(Point(1, 1, 0), Point(1, 1, 0)), Entity(geometry: .circle(center: .zero, radius: 0)),
        ])
        XCTAssertEqual(model.unreadPartCount, 3)
        XCTAssertEqual(model.drawing?.objectCount, 1)
        assertEqual(model.size, Point(10, 0, 0))
    }

    func testFillCornersGoAround() throws {
        let model = try render([
            Entity(geometry: .fill([Point(0, 0, 0), Point(10, 0, 0), Point(0, 5, 0), Point(10, 5, 0)])),
            Entity(geometry: .fill([Point(20, 0, 0), Point(30, 0, 0), Point(20, 5, 0), Point(20, 5, 0)])),
        ])
        XCTAssertEqual(model.area, 75, accuracy: 1e-3)
        XCTAssertTrue(model.parts[0].normals.allSatisfy { $0 == SIMD3(0, 0, 1) })
    }

    func testWidePolyline() throws {
        let vertices = [Point(0, 0, 0), Point(10, 0, 0)].map { PolylineVertex(position: $0) }
        let model = try render([Entity(geometry: .polyline(Polyline(vertices: vertices, constantWidth: 2)))])
        XCTAssertEqual(model.area, 20, accuracy: 1e-3)
        assertEqual(model.size, Point(10, 2, 0))
    }

    func testFaceHidesEdges() throws {
        let corners = [Point(0, 0, 0), Point(10, 0, 0), Point(10, 10, 5), Point(0, 10, 5)]
        let model = try render([Entity(geometry: .face(corners, hiddenEdges: 0b0101))])
        XCTAssertEqual(model.lines.count, 2)
        XCTAssertEqual(model.triangleCount, 2)
    }

    func testMeshSharesEdges() throws {
        let vertices = [Point(0, 0, 0), Point(1, 0, 0), Point(1, 1, 0), Point(0, 1, 1)]
        let mesh = PolygonMesh(vertices: vertices, faces: [[0, 1, 2], [0, 2, 3], [0, 1, 9]])
        let model = try render([Entity(geometry: .mesh(mesh))])
        XCTAssertEqual(model.triangleCount, 2)
        XCTAssertEqual(model.lines.count, 5)
        // Because of the face that is not there.
        XCTAssertEqual(model.unreadPartCount, 1)
    }

    func testThicknessMakesWalls() throws {
        let model = try render([line(.zero, Point(10, 0, 0), EntityProperties(thickness: 5))])
        XCTAssertEqual(model.triangleCount, 2)
        XCTAssertEqual(model.lines.count, 4)
        assertEqual(model.size, Point(10, 0, 5))
    }

    func testHatches() throws {
        let corners = [SIMD2<Double>(0, 0), SIMD2(10, 0), SIMD2(10, 10), SIMD2(0, 10)]
        let edges = corners.indices.map { HatchEdge.line(corners[$0], corners[($0 + 1) % 4]) }
        let loops = [HatchLoop(edges: edges)]
        let solid = try render([Entity(geometry: .hatch(Hatch(loops: loops)))])
        XCTAssertEqual(solid.area, 100, accuracy: 1e-3)
        XCTAssertTrue(solid.lines.isEmpty)

        func patterned(_ spacing: Double) -> Entity {
            let family = HatchPatternLine(angle: 0, base: SIMD2(0, 0.5), offset: SIMD2(0, spacing))
            return Entity(geometry: .hatch(Hatch(loops: loops, isSolid: false, pattern: [family])))
        }
        XCTAssertEqual(try render([patterned(1)]).lines.count, 10)
        // Too many lines: only the boundary.
        XCTAssertEqual(try render([patterned(1e-5)]).lines.map(\.count), [5])
    }

    func testLeaderArrow() throws {
        let leader = MultiLeader(lines: [[Point(0, 0, 0), Point(100, 0, 0)]], arrowSize: 6)
        let model = try render([Entity(geometry: .leader(leader))])
        XCTAssertEqual(model.triangleCount, 1)
        XCTAssertEqual(model.area, 6, accuracy: 1e-3)
        XCTAssertEqual(model.lines.count, 1)
        // The size may be missing.
        let plain = try render([Entity(geometry: .leader(MultiLeader(lines: leader.lines)))])
        XCTAssertGreaterThan(plain.area, 0)
    }

    func testToleranceFrame() throws {
        for height in [2.5, 0] {
            let tolerance = Tolerance(string: "A%%v0.1%%vB", position: Point(5, 5, 0), height: height)
            let model = try render([line(.zero, Point(100, 0, 0)), Entity(geometry: .tolerance(tolerance))])
            XCTAssertEqual(model.lines.count, 4, "\(height)")
            XCTAssertTrue(model.parts.contains { $0.name == "text" }, "\(height)")
        }
    }

    func testSmallCirclesAreRound() throws {
        let circle = Entity(geometry: .circle(center: .zero, radius: 1))
        let model = try render([circle, line(.zero, Point(10_000, 0, 0))])
        XCTAssertEqual(model.lines[0].count, 33)
    }

    func testPointIsACross() throws {
        let model = try render([line(.zero, Point(100, 0, 0)), Entity(geometry: .point(Point(50, 0, 0)))])
        XCTAssertEqual(model.lines.count, 3)
        XCTAssertEqual(model.size.y, 0.5, accuracy: 1e-9)
    }

    func testXlineClippedToBounds() throws {
        let model = try render([
            line(.zero, Point(10, 0, 0)), line(.zero, Point(0, 10, 0)),
            Entity(geometry: .ray(origin: Point(5, 5, 0), direction: Point(3, 0, 0), isBothWays: true)),
            Entity(geometry: .ray(origin: Point(5, 5, 0), direction: Point(0, 1, 0), isBothWays: false)),
        ])
        assertEqual(model.size, Point(10, 10, 0))
        XCTAssertEqual(model.lines[2], [SIMD3(-10, 0, 0), SIMD3(10, 0, 0)])
        XCTAssertEqual(model.lines[3], [SIMD3(0, 0, 0), SIMD3(0, 10, 0)])
    }

    func testOnlyXlinesFarFromOrigin() throws {
        let far = 1e7
        let rays = [0.0, 1].map { x in
            Entity(
                geometry: .ray(origin: Point(far + x, far, 0), direction: Point(0, 1, 0), isBothWays: true))
        }
        for model in [
            try render(rays),
            try render([insert("A")], blocks: blocks(Block(name: "A", entities: rays))),
        ] {
            XCTAssertEqual(model.lines[1][0].x - model.lines[0][0].x, 1, accuracy: 1e-5)
            XCTAssertLessThan(abs(model.lines[0][0].x), 10)
        }
    }

    func testOnlyXlines() throws {
        let model = try render([
            Entity(geometry: .ray(origin: Point(5, 5, 0), direction: Point(1, 1, 0), isBothWays: true))
        ])
        XCTAssertEqual(model.lines.count, 1)
        XCTAssertGreaterThan(model.size.x, 0)
    }

    // MARK: - Size and units

    func testFarFromOrigin() throws {
        for far in [2_000_000.0, 1e7] {
            let model = try render([
                line(Point(far, far, 0), Point(far, far + 10, 0)),
                line(Point(far + 1, far, 0), Point(far + 1, far + 10, 0)),
            ])
            XCTAssertEqual(model.lines[1][0].x - model.lines[0][0].x, 1, accuracy: 1e-5)
            assertEqual(model.size, Point(1, 10, 0))
        }
    }

    func testUnitsInches() throws {
        let entities = [line(.zero, Point(1, 0, 0))]
        let model = try render(Drawing(header: DrawingHeader(units: .inches), modelSpace: entities))
        XCTAssertEqual(model.size.x, 25.4, accuracy: 1e-9)
        XCTAssertEqual(model.lines[0][1].x - model.lines[0][0].x, 25.4, accuracy: 1e-4)
        XCTAssertEqual(model.displayUnit, .inch)
        let units: [(DrawingUnits, LengthUnit)] = [
            (.feet, .inch), (.millimeters, .millimeter), (.centimeters, .centimeter), (.meters, .meter),
        ]
        for (unit, expected) in units {
            let model = try render(Drawing(header: DrawingHeader(units: unit), modelSpace: entities))
            XCTAssertEqual(model.displayUnit, expected)
        }
    }

    func testUnitlessMetricAndImperial() throws {
        let expected: [(Bool, Double, LengthUnit)] = [(true, 1, .millimeter), (false, 25.4, .inch)]
        for (isMetric, size, unit) in expected {
            let header = DrawingHeader(isMetric: isMetric)
            let model = try render(Drawing(header: header, modelSpace: [line(.zero, Point(1, 0, 0))]))
            XCTAssertEqual(model.size.x, size, accuracy: 1e-9)
            XCTAssertEqual(model.displayUnit, unit)
        }
    }

    func testFlatDetection() throws {
        func isFlat(_ entities: [Entity], blocks: [String: Block] = [:]) throws -> Bool? {
            try render(entities + [line(.zero, Point(10, 10, 0))], blocks: blocks).drawing?.isFlat
        }
        let plan = line(.zero, Point(10, 5, 0))
        XCTAssertEqual(try isFlat([plan]), true)
        XCTAssertEqual(try isFlat([line(.zero, Point(10, 5, 0), EntityProperties(thickness: 1))]), false)
        let corners = [Point(0, 0, 0), Point(1, 0, 0), Point(1, 1, 0), Point(0, 1, 0)]
        XCTAssertEqual(try isFlat([Entity(geometry: .face(corners, hiddenEdges: 0))]), false)
        let spatial = Polyline(vertices: corners.map { PolylineVertex(position: $0) }, isSpatial: true)
        XCTAssertEqual(try isFlat([Entity(geometry: .polyline(spatial))]), false)

        let block = blocks(Block(name: "A", entities: [plan]))
        XCTAssertEqual(try isFlat([insert("A", at: Point(0, 0, 3000))], blocks: block), true)
        let fromBelow = EntityProperties(extrusion: SIMD3(0, 0, -1))
        XCTAssertEqual(try isFlat([insert(Insert(block: "A"), fromBelow)], blocks: block), true)

        let upright = EntityProperties(extrusion: SIMD3(0, -1, 0))
        XCTAssertEqual(try isFlat([insert(Insert(block: "A"), upright)], blocks: block), false)
        let circle = Entity(properties: upright, geometry: .circle(center: .zero, radius: 5))
        XCTAssertEqual(try render([circle]).drawing?.isFlat, false)
        // Lines do not know their plane.
        let elevation = [line(.zero, Point(10, 0, 0)), line(Point(0, 0, 0), Point(0, 0, 10))]
        XCTAssertEqual(try render(elevation).drawing?.isFlat, false)
    }

    // MARK: - Counts and errors

    func testCounts() throws {
        let model = try render(
            [
                line(.zero, Point(1, 0, 0), EntityProperties(layer: "A")),
                line(.zero, Point(2, 0, 0), EntityProperties(layer: "a")),
                insert(Insert(block: "Two"), EntityProperties(layer: "B")), insert("Two", at: Point(5, 0, 0)),
            ],
            blocks: blocks(
                Block(name: "Two", entities: [
                    line(.zero, Point(1, 1, 0)), line(.zero, Point(1, 1, 0), EntityProperties(layer: "C")),
                ])))
        XCTAssertEqual(model.drawing?.objectCount, 6)
        XCTAssertEqual(model.partCount, 6)
        // A, B, C, and 0 of the second insert.
        XCTAssertEqual(model.drawing?.layerCount, 4)
        XCTAssertEqual(model.unreadPartCount, 0)
    }

    func testUnreadFromReachableBlocksOnly() throws {
        let content = [line(.zero, Point(1, 0, 0)), line(.zero, Point(.infinity, 0, 0))]
        let drawing = Drawing(
            header: metric,
            blocks: blocks(
                Block(name: "Used", entities: content + [insert("Inner")]), Block(name: "Inner"),
                Block(name: "Unused", entities: content)),
            modelSpace: [insert("Used"), insert("used", at: Point(5, 0, 0))])
        let model = try render(drawing, unread: 1, unreadInBlocks: ["USED": 10, "INNER": 100, "UNUSED": 1000])
        XCTAssertEqual(model.unreadPartCount, 1 + 10 + 100 + 1)
    }

    func testSourceLine() throws {
        for (version, expected) in [
            ("AC1027", "DXF AutoCAD 2013"), ("AC1032", "DXF AutoCAD 2018"), ("AC1009", "DXF AutoCAD R12"),
            ("AC1099", "DXF AC1099"), (nil, nil),
        ] as [(String?, String?)] {
            let header = DrawingHeader(formatVersion: version)
            let model = try render(Drawing(header: header, modelSpace: [line(.zero, Point(1, 0, 0))]))
            XCTAssertEqual(model.sourceLine, expected)
        }
    }

    func testEmptyDrawing() {
        XCTAssertThrowsError(try render([])) { XCTAssertEqual($0 as? ModelError, .empty) }
        // There is something, only it cannot be drawn.
        let body = Entity(geometry: .unsupported(kind: "BODY"))
        XCTAssertThrowsError(try render([body])) { XCTAssertEqual($0 as? ModelError, .damaged) }
        XCTAssertThrowsError(try render(Drawing(), unread: 1)) { XCTAssertEqual($0 as? ModelError, .damaged) }
    }

    func testOnlyUnreadInABlock() {
        let blocks = ["A": Block(name: "A"), "B": Block(name: "B")]
        for (name, expected) in [("A", ModelError.damaged), ("B", .empty)] {
            let drawing = Drawing(blocks: blocks, modelSpace: [Entity(geometry: .insert(Insert(block: name)))])
            XCTAssertThrowsError(try render(drawing, unreadInBlocks: ["A": 1])) {
                XCTAssertEqual($0 as? ModelError, expected, name)
            }
        }
    }

    func testTooManyLineVertices() throws {
        var limits = DrawingRenderLimits()
        limits.maxLineVertices = 100
        let entities = (0..<51).map { line(Point(0, Double($0), 0), Point(1, Double($0), 0)) }
        XCTAssertNoThrow(try render(Drawing(modelSpace: Array(entities.prefix(50))), limits: limits))
        XCTAssertThrowsError(try render(Drawing(modelSpace: entities), limits: limits)) {
            XCTAssertEqual($0 as? ModelError, .tooLarge)
        }
    }

    func testTooManyTriangles() {
        let options = MeshOptions(relativeDeflection: 0.001, maxTriangles: 1, maxFileBytes: 1)
        let corners = [Point(0, 0, 0), Point(1, 0, 0), Point(0, 1, 0), Point(1, 1, 0)]
        let drawing = Drawing(modelSpace: Array(repeating: Entity(geometry: .fill(corners)), count: 2))
        XCTAssertThrowsError(try render(drawing, options: options)) {
            XCTAssertEqual($0 as? ModelError, .tooLarge)
        }
    }

    func testCancelIsAskedBeforeEveryHatch() {
        let corners = [SIMD2<Double>(0, 0), SIMD2(10, 0), SIMD2(10, 10)]
        let loop = HatchLoop(edges: corners.indices.map { .line(corners[$0], corners[($0 + 1) % 3]) })
        let hatches = Array(repeating: Entity(geometry: .hatch(Hatch(loops: [loop]))), count: 20)
        var calls = 0
        XCTAssertNoThrow(
            try render(
                Drawing(modelSpace: hatches),
                isCancelled: {
                    calls += 1
                    return false
                }))
        XCTAssertGreaterThanOrEqual(calls, 20)
    }

    func testCancelled() {
        let entities = (0..<1000).map { line(Point(0, Double($0), 0), Point(1, Double($0), 0)) }
        for allowed in [0, 1, 3, 6] {
            var calls = 0
            XCTAssertThrowsError(
                try render(
                    Drawing(modelSpace: entities),
                    isCancelled: {
                        calls += 1
                        return calls > allowed
                    })
            ) { XCTAssertEqual($0 as? ModelError, .cancelled) }
        }
    }
}
