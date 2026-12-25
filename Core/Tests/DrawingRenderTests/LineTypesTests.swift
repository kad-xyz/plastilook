import DrawingModel
@testable import DrawingRender
import Foundation
import ModelCore
import simd
import XCTest

final class LineTypesTests: XCTestCase {
    private let dashed = ["DASHED": LineType(name: "Dashed", pattern: [2, -1])]

    private func drawing(_ entities: [Entity], scale: Double = 1) -> Drawing {
        Drawing(
            header: DrawingHeader(isMetric: true, lineTypeScale: scale), lineTypes: dashed, modelSpace: entities)
    }

    private func dashedLine(_ length: Double, scale: Double = 1, y: Double = 0) -> Entity {
        line(
            Point(0, y, 0), Point(length, y, 0), EntityProperties(lineType: "dashed", lineTypeScale: scale))
    }

    func testDashedLine() throws {
        let lines = try render(drawing([dashedLine(9)])).lines
        // The center is at 4.5.
        XCTAssertEqual(lines.map { $0.map { $0.x + 4.5 } }, [[0, 2], [3, 5], [6, 8]])
    }

    func testLtscale() throws {
        XCTAssertEqual(try render(drawing([dashedLine(18)], scale: 2)).lines.count, 3)
        XCTAssertEqual(try render(drawing([dashedLine(18, scale: 2)])).lines.count, 3)
        XCTAssertEqual(try render(drawing([dashedLine(18, scale: 0.5)], scale: 2)).lines.count, 6)
    }

    func testTinyDashesBecomeSolid() throws {
        // A 4000th of the drawing is 2.5.
        let frame = line(Point(0, 1, 0), Point(10_000, 1, 0))
        XCTAssertEqual(try render(drawing([dashedLine(300), frame])).lines.count, 2)
        XCTAssertGreaterThan(try render(drawing([dashedLine(300, scale: 2), frame])).lines.count, 50)
    }

    func testTooManyDashesBecomeSolid() throws {
        var limits = DrawingRenderLimits()
        limits.maxDashesPerEntity = 10
        XCTAssertEqual(try render(drawing([dashedLine(30)]), limits: limits).lines.count, 10)
        XCTAssertEqual(try render(drawing([dashedLine(33)]), limits: limits).lines.count, 1)
    }

    func testDashesGoAroundCorners() throws {
        let pattern = try XCTUnwrap(DashPattern([2, -1], scale: 1, detail: 0.01))
        let path = [Point(0, 0, 0), Point(1, 0, 0), Point(1, 5, 0)]
        let dashes = try XCTUnwrap(pattern.dashes(along: path, limit: 100))
        XCTAssertEqual(
            dashes, [[Point(0, 0, 0), Point(1, 0, 0), Point(1, 1, 0)], [Point(1, 2, 0), Point(1, 4, 0)]])
    }

    func testDotsHaveLength() throws {
        let pattern = try XCTUnwrap(DashPattern([0, -1], scale: 1, detail: 0.1))
        let dashes = try XCTUnwrap(pattern.dashes(along: [.zero, Point(10, 0, 0)], limit: 100))
        XCTAssertGreaterThanOrEqual(dashes.count, 9)
        for dash in dashes.dropLast() { XCTAssertEqual(simd_distance(dash[0], dash[1]), 0.1, accuracy: 1e-9) }
    }

    func testSolidPatterns() {
        for pattern in [[], [1], [-1], [.nan, -1], [.infinity, -1], [0]] as [[Double]] {
            XCTAssertNil(DashPattern(pattern, scale: 1, detail: 0.01), "\(pattern)")
        }
    }

    func testLineTypeOfLayerAndInsert() throws {
        var drawing = self.drawing([])
        drawing.layers = ["D": Layer(name: "D", lineType: "Dashed"), "S": Layer(name: "S")]
        drawing.modelSpace = [line(.zero, Point(9, 0, 0), EntityProperties(layer: "D"))]
        XCTAssertEqual(try render(drawing).lines.count, 3)

        drawing.blocks = blocks(
            Block(name: "A", entities: [line(.zero, Point(9, 0, 0), EntityProperties(lineType: "ByBlock"))]),
            Block(name: "Zero", entities: [line(.zero, Point(9, 0, 0))]))
        drawing.modelSpace = [insert(Insert(block: "A"), EntityProperties(layer: "S", lineType: "DASHED"))]
        XCTAssertEqual(try render(drawing).lines.count, 3)
        drawing.modelSpace = [insert(Insert(block: "A"), EntityProperties(layer: "S"))]
        XCTAssertEqual(try render(drawing).lines.count, 1)
        drawing.modelSpace = [insert(Insert(block: "Zero"), EntityProperties(layer: "D"))]
        XCTAssertEqual(try render(drawing).lines.count, 3)
    }
}
