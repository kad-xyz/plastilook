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

    func testIndexWidthFollowsBufferLength() throws {
        let count = 70_000
        let large = PlasticityWriter.Mesh(
            positions: (0..<count).map { SIMD3<Float>(Float($0), 0, 1) },
            normals: [SIMD3<Float>](repeating: SIMD3<Float>(0, 0, 1), count: count),
            indices: [0, 1, 2, 65_535, 65_536, 65_537, 69_997, 69_998, 69_999],
            edgeVertices: []
        )
        let writer = PlasticityWriter(meshes: [large, .cube], nodes: [
            .init(kind: .group([1, 2])),
            .init(kind: .part(mesh: 0)),
            .init(kind: .part(mesh: 1))
        ])
        let document = try PlasticityFile.read(writer.build().data)

        XCTAssertEqual(document.skipped, [])
        XCTAssertEqual(document.meshes.count, 2)
        XCTAssertEqual(document.meshes.first?.indices, large.indices)
        XCTAssertEqual(document.meshes.first?.positions, large.positions)
        XCTAssertEqual(document.meshes.last?.indices, PlasticityWriter.Mesh.cube.indices)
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
