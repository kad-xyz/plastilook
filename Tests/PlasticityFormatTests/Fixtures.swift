import Foundation
import simd
import XCTest
@testable import PlasticityFormat

extension PlasticityWriter.Mesh {
    /// A 10 mm cube: 8 vertices, 12 triangles, 12 edge segments.
    static let cube: PlasticityWriter.Mesh = {
        let corners: [SIMD3<Float>] = (0..<8).map { i in
            SIMD3<Float>(Float(i & 1), Float((i >> 1) & 1), Float((i >> 2) & 1))
        }
        let indices: [UInt32] = [
            0, 2, 1, 1, 2, 3,
            4, 5, 6, 5, 7, 6,
            0, 1, 4, 1, 5, 4,
            2, 6, 3, 3, 6, 7,
            0, 4, 2, 2, 4, 6,
            1, 3, 5, 3, 7, 5
        ]
        let edges = [0, 1, 2, 3, 4, 5, 6, 7, 0, 2, 1, 3, 4, 6, 5, 7, 0, 4, 1, 5, 2, 6, 3, 7]
        return PlasticityWriter.Mesh(
            positions: corners.map { $0 * 0.01 },
            normals: corners.map { simd_normalize($0 - SIMD3<Float>(repeating: 0.5)) },
            indices: indices,
            edgeVertices: edges.map { corners[$0] * 0.01 }
        )
    }()

    static let triangle = PlasticityWriter.Mesh(
        positions: [SIMD3<Float>(0, 0, 0), SIMD3<Float>(1, 0, 0), SIMD3<Float>(0, 1, 0)],
        normals: [SIMD3<Float>](repeating: SIMD3<Float>(0, 0, 1), count: 3),
        indices: [0, 1, 2],
        edgeVertices: []
    )
}

enum Fixtures {
    static let thumbnail = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3])

    /// One group with one cube.
    static func cube() -> PlasticityWriter {
        var writer = PlasticityWriter(meshes: [.cube], nodes: [
            .init(kind: .group([1]), name: "root"),
            .init(kind: .part(mesh: 0), name: "cube")
        ])
        writer.thumbnail = thumbnail
        return writer
    }

    /// One group with parts "a" (a cube) and "b" (a triangle).
    static func twoParts() -> PlasticityWriter {
        var writer = PlasticityWriter(meshes: [.cube, .triangle], nodes: [
            .init(kind: .group([1, 2]), name: "root"),
            .init(kind: .part(mesh: 0), name: "a"),
            .init(kind: .part(mesh: 1), name: "b")
        ])
        writer.thumbnail = thumbnail
        return writer
    }

    /// Column-major translation, as in the file.
    static func translation(_ x: Double, _ y: Double, _ z: Double) -> [Double] {
        [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, x, y, z, 1]
    }

    static func translationMatrix(_ x: Float, _ y: Float, _ z: Float) -> simd_float4x4 {
        var matrix = matrix_identity_float4x4
        matrix.columns.3 = SIMD4<Float>(x, y, z, 1)
        return matrix
    }
}

func assertRead(
    _ data: Data,
    limits: PlasticityLimits = .default,
    throws expected: PlasticityError,
    file: StaticString = #filePath,
    line: UInt = #line
) {
    XCTAssertThrowsError(try PlasticityFile.read(data, limits: limits), file: file, line: line) { error in
        XCTAssertEqual(error as? PlasticityError, expected, file: file, line: line)
    }
}
