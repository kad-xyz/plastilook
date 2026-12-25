import DrawingModel
import DrawingRender
import Foundation
import ModelCore
import simd
import XCTest

final class BlockExpansionTests: XCTestCase {
    private let unitLine = line(.zero, Point(1, 0, 0))

    func testBlockInsertTransform() throws {
        let block = Block(name: "A", basePoint: Point(1, 0, 0), entities: [line(Point(1, 0, 0), Point(2, 0, 0))])
        let copy = Insert(block: "a", position: Point(10, 20, 0), scale: SIMD3(3, 1, 1), rotation: .pi / 2)
        let model = try render([line(.zero, Point(20, 40, 0)), insert(copy)], blocks: blocks(block))
        // The center is at (10, 20).
        let moved = model.lines[1].map { Point($0) }
        assertEqual(moved[0], .zero, accuracy: 1e-5)
        assertEqual(moved[1], Point(0, 3, 0), accuracy: 1e-5)
    }

    func testNestedBlocks() throws {
        let inner = Insert(block: "Inner", position: Point(10, 0, 0), scale: SIMD3(2, 2, 2))
        let model = try render(
            [insert("Outer", at: Point(100, 0, 0)), line(.zero, Point(200, 0, 0))],
            blocks: blocks(
                Block(name: "Outer", entities: [insert(inner)]),
                Block(name: "Inner", entities: [line(.zero, Point(5, 0, 0))])))
        let nested = try XCTUnwrap(model.lines.first { $0[0].x > -50 })
        assertEqual(Point(nested[0]), Point(10, 0, 0), accuracy: 1e-4)
        assertEqual(Point(nested[1]), Point(20, 0, 0), accuracy: 1e-4)
    }

    func testInsertArray() throws {
        let grid = Insert(block: "A", columns: 3, rows: 2, columnSpacing: 10, rowSpacing: 5)
        let model = try render([insert(grid)], blocks: blocks(Block(name: "A", entities: [unitLine])))
        XCTAssertEqual(model.lines.count, 6)
        XCTAssertEqual(model.drawing?.objectCount, 6)
        assertEqual(model.size, Point(21, 5, 0))
    }

    func testByBlockColorAndLayerZero() throws {
        let content = [
            line(.zero, Point(1, 0, 0), EntityProperties(color: .byBlock)),
            line(.zero, Point(2, 0, 0)),
            line(.zero, Point(3, 0, 0), EntityProperties(layer: "Own")),
        ]
        let layers = [
            "WALLS": Layer(name: "Walls", color: .index(3)), "OWN": Layer(name: "Own", color: .index(5)),
            // Does not matter for what is drawn on another layer.
            "0": Layer(name: "0", color: .index(2), isVisible: false),
        ]
        let red = EntityProperties(layer: "Walls", color: .index(1))
        let drawing = Drawing(
            layers: layers,
            blocks: blocks(
                Block(name: "A", entities: content),
                Block(name: "Outer", entities: [insert(Insert(block: "A"), EntityProperties(color: .byBlock))])),
            modelSpace: [insert(Insert(block: "A"), red)])
        let expected: [SIMD4<Float>?] = [SIMD4(1, 0, 0, 1), SIMD4(0, 1, 0, 1), SIMD4(0, 0, 1, 1)]
        XCTAssertEqual(try render(drawing).parts.map(\.edgeColor), expected)

        var nested = drawing
        nested.modelSpace = [insert(Insert(block: "Outer"), red)]
        XCTAssertEqual(try render(nested).parts.map(\.edgeColor), expected)
    }

    func testAttributesAreAlreadyInPlace() throws {
        let p = EntityProperties(color: .byBlock)
        let attribute = Entity(
            properties: p, geometry: .text(Text(string: "I", position: Point(50, 50, 0), height: 10)))
        let copy = Insert(
            block: "A", position: Point(1000, 0, 0), scale: SIMD3(9, 9, 9), columns: 2, columnSpacing: 5,
            attributes: [attribute])
        let model = try render(
            [line(.zero, Point(2000, 100, 0)), insert(copy, EntityProperties(color: .index(1)))],
            blocks: blocks(Block(name: "A", entities: [unitLine])))
        let text = try XCTUnwrap(model.parts.first { $0.name == "text" })
        XCTAssertEqual(text.color, SIMD4(1, 0, 0, 1))
        let ys = text.positions.map(\.y)
        // The center is at (1000, 50).
        XCTAssertEqual(ys.min() ?? .nan, 0, accuracy: 0.1)
        XCTAssertEqual(ys.max() ?? .nan, 10, accuracy: 0.1)
        XCTAssertTrue(text.positions.allSatisfy { $0.x < -940 })
        XCTAssertEqual(model.drawing?.objectCount, 4)
    }

    func testNonUniformScaleKeepsArcShape() throws {
        let circle = Entity(geometry: .circle(center: .zero, radius: 10))
        let model = try render(
            [insert(Insert(block: "A", scale: SIMD3(2, 1, 1)))],
            blocks: blocks(Block(name: "A", entities: [circle])))
        let points = try XCTUnwrap(model.lines.first)
        let tolerance = Float(simd_length(Point(40, 20, 0)) * MeshOptions.preview.relativeDeflection)
        for (a, b) in zip(points, points.dropFirst()) {
            for point in [a, (a + b) / 2] {
                let radius = simd_length(SIMD2(point.x / 2, point.y))
                XCTAssertEqual(radius, 10, accuracy: tolerance)
            }
        }
        assertEqual(model.size, Point(40, 20, 0), accuracy: 0.1)
    }

    func testMirroredFillFacesUp() throws {
        let corners = [Point(0, 0, 0), Point(10, 0, 0), Point(0, 10, 0), Point(10, 10, 0)]
        let model = try render(
            [insert(Insert(block: "A", scale: SIMD3(-1, 1, 1)))],
            blocks: blocks(Block(name: "A", entities: [Entity(geometry: .fill(corners))])))
        // The triangles go around the normal, whichever side it is on.
        XCTAssertEqual(abs(model.area), 100, accuracy: 1e-3)
        XCTAssertEqual(model.area > 0, model.parts[0].normals[0].z > 0)
    }

    // MARK: - Blocks that cannot be drawn

    func testMissingBlock() throws {
        let model = try render(
            [unitLine, insert("Nowhere"), insert("Xref")],
            blocks: blocks(Block(name: "Xref", isExternalReference: true)))
        XCTAssertEqual(model.unreadPartCount, 2)
        XCTAssertEqual(model.lines.count, 1)
    }

    func testBadInsertMatrix() throws {
        let block = blocks(Block(name: "A", entities: [unitLine]))
        for scale in [Point(.nan, 1, 1), Point(1e300, 1, 1)] {
            let model = try render([unitLine, insert(Insert(block: "A", scale: scale))], blocks: block)
            XCTAssertEqual(model.unreadPartCount, 1)
            XCTAssertEqual(model.lines.count, 1)
        }
    }

    func testCircularBlocks() throws {
        let model = try render(
            [insert("A")],
            blocks: blocks(
                Block(name: "A", entities: [unitLine, insert("B")]),
                Block(name: "B", entities: [unitLine, insert("A")])))
        XCTAssertEqual(model.lines.count, 2)
        XCTAssertEqual(model.unreadPartCount, 1)
    }

    func testDeepNesting() throws {
        let nested = (0..<40).map { Block(name: "B\($0)", entities: [unitLine, insert("B\($0 + 1)")]) }
        let model = try render(
            [insert("B0")], blocks: Dictionary(uniqueKeysWithValues: nested.map { ($0.name, $0) }))
        XCTAssertEqual(model.lines.count, 32)
        XCTAssertEqual(model.unreadPartCount, 1)
    }

    func testVeryDeepNestingDoesNotOverflowTheStack() throws {
        let nested = (0..<50_000).map { Block(name: "B\($0)", entities: [unitLine, insert("B\($0 + 1)")]) }
        let model = try render(
            [insert("B0")], blocks: Dictionary(uniqueKeysWithValues: nested.map { ($0.name, $0) }))
        XCTAssertEqual(model.lines.count, 32)
    }

    func testInsertBomb() throws {
        let bomb = Insert(block: "A", columns: 10_000, rows: 10_000, columnSpacing: 1, rowSpacing: 1)
        let start = Date()
        let model = try render([unitLine, insert(bomb)], blocks: blocks(Block(name: "A", entities: [unitLine])))
        XCTAssertLessThan(Date().timeIntervalSince(start), 10)
        XCTAssertEqual(model.lines.count, 1)
        XCTAssertGreaterThanOrEqual(model.unreadPartCount, 1)
    }

    func testDoublingBlocks() throws {
        let nested = (1..<32).map { i in
            Block(name: "B\(i)", entities: [insert("B\(i - 1)"), insert("B\(i - 1)", at: Point(1, 0, 0))])
        }
        var all = Dictionary(uniqueKeysWithValues: nested.map { ($0.name, $0) })
        all["B0"] = Block(name: "B0", entities: [unitLine])
        let start = Date()
        let model = try render([unitLine, insert("B31")], blocks: all)
        XCTAssertLessThan(Date().timeIntervalSince(start), 10)
        XCTAssertEqual(model.lines.count, 1)
        XCTAssertGreaterThanOrEqual(model.unreadPartCount, 1)
    }

    func testBombOfDroppedInserts() throws {
        // Without anything to draw a copy of A costs little; it must not take long either.
        let nowhere = Array(repeating: insert("Nowhere"), count: 1000)
        for content in [nowhere, nowhere + [insert("Empty")]] {
            let bomb = Insert(block: "A", columns: 1000, rows: 1400, columnSpacing: 1, rowSpacing: 1)
            let start = Date()
            let model = try render(
                [unitLine, insert(bomb)], blocks: blocks(Block(name: "A", entities: content), Block(name: "Empty")))
            XCTAssertLessThan(Date().timeIntervalSince(start), 10)
            XCTAssertEqual(model.lines.count, 1)
            XCTAssertEqual(model.unreadPartCount, 1000)
        }
    }

    func testDroppedInsertKeepsItsAttributes() throws {
        let attribute = Entity(geometry: .text(Text(string: "I", position: .zero, height: 1)))
        let model = try render([insert(Insert(block: "Nowhere", attributes: [attribute]))])
        XCTAssertEqual(model.parts.map(\.name), ["text"])
        XCTAssertEqual(model.unreadPartCount, 1)
    }

    func testFarContentOfABlock() throws {
        // As exported from maps: the block is far from its own origin, and the insert brings it back.
        let far = 1e7
        let block = Block(name: "A", basePoint: Point(far, far, 0), entities: [
            line(Point(far, far, 0), Point(far, far + 10, 0)),
            line(Point(far + 1, far, 0), Point(far + 1, far + 10, 0)),
        ])
        for position in [Point.zero, Point(far, -far, 0)] {
            let model = try render([insert("A", at: position)], blocks: blocks(block))
            assertEqual(model.size, Point(1, 10, 0))
            XCTAssertEqual(model.lines[1][0].x - model.lines[0][0].x, 1, accuracy: 1e-5)
        }
    }

    func testStretchedHeightDoesNotMakeCurvesFiner() throws {
        let circle = Entity(geometry: .circle(center: .zero, radius: 10))
        let counts = try [1, 1e6].map { height in
            try render(
                [insert(Insert(block: "A", scale: Point(1, 1, height)))],
                blocks: blocks(Block(name: "A", entities: [circle]))
            ).lines[0].count
        }
        XCTAssertEqual(counts[0], counts[1])
    }

    func testLimitIsForTheWholeDrawing() throws {
        var limits = DrawingRenderLimits()
        limits.maxExpandedEntities = 10
        let row = Insert(block: "A", columns: 4, columnSpacing: 2)
        let drawing = Drawing(
            blocks: blocks(Block(name: "A", entities: [unitLine])),
            modelSpace: [insert(row), insert(row), unitLine])
        // Each copy counts as the insert and its line.
        let model = try render(drawing, limits: limits)
        XCTAssertEqual(model.lines.count, 5)
        XCTAssertEqual(model.unreadPartCount, 1)
    }
}
