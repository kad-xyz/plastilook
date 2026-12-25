import DrawingModel
@testable import DrawingRender
import Foundation
import ModelCore
import simd
import XCTest

final class BudgetTests: XCTestCase {
    private func text(_ string: String, height: Double, y: Double) -> Entity {
        Entity(geometry: .text(Text(string: string, position: Point(0, y, 0), height: height)))
    }

    func testSmallestLabelsGoFirst() {
        func asLines(_ limit: Int) -> [Bool] {
            Budget.labelsAsLines(heights: [3, 1, 2, 1], triangleCounts: [10, 20, 30, 0], limit: limit)
        }
        XCTAssertEqual(asLines(60), [false, false, false, false])
        XCTAssertEqual(asLines(59), [false, true, false, false])
        XCTAssertEqual(asLines(39), [false, true, true, false])
        XCTAssertEqual(asLines(0), [true, true, true, false])
    }

    func testPatternSegments() {
        XCTAssertEqual(Budget.patternSegments(useCount: 1, used: 0, limit: 800), 350)
        XCTAssertEqual(Budget.patternSegments(useCount: 10, used: 100, limit: 800), 30)
        XCTAssertEqual(Budget.patternSegments(useCount: 1, used: 800, limit: 800), 0)
    }

    func testTextBudgetFallsBackToLines() throws {
        let small = (0..<10).map { text("ООООО", height: 1, y: Double($0) * 3) }
        let entities = small + [text("I", height: 10, y: 40)]
        // 60 triangles for text: less than one of the small labels takes.
        let options = MeshOptions(relativeDeflection: 0.001, maxTriangles: 100, maxFileBytes: 1)
        let model = try render(Drawing(modelSpace: entities), options: options)
        XCTAssertLessThanOrEqual(model.triangleCount, 60)
        let letters = try XCTUnwrap(model.parts.first { $0.name == "text" })
        // Only the large one, 10 inches high.
        let ys = letters.positions.map(\.y)
        XCTAssertGreaterThan((ys.max() ?? 0) - (ys.min() ?? 0), 200)
        XCTAssertEqual(model.lines.count, 10)
        XCTAssertEqual(model.drawing?.objectCount, 11)

        let full = try render(Drawing(modelSpace: entities))
        XCTAssertTrue(full.lines.isEmpty)
        XCTAssertGreaterThan(full.triangleCount, 100)
    }

    func testThumbnailSkipsTinyText() throws {
        let entities = [line(.zero, Point(1000, 0, 0)), text("I", height: 0.5, y: 1), text("I", height: 20, y: 5)]
        let thumbnail = MeshOptions(
            relativeDeflection: 0.005, maxTriangles: 200_000, maxFileBytes: 1, detailFloor: 1.0 / 256)
        XCTAssertEqual(try render(Drawing(modelSpace: entities), options: thumbnail).drawing?.objectCount, 2)
        XCTAssertEqual(try render(Drawing(modelSpace: entities)).drawing?.objectCount, 3)
    }

    func testTextInAScaledBlockIsMeasuredInTheDrawing() throws {
        let block = blocks(Block(name: "A", entities: [text("I", height: 0.5, y: 0)]))
        let thumbnail = MeshOptions(
            relativeDeflection: 0.005, maxTriangles: 200_000, maxFileBytes: 1, detailFloor: 1.0 / 256)
        for (scale, count) in [(1.0, 1), (40.0, 2)] {
            let copy = insert(Insert(block: "A", scale: Point(scale, scale, scale)))
            let drawing = Drawing(blocks: block, modelSpace: [line(.zero, Point(1000, 0, 0)), copy])
            XCTAssertEqual(try render(drawing, options: thumbnail).drawing?.objectCount, count)
        }
    }

    func testWithoutTimeFillsBecomeOutlines() throws {
        var limits = DrawingRenderLimits()
        limits.maxFillSeconds = 0
        let square = [SIMD2<Double>(0, 0), SIMD2(10, 0), SIMD2(10, 10), SIMD2(0, 10)]
        let loop = Polyline(vertices: square.map { PolylineVertex(position: SIMD3($0, 0)) })
        let loops = [HatchLoop(edges: [.polyline(loop)])]
        let family = HatchPatternLine(angle: 0, offset: SIMD2(0, 1))
        let wide = Polyline(vertices: Array(loop.vertices.prefix(2)), constantWidth: 1)
        // A wide polyline has its center line too.
        for (geometry, expected) in [
            (.hatch(Hatch(loops: loops)), [5]), (.hatch(Hatch(loops: loops, isSolid: false, pattern: [family])), [5]),
            (.fill([Point(0, 0, 0), Point(1, 0, 0), Point(0, 1, 0), Point(1, 1, 0)]), [5]), (.polyline(wide), [5, 2]),
        ] as [(EntityGeometry, [Int])] {
            let model = try render(Drawing(modelSpace: [Entity(geometry: geometry)]), limits: limits)
            XCTAssertEqual(model.lines.map(\.count), expected)
            XCTAssertEqual(model.triangleCount, 0)
            XCTAssertEqual(model.unreadPartCount, 0)
        }
    }

    func testManyCopiesOfALongText() throws {
        let long = String(repeating: "Слово ", count: 2000)
        let block = blocks(Block(name: "A", entities: [text(long, height: 1, y: 0)]))
        let grid = Insert(block: "A", columns: 300, rows: 300, columnSpacing: 1, rowSpacing: 2)
        let start = Date()
        let model = try render(Drawing(blocks: block, modelSpace: [insert(grid)]))
        // Laid out for every copy this takes many minutes.
        XCTAssertLessThan(Date().timeIntervalSince(start), 20)
        XCTAssertEqual(model.drawing?.objectCount, 90_000)
        XCTAssertGreaterThan(model.lines.count, 80_000)
    }

    func testTextLimit() throws {
        var limits = DrawingRenderLimits()
        limits.maxTextBytes = 10
        let entities = [text("IIIIII", height: 1, y: 0), text("IIIIII", height: 1, y: 2), text("II", height: 1, y: 4)]
        let model = try render(Drawing(modelSpace: entities), limits: limits)
        XCTAssertEqual(model.drawing?.objectCount, 2)
        XCTAssertEqual(model.unreadPartCount, 1)
    }

    func testShapesAreCountedWhileTheyAreMade() throws {
        func madeShapes(of entity: Entity, lineVertices: Int, triangles: Int) -> Int {
            let builder = ShapeBuilder(
                styles: [:], looks: LookTable(layers: [:], lineTypes: [:]), meshes: GlyphMeshes(), flattening: Flattening(tolerance: 1, minSegments: 32),
                defaultSize: 1, clock: FillClock(limit: 3),
                meter: ShapeMeter(maxLineVertices: lineVertices, maxTriangles: triangles))
            for count in 0..<1000 {
                do { _ = try builder.shape(of: entity) } catch {
                    // Only for lines coarser curves are tried.
                    XCTAssertEqual(error is TooManyLineVertices, triangles == 0)
                    XCTAssertEqual(error as? ModelError, triangles == 0 ? nil : .tooLarge)
                    return count
                }
            }
            return 1000
        }
        let circle = EntityGeometry.circle(center: .zero, radius: 1)
        XCTAssertEqual(madeShapes(of: Entity(geometry: circle), lineVertices: 330, triangles: 0), 10)
        let thick = Entity(properties: EntityProperties(thickness: 1), geometry: circle)
        XCTAssertEqual(madeShapes(of: thick, lineVertices: 1_000_000, triangles: 640), 10)
        let vertices = (0..<1000).map { PolylineVertex(position: Point(Double($0), 0, 0)) }
        let wide = Entity(geometry: .polyline(Polyline(vertices: vertices, constantWidth: 1)))
        XCTAssertEqual(madeShapes(of: wide, lineVertices: 1_000_000, triangles: 100), 0)
    }

    func testManyThickCirclesInABlock() {
        let circle = Entity(
            properties: EntityProperties(thickness: 1), geometry: .circle(center: .zero, radius: 1))
        let block = Block(name: "A", entities: Array(repeating: circle, count: 5000))
        // Room for 47 circles.
        let options = MeshOptions(relativeDeflection: 0.001, maxTriangles: 1000, maxFileBytes: 1)
        for copies in [1, 2] {
            let drawing = Drawing(blocks: blocks(block), modelSpace: [insert(Insert(block: "A", columns: copies))])
            XCTAssertThrowsError(try render(drawing, options: options)) {
                XCTAssertEqual($0 as? ModelError, .tooLarge)
            }
        }
    }

    func testLongWidePolylineStopsEarly() {
        let vertices = (0..<100_000).map { PolylineVertex(position: Point(Double($0), Double($0 % 2), 0)) }
        let wide = Entity(geometry: .polyline(Polyline(vertices: vertices, constantWidth: 0.1)))
        var limits = DrawingRenderLimits()
        limits.maxTriangles = 1000
        let clock = ContinuousClock(), start = clock.now
        XCTAssertThrowsError(try render(Drawing(modelSpace: [wide]), limits: limits)) {
            XCTAssertEqual($0 as? ModelError, .tooLarge)
        }
        XCTAssertLessThan(start.duration(to: clock.now), .seconds(3))
    }

    func testTrianglesOfADrawing() throws {
        var limits = DrawingRenderLimits()
        limits.maxTriangles = 2
        let corners = [Point(0, 0, 0), Point(1, 0, 0), Point(1, 1, 0), Point(0, 1, 0)]
        let face = Entity(geometry: .face(corners, hiddenEdges: 0))
        XCTAssertEqual(try render(Drawing(modelSpace: [face]), limits: limits).triangleCount, 2)
        XCTAssertThrowsError(try render(Drawing(modelSpace: [face, face]), limits: limits)) {
            XCTAssertEqual($0 as? ModelError, .tooLarge)
        }
    }

    /// Those that do not wait are drawn in a simpler way, in their places.
    func testManyWaitingCopies() throws {
        var limits = DrawingRenderLimits()
        limits.maxWaitingCopies = 2
        let text = Entity(geometry: .text(Text(string: "HI", position: .zero, height: 1)))
        let square = [Point(0, 0, 0), Point(1, 0, 0), Point(1, 1, 0), Point(0, 1, 0)]
        let loop = Polyline(vertices: square.map { PolylineVertex(position: $0) }, isClosed: true)
        let hatch = Entity(
            geometry: .hatch(
                Hatch(
                    loops: [HatchLoop(edges: [.polyline(loop)])], isSolid: false,
                    pattern: [HatchPatternLine(angle: 0, base: SIMD2(0, 0.5), offset: SIMD2(0, 1))])))
        func model(of entity: Entity, copies: Int) throws -> Model {
            let copy = insert(Insert(block: "A", columns: copies, columnSpacing: 10))
            return try render(
                Drawing(blocks: blocks(Block(name: "A", entities: [entity])), modelSpace: [copy]), limits: limits)
        }
        let two = try model(of: text, copies: 2), five = try model(of: text, copies: 5)
        XCTAssertGreaterThan(two.triangleCount, 0)
        XCTAssertEqual(five.triangleCount, two.triangleCount)
        XCTAssertEqual(five.parts.flatMap(\.edges).count, 3)
        XCTAssertEqual(five.partCount, 5)
        XCTAssertGreaterThan(five.boundsMax.x - five.boundsMin.x, 40)

        // A line of the pattern, or the boundary.
        let edges = try model(of: hatch, copies: 5).parts.flatMap(\.edges)
        XCTAssertEqual(edges.map(\.count).sorted(), [2, 2, 5, 5, 5])
    }

    /// No limit counts edges without a length, so they must not be looked at for every copy.
    func testManyCopiesOfAHatchWithoutABoundary() throws {
        let edge = HatchEdge.arc(center: .zero, radius: 0, start: 0, end: 6, isCounterClockwise: true)
        let loops = [HatchLoop(edges: Array(repeating: edge, count: 10_000))]
        let family = HatchPatternLine(angle: 0, offset: SIMD2(0, 1))
        let patterned = Hatch(loops: loops, isSolid: false, pattern: [family])
        var withoutTime = DrawingRenderLimits(), withoutWaiting = withoutTime
        withoutTime.maxFillSeconds = 0
        withoutWaiting.maxWaitingCopies = 10
        for (hatch, limits) in [(patterned, withoutWaiting), (patterned, withoutTime), (Hatch(loops: loops), withoutTime)] {
            let block = blocks(Block(name: "A", entities: [Entity(geometry: .hatch(hatch))]))
            let grid = Insert(block: "A", columns: 200, rows: 200, columnSpacing: 1, rowSpacing: 1)
            let clock = ContinuousClock(), start = clock.now
            let model = try render(
                Drawing(blocks: block, modelSpace: [line(.zero, Point(1, 0, 0)), insert(grid)]), limits: limits)
            XCTAssertEqual(model.lines.count, 1)
            XCTAssertLessThan(start.duration(to: clock.now), .seconds(5))
        }
    }

    /// The dashes are few, but all points of the line are looked at.
    func testManyCopiesOfALongGap() throws {
        let path = Polyline(vertices: (0..<10_000).map { PolylineVertex(position: Point(Double($0), 0, 0)) })
        let block = Block(
            name: "A", entities: [Entity(properties: EntityProperties(lineType: "Gap"), geometry: .polyline(path))])
        let drawing = Drawing(
            lineTypes: ["GAP": LineType(name: "Gap", pattern: [10, -9000])], blocks: blocks(block),
            modelSpace: [insert(Insert(block: "A", rows: 8, rowSpacing: 1))])
        var limits = DrawingRenderLimits()
        limits.maxLineVertices = 100_000
        // Half of the vertices are for dashes. That is enough for five copies, though they have only
        // 12 points in each of their two dashes.
        XCTAssertEqual(
            try render(drawing, limits: limits).lines.map(\.count),
            Array(repeating: 12, count: 10) + Array(repeating: 10_000, count: 3))
    }

    /// Names are looked up once for each entity, not for each copy.
    func testManyCopiesWithLongNames() throws {
        let names = ["Ж", "Я"].map { String(repeating: $0, count: 100_000) }
        let entities = names.map { line(.zero, Point(1, 0, 0), EntityProperties(layer: $0, lineType: $0)) }
        let drawing = Drawing(
            layers: [Drawing.key(names[0]): Layer(name: names[0], color: .index(1), lineType: names[1])],
            blocks: blocks(Block(name: "A", entities: entities)),
            modelSpace: [
                insert(
                    Insert(block: "A", columns: 100, rows: 100, columnSpacing: 1, rowSpacing: 1),
                    EntityProperties(layer: names[1]))
            ])
        let clock = ContinuousClock(), start = clock.now
        let model = try render(drawing)
        XCTAssertLessThan(start.duration(to: clock.now), .seconds(5))
        XCTAssertEqual(model.lines.count, 20_000)
        XCTAssertEqual(model.drawing?.layerCount, 2)
        // A long name finds its layer too.
        XCTAssertEqual(model.parts.map(\.edgeColor), [SIMD4(1, 0, 0, 1), nil])
    }

    func testLooksHaveNumbers() {
        let looks = LookTable(
            layers: ["WALLS": Layer(name: "Walls", lineType: "dashed")],
            lineTypes: ["DASHED": LineType(name: "Dashed", pattern: [1, -1]), "PLAIN": LineType(name: "Plain")])
        func layer(_ name: String) -> Int { looks.look(of: EntityProperties(layer: name)).layer }
        XCTAssertEqual(layer("0"), LookTable.layerZero)
        XCTAssertEqual(layer("walls"), layer("Walls"))
        XCTAssertEqual(Set(["0", "Walls", "Missing", "Other"].map(layer)).count, 4)
        XCTAssertEqual(looks.patterns[looks.layers[layer("Walls")].lineType], [1, -1])
        for name in ["Plain", "Missing", "Continuous", "DASHED"] {
            guard case .own(let number) = looks.look(of: EntityProperties(lineType: name)).lineType else {
                XCTFail(name)
                continue
            }
            XCTAssertEqual(looks.patterns[number], name == "DASHED" ? [1, -1] : [], name)
        }
        guard case .byBlock = looks.look(of: EntityProperties(lineType: "byblock")).lineType,
            case .byLayer = looks.look(of: EntityProperties(lineType: "ByLayer")).lineType,
            case .byLayer = looks.look(of: EntityProperties()).lineType
        else { return XCTFail("not from elsewhere") }
    }

    func testPointsWithoutTrianglesAreDropped() {
        var surface = SurfacePieces()
        let positions = (0..<1000).map { Point(Double($0), Double($0 % 2), 0) }
        surface.append(positions: positions, normal: Point(0, 0, 1), indices: [0, 501, 2])
        let piece = surface.popFirst()
        XCTAssertEqual(piece?.positions, [positions[0], positions[501], positions[2]])
        XCTAssertEqual(piece?.normals.count, 3)
        XCTAssertEqual(piece?.indices, [0, 1, 2])
        XCTAssertTrue(surface.isEmpty)
    }

    func testLinesAndTrianglesTogether() throws {
        let square = [Point(0, 0, 0), Point(1, 0, 0), Point(1, 1, 0), Point(0, 1, 0)]
        let face = Entity(geometry: .face(square, hiddenEdges: 15))
        var limits = DrawingRenderLimits()
        limits.maxLineVertices = 1000
        limits.maxTriangles = 1000
        // All of one kind, or both up to 1.4 of the limits.
        for (lines, faces, fits) in [
            (500, 0, true), (0, 500, true), (500, 190, true), (190, 500, true), (500, 210, false), (210, 500, false),
        ] {
            let drawn = (0..<lines).map { line(Point(0, Double($0), 0), Point(1, Double($0), 0)) }
                + Array(repeating: face, count: faces)
            // Whatever comes first.
            for entities in [drawn, drawn.reversed()] {
                func model() throws -> Model { try render(Drawing(modelSpace: entities), limits: limits) }
                if fits {
                    XCTAssertEqual(try model().triangleCount, 2 * faces, "\(lines) lines")
                } else {
                    XCTAssertThrowsError(try model(), "\(lines) lines") { XCTAssertEqual($0 as? ModelError, .tooLarge) }
                }
            }
        }
    }

    func testTextGivesWayToLines() throws {
        var limits = DrawingRenderLimits()
        limits.maxLineVertices = 1000
        limits.maxTriangles = 1000
        let letters = (0..<40).map { text("O", height: 1, y: Double($0) * 3) }
        let lines = (0..<450).map { line(Point(9, Double($0), 0), Point(10, Double($0), 0)) }
        let alone = try render(Drawing(modelSpace: letters), limits: limits)
        let model = try render(Drawing(modelSpace: letters + lines), limits: limits)
        XCTAssertGreaterThan(model.triangleCount, 0)
        XCTAssertLessThanOrEqual(model.triangleCount, 500)
        XCTAssertGreaterThan(alone.triangleCount, model.triangleCount)
        XCTAssertGreaterThan(model.lines.count, 450)
        XCTAssertEqual(model.drawing?.objectCount, 490)
    }

    /// The second try of a preview needs no more than the lines themselves.
    func testDashesAndPatternsGiveWay() throws {
        var limits = DrawingRenderLimits()
        limits.maxLineVertices = 100
        let dashed = EntityProperties(lineType: "D")
        let lines = (0..<45).map { line(Point(0, Double($0), 0), Point(30, Double($0), 0), dashed) }
        let square = [Point(0, 0, 0), Point(9, 0, 0), Point(9, 9, 0), Point(0, 9, 0)]
        let loop = Polyline(vertices: square.map { PolylineVertex(position: $0) }, isClosed: true)
        let hatch = Entity(geometry: .hatch(Hatch(
            loops: [HatchLoop(edges: [.polyline(loop)])], isSolid: false,
            pattern: [HatchPatternLine(angle: 0, offset: SIMD2(0, 1))])))
        let drawing = Drawing(
            lineTypes: ["D": LineType(name: "D", pattern: [2, -1])], modelSpace: lines + [hatch])
        let model = try render(drawing, limits: limits)
        XCTAssertEqual(model.lines.map(\.count).sorted(), Array(repeating: 2, count: 45) + [5])
        XCTAssertGreaterThan(try render(drawing).lines.count, 100)
        // Thumbnails have no second try.
        limits.maxLineVertices = 200
        XCTAssertThrowsError(try render(drawing, options: thumbnail, limits: limits))
    }

    /// Triangles are not tried again with coarser curves, though there would be fewer of them.
    func testOnlyLinesAreDrawnCoarser() throws {
        let circle = Entity(
            properties: EntityProperties(thickness: 1), geometry: .circle(center: .zero, radius: 1))
        let drawing = Drawing(modelSpace: [circle])
        var limits = DrawingRenderLimits()
        limits.maxTriangles = try render(drawing).triangleCount
        XCTAssertNoThrow(try render(drawing, limits: limits))
        limits.maxTriangles -= 1
        XCTAssertThrowsError(try render(drawing, limits: limits)) { XCTAssertEqual($0 as? ModelError, .tooLarge) }
    }

    func testTextGivesWayToFills() throws {
        let face = Entity(
            geometry: .face([Point(0, 0, 0), Point(1, 0, 0), Point(1, 1, 0), Point(0, 1, 0)], hiddenEdges: 15))
        var limits = DrawingRenderLimits()
        limits.maxTriangles = 20
        let entities = Array(repeating: face, count: 9) + [text("OOO", height: 1, y: 3), text("I", height: 5, y: 6)]
        let model = try render(Drawing(modelSpace: entities), limits: limits)
        XCTAssertEqual(model.triangleCount, 20)
        XCTAssertEqual(model.lines.count, 1)
    }

    /// The label is laid out once, but each copy has its own colors and place.
    func testReusedLabel() throws {
        let label = Entity(
            properties: EntityProperties(color: .byBlock),
            geometry: .text(Text(string: "I", position: Point(10, 0, 0), height: 10)))
        let byLayer = Entity(geometry: .text(Text(string: "I", position: Point(20, 0, 0), height: 10)))
        func copy(_ y: Double, _ layer: String, _ color: UInt8, mirrored: Bool = false) -> Entity {
            insert(
                Insert(block: "A", position: Point(0, y, 0), scale: Point(mirrored ? -1 : 1, 1, 1)),
                EntityProperties(layer: layer, color: .index(color)))
        }
        let drawing = Drawing(
            header: DrawingHeader(isMetric: true),
            layers: ["ONE": Layer(name: "One", color: .index(4)), "TWO": Layer(name: "Two", color: .index(5))],
            blocks: blocks(Block(name: "A", entities: [label, byLayer])),
            modelSpace: [copy(0, "One", 1), copy(100, "Two", 2), copy(200, "One", 3, mirrored: true)])
        for waiting in [100, 0] {
            var limits = DrawingRenderLimits()
            limits.maxWaitingCopies = waiting
            let model = try render(drawing, limits: limits)
            XCTAssertEqual(model.drawing?.layerCount, 2)
            XCTAssertEqual(model.drawing?.objectCount, 6)
            XCTAssertEqual(model.parts.count, 5)
            /// Where the part of a color is, from left to right.
            func range(_ color: SIMD4<Float>) throws -> ClosedRange<Double> {
                let part = try XCTUnwrap(model.parts.first { ($0.color ?? $0.edgeColor) == color })
                let xs = (part.positions + part.edges.joined()).map { Double($0.x) }
                return try XCTUnwrap(xs.min())...XCTUnwrap(xs.max())
            }
            let red = try range(SIMD4(1, 0, 0, 1)), yellow = try range(SIMD4(1, 1, 0, 1))
            let green = try range(SIMD4(0, 1, 0, 1))
            XCTAssertEqual(red.lowerBound, yellow.lowerBound, accuracy: 1e-3)
            XCTAssertLessThan(green.upperBound, red.lowerBound - 15)
            XCTAssertEqual(green.upperBound - green.lowerBound, red.upperBound - red.lowerBound, accuracy: 1e-3)
            // Of the layers of the inserts.
            XCTAssertNoThrow(try range(SIMD4(0, 1, 1, 1)))
            XCTAssertNoThrow(try range(SIMD4(0, 0, 1, 1)))
        }
    }

    func testTooManyRays() {
        var limits = DrawingRenderLimits()
        limits.maxRays = 2
        let ray = Entity(geometry: .ray(origin: .zero, direction: Point(1, 1, 0), isBothWays: true))
        XCTAssertNoThrow(try render(Drawing(modelSpace: [ray, ray]), limits: limits))
        XCTAssertThrowsError(try render(Drawing(modelSpace: [ray, ray, ray]), limits: limits)) {
            XCTAssertEqual($0 as? ModelError, .tooLarge)
        }
    }

    func testFillClock() {
        let clock = FillClock(limit: 0.01)
        XCTAssertFalse(clock.isOver)
        XCTAssertLessThan(clock.maxFillWork, Triangulator.maxWork)
        XCTAssertEqual(FillClock(limit: 3).maxFillWork, Triangulator.maxWork)
        clock.measure { Thread.sleep(forTimeInterval: 0.02) }
        XCTAssertTrue(clock.isOver)
        XCTAssertEqual(clock.maxFillWork, 0)
    }

    func testDashesLeaveRoomForOtherLines() throws {
        var limits = DrawingRenderLimits()
        limits.maxLineVertices = 100
        let p = EntityProperties(lineType: "D")
        let entities = (0..<10).map { line(Point(0, Double($0), 0), Point(30, Double($0), 0), p) }
        let drawing = Drawing(lineTypes: ["D": LineType(name: "D", pattern: [2, -1])], modelSpace: entities)
        XCTAssertNoThrow(try render(drawing, limits: limits))
    }

    private let thumbnail = MeshOptions(
        relativeDeflection: 0.0005, maxTriangles: 200_000, maxFileBytes: 1, detailFloor: 1.0 / 1024)

    /// Points on a circle that fills the drawing.
    func testLargeCirclesAreFinerInThePreview() throws {
        func pointCount(_ options: MeshOptions, _ limits: DrawingRenderLimits = .init()) throws -> Int {
            let circle = Entity(geometry: .circle(center: .zero, radius: 100))
            return try render(Drawing(modelSpace: [circle]), options: options, limits: limits).lines[0].count
        }
        let preview = try pointCount(.preview), small = try pointCount(thumbnail)
        XCTAssertGreaterThan(preview, 33)
        XCTAssertGreaterThan(preview, small)
        // The distance to the arc is r(1 - cos(a/2)), here for a tolerance of 0.0005 of the diagonal.
        let angle = 2 * acos(1 - 0.0005 * 200 * 2.0.squareRoot() / 100)
        XCTAssertEqual(Double(small - 1), 2 * .pi / angle, accuracy: 4)

        // Coarser if that is what it takes, but only in a preview.
        var limits = DrawingRenderLimits()
        limits.maxLineVertices = preview - 1
        XCTAssertLessThan(try pointCount(.preview, limits), preview - 1)
        XCTAssertGreaterThan(try pointCount(.preview, limits), 16)
        limits.maxLineVertices = 10
        XCTAssertThrowsError(try pointCount(.preview, limits)) { XCTAssertEqual($0 as? ModelError, .tooLarge) }
    }

    func testThumbnailHasHalfOfTheLineVertices() {
        let drawing = Drawing(modelSpace: (0..<30).map { line(Point(0, Double($0), 0), Point(100, Double($0), 0)) })
        var limits = DrawingRenderLimits()
        limits.maxLineVertices = 120
        XCTAssertNoThrow(try render(drawing, options: thumbnail, limits: limits))
        limits.maxLineVertices = 118
        XCTAssertThrowsError(try render(drawing, options: thumbnail, limits: limits)) {
            XCTAssertEqual($0 as? ModelError, .tooLarge)
        }
        XCTAssertNoThrow(try render(drawing, limits: limits))
    }
}
