import Foundation
import simd
import XCTest
@testable import PlasticityFormat

final class ReaderTests: XCTestCase {
    func testCubeRoundTrip() throws {
        let document = try PlasticityFile.read(Fixtures.cube().build().data)

        XCTAssertEqual(document.generator, "Plasticity 26.2.10")
        XCTAssertEqual(document.formatVersion, "2.8")
        XCTAssertEqual(document.lengthUnit, "millimeter")
        XCTAssertEqual(document.skipped, [])

        XCTAssertEqual(document.instances.count, 1)
        let instance = try XCTUnwrap(document.instances.first)
        XCTAssertEqual(instance.name, "cube")
        XCTAssertEqual(instance.meshIndex, 0)
        XCTAssertEqual(instance.transform, matrix_identity_float4x4)
        XCTAssertNil(instance.baseColor)

        XCTAssertEqual(document.meshes.count, 1)
        let mesh = try XCTUnwrap(document.meshes.first)
        let cube = PlasticityWriter.Mesh.cube
        XCTAssertEqual(mesh.positions.count, 8)
        XCTAssertEqual(mesh.indices.count, 36)
        XCTAssertEqual(mesh.positions, cube.positions)
        XCTAssertEqual(mesh.normals, cube.normals)
        XCTAssertEqual(mesh.indices, cube.indices)
        XCTAssertEqual(mesh.edgeVertices, cube.edgeVertices)
    }

    func testReadFromURL() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(UUID().uuidString).plasticity")
        try Fixtures.cube().build().data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        let document = try PlasticityFile.read(url)
        XCTAssertEqual(document.instances.map(\.name), ["cube"])
        XCTAssertEqual(document.meshes.first?.positions, PlasticityWriter.Mesh.cube.positions)
    }

    func testDataSliceWithNonzeroStartIndex() throws {
        var padded = Data([1, 2, 3, 4, 5])
        padded.append(try Fixtures.cube().build().data)

        let document = try PlasticityFile.read(padded.dropFirst(5))
        XCTAssertEqual(document.meshes.first?.positions, PlasticityWriter.Mesh.cube.positions)
        XCTAssertEqual(document.thumbnailPNG, Fixtures.thumbnail)
        XCTAssertEqual(document.skipped, [])
    }

    func testNumericFormatVersion() throws {
        var writer = Fixtures.cube()
        writer.formatVersion = 2.5
        XCTAssertEqual(try PlasticityFile.read(writer.build().data).formatVersion, "2.5")
    }

    func testGroupInstancesWithTranslation() throws {
        let writer = PlasticityWriter(meshes: [.cube], nodes: [
            .init(kind: .group([1, 2, 3])),
            .init(kind: .part(mesh: 0), name: "cube"),
            .init(kind: .instance(of: 1), transform: Fixtures.translation(1, 0, 0)),
            .init(kind: .instance(of: 1), transform: Fixtures.translation(0, 2, 0))
        ])
        let document = try PlasticityFile.read(writer.build().data)

        XCTAssertEqual(document.meshes.count, 1)
        XCTAssertEqual(document.instances.map(\.meshIndex), [0, 0, 0])
        XCTAssertEqual(document.instances.map(\.name), ["cube", "cube", "cube"])
        XCTAssertEqual(document.instances.map(\.transform), [
            matrix_identity_float4x4,
            Fixtures.translationMatrix(1, 0, 0),
            Fixtures.translationMatrix(0, 2, 0)
        ])
    }

    func testInstanceOfGroup() throws {
        let writer = PlasticityWriter(meshes: [.cube, .triangle], nodes: [
            .init(kind: .group([1, 4])),
            .init(kind: .group([2, 3])),
            .init(kind: .part(mesh: 0), name: "a"),
            .init(kind: .part(mesh: 1), name: "b"),
            .init(kind: .instance(of: 1), transform: Fixtures.translation(1, 0, 0))
        ])
        let document = try PlasticityFile.read(writer.build().data)

        XCTAssertEqual(document.meshes.count, 2)
        XCTAssertEqual(document.instances.map(\.name), ["a", "b", "a", "b"])
        XCTAssertEqual(document.instances.map(\.meshIndex), [0, 1, 0, 1])
        XCTAssertEqual(document.instances.map { $0.transform.columns.3.x }, [0, 0, 1, 1])
    }

    /// Outer matrix times inner matrix, not the other way round.
    func testNestedTransformsMultiplyFromTheRoot() throws {
        // A quarter turn about Z: x becomes y.
        let turn: [Double] = [0, 1, 0, 0, -1, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1]
        let writer = PlasticityWriter(meshes: [.triangle], nodes: [
            .init(kind: .group([1, 3])),
            .init(kind: .group([2, 4]), isHidden: true),
            .init(kind: .part(mesh: 0)),
            .init(kind: .instance(of: 1), transform: turn),
            .init(kind: .instance(of: 2), transform: Fixtures.translation(1, 0, 0))
        ])
        let document = try PlasticityFile.read(writer.build().data)

        XCTAssertEqual(document.instances.count, 2)
        XCTAssertEqual(document.instances.map { $0.transform.columns.3 }, [
            SIMD4<Float>(0, 0, 0, 1),
            SIMD4<Float>(0, 1, 0, 1)
        ])
        XCTAssertEqual(document.instances.map(\.name), ["", ""])
    }

    func testTransformsOnGroupAndPartNodes() throws {
        // A quarter turn about Z: x becomes y.
        let turn: [Double] = [0, 1, 0, 0, -1, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1]
        let writer = PlasticityWriter(meshes: [.triangle], nodes: [
            .init(kind: .group([1, 3])),
            .init(kind: .group([2]), transform: turn),
            .init(kind: .part(mesh: 0), name: "in group", transform: Fixtures.translation(1, 0, 0)),
            .init(kind: .part(mesh: 0), name: "alone", transform: Fixtures.translation(1, 0, 0))
        ])
        let document = try PlasticityFile.read(writer.build().data)
        XCTAssertEqual(document.instances.map(\.name), ["in group", "alone"])
        XCTAssertEqual(document.instances.map { $0.transform.columns.3 }, [
            SIMD4<Float>(0, 1, 0, 1),
            SIMD4<Float>(1, 0, 0, 1)
        ])
        XCTAssertEqual(document.instances.first?.transform.columns.0, SIMD4<Float>(0, 1, 0, 0))
    }

    func testHiddenAndInvisibleSourcesStillDrawInstances() throws {
        for isHidden in [true, false] {
            let writer = PlasticityWriter(meshes: [.cube], nodes: [
                .init(kind: .group([1, 2])),
                .init(kind: .part(mesh: 0), name: "source", isHidden: isHidden, isInvisible: !isHidden),
                .init(kind: .instance(of: 1), transform: Fixtures.translation(3, 0, 0))
            ])
            let document = try PlasticityFile.read(writer.build().data)
            XCTAssertEqual(document.instances.map(\.transform), [Fixtures.translationMatrix(3, 0, 0)])
            XCTAssertEqual(document.skipped, [])
        }
    }

    func testHiddenInstanceAndHiddenGroupAreNotDrawn() throws {
        let writer = PlasticityWriter(meshes: [.cube], nodes: [
            .init(kind: .group([1, 2, 3])),
            .init(kind: .part(mesh: 0), name: "visible"),
            .init(kind: .instance(of: 1), isHidden: true),
            .init(kind: .group([4]), isInvisible: true),
            .init(kind: .part(mesh: 0), name: "inside")
        ])
        let document = try PlasticityFile.read(writer.build().data)
        XCTAssertEqual(document.instances.map(\.name), ["visible"])
    }

    /// Only the source node itself is shown again by an instance, not what is hidden inside it.
    func testHiddenChildOfAnInstancedGroupIsNotDrawn() throws {
        let writer = PlasticityWriter(meshes: [.cube], nodes: [
            .init(kind: .group([1, 4])),
            .init(kind: .group([2, 3])),
            .init(kind: .part(mesh: 0), name: "visible"),
            .init(kind: .part(mesh: 0), name: "hidden", isHidden: true),
            .init(kind: .instance(of: 1), transform: Fixtures.translation(1, 0, 0))
        ])
        let document = try PlasticityFile.read(writer.build().data)
        XCTAssertEqual(document.instances.map(\.name), ["visible", "visible"])
        XCTAssertEqual(document.instances.map { $0.transform.columns.3.x }, [0, 1])
        XCTAssertEqual(document.skipped, [])
    }

    func testMaterialResolutionOrder() throws {
        var writer = PlasticityWriter(meshes: [.triangle], nodes: [
            .init(kind: .group([1, 2, 3, 4, 5, 6])),
            .init(kind: .part(mesh: 0), name: "own", material: 0),
            .init(kind: .part(mesh: 0), name: "bare"),
            .init(kind: .instance(of: 1), material: 1),
            .init(kind: .instance(of: 2), material: 1),
            .init(kind: .group([7]), material: 2),
            .init(kind: .instance(of: 5), material: 1),
            .init(kind: .part(mesh: 0), name: "grouped")
        ])
        writer.materials = [[1, 0, 0, 1], [0, 1, 0, 0.5], [0, 0, 1, 1]]
        let document = try PlasticityFile.read(writer.build().data)

        let red = SIMD4<Float>(1, 0, 0, 1)
        let green = SIMD4<Float>(0, 1, 0, 0.5)
        let blue = SIMD4<Float>(0, 0, 1, 1)
        XCTAssertEqual(document.instances.map(\.name), ["own", "bare", "own", "bare", "grouped", "grouped"])
        XCTAssertEqual(document.instances.map(\.baseColor), [red, nil, red, green, blue, green])
        XCTAssertEqual(document.skipped, [])
    }

    func testNearestOfNestedGroupMaterialsIsUsed() throws {
        var writer = PlasticityWriter(meshes: [.triangle], nodes: [
            .init(kind: .group([1])),
            .init(kind: .group([2, 3]), material: 0),
            .init(kind: .part(mesh: 0), name: "outer"),
            .init(kind: .group([4]), material: 1),
            .init(kind: .part(mesh: 0), name: "inner")
        ])
        writer.materials = [[1, 0, 0, 1], [0, 1, 0, 1]]
        let document = try PlasticityFile.read(writer.build().data)
        XCTAssertEqual(document.instances.map(\.name), ["outer", "inner"])
        XCTAssertEqual(document.instances.map(\.baseColor), [SIMD4<Float>(1, 0, 0, 1), SIMD4<Float>(0, 1, 0, 1)])
    }

    /// The instance node closest to the part wins, and both transforms apply.
    func testInstanceOfAnInstance() throws {
        let red = SIMD4<Float>(1, 0, 0, 1)
        let green = SIMD4<Float>(0, 1, 0, 1)
        let cases: [(inner: Int?, outer: Int?, innerColor: SIMD4<Float>?, outerColor: SIMD4<Float>?)] = [
            (0, 1, red, red),
            (0, nil, red, red),
            (nil, 1, nil, green),
            (nil, nil, nil, nil)
        ]
        for (inner, outer, innerColor, outerColor) in cases {
            var writer = PlasticityWriter(meshes: [.triangle], nodes: [
                .init(kind: .group([1, 2, 3])),
                .init(kind: .part(mesh: 0), name: "part"),
                .init(kind: .instance(of: 1), material: inner, transform: Fixtures.translation(1, 0, 0)),
                .init(kind: .instance(of: 2), material: outer, transform: Fixtures.translation(0, 2, 0))
            ])
            writer.materials = [[1, 0, 0, 1], [0, 1, 0, 1]]
            let document = try PlasticityFile.read(writer.build().data)
            XCTAssertEqual(document.instances.map(\.transform), [
                matrix_identity_float4x4,
                Fixtures.translationMatrix(1, 0, 0),
                Fixtures.translationMatrix(1, 2, 0)
            ])
            XCTAssertEqual(document.instances.map(\.baseColor), [nil, innerColor, outerColor])
            XCTAssertEqual(document.skipped, [])
        }
    }

    func testMaterialWithoutColorAndMissingMaterial() throws {
        var writer = PlasticityWriter(meshes: [.triangle], nodes: [
            .init(kind: .group([1, 2])),
            .init(kind: .part(mesh: 0), name: "plain", material: 0),
            .init(kind: .part(mesh: 0), name: "broken", material: 9)
        ])
        writer.materials = [nil]
        let document = try PlasticityFile.read(writer.build().data)

        XCTAssertEqual(document.instances.map(\.baseColor), [nil, nil])
        XCTAssertEqual(document.skipped, [
            PlasticitySkipped(name: "broken", reason: "the material is unreadable")
        ])
    }

    func testCurveWithoutLodsIsIgnored() throws {
        let writer = PlasticityWriter(nodes: [
            .init(kind: .group([1])),
            .init(kind: .curve, name: "curve")
        ])
        let document = try PlasticityFile.read(writer.build().data)
        XCTAssertEqual(document.instances.count, 0)
        XCTAssertEqual(document.meshes.count, 0)
        XCTAssertEqual(document.skipped, [])
    }

    func testThumbnailAndCameraReadBack() throws {
        var writer = Fixtures.cube()
        writer.camera = .init(
            type: "orthographic",
            translation: [1, -2, 3.5],
            rotation: [0.5, -0.5, 0.5, 0.25],
            target: [0, 0, 0.125]
        )
        var document = try PlasticityFile.read(writer.build().data)
        XCTAssertEqual(document.thumbnailPNG, Fixtures.thumbnail)
        let camera = try XCTUnwrap(document.camera)
        XCTAssertTrue(camera.isOrthographic)
        XCTAssertEqual(camera.position, SIMD3<Float>(1, -2, 3.5))
        XCTAssertEqual(camera.rotation.vector, SIMD4<Float>(0.5, -0.5, 0.5, 0.25))
        XCTAssertEqual(camera.target, SIMD3<Float>(0, 0, 0.125))

        writer.camera?.type = "perspective"
        document = try PlasticityFile.read(writer.build().data)
        XCTAssertEqual(document.camera?.isOrthographic, false)

        document = try PlasticityFile.read(Fixtures.cube().build().data)
        XCTAssertNil(document.camera)
    }

    /// Vertices on a line, with triangles that reach the last one.
    private static func line(vertexCount count: Int) -> PlasticityWriter.Mesh {
        let last = UInt32(count - 1)
        return PlasticityWriter.Mesh(
            positions: (0..<count).map { SIMD3<Float>(Float($0), 0, 1) },
            normals: [SIMD3<Float>](repeating: SIMD3<Float>(0, 0, 1), count: count),
            indices: [0, 1, 2, last - 2, last - 1, last],
            edgeVertices: []
        )
    }

    private static func onePart(_ mesh: PlasticityWriter.Mesh) -> PlasticityWriter {
        PlasticityWriter(meshes: [mesh], nodes: [
            .init(kind: .group([1])),
            .init(kind: .part(mesh: 0), name: "part")
        ])
    }

    func testDeclaredIndexTypeDecidesTheWidth() throws {
        for (vertexCount, isWide) in [(8, false), (8, true), (65_536, false), (65_536, true), (70_000, true)] {
            var mesh = Self.line(vertexCount: vertexCount)
            mesh.hasWideIndices = isWide
            let document = try PlasticityFile.read(Self.onePart(mesh).build().data)
            XCTAssertEqual(document.skipped, [], "\(vertexCount) vertices, wide: \(isWide)")
            XCTAssertEqual(document.meshes.first?.indices, mesh.indices, "\(vertexCount) vertices, wide: \(isWide)")
            XCTAssertEqual(document.meshes.first?.positions, mesh.positions, "\(vertexCount) vertices, wide: \(isWide)")
        }
    }

    /// Without a declared type the width is `uint16` up to 65 535 vertices and `uint32` from 65 536 on.
    func testUndeclaredIndexWidthFollowsVertexCount() throws {
        for (vertexCount, isWide) in [(8, false), (65_535, false), (65_536, true), (70_000, true)] {
            var mesh = Self.line(vertexCount: vertexCount)
            mesh.declaresIndexType = false
            mesh.hasWideIndices = isWide
            let document = try PlasticityFile.read(Self.onePart(mesh).build().data)
            XCTAssertEqual(document.skipped, [], "\(vertexCount) vertices")
            XCTAssertEqual(document.meshes.first?.positions, mesh.positions, "\(vertexCount) vertices")
            XCTAssertEqual(document.meshes.first?.indices, mesh.indices, "\(vertexCount) vertices")
        }
    }

    func testSeveralTrianglePrimitivesAreJoined() throws {
        var writer = Fixtures.twoParts()
        // Mesh 0 gets the triangles of both meshes, and node "b" uses it too.
        func primitive(_ mesh: Int) -> [String: Any] {
            [
                "mode": 4,
                "indices": writer.bufferView(mesh: mesh, .indices),
                "attributes": [
                    "POSITION": writer.bufferView(mesh: mesh, .positions),
                    "NORMAL": writer.bufferView(mesh: mesh, .normals)
                ]
            ]
        }
        let primitives = [primitive(0), primitive(1)]
        writer.replace("meshes", 0, "primitives", with: primitives)
        writer.replace("items", 1, "lods", 0, "mesh", with: 0)
        let document = try PlasticityFile.read(writer.build().data)

        XCTAssertEqual(document.instances.map(\.meshIndex), [0, 0])
        XCTAssertEqual(document.meshes.count, 1)
        let mesh = try XCTUnwrap(document.meshes.first)
        XCTAssertEqual(mesh.positions, PlasticityWriter.Mesh.cube.positions + PlasticityWriter.Mesh.triangle.positions)
        XCTAssertEqual(mesh.normals.count, 11)
        XCTAssertEqual(mesh.indices, PlasticityWriter.Mesh.cube.indices + [8, 9, 10])
    }
}
