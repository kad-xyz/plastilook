import Foundation
import ModelCore
import simd
@testable import ThreeMFFormat
import XCTest

/// Shapes that make the work of the mesher grow faster than the mesh.
final class ThreeMFMesherTests: XCTestCase {
    private let count = 200_000

    func testManyTrianglesAtOneVertexWithoutCommonEdges() throws {
        var mesh = ThreeMFMesh()
        mesh.vertices.append([0, 0, 0])
        for i in 0..<count {
            let x = Float(i % 1000), y = Float(i / 1000)
            mesh.vertices += [[x + 1, y, 100], [x + 1.5, y, 100]]
            mesh.indices += [0, UInt32(2 * i + 1), UInt32(2 * i + 2)]
        }
        let output = try output(mesh, vertices: 3 * count)
        XCTAssertEqual(output.parts[0].positions.count, 3 * count)
        XCTAssertEqual(output.parts[0].edges.count, 3 * count)
        XCTAssertThrowsError(try self.output(mesh, vertices: 3 * count - 1)) {
            XCTAssertEqual($0 as? ModelError, .tooLarge)
        }
    }

    func testManyTrianglesAroundOneVertex() throws {
        var mesh = ThreeMFMesh()
        mesh.vertices.append([0, 0, 0])
        for i in 0..<count {
            let angle = 2 * Double.pi * Double(i) / Double(count)
            mesh.vertices.append([Float(1000 * cos(angle)), Float(1000 * sin(angle)), 0])
            mesh.indices += [0, UInt32(i + 1), UInt32((i + 1) % count + 1)]
        }
        let output = try output(mesh, vertices: count + 1)
        XCTAssertEqual(output.parts[0].positions.count, count + 1)
        XCTAssertEqual(output.parts[0].edges.count, count)
        XCTAssertTrue(output.parts[0].normals.allSatisfy { $0 == [0, 0, 1] })
    }

    /// All the triangles have the same edge.
    func testManyTrianglesAtOneEdge() throws {
        var mesh = ThreeMFMesh()
        mesh.vertices += [[0, 0, 0], [0, 0, 1]]
        for i in 0..<count {
            mesh.vertices.append([Float(i + 1), 1, 0])
            mesh.indices += [0, 1, UInt32(i + 2)]
        }
        let output = try output(mesh, vertices: 3 * count)
        XCTAssertEqual(output.parts[0].edges.count, 2 * count + 1)
    }

    private func output(
        _ mesh: ThreeMFMesh, vertices: Int, line: UInt = #line
    ) throws -> ThreeMFMesher.Output {
        let occurrence = ThreeMFOccurrence(
            name: "", mesh: mesh, toModel: matrix_identity_double4x4, part: ThreeMFModelPart(),
            objectColor: ThreeMFColorReference())
        let limits = ThreeMFMesher.Limits(parts: 1, vertices: vertices, edgePoints: 6 * count)
        let start = Date()
        defer { XCTAssertLessThan(Date().timeIntervalSince(start), 20, line: line) }
        let output = try ThreeMFMesher.mesh(
            occurrence, millimetersInUnit: 1, limits: limits, isCancelled: { false })
        return try XCTUnwrap(output)
    }
}
