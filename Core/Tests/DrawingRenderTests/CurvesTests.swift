import DrawingModel
@testable import DrawingRender
import simd
import XCTest

final class CurvesTests: XCTestCase {
    private let fine = Flattening(tolerance: 0.001)

    // MARK: - Arcs

    func testArcStaysWithinTolerance() {
        let center = SIMD3<Double>(5, -3, 2)
        for radius in [0.001, 0.5, 1, 10] {
            let points = Curves.arc(center: center, radius: radius, start: 0, end: 2 * .pi, fine)
            XCTAssertGreaterThanOrEqual(points.count - 1, 8)
            XCTAssertLessThanOrEqual(points.count - 1, 256)
            XCTAssertEqual(points.first, points.last)
            for (a, b) in zip(points, points.dropFirst()) {
                XCTAssertEqual(simd_distance(a, center), radius, accuracy: 1e-9)
                XCTAssertLessThanOrEqual(radius - simd_distance((a + b) / 2, center), fine.tolerance + 1e-9)
            }
        }
        // The limit of segments is stronger than the tolerance.
        XCTAssertEqual(Curves.arc(center: .zero, radius: 1e9, start: 0, end: 2 * .pi, fine).count, 257)
        for tolerance in [0, -1, .nan] as [Double] {
            let f = Flattening(tolerance: tolerance)
            XCTAssertEqual(Curves.arc(center: .zero, radius: 1, start: 0, end: 1, f).count, 257)
        }
        let coarse = Flattening(tolerance: .infinity)
        XCTAssertEqual(Curves.arc(center: .zero, radius: 1, start: 0, end: 2 * .pi, coarse).count, 9)
    }

    func testArcAcrossZero() {
        let degree = Double.pi / 180
        for end in [10 * degree, 370 * degree] {
            let points = Curves.arc(center: .zero, radius: 10, start: 350 * degree, end: end, fine)
            assertEqual(points.first, SIMD3(10 * cos(10 * degree), -10 * sin(10 * degree), 0))
            assertEqual(points.last, SIMD3(10 * cos(10 * degree), 10 * sin(10 * degree), 0))
            XCTAssertTrue(points.allSatisfy { $0.x > 9.8 })
            XCTAssertTrue(zip(points, points.dropFirst()).allSatisfy { $0.y < $1.y })
        }
    }

    func testFullTurns() {
        // Rounded in the file to a bit more than a turn.
        for end in [2 * Double.pi, 6.28318531, -2 * .pi] {
            let points = Curves.arc(center: .zero, radius: 1, start: 0, end: end, fine)
            XCTAssertTrue(points.contains { $0.x < -0.99 }, "\(end)")
            XCTAssertEqual(points.first, points.last)
        }
        let many = Curves.arc(center: .zero, radius: 1, start: 0, end: 2e6 * .pi, fine)
        XCTAssertLessThanOrEqual(many.count, 257)
        XCTAssertLessThanOrEqual(Curves.arc(center: .zero, radius: 1, start: 0, end: 1e300, fine).count, 257)
    }

    func testEllipseQuarter() {
        let center = SIMD3<Double>(1, 2, 3)
        let points = Curves.ellipse(
            center: center, majorAxis: SIMD3(0, 4, 0), ratio: 0.5, start: 0, end: .pi / 2, fine)
        assertEqual(points.first, SIMD3(1, 6, 3))
        assertEqual(points.last, SIMD3(-1, 2, 3))
        for point in points {
            let p = point - center
            XCTAssertEqual(p.y * p.y / 16 + p.x * p.x / 4, 1, accuracy: 1e-9)
            XCTAssertEqual(p.z, 0)
        }
    }

    func testEllipseFacingDownRunsTheOtherWay() {
        let points = Curves.ellipse(
            center: .zero, majorAxis: SIMD3(4, 0, 0), ratio: 0.5, start: 0, end: .pi / 2,
            normal: SIMD3(0, 0, -1), fine)
        assertEqual(points.last, SIMD3(0, -2, 0))
    }

    // MARK: - Polylines

    func testBulgeIsHalfCircle() throws {
        var polyline = Polyline(
            vertices: [PolylineVertex(position: .zero, bulge: 1), PolylineVertex(position: SIMD3(2, 0, 0))],
            elevation: 7)
        var points = Curves.polyline(polyline, fine)
        XCTAssertEqual(points.first, SIMD3(0, 0, 7))
        XCTAssertEqual(points.last, SIMD3(2, 0, 7))
        XCTAssertTrue(points.allSatisfy { abs(simd_distance($0, SIMD3(1, 0, 7)) - 1) < 1e-9 && $0.y <= 0 })
        let lowest = try XCTUnwrap(points.map(\.y).min())
        XCTAssertEqual(lowest, -1, accuracy: fine.tolerance)

        polyline.vertices[0].bulge = -1
        points = Curves.polyline(polyline, fine)
        XCTAssertEqual(try XCTUnwrap(points.map(\.y).max()), 1, accuracy: fine.tolerance)

        // A quarter of a circle around (0, 2) or (2, 0): the first is on the left of the way.
        polyline.vertices[0].bulge = tan(.pi / 8)
        polyline.vertices[1].position = SIMD3(2, 2, 0)
        points = Curves.polyline(polyline, fine)
        XCTAssertTrue(points.allSatisfy { abs(simd_distance($0, SIMD3(0, 2, 7)) - 2) < 1e-9 })
    }

    func testAlmostStraightBulge() {
        for bulge in [1e-12, 1e-300, -1e-12] {
            let points = Curves.polyline(
                Polyline(vertices: [
                    PolylineVertex(position: SIMD3(1, 1, 0), bulge: bulge),
                    PolylineVertex(position: SIMD3(5, 1, 0)),
                ]), fine)
            XCTAssertEqual(points, [SIMD3(1, 1, 0), SIMD3(5, 1, 0)])
        }
    }

    func testClosedPolyline() {
        let corners = [SIMD3<Double>(0, 0, 0), SIMD3(1, 0, 0), SIMD3(1, 1, 0)]
        var polyline = Polyline(vertices: corners.map { PolylineVertex(position: $0) }, isClosed: true)
        XCTAssertEqual(Curves.polyline(polyline, fine), corners + [corners[0]])
        // The file may repeat the first vertex itself.
        polyline.vertices.append(PolylineVertex(position: corners[0]))
        XCTAssertEqual(Curves.polyline(polyline, fine), corners + [corners[0]])
        // The bulge of the last vertex belongs to the closing segment.
        polyline.vertices = [
            PolylineVertex(position: .zero, bulge: 1), PolylineVertex(position: SIMD3(2, 0, 0), bulge: 1),
        ]
        let circle = Curves.polyline(polyline, fine)
        XCTAssertEqual(circle.first, circle.last)
        XCTAssertTrue(circle.allSatisfy { abs(simd_distance($0, SIMD3(1, 0, 0)) - 1) < 1e-9 })
        XCTAssertTrue(circle.contains { $0.y > 0.9 } && circle.contains { $0.y < -0.9 })
    }

    func testSpatialPolyline() {
        let polyline = Polyline(
            vertices: [
                PolylineVertex(position: SIMD3(0, 0, 1), bulge: 1), PolylineVertex(position: SIMD3(1, 0, 2)),
            ],
            elevation: 5, constantWidth: 1, isSpatial: true)
        XCTAssertEqual(Curves.polyline(polyline, fine), [SIMD3(0, 0, 1), SIMD3(1, 0, 2)])
        XCTAssertEqual(Curves.outline(ofWide: polyline, fine), [])
    }

    func testManyBulgesAreBounded() {
        let vertices = (0..<50_000).map { PolylineVertex(position: SIMD3(Double($0), 0, 0), bulge: 1) }
        let points = Curves.polyline(Polyline(vertices: vertices), Flattening(tolerance: 0))
        XCTAssertGreaterThanOrEqual(points.count, vertices.count)
        XCTAssertLessThanOrEqual(points.count, vertices.count + Curves.maxPoints)
    }

    func testWidePolylineOutline() {
        var polyline = Polyline(
            vertices: [
                PolylineVertex(position: .zero), PolylineVertex(position: SIMD3(4, 0, 0)),
                PolylineVertex(position: SIMD3(4, 4, 0), startWidth: 1, endWidth: 0),
                PolylineVertex(position: SIMD3(4, 6, 0)),
            ],
            elevation: 3, constantWidth: 2)
        XCTAssertEqual(
            Curves.outline(ofWide: polyline, fine),
            [
                [SIMD3(0, -1, 3), SIMD3(4, -1, 3), SIMD3(3, 1, 3), SIMD3(0, 1, 3)],
                [SIMD3(5, 0, 3), SIMD3(5, 4, 3), SIMD3(3, 4, 3), SIMD3(3, 1, 3)],
                // An arrow head.
                [SIMD3(4.5, 4, 3), SIMD3(4, 6, 3), SIMD3(3.5, 4, 3)],
                // The mitre at the right angle.
                [SIMD3(3, 1, 3), SIMD3(4, -1, 3), SIMD3(5, -1, 3), SIMD3(5, 0, 3)],
            ])
        polyline.constantWidth = 0
        XCTAssertEqual(Curves.outline(ofWide: polyline, fine).count, 1)
    }

    func testWideClosedPolylineHasFourMitres() {
        let corners = [SIMD3<Double>(0, 0, 0), SIMD3(10, 0, 0), SIMD3(10, 10, 0), SIMD3(0, 10, 0)]
        let polyline = Polyline(
            vertices: corners.map { PolylineVertex(position: $0) }, isClosed: true, constantWidth: 2)
        let loops = Curves.outline(ofWide: polyline, fine)
        XCTAssertEqual(loops.count, 8)
        // The frame between squares with sides of 12 and 8, covered once.
        XCTAssertEqual(loops.map(area).reduce(0, +), 144 - 64, accuracy: 1e-9)
        for corner in [SIMD3(-1, -1, 0), SIMD3(11, -1, 0), SIMD3(11, 11, 0), SIMD3(-1, 11, 0)] as [SIMD3<Double>] {
            XCTAssertTrue(loops.contains { $0.contains { simd_distance($0, corner) < 1e-9 } }, "\(corner)")
        }
    }

    func testWideSharpCornerIsBeveled() throws {
        func joint(turn degrees: Double) throws -> [SIMD3<Double>] {
            let angle = degrees * .pi / 180
            let polyline = Polyline(
                vertices: [
                    PolylineVertex(position: SIMD3(-100, 0, 0)), PolylineVertex(position: .zero),
                    PolylineVertex(position: SIMD3(100 * cos(angle), 100 * sin(angle), 0)),
                ],
                constantWidth: 2)
            let loops = Curves.outline(ofWide: polyline, fine)
            XCTAssertEqual(loops.count, 3)
            return try XCTUnwrap(loops.last)
        }
        // The mitre is 1 / cos(turn / 2) long: 4 at 151 degrees.
        for degrees in [150.0, -150] {
            let mitre = try joint(turn: degrees)
            XCTAssertEqual(mitre.count, 4)
            XCTAssertEqual(simd_length(mitre[2]), 1 / cos(75 * .pi / 180), accuracy: 1e-9)
        }
        for degrees in [152.0, -152, 175] {
            let bevel = try joint(turn: degrees)
            XCTAssertEqual(bevel.count, 3)
            XCTAssertEqual(simd_length(bevel[1]), 1, accuracy: 1e-9)
            XCTAssertEqual(simd_length(bevel[2]), 1, accuracy: 1e-9)
        }
    }

    func testWideJointOfDifferentWidths() {
        // From width 2 to 4 at a right angle to the right; the second one gets narrower.
        let polyline = Polyline(vertices: [
            PolylineVertex(position: SIMD3(-20, 0, 0), startWidth: 2, endWidth: 2),
            PolylineVertex(position: .zero, startWidth: 4, endWidth: 2),
            PolylineVertex(position: SIMD3(0, -20, 0)),
        ])
        let loops = Curves.outline(ofWide: polyline, fine)
        XCTAssertEqual(loops.count, 3)
        // The outer edge of the second one is x = 2 + y / 20, the inner one its mirror image.
        assertEqual(loops.last?[0], SIMD3(-1.95, -1, 0))
        assertEqual(loops.last?[2], SIMD3(2.05, 1, 0))
    }

    func testWideSegmentTooShortForItsJoints() {
        // The inner edges of the short segment would cross, so it stays a whole rectangle.
        let polyline = Polyline(
            vertices: [SIMD3(0, 0, 0), SIMD3(10, 0, 0), SIMD3(10, 0.5, 0), SIMD3(0, 0.5, 0)]
                .map { PolylineVertex(position: $0) },
            constantWidth: 2)
        let loops = Curves.outline(ofWide: polyline, fine)
        XCTAssertEqual(loops.count, 5)
        XCTAssertEqual(loops[1], [SIMD3(11, 0, 0), SIMD3(11, 0.5, 0), SIMD3(9, 0.5, 0), SIMD3(9, 0, 0)])
        for loop in loops { XCTAssertGreaterThan(area(loop), 0) }
    }

    func testWideJointWithArc() {
        // The line runs into the first arc without a corner, but not into the second one.
        for (bulge, loopsOfJoint) in [(tan(.pi / 8), 0), (1.0, 1)] {
            let end = bulge == 1 ? SIMD3<Double>(20, 0, 0) : SIMD3(20, 10, 0)
            let arc = PolylineVertex(position: SIMD3(10, 0, 0), bulge: bulge)
            var polyline = Polyline(vertices: [arc, PolylineVertex(position: end)], constantWidth: 1)
            let quads = Curves.outline(ofWide: polyline, fine).count
            polyline.vertices.insert(PolylineVertex(position: .zero), at: 0)
            XCTAssertEqual(Curves.outline(ofWide: polyline, fine).count, quads + 1 + loopsOfJoint)
        }
    }

    func testWideBulgeOutline() {
        let polyline = Polyline(
            vertices: [PolylineVertex(position: .zero, bulge: 1), PolylineVertex(position: SIMD3(20, 0, 0))],
            constantWidth: 2)
        let quads = Curves.outline(ofWide: polyline, fine)
        XCTAssertGreaterThan(quads.count, 8)
        for quad in quads {
            XCTAssertEqual(quad.count, 4)
            let radii = quad.map { simd_distance($0, SIMD3(10, 0, 0)) }
            for (radius, expected) in zip(radii, [11, 11, 9, 9] as [Double]) {
                XCTAssertEqual(radius, expected, accuracy: 1e-9)
            }
        }
        for (a, b) in zip(quads, quads.dropFirst()) {
            XCTAssertEqual(a[1], b[0])
            XCTAssertEqual(a[2], b[3])
        }
    }

    // MARK: - Splines

    func testSplineClampedCubic() {
        let control = [SIMD3<Double>(0, 0, 0), SIMD3(1, 2, 0), SIMD3(3, 2, 1), SIMD3(4, 0, 1)]
        let points = Curves.spline(Spline(knots: [0, 0, 0, 0, 1, 1, 1, 1], controlPoints: control), fine)
        XCTAssertEqual(points.first, control[0])
        XCTAssertEqual(points.last, control[3])
        // The mean with the weights 1, 3, 3, 1.
        let middle = SIMD3(2, 1.5, 0.5)
        XCTAssertTrue(points.contains { simd_distance($0, middle) < 1e-12 })
        XCTAssertLessThan(points.count, 257)
    }

    func testRationalSplineIsCircleArc() {
        let spline = Spline(
            degree: 2, knots: [0, 0, 0, 1, 1, 1],
            controlPoints: [SIMD3(1, 0, 0), SIMD3(1, 1, 0), SIMD3(0, 1, 0)],
            weights: [1, 0.5.squareRoot(), 1])
        let points = Curves.spline(spline, fine)
        XCTAssertGreaterThan(points.count, 4)
        for point in points { XCTAssertEqual(simd_length(point), 1, accuracy: 1e-9) }
        for (a, b) in zip(points, points.dropFirst()) {
            XCTAssertLessThanOrEqual(1 - simd_length((a + b) / 2), fine.tolerance)
        }
    }

    func testSplineWithSeveralSpans() {
        // Not clamped: the curve starts and ends inside the range of the knots.
        let line = Spline(
            degree: 2, knots: [0, 1, 2, 3, 4, 5, 6],
            controlPoints: [SIMD3(0, 0, 0), SIMD3(1, 0, 0), SIMD3(2, 0, 0), SIMD3(3, 0, 0)])
        let points = Curves.spline(line, fine)
        assertEqual(points.first, SIMD3(0.5, 0, 0))
        assertEqual(points.last, SIMD3(2.5, 0, 0))
        XCTAssertTrue(zip(points, points.dropFirst()).allSatisfy { $0.x < $1.x })

        let corners = [SIMD3<Double>(0, 0, 0), SIMD3(1, 5, 0), SIMD3(2, 0, 0)]
        XCTAssertEqual(
            Curves.spline(Spline(degree: 1, knots: [0, 0, 1, 2, 2], controlPoints: corners), fine), corners)
    }

    func testSplineThroughFitPoints() {
        let fit = [SIMD3<Double>(0, 0, 0), SIMD3(1, 2, 0), SIMD3(3, 1, 0), SIMD3(4, 4, 1)]
        var points = Curves.spline(Spline(fitPoints: fit), fine)
        XCTAssertGreaterThan(points.count, 8)
        XCTAssertEqual(points.first, fit.first)
        XCTAssertEqual(points.last, fit.last)
        for point in fit { XCTAssertTrue(points.contains(point)) }
        assertSmooth(points)

        points = Curves.spline(Spline(fitPoints: fit, isClosed: true), fine)
        XCTAssertEqual(points.first, points.last)
        for point in fit { XCTAssertTrue(points.contains(point)) }
        // Also where it closes.
        assertSmooth(points + [points[1]])

        XCTAssertEqual(Curves.spline(Spline(fitPoints: Array(fit[0...1])), fine), Array(fit[0...1]))
        XCTAssertEqual(Curves.spline(Spline(fitPoints: [fit[0], fit[0], fit[1]]), fine), Array(fit[0...1]))
    }

    func testManySpansAreBounded() {
        let count = 50_000
        let control = (0..<count).map { SIMD3(Double($0), Double($0 % 2), 0) }
        let knots = (0..<count + 4).map(Double.init)
        let points = Curves.spline(Spline(knots: knots, controlPoints: control), Flattening(tolerance: 0))
        XCTAssertGreaterThanOrEqual(points.count, count - 3)
        XCTAssertLessThanOrEqual(points.count, Curves.maxPoints + 1)
    }

    // MARK: - Bad input

    func testDegenerateCurvesGiveNothing() {
        let x = SIMD3<Double>(1, 0, 0)
        for radius in [0, -1, .nan, .infinity] as [Double] {
            XCTAssertEqual(Curves.arc(center: .zero, radius: radius, start: 0, end: 1, fine), [])
        }
        for bad in [Double.nan, .infinity, -.infinity] {
            XCTAssertEqual(Curves.arc(center: SIMD3(bad, 0, 0), radius: 1, start: 0, end: 1, fine), [])
            XCTAssertEqual(Curves.arc(center: .zero, radius: 1, start: bad, end: 1, fine), [])
            XCTAssertEqual(Curves.arc(center: .zero, radius: 1, start: 0, end: bad, fine), [])
            XCTAssertEqual(Curves.ellipse(center: .zero, majorAxis: x, ratio: bad, start: 0, end: 1, fine), [])
            XCTAssertEqual(
                Curves.ellipse(center: .zero, majorAxis: x * bad, ratio: 1, start: 0, end: 1, fine), [])
            for vertex in [
                PolylineVertex(position: SIMD3(bad, 0, 0)), PolylineVertex(position: .zero, bulge: bad),
            ] {
                let polyline = Polyline(vertices: [vertex, PolylineVertex(position: x)], constantWidth: 1)
                XCTAssertEqual(Curves.polyline(polyline, fine), [])
                XCTAssertEqual(Curves.outline(ofWide: polyline, fine), [])
            }
            XCTAssertEqual(Curves.spline(Spline(fitPoints: [.zero, x * bad, x]), fine), [])
        }
        XCTAssertEqual(Curves.arc(center: .zero, radius: 1, start: 2, end: 2, fine), [])
        XCTAssertEqual(Curves.ellipse(center: .zero, majorAxis: .zero, ratio: 1, start: 0, end: 1, fine), [])
        XCTAssertEqual(Curves.ellipse(center: .zero, majorAxis: x, ratio: 0, start: 0, end: 1, fine), [])

        for count in 0...1 {
            let vertices = Array(repeating: PolylineVertex(position: x, bulge: 1), count: count)
            XCTAssertEqual(Curves.polyline(Polyline(vertices: vertices, isClosed: true), fine), [])
            XCTAssertEqual(Curves.spline(Spline(fitPoints: vertices.map(\.position)), fine), [])
        }
        let same = Polyline(vertices: Array(repeating: PolylineVertex(position: x, bulge: 1), count: 3))
        XCTAssertEqual(Curves.polyline(same, fine), [])
    }

    func testBadSplinesGiveNothing() {
        let good = Spline(
            degree: 2, knots: [0, 0, 0, 1, 1, 1],
            controlPoints: [SIMD3(1, 0, 0), SIMD3(1, 1, 0), SIMD3(0, 1, 0)], weights: [1, 1, 1])
        XCTAssertFalse(Curves.spline(good, fine).isEmpty)
        func assertNothing(line: UInt = #line, _ change: (inout Spline) -> Void) {
            var spline = good
            change(&spline)
            XCTAssertEqual(Curves.spline(spline, fine), [], line: line)
        }
        assertNothing { $0.knots = [0, 0, 1, 0, 1, 1] }
        assertNothing { $0.knots = [1, 1, 1, 0, 0, 0] }
        assertNothing { $0.knots = [0, 0, 0, 0, 0, 0] }
        assertNothing { $0.knots = [0, 0, 0, 1, 1] }
        assertNothing { $0.knots = [] }
        assertNothing { $0.knots[3] = .nan }
        assertNothing { $0.knots[5] = .infinity }
        for degree in [0, -1, 3, 1000, .max, .min] { assertNothing { $0.degree = degree } }
        assertNothing { $0.weights = [0, 0, 0] }
        assertNothing { $0.weights = [1, 0, 1] }
        assertNothing { $0.weights = [1, -1, 1] }
        assertNothing { $0.weights = [1, .nan, 1] }
        assertNothing { $0.weights = [1, 1] }
        assertNothing { $0.controlPoints[1].y = .nan }
        assertNothing { $0.controlPoints[1].y = .infinity }
        assertNothing { $0.controlPoints = Array(repeating: SIMD3(1, 1, 1), count: 3) }
        assertNothing { $0.controlPoints = [] }

        let count = 2000
        let steep = Spline(
            degree: count - 1,
            knots: Array(repeating: 0, count: count) + Array(repeating: 1, count: count),
            controlPoints: (0..<count).map { SIMD3(Double($0), 0, 0) })
        XCTAssertEqual(Curves.spline(steep, fine), [])
    }

    func testOddLimits() {
        for limit in [Int.min, 0, 1] {
            let f = Flattening(tolerance: 0, minSegments: .max, maxSegments: limit)
            XCTAssertEqual(Curves.arc(center: .zero, radius: 1, start: 0, end: 1, f).count, 2)
            let fit: [SIMD3<Double>] = [.zero, SIMD3(1, 1, 0), SIMD3(2, 0, 0)]
            XCTAssertEqual(Curves.spline(Spline(fitPoints: fit), f), fit)
        }
    }

    // MARK: - Helpers

    private func assertEqual(_ a: SIMD3<Double>?, _ b: SIMD3<Double>, line: UInt = #line) {
        guard let a else { return XCTFail("no point", line: line) }
        XCTAssertLessThan(simd_distance(a, b), 1e-9, "\(a) is not \(b)", line: line)
    }

    /// Positive if the loop goes counter-clockwise.
    private func area(_ loop: [SIMD3<Double>]) -> Double {
        zip(loop, loop.dropFirst() + loop.prefix(1)).map { ($0.x * $1.y - $0.y * $1.x) / 2 }.reduce(0, +)
    }

    /// No segment turns by more than 20 degrees from the one before.
    private func assertSmooth(_ points: [SIMD3<Double>], line: UInt = #line) {
        for i in 1..<max(points.count - 1, 1) {
            let before = simd_normalize(points[i] - points[i - 1])
            let after = simd_normalize(points[i + 1] - points[i])
            XCTAssertGreaterThan(simd_dot(before, after), cos(20 * .pi / 180), "point \(i)", line: line)
        }
    }
}
