@testable import DrawingRender
import Foundation
import simd
import XCTest

final class TriangulatorTests: XCTestCase {
    private typealias Point = SIMD2<Double>

    func testSquare() {
        let loops = [square(0, 1)]
        XCTAssertEqual(Triangulator.triangulate(loops).count, 6)
        assertFills(loops, area: 1)
    }

    func testSquareWithHole() {
        assertFills([square(0, 4), square(1, 1)], area: 15)
        // The order does not matter.
        assertFills([square(1, 1), square(0, 4)], area: 15)
    }

    func testConcavePolygon() {
        let comb: [Point] = [
            Point(0, 0), Point(7, 0), Point(7, 5), Point(6, 5), Point(5, 1), Point(4, 5), Point(3, 5),
            Point(2, 1), Point(1, 5), Point(0, 5),
        ]
        assertFills([comb], area: 27)
        // All bends open to the right, then to the left.
        let arrow: [Point] = [Point(0, 0), Point(4, 2), Point(0, 4), Point(3, 2)]
        assertFills([arrow], area: 2)
        assertFills([arrow.map { Point(-$0.x, $0.y) }], area: 2)
    }

    func testNestedIslands() {
        assertFills([square(0, 9), square(1, 7), square(3, 2)], area: 81 - 49 + 4)
    }

    func testClockwiseAndCounterClockwiseGiveSameArea() {
        let outer = square(0, 4), hole = square(1, 2)
        for outer in [outer, outer.reversed()] {
            for hole in [hole, hole.reversed()] { assertFills([outer, hole], area: 12) }
        }
    }

    func testTouchingLoops() {
        // A common side vanishes, whole or in part; a hole may touch the boundary and another hole.
        assertFills([square(0, 1), square(0, 1).map { $0 + Point(1, 0) }], area: 2)
        assertFills([square(0, 2), square(0, 1).map { $0 + Point(2, 0.5) }], area: 5)
        assertFills([square(0, 4), square(0, 1), square(1, 1)], area: 14)
        assertFills([square(0, 4), [Point(2, 0), Point(4, 2), Point(2, 4), Point(0, 2)]], area: 8)
        assertFills([square(0, 4), square(0, 4)], area: 0)
    }

    func testAllPatternsOfCells() {
        // Every way to fill the cells of a turned 3 by 3 grid: common sides, corners and holes.
        let turn = simd_double2x2(rows: [Point(cos(0.7), -sin(0.7)), Point(sin(0.7), cos(0.7))])
        for pattern in 1..<512 {
            let cells = (0..<9).filter { pattern >> $0 & 1 == 1 }
            let loops = cells.map { cell in
                square(0, 1).map { turn * ($0 + Point(Double(cell % 3), Double(cell / 3))) }
            }
            let area = Self.area(Triangulator.triangulate(loops), Array(loops.joined()))
            XCTAssertEqual(area, Double(cells.count), accuracy: 1e-6, "\(pattern)")
        }
    }

    func testTouchingLoopsWithRoundedCoordinates() {
        // The corners of the hole miss the sides a little, some to the outside.
        let turn = simd_double2x2(rows: [Point(cos(0.3), -sin(0.3)), Point(sin(0.3), cos(0.3))])
        func placed(_ loop: [Point]) -> [Point] {
            loop.map {
                let p = turn * $0 + Point(1234, 567)
                return Point((p.x * 1e6).rounded() / 1e6, (p.y * 1e6).rounded() / 1e6)
            }
        }
        let hole: [Point] = [Point(3, 0), Point(9, 2), Point(5, 9), Point(0, 4)]
        let area = 81 - Self.area(hole)
        assertFills([placed(square(0, 9)), placed(hole)], area: area, accuracy: 1e-3)
    }

    func testRepeatedAndCollinearPoints() {
        let loop: [Point] = [
            Point(0, 0), Point(1, 0), Point(1, 0), Point(2, 0), Point(2, 1), Point(2, 2), Point(2, 2), Point(1, 2),
            Point(0, 2), Point(0, 1), Point(0, 0),
        ]
        assertFills([loop], area: 4)
    }

    func testDegenerateLoops() {
        let bad: [[Point]] = [
            [], [Point(1, 1)], [Point(0, 0), Point(1, 1)], [Point(0, 0), Point(1, 1), Point(2, 2)],
            [Point(3, 3), Point(3, 3), Point(3, 3)], [Point(0, 0), Point(.nan, 0), Point(1, 1)],
            [Point(0, 0), Point(.infinity, 0), Point(1, 1)],
        ]
        for loop in bad { XCTAssertEqual(Triangulator.triangulate([loop]), [], "\(loop)") }
        XCTAssertEqual(Triangulator.triangulate([]), [])
        XCTAssertEqual(Triangulator.triangulate(bad), [])
        // The ignored loops still count in the indices.
        assertFills(bad + [square(0, 3)], area: 9)
    }

    func testHugeCoordinates() {
        let far = Point(1e9, -1e9)
        assertFills([square(0, 1).map { $0 + far }, square(0.25, 0.5).map { $0 + far }], area: 0.75)
        assertFills([square(-1e9, 2e9), square(0, 1)], area: 4e18, accuracy: 1e6)
        _ = Triangulator.triangulate([square(-1e308, 1.5e308), square(1e307, 1e308)])
        _ = Triangulator.triangulate([square(0, 1e-320)])
    }

    func testSelfIntersectingLoopTerminates() {
        let tangle = (0..<2000).map { i -> Point in
            let x = (i * 7919) % 2003 % 51, y = (i * i * 31) % 1999 % 51
            return Point(Double(x), Double(y))
        }
        let loops: [[[Point]]] = [
            [[Point(0, 0), Point(1, 1), Point(1, 0), Point(0, 1)]], [square(0, 2), square(1, 2)], [tangle],
            [tangle, square(10, 20)],
        ]
        let start = Date()
        for loops in loops {
            let indices = Triangulator.triangulate(loops), pointCount = loops.joined().count
            XCTAssertEqual(indices.count % 3, 0)
            XCTAssertTrue(indices.allSatisfy { $0 < pointCount })
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 10)
    }

    func testTooMuchWorkGivesNothing() {
        let big = [square(0, 9), square(1, 7), square(3, 2)]
        let stopped = Triangulator.triangulateChecked(big, maxWork: 20)
        XCTAssertFalse(stopped.isComplete)
        XCTAssertEqual(stopped.indices, [])
        let whole = Triangulator.triangulateChecked(big)
        XCTAssertTrue(whole.isComplete)
        XCTAssertEqual(whole.indices, Triangulator.triangulate(big))
        // Nothing to fill is not a failure.
        XCTAssertTrue(Triangulator.triangulateChecked([[Point(0, 0), Point(1, 1)]]).isComplete)
    }

    func testTooMuchWorkInCrossingLoops() {
        // Wherever the work ends, in the first pass, a repair or the second pass: all or nothing.
        let tangle = (0..<40).map { i -> Point in
            let x = (i * 37) % 23, y = (i * i * 7) % 29
            return Point(Double(x), Double(y))
        }
        var isComplete = false
        for maxWork in stride(from: 0, to: 5_000_000, by: 500) where !isComplete {
            let result = Triangulator.triangulateChecked([tangle], maxWork: maxWork)
            isComplete = result.isComplete
            XCTAssertEqual(result.indices.isEmpty, !isComplete, "\(maxWork)")
        }
        XCTAssertTrue(isComplete)
    }

    func testNarrowFan() {
        // All edges of the fan are closer to each point of the zigzag than a step of the grid, so all
        // are cut again at each of them. Nothing crosses.
        func fan(edges: Int, points: Int) -> [[Point]] {
            var fan: [Point] = []
            for i in 0..<edges {
                if i % 2 == 0 { fan.append(Point(0, 0)) }
                fan.append(Point(0x1p42, Double(i) * 8))
            }
            return [fan, (1...points).map { Point(Double($0) * 10, Double($0 % 2)) }]
        }
        let small = Triangulator.triangulateChecked(fan(edges: 100, points: 100))
        XCTAssertTrue(small.isComplete)
        XCTAssertFalse(small.indices.isEmpty)

        let start = Date()
        let large = Triangulator.triangulateChecked(fan(edges: 4000, points: 20_000))
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
        XCTAssertFalse(large.isComplete)
        XCTAssertEqual(large.indices, [])
    }

    func testTooManyPoints() {
        let point = [Point](repeating: Point(1, 1), count: Triangulator.maxPoints)
        XCTAssertFalse(Triangulator.triangulateChecked([point, square(0, 1)]).isComplete)
    }

    func testManyPoints() {
        let circle = (0..<10_000).map { i in
            let angle = 2 * Double.pi * Double(i) / 10_000
            return Point(cos(angle), sin(angle)) * 100
        }
        let start = Date()
        let indices = Triangulator.triangulate([circle])
        XCTAssertLessThan(Date().timeIntervalSince(start), 10)
        XCTAssertEqual(Self.area(indices, circle), .pi * 10_000, accuracy: 10 * .pi)
    }

    func testManyIslands() {
        var loops = [square(0, 100)]
        for x in 0..<50 {
            for y in 0..<50 { loops.append(square(0.5, 1).map { $0 + Point(Double(x), Double(y)) * 2 }) }
        }
        let start = Date()
        let indices = Triangulator.triangulate(loops)
        XCTAssertLessThan(Date().timeIntervalSince(start), 10)
        XCTAssertEqual(Self.area(indices, Array(loops.joined())), 7500, accuracy: 1e-6)
    }

    // MARK: - Helpers

    private func square(_ corner: Double, _ side: Double) -> [Point] {
        let end = corner + side
        return [Point(corner, corner), Point(end, corner), Point(end, end), Point(corner, end)]
    }

    /// The triangles must have the area, and cover points inside once and points outside never.
    private func assertFills(
        _ loops: [[Point]], area: Double, accuracy: Double = 1e-6, line: UInt = #line
    ) {
        let indices = Triangulator.triangulate(loops)
        let points = Array(loops.joined())
        guard indices.count % 3 == 0, indices.allSatisfy({ $0 < points.count }) else {
            return XCTFail("bad indices", line: line)
        }
        XCTAssertEqual(Self.area(indices, points), area, accuracy: accuracy, line: line)

        let triangles = stride(from: 0, to: indices.count, by: 3).map { t in
            indices[t..<t + 3].map { points[Int($0)] }
        }
        let good = loops.filter { $0.count > 2 && $0.allSatisfy { $0.x.isFinite && $0.y.isFinite } }
        let low = good.joined().reduce(Point(repeating: .infinity)) { simd_min($0, $1) }
        let high = good.joined().reduce(Point(repeating: -.infinity)) { simd_max($0, $1) }
        for i in 0..<17 {
            for j in 0..<19 {
                // Fractions that do not hit the lines of the loops.
                let p = low + (high - low) * Point((Double(i) + 0.4142) / 17, (Double(j) + 0.7321) / 19)
                let covering = triangles.count(where: { Self.contains($0, p) })
                let isInside = good.count(where: { Self.contains($0, p) }) % 2 == 1
                XCTAssertEqual(covering, isInside ? 1 : 0, "\(p)", line: line)
            }
        }
    }

    private static func contains(_ loop: [Point], _ p: Point) -> Bool {
        var isInside = false
        for (a, b) in zip(loop, loop.dropFirst() + loop.prefix(1)) where (a.y > p.y) != (b.y > p.y) {
            if p.x < a.x + (p.y - a.y) * (b.x - a.x) / (b.y - a.y) { isInside.toggle() }
        }
        return isInside
    }

    private static func area(_ loop: [Point]) -> Double {
        var sum = 0.0
        for (a, b) in zip(loop, loop.dropFirst() + loop.prefix(1)) { sum += a.x * b.y - a.y * b.x }
        return sum / 2
    }

    /// Triangles that go clockwise count as negative.
    private static func area(_ indices: [UInt32], _ points: [Point]) -> Double {
        stride(from: 0, to: indices.count, by: 3).reduce(0) { sum, t in
            let a = points[Int(indices[t])], b = points[Int(indices[t + 1])], c = points[Int(indices[t + 2])]
            return sum + ((b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)) / 2
        }
    }
}
