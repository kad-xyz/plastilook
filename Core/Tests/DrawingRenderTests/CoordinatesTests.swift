import DrawingModel
@testable import DrawingRender
import simd
import XCTest

final class CoordinatesTests: XCTestCase {
    private let x = SIMD3<Double>(1, 0, 0), y = SIMD3<Double>(0, 1, 0), z = SIMD3<Double>(0, 0, 1)

    func testArbitraryAxis() {
        XCTAssertEqual(Coordinates.ocsToWcs(z), matrix_identity_double3x3)
        XCTAssertEqual(Coordinates.ocsToWcs(5 * z), matrix_identity_double3x3)
        XCTAssertEqual(Coordinates.ocsToWcs(-z), simd_double3x3(-x, y, -z))
        XCTAssertEqual(Coordinates.ocsToWcs(x), simd_double3x3(y, z, x))
        XCTAssertEqual(Coordinates.ocsToWcs(y), simd_double3x3(-x, z, y))
    }

    func testArbitraryAxisNearZ() {
        // The choice of the axis depends on 1/64.
        for (tilt, expected) in [(0.015, x), (0.016, y)] {
            let normal = SIMD3(tilt, 0, (1 - tilt * tilt).squareRoot())
            let axis = Coordinates.ocsToWcs(normal).columns.0
            XCTAssertGreaterThan(simd_dot(axis, expected), 0.99, "\(tilt)")
        }
        for normal in [SIMD3(1, 2, 3), SIMD3(-1e-200, 1e-200, 0), SIMD3(1e200, 1e200, -1e200)] as [SIMD3<Double>] {
            let matrix = Coordinates.ocsToWcs(normal)
            let product = matrix.transpose * matrix
            XCTAssertTrue(simd_almost_equal_elements(product, matrix_identity_double3x3, 1e-12))
            XCTAssertEqual(matrix.determinant, 1, accuracy: 1e-12)
        }
    }

    func testBadExtrusion() {
        for normal in [.zero, SIMD3(.nan, 0, 1), SIMD3(0, .infinity, 0)] as [SIMD3<Double>] {
            XCTAssertEqual(Coordinates.ocsToWcs(normal), matrix_identity_double3x3)
        }
    }

    func testInsertTransform() {
        let block = Block(name: "A", basePoint: SIMD3(1, 1, 0))
        let insert = Insert(
            block: "A", position: SIMD3(10, 20, 30), scale: SIMD3(2, 3, 4), rotation: .pi / 2,
            columns: 3, rows: 2, columnSpacing: 5, rowSpacing: 7)
        func assertMoves(
            _ point: SIMD3<Double>, to expected: SIMD3<Double>, column: Int = 0, row: Int = 0,
            extrusion: SIMD3<Double> = SIMD3(0, 0, 1), line: UInt = #line
        ) {
            let matrix = Coordinates.transform(
                of: insert, block: block, column: column, row: row, extrusion: extrusion)
            let p = matrix * SIMD4(point, 1)
            XCTAssertLessThan(simd_distance(p, SIMD4(expected, 1)), 1e-12, "\(p)", line: line)
        }
        assertMoves(SIMD3(1, 1, 0), to: SIMD3(10, 20, 30))
        // Stretched first, turned after that.
        assertMoves(SIMD3(2, 1, 0), to: SIMD3(10, 22, 30))
        assertMoves(SIMD3(1, 2, 1), to: SIMD3(7, 20, 34))
        // The grid is turned but not stretched.
        assertMoves(SIMD3(1, 1, 0), to: SIMD3(10, 30, 30), column: 2)
        assertMoves(SIMD3(1, 1, 0), to: SIMD3(3, 20, 30), row: 1)
        assertMoves(SIMD3(2, 1, 0), to: SIMD3(3, 27, 30), column: 1, row: 1)
        // Seen from below.
        assertMoves(SIMD3(1, 1, 0), to: SIMD3(-10, 20, -30), extrusion: SIMD3(0, 0, -1))
        assertMoves(SIMD3(1, 2, 0), to: SIMD3(-7, 20, -30), extrusion: SIMD3(0, 0, -1))
    }
}
