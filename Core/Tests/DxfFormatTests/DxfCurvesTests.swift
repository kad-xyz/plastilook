import DrawingModel
import XCTest
@testable import DxfFormat

/// Reads a file that has only the given entities, and entries of tables and blocks if there are any.
func readEntities(
    _ pairs: [(Int, String)], tables: [(Int, String)] = [], blocks: [(Int, String)] = [],
    limits: DxfLimits = DxfLimits()
) throws -> DxfReadResult {
    var file: [(Int, String)] = []
    for (name, content) in [("TABLES", tables), ("BLOCKS", blocks), ("ENTITIES", pairs)] {
        if content.isEmpty, name != "ENTITIES" { continue }
        file += [(0, "SECTION"), (2, name)]
        file += content
        file += [(0, "ENDSEC")]
    }
    file += [(0, "EOF")]
    return try DxfParser.read(dxf(file), limits: limits, isCancelled: { false })
}

final class DxfCurvesTests: XCTestCase {
    private typealias Pairs = [(Int, String)]

    /// The geometry of a file in which everything can be read.
    private func geometry(
        _ pairs: Pairs, file: StaticString = #filePath, line: UInt = #line
    ) throws -> [EntityGeometry] {
        let result = try readEntities(pairs)
        XCTAssertEqual(result.unreadInModelSpace, 0, file: file, line: line)
        return result.drawing.modelSpace.map(\.geometry)
    }

    private func polylines(_ pairs: Pairs) throws -> [Polyline] {
        try geometry(pairs).compactMap {
            if case .polyline(let polyline) = $0 { return polyline }
            return nil
        }
    }

    private func polyline(_ pairs: Pairs) throws -> Polyline {
        try XCTUnwrap(polylines(pairs).first)
    }

    private func mesh(_ pairs: Pairs) throws -> PolygonMesh {
        let meshes = try geometry(pairs).compactMap { geometry -> PolygonMesh? in
            if case .mesh(let mesh) = geometry { return mesh }
            return nil
        }
        return try XCTUnwrap(meshes.first)
    }

    private func spline(_ pairs: Pairs) throws -> Spline {
        let splines = try geometry(pairs).compactMap { geometry -> Spline? in
            if case .spline(let spline) = geometry { return spline }
            return nil
        }
        return try XCTUnwrap(splines.first)
    }

    private func unreadCount(_ pairs: Pairs, limits: DxfLimits = DxfLimits()) throws -> Int {
        let result = try readEntities(pairs, limits: limits)
        XCTAssertTrue(result.drawing.modelSpace.isEmpty)
        return result.unreadInModelSpace
    }

    private func vertex(_ x: Int, _ y: Int, _ z: Int = 0, _ extra: Pairs = []) -> Pairs {
        [(0, "VERTEX"), (8, "0"), (10, "\(x)"), (20, "\(y)"), (30, "\(z)")] + extra
    }

    // MARK: Lines and arcs

    func testLineAndPoint() throws {
        let all = try geometry([
            (0, "LINE"), (10, "1"), (20, "2"), (30, "3"), (11, "4"), (21, "5"), (31, "6"),
            (0, "POINT"), (10, "7"), (20, "8"), (30, "9"),
        ])
        XCTAssertEqual(all.count, 2)
        guard case .line(let start, let end)? = all.first else { return XCTFail("Not a line") }
        XCTAssertEqual(start, SIMD3(1, 2, 3))
        XCTAssertEqual(end, SIMD3(4, 5, 6))
        guard case .point(let point)? = all.last else { return XCTFail("Not a point") }
        XCTAssertEqual(point, SIMD3(7, 8, 9))
    }

    func testXlineAndRay() throws {
        let line: Pairs = [(10, "1"), (20, "2"), (30, "3"), (11, "0"), (21, "1"), (31, "0")]
        var pairs: Pairs = [(0, "XLINE")]
        pairs += line
        pairs += [(0, "RAY")]
        pairs += line
        var ways: [Bool] = []
        for geometry in try geometry(pairs) {
            guard case .ray(let origin, let direction, let isBothWays) = geometry else { return XCTFail("Not a ray") }
            XCTAssertEqual(origin, SIMD3(1, 2, 3))
            XCTAssertEqual(direction, SIMD3(0, 1, 0))
            ways.append(isBothWays)
        }
        XCTAssertEqual(ways, [true, false])
    }

    func testArcAnglesInRadians() throws {
        let all = try geometry([
            (0, "ARC"), (10, "1"), (20, "2"), (30, "3"), (40, "5"), (100, "AcDbArc"), (50, "90"), (51, "180"),
        ])
        guard case .arc(let center, let radius, let start, let end)? = all.first else { return XCTFail("Not an arc") }
        XCTAssertEqual(center, SIMD3(1, 2, 3))
        XCTAssertEqual(radius, 5)
        XCTAssertEqual(start, .pi / 2, accuracy: 1e-12)
        XCTAssertEqual(end, .pi, accuracy: 1e-12)
    }

    func testEllipseParameters() throws {
        let axes: Pairs = [(10, "1"), (20, "2"), (30, "3"), (11, "4"), (21, "0"), (31, "0"), (40, "0.5")]
        var pairs: Pairs = [(0, "ELLIPSE")]
        pairs += axes
        pairs += [(41, "0.25"), (42, "3"), (0, "ELLIPSE")]
        pairs += axes
        let all = try geometry(pairs)
        XCTAssertEqual(all.count, 2)
        guard case .ellipse(let center, let axis, let ratio, let start, let end)? = all.first else {
            return XCTFail("Not an ellipse")
        }
        XCTAssertEqual(center, SIMD3(1, 2, 3))
        XCTAssertEqual(axis, SIMD3(4, 0, 0))
        XCTAssertEqual(ratio, 0.5)
        // Not degrees, unlike in an arc.
        XCTAssertEqual(start, 0.25)
        XCTAssertEqual(end, 3)
        guard case .ellipse(_, _, _, let first, let last)? = all.last else { return XCTFail("Not an ellipse") }
        XCTAssertEqual(first, 0)
        XCTAssertEqual(last, 2 * .pi, accuracy: 1e-12)
    }

    func testMissingFieldsGiveDefaults() throws {
        guard case .circle(let center, let radius)? = try geometry([(0, "CIRCLE"), (8, "0")]).first else {
            return XCTFail("Not a circle")
        }
        XCTAssertEqual(center, .zero)
        XCTAssertEqual(radius, 0)
        let kinds = [
            "LINE", "XLINE", "RAY", "POINT", "ARC", "ELLIPSE", "LWPOLYLINE", "POLYLINE", "SPLINE", "HELIX", "MLINE",
            "SOLID", "TRACE", "3DFACE", "MESH", "HATCH", "MPOLYGON", "IMAGE",
        ]
        for kind in kinds {
            XCTAssertEqual(try geometry([(0, kind)]).count, 1, kind)
        }
    }

    func testInvalidNumberIsUnread() throws {
        XCTAssertEqual(try unreadCount([(0, "CIRCLE"), (10, "1"), (20, "1e999"), (40, "5")]), 1)
        var pairs: Pairs = [(0, "POLYLINE")]
        pairs += vertex(0, 0)
        pairs += [(0, "VERTEX"), (10, "x"), (20, "0"), (0, "SEQEND")]
        XCTAssertEqual(try unreadCount(pairs), 1)
        // The data of other applications is not drawn.
        XCTAssertEqual(try geometry([(0, "CIRCLE"), (40, "5"), (1001, "APP"), (1040, "x")]).count, 1)
    }

    func testPointWithInvalidCoordinate() {
        func record(_ pairs: [DxfPair]) -> DxfEntityRecord {
            DxfEntityRecord(kind: "POINT", pairs: pairs, data: Data(), limits: DxfLimits())
        }
        let x = DxfPair(code: 10, value: .real(1))
        XCTAssertEqual(record([x]).point(10), SIMD3(1, 0, 0))
        XCTAssertNil(record([x, DxfPair(code: 20, value: .invalid)]).point(10))
        XCTAssertNil(record([x, DxfPair(code: 30, value: .invalid)]).point(10))
    }

    // MARK: Polylines

    func testLwPolylineBulgeAndWidth() throws {
        let polyline = try polyline([
            (0, "LWPOLYLINE"), (90, "3"), (70, "1"), (43, "0.5"), (38, "7"),
            (10, "0"), (20, "0"), (40, "1"), (41, "2"), (42, "1"),
            (10, "4"), (20, "5"),
            (10, "6"), (20, "8"), (42, "-0.5"),
        ])
        XCTAssertTrue(polyline.isClosed)
        XCTAssertFalse(polyline.isSpatial)
        XCTAssertEqual(polyline.elevation, 7)
        XCTAssertEqual(polyline.constantWidth, 0.5)
        XCTAssertEqual(polyline.vertices.map(\.position), [SIMD3(0, 0, 0), SIMD3(4, 5, 0), SIMD3(6, 8, 0)])
        XCTAssertEqual(polyline.vertices.map(\.bulge), [1, 0, -0.5])
        XCTAssertEqual(polyline.vertices.map(\.startWidth), [1, 0, 0])
        XCTAssertEqual(polyline.vertices.map(\.endWidth), [2, 0, 0])
    }

    func testPolylineKinds() throws {
        var flat: Pairs = [(0, "POLYLINE"), (66, "1"), (10, "0"), (20, "0"), (30, "4"), (70, "1"), (40, "2"), (41, "3")]
        flat += vertex(0, 0, 4, [(42, "1")])
        flat += vertex(5, 0, 4, [(40, "0"), (41, "0")])
        flat += [(0, "SEQEND")]
        let first = try polyline(flat)
        XCTAssertTrue(first.isClosed)
        XCTAssertFalse(first.isSpatial)
        XCTAssertEqual(first.elevation, 4)
        XCTAssertEqual(first.vertices.map(\.position), [SIMD3(0, 0, 0), SIMD3(5, 0, 0)])
        XCTAssertEqual(first.vertices.map(\.bulge), [1, 0])
        XCTAssertEqual(first.vertices.map(\.startWidth), [2, 0])
        XCTAssertEqual(first.vertices.map(\.endWidth), [3, 0])

        var spatial: Pairs = [(0, "POLYLINE"), (70, "8")]
        spatial += vertex(1, 2, 3)
        spatial += vertex(4, 5, 6)
        spatial += [(0, "SEQEND")]
        let second = try polyline(spatial)
        XCTAssertTrue(second.isSpatial)
        XCTAssertFalse(second.isClosed)
        XCTAssertEqual(second.vertices.map(\.position), [SIMD3(1, 2, 3), SIMD3(4, 5, 6)])

        var grid: Pairs = [(0, "POLYLINE"), (70, "16"), (71, "2"), (72, "3")]
        for i in 0..<6 { grid += vertex(i / 3, i % 3, 1, [(70, "64")]) }
        grid += [(0, "SEQEND")]
        let gridMesh = try mesh(grid)
        XCTAssertEqual(gridMesh.vertices.count, 6)
        XCTAssertEqual(gridMesh.vertices.last, SIMD3(1, 2, 1))
        XCTAssertEqual(gridMesh.faces, [[0, 1, 4, 3], [1, 2, 5, 4]])

        var polyface: Pairs = [(0, "POLYLINE"), (70, "64"), (71, "4"), (72, "2")]
        for (x, y) in [(0, 0), (1, 0), (1, 1), (0, 1)] { polyface += vertex(x, y, 0, [(70, "192")]) }
        polyface += vertex(0, 0, 0, [(70, "128"), (71, "1"), (72, "2"), (73, "-3")])
        polyface += vertex(0, 0, 0, [(70, "128"), (71, "-1"), (72, "3"), (73, "4"), (74, "0")])
        polyface += [(0, "SEQEND")]
        let faces = try mesh(polyface)
        XCTAssertEqual(faces.vertices, [SIMD3(0, 0, 0), SIMD3(1, 0, 0), SIMD3(1, 1, 0), SIMD3(0, 1, 0)])
        XCTAssertEqual(faces.faces, [[0, 1, 2], [0, 2, 3]])
    }

    func testClosedPolygonMesh() throws {
        // Closed along M, the direction with three rows; two columns are too few to close.
        var pairs: Pairs = [(0, "POLYLINE"), (70, "\(16 | 1 | 32)"), (71, "3"), (72, "2")]
        for i in 0..<6 { pairs += vertex(i / 2, i % 2, 0, [(70, "64")]) }
        pairs += [(0, "SEQEND")]
        XCTAssertEqual(try mesh(pairs).faces, [[0, 1, 3, 2], [2, 3, 5, 4], [4, 5, 1, 0]])
    }

    func testPolygonMeshOfWrongSizeIsUnread() throws {
        for size in ["3", "0", "9223372036854775807"] {
            var pairs: Pairs = [(0, "POLYLINE"), (70, "16"), (71, size), (72, "3")]
            pairs += vertex(0, 0)
            pairs += [(0, "SEQEND")]
            XCTAssertEqual(try unreadCount(pairs), 1, size)
        }
    }

    func testFrameOfFittedPolylineIsLeftOut() throws {
        var pairs: Pairs = [(0, "POLYLINE"), (70, "4")]
        pairs += vertex(0, 9, 0, [(70, "16")])
        pairs += vertex(1, 1, 0, [(70, "8")])
        pairs += vertex(2, 2, 0, [(70, "8")])
        pairs += [(0, "SEQEND")]
        XCTAssertEqual(try polyline(pairs).vertices.map(\.position), [SIMD3(1, 1, 0), SIMD3(2, 2, 0)])
    }

    func testVertexLimit() throws {
        var limits = DxfLimits()
        limits.maxVerticesPerEntity = 3
        let points: Pairs = (0..<4).flatMap { [(10, "\($0)"), (20, "0")] }
        let vertices = (0..<4).flatMap { vertex($0, 0) }
        XCTAssertEqual(try unreadCount([(0, "LWPOLYLINE")] + points, limits: limits), 1)
        XCTAssertEqual(try unreadCount([(0, "POLYLINE")] + vertices + [(0, "SEQEND")], limits: limits), 1)
        XCTAssertEqual(try unreadCount([(0, "SPLINE")] + points, limits: limits), 1)
        XCTAssertEqual(try unreadCount([(0, "MESH")] + points, limits: limits), 1)
        XCTAssertEqual(try unreadCount([(0, "HATCH"), (91, "1"), (92, "3")] + points + [(75, "0")], limits: limits), 1)
        let knots = Pairs(repeating: (40, "0"), count: 4)
        XCTAssertEqual(try unreadCount([(0, "SPLINE")] + knots, limits: limits), 1)
        let kept = try readEntities([(0, "LWPOLYLINE")] + Pairs(points.prefix(6)), limits: limits)
        XCTAssertEqual(kept.drawing.modelSpace.count, 1)
    }

    /// More triangles than the renderer draws would cost the whole drawing.
    func testMeshTriangleLimit() throws {
        var limits = DxfLimits()
        limits.maxTrianglesPerMesh = 6
        func result(faces: Int, corners: Int) throws -> DxfReadResult {
            var pairs: Pairs = [(0, "MESH"), (93, "\(faces * (corners + 1))")]
            for _ in 0..<faces {
                pairs += [(90, "\(corners)")]
                pairs += Pairs(repeating: (90, "0"), count: corners)
            }
            pairs += [(94, "0"), (0, "LINE"), (11, "1")]
            return try readEntities(pairs, limits: limits)
        }
        for (faces, corners, isRead) in [
            (6, 3, true), (7, 3, false), (3, 4, true), (4, 4, false), (1, 8, true), (1, 9, false),
        ] {
            let result = try result(faces: faces, corners: corners)
            XCTAssertEqual(result.unreadInModelSpace, isRead ? 0 : 1, "\(faces) faces with \(corners) corners")
            XCTAssertEqual(result.drawing.modelSpace.count, isRead ? 2 : 1)
        }
    }

    /// They would take more memory than the mesh.
    func testEdgesOfAMeshAndBinaryDataAreNotKept() throws {
        var limits = DxfLimits()
        limits.maxVerticesPerEntity = 1
        let many = 2 * limits.maxPairsPerEntity
        var pairs: Pairs = [(0, "MESH")]
        pairs += Pairs(repeating: (310, "FFFF"), count: many)
        pairs += [(92, "1"), (10, "1"), (20, "2"), (30, "3"), (93, "4"), (90, "3"), (90, "0"), (90, "0"), (90, "0")]
        pairs += [(94, "\(many)")]
        pairs += Pairs(repeating: (90, "0"), count: 2 * many)
        pairs += [(95, "\(many)")]
        pairs += Pairs(repeating: (140, "0"), count: many)
        let result = try readEntities(pairs, limits: limits)
        XCTAssertEqual(result.unreadInModelSpace, 0)
        guard case .mesh(let mesh)? = result.drawing.modelSpace.first?.geometry else { return XCTFail("no mesh") }
        XCTAssertEqual(mesh.vertices, [SIMD3(1, 2, 3)])
        XCTAssertEqual(mesh.faces, [[0, 0, 0]])
    }

    func testMultilineElements() throws {
        let polylines = try polylines([
            (0, "MLINE"), (2, "STANDARD"), (40, "1"), (71, "3"), (72, "2"), (73, "2"), (10, "0"), (20, "0"), (30, "0"),
            (11, "0"), (21, "0"), (31, "1"), (12, "1"), (22, "0"), (32, "0"), (13, "0"), (23, "1"), (33, "0"),
            (74, "2"), (41, "0.5"), (41, "9"), (75, "0"), (74, "1"), (41, "-0.5"), (75, "0"),
            (11, "10"), (21, "0"), (31, "1"), (12, "1"), (22, "0"), (32, "0"), (13, "0"), (23, "1"), (33, "0"),
            (74, "2"), (41, "0.5"), (41, "9"), (75, "0"), (74, "1"), (41, "-0.5"), (75, "0"),
        ])
        XCTAssertEqual(polylines.map { $0.vertices.map(\.position) }, [
            [SIMD3(0, 0.5, 0), SIMD3(10, 0.5, 0)],
            [SIMD3(0, -0.5, 0), SIMD3(10, -0.5, 0)],
        ])
        XCTAssertEqual(polylines.map(\.elevation), [1, 1])
        XCTAssertEqual(polylines.map(\.isClosed), [true, true])
        XCTAssertEqual(polylines.map(\.isSpatial), [false, false])
    }

    func testMultilineIsInItsPlane() throws {
        let start: Pairs = [(0, "MLINE"), (71, "1"), (11, "1"), (21, "2"), (31, "3"), (11, "5"), (21, "6")]
        // Seen from below, X goes the other way.
        let below = try polylines(start + [(31, "3"), (210, "0"), (220, "0"), (230, "-1")])
        XCTAssertEqual(below.first?.vertices.map(\.position), [SIMD3(-1, 2, 0), SIMD3(-5, 6, 0)])
        XCTAssertEqual(below.first?.elevation, -3)
        XCTAssertEqual(below.first?.isSpatial, false)
        let sloped = try polylines(start + [(31, "4")])
        XCTAssertEqual(sloped.first?.vertices.map(\.position), [SIMD3(1, 2, 3), SIMD3(5, 6, 4)])
        XCTAssertEqual(sloped.first?.isSpatial, true)
    }

    func testMultilineWithoutParameters() throws {
        let polylines = try polylines([
            (0, "MLINE"), (71, "1"), (11, "0"), (21, "0"), (13, "0"), (23, "1"), (74, "1"), (41, "2"),
            (11, "5"), (21, "0"), (13, "0"), (23, "1"), (74, "0"),
        ])
        XCTAssertEqual(polylines.map { $0.vertices.map(\.position) }, [[SIMD3(0, 0, 0), SIMD3(5, 0, 0)]])
        XCTAssertEqual(polylines.first?.isClosed, false)
    }

    // MARK: Splines

    func testSplineKnotsAndWeights() throws {
        let pairs: Pairs = [
            (0, "SPLINE"), (70, "5"), (71, "2"), (72, "6"), (73, "3"), (74, "0"), (42, "0.0000001"),
            (40, "0"), (40, "0"), (40, "0"), (40, "1"), (40, "1"), (40, "1"),
            (41, "1"), (41, "0.5"), (41, "1"),
            (10, "0"), (20, "0"), (30, "1"), (10, "1"), (20, "2"), (30, "1"), (10, "3"), (20, "0"), (30, "1"),
        ]
        let curve = try spline(pairs)
        XCTAssertEqual(curve.degree, 2)
        XCTAssertEqual(curve.knots, [0, 0, 0, 1, 1, 1])
        XCTAssertEqual(curve.weights, [1, 0.5, 1])
        XCTAssertEqual(curve.controlPoints, [SIMD3(0, 0, 1), SIMD3(1, 2, 1), SIMD3(3, 0, 1)])
        XCTAssertTrue(curve.fitPoints.isEmpty)
        XCTAssertTrue(curve.isClosed)

        let equal = try spline(pairs.map { $0.0 == 41 ? (41, "1") : $0 })
        XCTAssertTrue(equal.weights.isEmpty)
    }

    func testSplineFitPointsOnly() throws {
        let curve = try spline([
            (0, "SPLINE"), (70, "8"), (71, "3"), (74, "2"), (12, "1"), (22, "0"), (32, "0"),
            (11, "0"), (21, "0"), (31, "0"), (11, "5"), (21, "6"), (31, "7"),
        ])
        XCTAssertEqual(curve.fitPoints, [SIMD3(0, 0, 0), SIMD3(5, 6, 7)])
        XCTAssertTrue(curve.controlPoints.isEmpty)
        XCTAssertTrue(curve.knots.isEmpty)
        XCTAssertFalse(curve.isClosed)
        XCTAssertEqual(curve.degree, 3)
    }

    func testHelixIsItsSpline() throws {
        let curve = try spline([
            (0, "HELIX"), (100, "AcDbSpline"), (70, "0"), (71, "1"), (40, "0"), (40, "0"), (40, "1"), (40, "1"),
            (10, "1"), (20, "0"), (30, "0"), (10, "1"), (20, "0"), (30, "5"),
            (100, "AcDbHelix"), (90, "29"), (10, "8"), (20, "8"), (30, "8"), (11, "9"), (21, "9"), (31, "9"),
            (12, "0"), (22, "0"), (32, "1"), (40, "3"), (41, "4"), (42, "5"),
        ])
        XCTAssertEqual(curve.controlPoints, [SIMD3(1, 0, 0), SIMD3(1, 0, 5)])
        XCTAssertEqual(curve.knots, [0, 0, 1, 1])
        XCTAssertTrue(curve.fitPoints.isEmpty)
        XCTAssertTrue(curve.weights.isEmpty)
    }

    // MARK: Faces and pictures

    private let corners: Pairs = [
        (10, "0"), (20, "0"), (30, "1"), (11, "2"), (21, "0"), (31, "1"), (12, "0"), (22, "2"), (32, "1"),
    ]

    func testSolidCornerOrder() throws {
        let last: Pairs = [(13, "2"), (23, "2"), (33, "1")]
        for kind in ["SOLID", "TRACE"] {
            guard case .fill(let points)? = try geometry([(0, kind)] + corners + last).first else {
                return XCTFail("Not a fill")
            }
            XCTAssertEqual(points, [SIMD3(0, 0, 1), SIMD3(2, 0, 1), SIMD3(0, 2, 1), SIMD3(2, 2, 1)])
        }
        guard case .fill(let points)? = try geometry([(0, "SOLID")] + corners).first else {
            return XCTFail("Not a fill")
        }
        XCTAssertEqual(points, [SIMD3(0, 0, 1), SIMD3(2, 0, 1), SIMD3(0, 2, 1), SIMD3(0, 2, 1)])
    }

    func testFace3dHiddenEdges() throws {
        let last: Pairs = [(13, "-1"), (23, "1"), (33, "1"), (70, "5")]
        guard case .face(let points, let hiddenEdges)? = try geometry([(0, "3DFACE")] + corners + last).first else {
            return XCTFail("Not a face")
        }
        XCTAssertEqual(points, [SIMD3(0, 0, 1), SIMD3(2, 0, 1), SIMD3(0, 2, 1), SIMD3(-1, 1, 1)])
        XCTAssertEqual(hiddenEdges, 0b0101)
    }

    func testMeshFaces() throws {
        let start: Pairs = [
            // The size of a picture of the entity, not the number of vertices.
            (0, "MESH"), (92, "2"), (310, "FFFF"), (100, "AcDbSubDMesh"), (71, "2"), (72, "0"), (91, "0"), (92, "4"),
            (10, "0"), (20, "0"), (30, "0"), (10, "1"), (20, "0"), (30, "0"),
            (10, "1"), (20, "1"), (30, "0"), (10, "0"), (20, "1"), (30, "2"),
            (93, "9"), (90, "3"), (90, "0"), (90, "1"), (90, "2"),
        ]
        let mesh = try mesh(start + [
            (90, "4"), (90, "0"), (90, "1"), (90, "2"), (90, "3"), (94, "1"), (90, "0"), (90, "1"),
            (95, "1"), (140, "0"), (90, "0"),
        ])
        XCTAssertEqual(mesh.vertices, [SIMD3(0, 0, 0), SIMD3(1, 0, 0), SIMD3(1, 1, 0), SIMD3(0, 1, 2)])
        XCTAssertEqual(mesh.faces, [[0, 1, 2], [0, 1, 2, 3]])
        // A face that says it has more corners than there are.
        XCTAssertEqual(try unreadCount(start + [(90, "2147483647"), (90, "0"), (94, "0")]), 1)
        XCTAssertEqual(try unreadCount(start + [(90, "-1"), (90, "0"), (94, "0")]), 1)
    }

    func testImageFrame() throws {
        let image: Pairs = [
            (0, "IMAGE"), (10, "1"), (20, "2"), (30, "3"), (11, "0.5"), (21, "0"), (31, "0"),
            (12, "0"), (22, "0.5"), (32, "0"), (13, "20"), (23, "10"), (70, "7"),
        ]
        func frame(_ clip: Pairs) throws -> [SIMD3<Double>] {
            guard case .imageFrame(let points)? = try geometry(image + clip).first else { return [] }
            return points
        }
        let whole = [SIMD3<Double>(1, 2, 3), SIMD3(11, 2, 3), SIMD3(11, 7, 3), SIMD3(1, 7, 3)]
        let rectangle: Pairs = [(71, "1"), (91, "2"), (14, "-0.5"), (24, "-0.5"), (14, "19.5"), (24, "9.5")]
        // Pixels are counted from the top left one, whose center is at zero.
        let polygon: Pairs = [
            (71, "2"), (91, "3"), (14, "-0.5"), (24, "-0.5"), (14, "19.5"), (24, "-0.5"), (14, "-0.5"), (24, "9.5"),
        ]
        XCTAssertEqual(try frame([]), whole)
        XCTAssertEqual(try frame([(280, "1")] + rectangle), whole)
        XCTAssertEqual(try frame([(280, "1")] + polygon), [SIMD3(1, 7, 3), SIMD3(11, 7, 3), SIMD3(1, 2, 3)])
        XCTAssertEqual(try frame([(280, "0")] + polygon), whole)
    }
}
