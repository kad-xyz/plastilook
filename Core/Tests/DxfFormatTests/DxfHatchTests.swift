import DrawingModel
import XCTest
@testable import DxfFormat

final class DxfHatchTests: XCTestCase {
    private typealias Pairs = [(Int, String)]

    private func entity(_ pairs: Pairs) throws -> Entity {
        let result = try readEntities(pairs)
        XCTAssertEqual(result.unreadInModelSpace, 0)
        return try XCTUnwrap(result.drawing.modelSpace.first)
    }

    private func hatch(_ pairs: Pairs) throws -> Hatch {
        guard case .hatch(let hatch) = try entity(pairs).geometry else {
            XCTFail("Not a hatch")
            return Hatch(loops: [])
        }
        return hatch
    }

    private func start(isSolid: Bool, paths: Int) -> Pairs {
        [
            (0, "HATCH"), (100, "AcDbEntity"), (8, "0"), (62, "3"), (92, "2"), (310, "FFFF"), (100, "AcDbHatch"),
            (10, "0"), (20, "0"), (30, "4"), (210, "0"), (220, "0"), (230, "1"),
            (2, "NAME"), (70, isSolid ? "1" : "0"), (71, "0"), (91, "\(paths)"),
        ]
    }

    /// A square whose lower left corner is at (`x`, `x`).
    private func square(_ x: Int, flags: Int) -> Pairs {
        [
            (92, "\(flags)"), (72, "0"), (73, "1"), (93, "4"), (10, "\(x)"), (20, "\(x)"), (10, "9"), (20, "\(x)"),
            (10, "9"), (20, "9"), (10, "\(x)"), (20, "9"), (97, "1"), (330, "1F"),
        ]
    }

    private let seeds: Pairs = [(98, "1"), (10, "50"), (20, "60")]

    /// The X coordinates where the polyline loops start.
    private func starts(_ hatch: Hatch) -> [Double] {
        hatch.loops.compactMap { loop in
            if case .polyline(let polyline)? = loop.edges.first { return polyline.vertices.first?.position.x }
            return nil
        }
    }

    func testHatchPolylineLoop() throws {
        var pairs = start(isSolid: true, paths: 1)
        pairs += [
            (92, "3"), (72, "1"), (73, "1"), (93, "3"), (10, "0"), (20, "0"), (42, "1"), (10, "4"), (20, "0"),
            (42, "0"), (10, "4"), (20, "5"), (42, "-1"), (97, "0"), (75, "0"), (76, "1"),
        ]
        let hatch = try hatch(pairs + seeds)
        XCTAssertTrue(hatch.isSolid)
        XCTAssertFalse(hatch.isMPolygon)
        XCTAssertTrue(hatch.pattern.isEmpty)
        XCTAssertEqual(hatch.elevation, 4)
        XCTAssertEqual(hatch.loops.count, 1)
        XCTAssertEqual(hatch.loops.first?.isOuter, true)
        XCTAssertEqual(hatch.loops.first?.edges.count, 1)
        guard case .polyline(let polyline)? = hatch.loops.first?.edges.first else { return XCTFail("Not a polyline") }
        XCTAssertTrue(polyline.isClosed)
        XCTAssertEqual(polyline.vertices.map(\.position), [SIMD3(0, 0, 0), SIMD3(4, 0, 0), SIMD3(4, 5, 0)])
        XCTAssertEqual(polyline.vertices.map(\.bulge), [1, 0, -1])
    }

    func testHatchEdgeLoop() throws {
        var pairs = start(isSolid: true, paths: 1)
        pairs += [
            (92, "1"), (93, "6"),
            (72, "1"), (10, "0"), (20, "1"), (11, "2"), (21, "3"),
            (72, "2"), (10, "5"), (20, "6"), (40, "7"), (50, "30"), (51, "90"), (73, "1"),
            (72, "2"), (10, "5"), (20, "6"), (40, "7"), (50, "30"), (51, "90"), (73, "0"),
            (72, "3"), (10, "1"), (20, "1"), (11, "4"), (21, "0"), (40, "0.5"), (50, "45"), (51, "360"), (73, "1"),
            (72, "3"), (10, "1"), (20, "1"), (11, "4"), (21, "0"), (40, "0.5"), (50, "30"), (51, "360"), (73, "0"),
        ]
        pairs += [
            (72, "4"), (94, "2"), (73, "1"), (74, "0"), (95, "6"), (96, "3"),
            (40, "0"), (40, "0"), (40, "0"), (40, "1"), (40, "1"), (40, "1"),
            (10, "0"), (20, "0"), (42, "1"), (10, "1"), (20, "2"), (42, "0.5"), (10, "3"), (20, "0"), (42, "1"),
            (97, "0"), (97, "1"), (330, "1F"), (75, "0"), (76, "1"),
        ]
        let edges = try XCTUnwrap(hatch(pairs + seeds).loops.first).edges
        XCTAssertEqual(edges.count, 6)
        guard edges.count == 6 else { return }

        guard case .line(let from, let to) = edges[0] else { return XCTFail("Not a line") }
        XCTAssertEqual(from, SIMD2(0, 1))
        XCTAssertEqual(to, SIMD2(2, 3))

        guard case .arc(let center, let radius, let arcStart, let arcEnd, true) = edges[1] else {
            return XCTFail("Not a counter-clockwise arc")
        }
        XCTAssertEqual(center, SIMD2(5, 6))
        XCTAssertEqual(radius, 7)
        XCTAssertEqual(arcStart, .pi / 6, accuracy: 1e-12)
        XCTAssertEqual(arcEnd, .pi / 2, accuracy: 1e-12)

        // The file measures these angles clockwise.
        guard case .arc(_, _, let back, let backEnd, false) = edges[2] else { return XCTFail("Not a clockwise arc") }
        XCTAssertEqual(back, -.pi / 6, accuracy: 1e-12)
        XCTAssertEqual(backEnd, -.pi / 2, accuracy: 1e-12)

        guard case .ellipse(let middle, let axis, let ratio, let first, let last, true) = edges[3] else {
            return XCTFail("Not a counter-clockwise ellipse")
        }
        XCTAssertEqual(middle, SIMD2(1, 1))
        XCTAssertEqual(axis, SIMD2(4, 0))
        XCTAssertEqual(ratio, 0.5)
        // The parameter of the point that is seen at 45 degrees.
        XCTAssertEqual(first, atan(2), accuracy: 1e-12)
        XCTAssertEqual(last, 2 * .pi, accuracy: 1e-12)
        guard case .ellipse(_, _, _, let firstBack, let lastBack, false) = edges[4] else {
            return XCTFail("Not a clockwise ellipse")
        }
        XCTAssertEqual(firstBack, -atan(2 / 3.0.squareRoot()), accuracy: 1e-12)
        XCTAssertEqual(lastBack, -2 * .pi, accuracy: 1e-12)

        guard case .spline(let spline) = edges[5] else { return XCTFail("Not a spline") }
        XCTAssertEqual(spline.degree, 2)
        XCTAssertEqual(spline.knots, [0, 0, 0, 1, 1, 1])
        XCTAssertEqual(spline.weights, [1, 0.5, 1])
        XCTAssertEqual(spline.controlPoints, [SIMD3(0, 0, 0), SIMD3(1, 2, 0), SIMD3(3, 0, 0)])
    }

    /// The start and the end of an arc or an ellipse, the only edge of a hatch, in degrees.
    private func edgeAngles(
        type: Int, _ from: String, _ to: String, isCounterClockwise: Bool
    ) throws -> [Double] {
        var pairs = start(isSolid: true, paths: 1)
        pairs += [(92, "1"), (93, "1"), (72, "\(type)"), (10, "0"), (20, "0"), (11, "2"), (21, "0"), (40, "0.5")]
        pairs += [(50, from), (51, to), (73, isCounterClockwise ? "1" : "0"), (97, "0"), (75, "0"), (76, "1")]
        switch try hatch(pairs).loops.first?.edges.first {
        case .arc(_, _, let first, let last, isCounterClockwise)?,
             .ellipse(_, _, _, let first, let last, isCounterClockwise)?:
            return [first * 180 / .pi, last * 180 / .pi]
        default:
            return []
        }
    }

    func testEdgeAnglesFollowTheDirection() throws {
        // From, to, counter-clockwise, start, end.
        let cases: [(String, String, Bool, Double, Double)] = [
            ("350", "10", true, 350, 370),
            ("10", "350", true, 10, 350),
            ("350", "10", false, -350, -370),
            ("10", "350", false, -10, -350),
            ("0", "360", true, 0, 360),
            ("0", "360", false, 0, -360),
            ("30", "30", true, 30, 390),
            ("30", "390", false, -30, -390),
            // The same point, with a rounding error.
            ("30", "390.0000000000001", true, 30, 390),
        ]
        for (from, to, isCounterClockwise, start, end) in cases {
            let name = "\(from) to \(to), \(isCounterClockwise)"
            let arc = try edgeAngles(type: 2, from, to, isCounterClockwise: isCounterClockwise)
            XCTAssertEqual(arc.count, 2, name)
            guard arc.count == 2 else { continue }
            XCTAssertEqual(arc[0], start, accuracy: 1e-9, name)
            XCTAssertEqual(arc[1], end, accuracy: 1e-9, name)

            let ellipse = try edgeAngles(type: 3, from, to, isCounterClockwise: isCounterClockwise)
            XCTAssertEqual(ellipse.count, 2, name)
            guard ellipse.count == 2 else { continue }
            // A parameter is in the same quadrant as its angle.
            XCTAssertEqual((ellipse[0] / 90).rounded(.down), (start / 90).rounded(.down), name)
            let sweep = ellipse[1] - ellipse[0]
            XCTAssertEqual(sweep > 0, isCounterClockwise, name)
            if abs(end - start) == 360 {
                XCTAssertEqual(abs(sweep), 360, accuracy: 1e-9, name)
            } else {
                XCTAssertLessThan(abs(sweep), 360, name)
            }
        }
    }

    func testHugeAnglesStayFinite() throws {
        for type in [2, 3] {
            let angles = try edgeAngles(type: type, "1e308", "-1e308", isCounterClockwise: true)
            XCTAssertEqual(angles.count, 2)
            XCTAssertTrue(angles.allSatisfy(\.isFinite))
        }
        var pairs = start(isSolid: false, paths: 0)
        pairs += [(75, "0"), (76, "1"), (78, "1"), (53, "1e308"), (45, "1")]
        XCTAssertEqual(try hatch(pairs).pattern.map(\.angle.isFinite), [true])
    }

    func testEdgeLimit() throws {
        var limits = DxfLimits()
        limits.maxVerticesPerEntity = 3
        func unreadCount(_ boundary: Pairs) throws -> Int {
            let pairs = start(isSolid: true, paths: 1) + boundary + [(75, "0"), (76, "1")]
            return try readEntities(pairs, limits: limits).unreadInModelSpace
        }
        let path: Pairs = [(92, "1")]
        // Edges without a single point.
        XCTAssertEqual(try unreadCount(path + Pairs(repeating: (72, "1"), count: 4)), 1)
        XCTAssertEqual(try unreadCount(path + Pairs(repeating: (72, "4"), count: 4)), 1)
        XCTAssertEqual(try unreadCount(path + Pairs(repeating: (72, "1"), count: 3)), 0)
        // The edge itself counts too.
        for code in [10, 11, 40] {
            XCTAssertEqual(try unreadCount(path + [(72, "4")] + Pairs(repeating: (code, "1"), count: 3)), 1)
            XCTAssertEqual(try unreadCount(path + [(72, "4")] + Pairs(repeating: (code, "1"), count: 2)), 0)
        }
        XCTAssertEqual(try unreadCount(Pairs(repeating: (92, "1"), count: 4)), 1)
    }

    func testPatternLimits() throws {
        func patterned(lines: Int, dashes: Int) throws -> Hatch {
            var pairs = start(isSolid: false, paths: 1)
            pairs += square(0, flags: 3)
            pairs += [(75, "0"), (76, "1"), (78, "\(lines)")]
            for _ in 0..<lines {
                pairs += [(53, "0"), (46, "1")]
                pairs += Pairs(repeating: (49, "1"), count: dashes)
            }
            return try hatch(pairs)
        }
        XCTAssertEqual(try patterned(lines: 64, dashes: 64).pattern.count, 64)
        for (lines, dashes) in [(65, 1), (1, 65)] {
            let hatch = try patterned(lines: lines, dashes: dashes)
            XCTAssertTrue(hatch.pattern.isEmpty)
            XCTAssertFalse(hatch.isSolid)
            XCTAssertEqual(hatch.loops.count, 1)
        }
    }

    func testUnknownEdgeIsUnread() throws {
        var pairs = start(isSolid: true, paths: 1)
        pairs += [(92, "1"), (93, "1"), (72, "9"), (10, "0"), (20, "1"), (97, "0"), (75, "0")]
        let result = try readEntities(pairs)
        XCTAssertTrue(result.drawing.modelSpace.isEmpty)
        XCTAssertEqual(result.unreadInModelSpace, 1)
    }

    func testHatchStyle() throws {
        func starts(style: Int, flags: [Int]) throws -> [Double] {
            var pairs = start(isSolid: true, paths: flags.count)
            for (i, flag) in flags.enumerated() { pairs += square(i, flags: flag | 2) }
            pairs += [(75, "\(style)"), (76, "1")]
            return self.starts(try hatch(pairs + seeds))
        }
        XCTAssertEqual(try starts(style: 0, flags: [1, 16, 0]), [0, 1, 2])
        XCTAssertEqual(try starts(style: 1, flags: [1, 16, 0]), [0, 1])
        XCTAssertEqual(try starts(style: 2, flags: [1, 16, 0]), [0])
        XCTAssertEqual(try starts(style: 1, flags: [0, 0]), [0, 1])
        XCTAssertEqual(try starts(style: 2, flags: [0, 0]), [0, 1])
    }

    func testHatchPattern() throws {
        var pairs = start(isSolid: false, paths: 1)
        pairs += square(0, flags: 3)
        pairs += [
            (75, "0"), (76, "1"), (52, "0"), (41, "1"), (77, "0"), (78, "2"),
            (53, "45"), (43, "1"), (44, "2"), (45, "-3"), (46, "4"), (79, "2"), (49, "0.5"), (49, "-0.25"),
            (53, "90"), (43, "0"), (44, "0"), (45, "5"), (46, "0"), (79, "0"), (47, "0.1"),
        ]
        let hatch = try hatch(pairs + seeds)
        XCTAssertFalse(hatch.isSolid)
        XCTAssertEqual(hatch.loops.count, 1)
        XCTAssertEqual(hatch.pattern.count, 2)
        guard hatch.pattern.count == 2 else { return }
        XCTAssertEqual(hatch.pattern[0].angle, .pi / 4, accuracy: 1e-12)
        XCTAssertEqual(hatch.pattern[0].base, SIMD2(1, 2))
        XCTAssertEqual(hatch.pattern[0].offset, SIMD2(-3, 4))
        XCTAssertEqual(hatch.pattern[0].dashes, [0.5, -0.25])
        XCTAssertEqual(hatch.pattern[1].angle, .pi / 2, accuracy: 1e-12)
        XCTAssertEqual(hatch.pattern[1].offset, SIMD2(5, 0))
        XCTAssertTrue(hatch.pattern[1].dashes.isEmpty)
    }

    func testGradientHatchIsSolid() throws {
        func entity(_ colors: Pairs) throws -> Entity {
            var pairs = start(isSolid: false, paths: 1)
            pairs += square(0, flags: 3)
            pairs += [(75, "0"), (76, "1"), (450, "1"), (451, "0"), (460, "0"), (461, "0"), (452, "0"), (462, "0")]
            pairs += [(453, "2")]
            return try self.entity(pairs + colors + [(470, "LINEAR")])
        }
        let gradient = try entity([
            (463, "0"), (63, "5"), (421, "1122867"), (463, "1"), (63, "2"), (421, "16776960"),
        ])
        XCTAssertEqual(gradient.properties.color, .rgb(0x11, 0x22, 0x33))
        guard case .hatch(let hatch) = gradient.geometry else { return XCTFail("Not a hatch") }
        XCTAssertTrue(hatch.isSolid)
        XCTAssertTrue(hatch.pattern.isEmpty)

        let indexed = try entity([(463, "0"), (63, "5"), (463, "1"), (63, "2"), (421, "16776960")])
        XCTAssertEqual(indexed.properties.color, .index(5))
        XCTAssertEqual(try entity([]).properties.color, .index(3))
    }

    func testColorOfPlainHatchIsKept() throws {
        var pairs = start(isSolid: true, paths: 1)
        pairs += square(0, flags: 3)
        pairs += [(75, "0"), (76, "1"), (450, "0"), (453, "0"), (63, "5")]
        XCTAssertEqual(try entity(pairs).properties.color, .index(3))
    }

    func testMPolygon() throws {
        var pairs: Pairs = [
            (0, "MPOLYGON"), (100, "AcDbMPolygon"), (70, "1"), (10, "0"), (20, "0"), (30, "2"), (2, "ANSI31"),
            (71, "0"), (91, "2"),
        ]
        pairs += square(0, flags: 2)
        pairs += square(1, flags: 2)
        pairs += [
            (76, "1"), (52, "0"), (41, "1"), (77, "0"), (78, "1"),
            (53, "0"), (43, "0"), (44, "0"), (45, "0"), (46, "1"), (79, "0"), (11, "0"), (21, "0"), (99, "0"),
        ]
        let hatch = try hatch(pairs)
        XCTAssertTrue(hatch.isMPolygon)
        // 70 is a version here.
        XCTAssertFalse(hatch.isSolid)
        XCTAssertEqual(hatch.elevation, 2)
        XCTAssertEqual(starts(hatch), [0, 1])
        XCTAssertEqual(hatch.pattern.map(\.offset), [SIMD2(0, 1)])
    }
}
