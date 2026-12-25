import DrawingModel
@testable import DrawingRender
import Foundation
import simd
import XCTest

final class HatchRenderTests: XCTestCase {
    private typealias Point = SIMD2<Double>
    private let flattening = Flattening(tolerance: 0.001)

    // MARK: - Boundary and solid fill

    func testLooseBoundaryOfManyArcs() {
        let count = 20_000
        let arc = HatchEdge.arc(center: .zero, radius: 1, start: 0, end: 3, isCounterClockwise: true)
        let hatch = Hatch(loops: [HatchLoop(edges: Array(repeating: arc, count: count))])
        let lines = HatchRender.looseBoundary(hatch, Flattening(tolerance: 0))
        XCTAssertEqual(lines.count, count)
        XCTAssertLessThanOrEqual(lines.reduce(0) { $0 + $1.count }, Triangulator.maxPoints + count)
    }

    /// All segments together fit the limit, and so must their end points.
    func testManyArcsLeaveRoomForTheirEnds() {
        let count = 5_000
        let arcs = (0..<count).map { i in
            let x = Double(i) * 3
            return HatchLoop(edges: [
                .arc(center: Point(x, 0), radius: 1, start: 0, end: 6, isCounterClockwise: true),
            ])
        }
        let lines = HatchRender.looseBoundary(Hatch(loops: arcs), Flattening(tolerance: 0))
        XCTAssertEqual(lines.count, count)
        XCTAssertLessThanOrEqual(lines.reduce(0) { $0 + $1.count }, Triangulator.maxPoints)
    }

    func testStraightEdgesLeaveCurvesFine() {
        let count = 100_000
        let arc = HatchEdge.arc(center: .zero, radius: 1, start: 0, end: 3, isCounterClockwise: true)
        let line = HatchEdge.line(Point(0, 0), Point(1, 0))
        let corners = (0..<count).map { PolylineVertex(position: SIMD3(Double($0), 0, 0)) }
        for straight in [Array(repeating: line, count: count), [.polyline(Polyline(vertices: corners))]] {
            let hatch = Hatch(loops: [HatchLoop(edges: straight + [arc])])
            let lines = HatchRender.looseBoundary(hatch, Flattening(tolerance: 0))
            XCTAssertEqual(lines.last?.count, Flattening(tolerance: 0).maxSegments + 1)
        }
    }

    func testSolidHatchArea() {
        let result = geometry(Hatch(loops: [square(0, 10), square(2, 3)]))
        XCTAssertEqual(area(result), 91, accuracy: 1e-9)
        XCTAssertEqual(result.fillLoops.map(\.count), [4, 4])
        XCTAssertEqual(result.boundary.map(\.count), [5, 5])
        XCTAssertTrue(result.boundary.allSatisfy { $0.first == $0.last })
        XCTAssertTrue(result.patternSegments.isEmpty)
        XCTAssertFalse(result.patternWasDropped)
    }

    func testDroppedFill() {
        let hatch = Hatch(loops: [square(0, 10), square(2, 3)])
        let result = HatchRender.geometry(hatch, flattening, maxPatternSegments: 10, maxFillWork: 10)
        XCTAssertTrue(result.fillWasDropped)
        XCTAssertTrue(result.triangles.isEmpty)
        XCTAssertEqual(result.boundary.count, 2)
        XCTAssertFalse(geometry(hatch).fillWasDropped)
    }

    func testBulgesOfPolylineLoop() {
        // A circle of two halves; the reader may leave the polyline open.
        let vertices = [Point(0, 0), Point(2, 0)].map { PolylineVertex(position: SIMD3($0, 0), bulge: 1) }
        let result = geometry(Hatch(loops: [HatchLoop(edges: [.polyline(Polyline(vertices: vertices))])]))
        XCTAssertEqual(area(result), .pi, accuracy: 0.01)
    }

    func testHatchFromEdges() {
        // Half a disk above the X axis, walked both ways.
        let line = HatchEdge.line(Point(-1, 0), Point(1, 0))
        let counterClockwise = HatchLoop(edges: [
            line, .arc(center: .zero, radius: 1, start: 0, end: .pi, isCounterClockwise: true),
        ])
        let clockwise = HatchLoop(edges: [
            .line(Point(1, 0), Point(-1, 0)),
            .arc(center: .zero, radius: 1, start: .pi, end: 0, isCounterClockwise: false),
        ])
        let ellipse = HatchLoop(edges: [
            .line(Point(1, 0), Point(-1, 0)),
            .ellipse(center: .zero, majorAxis: Point(1, 0), ratio: 1, start: .pi, end: 0, isCounterClockwise: false),
        ])
        for loop in [counterClockwise, clockwise, ellipse] {
            let result = geometry(Hatch(loops: [loop]))
            XCTAssertEqual(area(result), .pi / 2, accuracy: 0.01)
            XCTAssertEqual(result.boundary.first?.first, result.boundary.first?.last)
            XCTAssertTrue(result.boundary.joined().allSatisfy { $0.y > -1e-9 })
        }
        let circle = HatchEdge.arc(center: .zero, radius: 1, start: 0, end: 2 * .pi, isCounterClockwise: false)
        XCTAssertEqual(area(geometry(Hatch(loops: [HatchLoop(edges: [circle])]))), .pi, accuracy: 0.01)

        let spline = Spline(
            degree: 1, knots: [0, 0, 1, 2, 2], controlPoints: [SIMD3(1, 0, 0), SIMD3(1, 1, 0), SIMD3(-1, 1, 0)])
        XCTAssertEqual(
            area(geometry(Hatch(loops: [HatchLoop(edges: [line, .spline(spline)])]))), 2, accuracy: 1e-9)
    }

    func testPartsOfArcAndEllipse() {
        // Sectors, walked both ways; the loop closes at the center. The angles of an ellipse are
        // its parameters: at 45 degrees the point is not on the diagonal.
        let end = Point(2.0.squareRoot(), 0.5.squareRoot())
        let axis = Point(2, 0)
        let ellipses: [[HatchEdge]] = [
            [
                .line(.zero, axis),
                .ellipse(center: .zero, majorAxis: axis, ratio: 0.5, start: 0, end: .pi / 4, isCounterClockwise: true),
            ],
            [
                .line(.zero, end),
                .ellipse(center: .zero, majorAxis: axis, ratio: 0.5, start: .pi / 4, end: 0, isCounterClockwise: false),
            ],
        ]
        for edges in ellipses {
            let result = geometry(Hatch(loops: [HatchLoop(edges: edges)]))
            XCTAssertEqual(area(result), .pi / 4, accuracy: 0.005)
            let distance = result.boundary.joined().map { simd_distance($0, end) }.min()
            XCTAssertEqual(distance ?? .infinity, 0, accuracy: 1e-9)
        }
        let arc = HatchEdge.arc(center: .zero, radius: 2, start: .pi / 3, end: 0, isCounterClockwise: false)
        let result = geometry(Hatch(loops: [HatchLoop(edges: [.line(.zero, Point(1, 3.0.squareRoot())), arc])]))
        XCTAssertEqual(area(result), 2 * .pi / 3, accuracy: 0.005)
        XCTAssertEqual(result.boundary.first?.dropLast().last?.y ?? .nan, 0, accuracy: 1e-9)
    }

    func testOpenLoopIsClosed() {
        let loop = HatchLoop(edges: [.line(Point(0, 0), Point(4, 0)), .line(Point(4, 0), Point(4, 4))])
        let result = geometry(Hatch(loops: [loop]))
        XCTAssertEqual(area(result), 8, accuracy: 1e-9)
        XCTAssertEqual(result.boundary, [[Point(0, 0), Point(4, 0), Point(4, 4), Point(0, 0)]])
    }

    func testUnsortedEdges() {
        let a = Point(0, 0), b = Point(1, 0), c = Point(1, 1), d = Point(0, 1)
        // Some of them backwards.
        let shuffled: [HatchEdge] = [.line(a, b), .line(d, c), .line(c, b), .line(d, a)]
        // The ends miss each other a little.
        let apart: [HatchEdge] = [
            .line(a, b), .line(d, c), .line(c, b + Point(1e-9, 1e-9)), .line(d - Point(1e-4, 0), a),
        ]
        for edges in [shuffled, shuffled.reversed(), apart] {
            let result = geometry(Hatch(loops: [HatchLoop(edges: edges)]))
            XCTAssertEqual(result.fillLoops.count, 1)
            XCTAssertEqual(area(result), 1, accuracy: 1e-3)
        }
        XCTAssertEqual(geometry(Hatch(loops: [HatchLoop(edges: shuffled)])).fillLoops.first?.count, 4)
    }

    func testUnsortedEdgesWithGap() {
        // One side of a long rectangle is missing: the ends of the rest are farther from each other
        // than most points.
        let a = Point(0, 0), b = Point(10, 0), c = Point(10, 1), d = Point(0, 1)
        let edges: [HatchEdge] = [.line(d, a), .line(c, b), .line(a, b)]
        // Then both long sides.
        for edges in [edges, Array(edges.prefix(2))] {
            let result = geometry(Hatch(loops: [HatchLoop(edges: edges)]))
            XCTAssertEqual(result.fillLoops.count, 1)
            XCTAssertEqual(area(result), 10, accuracy: 1e-9)
        }
    }

    func testSeveralChainsInOneLoop() {
        let square = [Point(0, 0), Point(1, 0), Point(1, 1), Point(0, 1)]
        let triangle = [Point(100, 100), Point(104, 100), Point(100, 102)]
        func edges(_ corners: [Point]) -> [HatchEdge] {
            zip(corners, corners.dropFirst() + corners.prefix(1)).map { .line($0, $1) }
        }
        let first = edges(square), second = edges(triangle)
        let mixed = [first[0], second[2], first[2], second[0], first[1], first[3], second[1]]
        let circle = HatchEdge.arc(center: Point(50, 0), radius: 1, start: 0, end: 2 * .pi, isCounterClockwise: true)
        for list in [first + second, mixed] {
            let result = geometry(Hatch(loops: [HatchLoop(edges: list)]))
            XCTAssertEqual(result.fillLoops.count, 2)
            XCTAssertEqual(result.boundary.count, 2)
            XCTAssertEqual(area(result), 5, accuracy: 1e-9)

            let withCircle = geometry(Hatch(loops: [HatchLoop(edges: [circle] + list)]))
            XCTAssertEqual(withCircle.fillLoops.count, 3)
            XCTAssertEqual(area(withCircle), 5 + .pi, accuracy: 0.01)
        }
    }

    func testOpenLoopsMakeOneOutline() {
        // The corners of a square cut off by its middles: one open loop for each, one of a single
        // line, and an island.
        let loops: [HatchLoop] = [
            HatchLoop(edges: [.line(Point(5, 0), Point(10, 0)), .line(Point(10, 0), Point(10, 5))]),
            HatchLoop(edges: [.line(Point(5, 10), Point(10, 10)), .line(Point(10, 10), Point(10, 5))]),
            HatchLoop(edges: [.line(Point(5, 10), Point(0, 5))]),
            square(4, 2),
            HatchLoop(edges: [.line(Point(0, 5), Point(0, 0)), .line(Point(0, 0), Point(5, 0))]),
        ]
        let result = geometry(Hatch(loops: loops))
        XCTAssertEqual(result.fillLoops.count, 2)
        XCTAssertEqual(area(result), 100 - 12.5 - 4, accuracy: 1e-9)

        // Without one of them there is no outline, and each is closed on its own.
        let rest = geometry(Hatch(loops: Array(loops.prefix(2))))
        XCTAssertEqual(rest.fillLoops.count, 2)
        XCTAssertEqual(area(rest), 25, accuracy: 1e-9)
    }

    func testManyUnsortedEdges() {
        // The second one is above the limit: its edges are taken as listed.
        for count in [1000, 100_000] {
            let edges = (0..<count).map { i -> HatchEdge in
                let start = Point(Double((i * 7919) % 1009), Double((i * 104_729) % 1013))
                return .line(start, start + Point(0.25, 0.5))
            }
            let start = Date()
            _ = HatchRender.geometry(
                Hatch(loops: [HatchLoop(edges: edges)], isSolid: false), flattening, maxPatternSegments: 10)
            XCTAssertLessThan(Date().timeIntervalSince(start), 10, "\(count)")
        }
    }

    func testSortingWorkIsShared() {
        // Two squares with unsorted edges, and between them a loop with too many.
        let a = Point(0, 0), b = Point(1, 0), c = Point(1, 1), d = Point(0, 1)
        let shuffled = HatchLoop(edges: [.line(a, b), .line(d, c), .line(c, b), .line(d, a)])
        let scattered = HatchLoop(edges: (0..<20_000).map { i -> HatchEdge in
            let start = Point(Double((i * 7919) % 1009), Double((i * 104_729) % 1013))
            return .line(start, start + Point(0.25, 0.5))
        })
        let result = geometry(Hatch(loops: [shuffled, scattered, shuffled], isSolid: false))
        // The first is sorted, the last is not.
        XCTAssertEqual(result.fillLoops.first?.count, 4)
        XCTAssertEqual(result.fillLoops.last?.count, 6)
    }

    func testBadLoops() {
        let flat = HatchLoop(edges: [.line(Point(0, 0), Point(1, 0)), .line(Point(1, 0), Point(0, 0))])
        let notFinite = HatchLoop(edges: [
            .line(Point(.nan, 0), Point(1, 0)),
            .arc(center: .zero, radius: .infinity, start: 0, end: 1, isCounterClockwise: true),
        ])
        for isSolid in [true, false] {
            let result = geometry(
                Hatch(loops: [HatchLoop(edges: []), flat, notFinite], isSolid: isSolid, pattern: [lines(spacing: 1)]))
            XCTAssertTrue(result.fillLoops.isEmpty)
            XCTAssertTrue(result.boundary.isEmpty)
            XCTAssertTrue(result.triangles.isEmpty)
            XCTAssertTrue(result.patternSegments.isEmpty)
        }
    }

    // MARK: - Pattern

    func testPatternLinesClipped() {
        let side = 0.5.squareRoot()
        let family = HatchPatternLine(angle: .pi / 4, offset: Point(-side, side))
        let result = pattern([square(0, 10)], family)
        XCTAssertTrue(result.triangles.isEmpty)
        // The diagonal is 14.14 long: seven lines on each side of the middle one.
        XCTAssertEqual(result.patternSegments.count, 15)
        for (a, b) in result.patternSegments {
            for p in [a, b] {
                XCTAssertTrue(simd_reduce_min(p) > -1e-9 && simd_reduce_max(p) < 10 + 1e-9, "\(p)")
                XCTAssertTrue(min(abs(p.x), abs(p.y), abs(p.x - 10), abs(p.y - 10)) < 1e-9, "\(p)")
            }
            XCTAssertEqual((b - a).x, (b - a).y, accuracy: 1e-9)
        }
        let expected = (-7...7).reduce(0.0) { $0 + 2 * (10 / 2.0.squareRoot() - abs(Double($1))) }
        XCTAssertEqual(length(result), expected, accuracy: 1e-9)
    }

    func testPatternAvoidsIsland() {
        let result = pattern([square(0, 10), square(4, 2)], lines(spacing: 1))
        // Two of ten lines are cut in two.
        XCTAssertEqual(result.patternSegments.count, 12)
        XCTAssertEqual(length(result), 96, accuracy: 1e-9)
        for (a, b) in result.patternSegments {
            let middle = (a + b) / 2
            XCTAssertFalse(simd_reduce_min(middle) > 4 && simd_reduce_max(middle) < 6, "\(middle)")
        }
    }

    func testDashedPattern() {
        let family = HatchPatternLine(angle: 0, base: Point(0, 0.5), offset: Point(0.5, 1), dashes: [1, -1])
        let result = pattern([square(0, 10)], family)
        XCTAssertEqual(length(result), 50, accuracy: 1e-9)
        for (a, b) in result.patternSegments {
            // Each line starts its dashes half a unit after the one below.
            let phase = (a.x - (a.y - 0.5) / 2).truncatingRemainder(dividingBy: 2)
            let start = phase < -1e-9 ? phase + 2 : phase
            XCTAssertTrue(abs(start) < 1e-9 || a.x == 0, "\(a)")
            XCTAssertLessThan(b.x - a.x, 1 + 1e-9)
        }
    }

    func testDots() {
        let family = HatchPatternLine(angle: 0, base: Point(0.5, 0.5), offset: Point(0, 1), dashes: [0, -1])
        let result = pattern([square(0, 10)], family)
        XCTAssertEqual(result.patternSegments.count, 100)
        for (a, b) in result.patternSegments {
            XCTAssertGreaterThan(b.x, a.x)
            XCTAssertLessThan(b.x - a.x, 0.1)
        }
    }

    func testPatternBudget() {
        for spacing in [0.0001, 1e-9, 1e-300] {
            assertDropped(lines(spacing: spacing))
        }
        assertDropped(HatchPatternLine(angle: 0, base: Point(0, 0.5), offset: Point(0, 1), dashes: [1e-9, -1e-9]))
        // The limit is for all families together.
        let result = geometry(
            Hatch(loops: [square(0, 10)], isSolid: false, pattern: [lines(spacing: 1), lines(spacing: 1)]), limit: 19)
        XCTAssertTrue(result.patternWasDropped)
        XCTAssertTrue(result.patternSegments.isEmpty)
        XCTAssertEqual(pattern([square(0, 10)], lines(spacing: 1), limit: 10).patternSegments.count, 10)
    }

    func testManyFamilies() {
        // Lines that miss the hatch, and dashes that draw nothing.
        let far = HatchPatternLine(angle: 0, base: Point(0, -1e6), offset: Point(0, 1e9))
        let gaps = HatchPatternLine(angle: 0, offset: Point(0, 1), dashes: [-1])
        for family in [far, gaps] {
            for (count, isDropped) in [(64, false), (65, true), (100_000, true)] {
                let hatch = Hatch(
                    loops: [square(0, 10)], isSolid: false, pattern: Array(repeating: family, count: count))
                let start = Date()
                let result = geometry(hatch)
                XCTAssertLessThan(Date().timeIntervalSince(start), 10)
                XCTAssertEqual(result.patternWasDropped, isDropped, "\(count)")
                XCTAssertTrue(result.patternSegments.isEmpty)
                XCTAssertEqual(result.boundary.count, 1)
            }
        }
    }

    func testManyFamiliesOfManyPoints() {
        // 200 000 points: a few families are fine, 64 are too much work.
        let vertices = (0..<200_000).map { PolylineVertex(position: SIMD3(Double($0), Double($0 % 2), 0)) }
        let loop = HatchLoop(edges: [.polyline(Polyline(vertices: vertices, isClosed: true))])
        let far = HatchPatternLine(angle: 0, base: Point(0, -1e6), offset: Point(0, 1e9))
        for (count, isDropped) in [(2, false), (64, true)] {
            let hatch = Hatch(loops: [loop], isSolid: false, pattern: Array(repeating: far, count: count))
            XCTAssertEqual(geometry(hatch).patternWasDropped, isDropped, "\(count)")
        }
    }

    func testBadPattern() {
        let bad = [
            HatchPatternLine(angle: 0, offset: .zero), HatchPatternLine(angle: 0, offset: Point(1, 0)),
            HatchPatternLine(angle: 0, offset: Point(0, .nan)), HatchPatternLine(angle: .nan, offset: Point(0, 1)),
            HatchPatternLine(angle: 0, base: Point(.infinity, 0), offset: Point(0, 1)),
            HatchPatternLine(angle: 0, offset: Point(0, 1), dashes: [-1, -2]),
        ]
        for family in bad {
            let result = pattern([square(0, 10)], family)
            XCTAssertTrue(result.patternSegments.isEmpty, "\(family)")
            XCTAssertFalse(result.patternWasDropped, "\(family)")
        }
        // Dashes that make no pattern give whole lines.
        for dashes in [[0], [.nan, 1], [.infinity, -1]] as [[Double]] {
            let family = HatchPatternLine(angle: 0, base: Point(0, 0.5), offset: Point(0, 1), dashes: dashes)
            XCTAssertEqual(pattern([square(0, 10)], family).patternSegments.count, 10, "\(dashes)")
        }
        _ = pattern([square(-1e300, 2e300)], lines(spacing: 1))
        _ = pattern([square(1e9, 1e-3)], lines(spacing: 1e-4))
    }

    // MARK: - Walls

    func testWalls() {
        let start = SIMD3<Double>(1, 2, 3), end = SIMD3<Double>(5, 2, 3)
        // The length of the normal does not matter.
        let walls = Extrusion.walls([start, end], thickness: 3, normal: SIMD3(0, 0, 2))
        XCTAssertEqual(walls.indices.count, 6)
        XCTAssertEqual(walls.positions.count, 4)
        XCTAssertEqual(walls.normals.count, 4)
        for normal in walls.normals {
            XCTAssertEqual(simd_length(normal), 1, accuracy: 1e-12)
            XCTAssertEqual(simd_dot(normal, end - start), 0, accuracy: 1e-12)
            XCTAssertEqual(normal.z, 0, accuracy: 1e-12)
        }
        XCTAssertEqual(walls.positions.map(\.z).min(), 3)
        XCTAssertEqual(walls.positions.map(\.z).max(), 6)
        XCTAssertEqual(wallArea(walls), 12, accuracy: 1e-12)

        let down = Extrusion.walls([start, end, end + SIMD3(0, 1, 0)], thickness: -3, normal: SIMD3(0, 0, 1))
        XCTAssertEqual(down.indices.count, 12)
        XCTAssertEqual(down.positions.map(\.z).min(), 0)
        XCTAssertEqual(wallArea(down), 15, accuracy: 1e-12)
    }

    func testBadWalls() {
        let a = SIMD3<Double>(0, 0, 0), b = SIMD3<Double>(1, 0, 0), up = SIMD3<Double>(0, 0, 1)
        let bad: [(path: [SIMD3<Double>], thickness: Double)] = [
            ([], 1), ([a], 1), ([a, a], 1), ([a, up], 1), ([a, b], 0), ([a, b], .nan), ([a, SIMD3(.nan, 0, 0)], 1),
        ]
        for (path, thickness) in bad {
            let walls = Extrusion.walls(path, thickness: thickness, normal: up)
            XCTAssertTrue(walls.positions.isEmpty && walls.normals.isEmpty && walls.indices.isEmpty, "\(path)")
        }
    }

    // MARK: - Helpers

    private func square(_ corner: Double, _ side: Double) -> HatchLoop {
        let end = corner + side
        let corners = [Point(corner, corner), Point(end, corner), Point(end, end), Point(corner, end)]
        let vertices = corners.map { PolylineVertex(position: SIMD3($0, 0)) }
        return HatchLoop(edges: [.polyline(Polyline(vertices: vertices, isClosed: true))])
    }

    /// Horizontal, the first one half the spacing above the X axis.
    private func lines(spacing: Double) -> HatchPatternLine {
        HatchPatternLine(angle: 0, base: Point(0, spacing / 2), offset: Point(0, spacing))
    }

    private func geometry(_ hatch: Hatch, limit: Int = 10_000) -> HatchGeometry {
        HatchRender.geometry(hatch, flattening, maxPatternSegments: limit)
    }

    private func pattern(_ loops: [HatchLoop], _ family: HatchPatternLine, limit: Int = 10_000) -> HatchGeometry {
        geometry(Hatch(loops: loops, isSolid: false, pattern: [family]), limit: limit)
    }

    private func assertDropped(_ family: HatchPatternLine, line: UInt = #line) {
        let start = Date()
        let result = pattern([square(0, 10)], family)
        XCTAssertLessThan(Date().timeIntervalSince(start), 10, line: line)
        XCTAssertTrue(result.patternWasDropped, line: line)
        XCTAssertTrue(result.patternSegments.isEmpty, line: line)
        XCTAssertEqual(result.boundary.count, 1, line: line)
    }

    private func length(_ geometry: HatchGeometry) -> Double {
        geometry.patternSegments.reduce(0) { $0 + simd_distance($1.0, $1.1) }
    }

    private func area(_ geometry: HatchGeometry) -> Double {
        let points = Array(geometry.fillLoops.joined()), indices = geometry.triangles
        return stride(from: 0, to: indices.count, by: 3).reduce(0) { sum, t in
            let a = points[Int(indices[t])]
            let ab = points[Int(indices[t + 1])] - a, ac = points[Int(indices[t + 2])] - a
            return sum + (ab.x * ac.y - ab.y * ac.x) / 2
        }
    }

    /// Triangles that turn away from their normal count as negative.
    private func wallArea(
        _ walls: (positions: [SIMD3<Double>], normals: [SIMD3<Double>], indices: [UInt32])
    ) -> Double {
        stride(from: 0, to: walls.indices.count, by: 3).reduce(0) { sum, t in
            let corners = walls.indices[t..<t + 3].map { walls.positions[Int($0)] }
            let cross = simd_cross(corners[1] - corners[0], corners[2] - corners[0])
            return sum + simd_dot(cross, walls.normals[Int(walls.indices[t])]) / 2
        }
    }
}
