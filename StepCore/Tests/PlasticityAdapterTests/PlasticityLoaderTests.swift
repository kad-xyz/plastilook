import CoreGraphics
import Foundation
import ImageIO
import ModelCore
import PlasticityAdapter
import simd
import UniformTypeIdentifiers
import XCTest

final class PlasticityLoaderTests: XCTestCase {
    private typealias Writer = PlasticityWriter

    // MARK: - Geometry

    func testCubeInMillimetres() throws {
        let model = try load(cube())
        XCTAssertEqual(model.boundsMin, [0, 0, 0])
        XCTAssertEqual(model.boundsMax, [1000, 1000, 1000])
        XCTAssertEqual(model.partCount, 1)
        XCTAssertEqual(model.triangleCount, 12)
        XCTAssertEqual(model.parts.map(\.name), ["cube"])
        XCTAssertEqual(model.unreadPartCount, 0)
        XCTAssertFalse(model.isApproximate)
        XCTAssertNil(model.initialView)
    }

    func testInstancesPlacedInWorldSpace() throws {
        // A quarter turn about Z (x becomes y), then two metres along x.
        let placed: [Double] = [0, 1, 0, 0, -1, 0, 0, 0, 0, 0, 1, 0, 2, 0, 0, 1]
        var writer = cube()
        writer.nodes = [
            .init(kind: .group([1, 2])),
            .init(kind: .part(mesh: 0), name: "cube"),
            .init(kind: .instance(of: 1), transform: placed),
        ]
        let model = try load(writer)
        XCTAssertEqual(model.partCount, 2)
        XCTAssertEqual(model.triangleCount, 24)
        XCTAssertEqual(model.boundsMin, [0, 0, 0])
        XCTAssertEqual(model.boundsMax, [2000, 1000, 1000])

        let second = try XCTUnwrap(model.parts.last)
        XCTAssertEqual(second.positions[1], [2000, 1000, 0])
        let source = Writer.Mesh.cube.normals[1]
        XCTAssertEqual(simd_distance(second.normals[1], [-source.y, source.x, source.z]), 0, accuracy: 1e-5)
        XCTAssertEqual(second.edges.first, [[2000, 0, 0], [2000, 1000, 0]])
    }

    func testMirroredInstanceKeepsOutwardNormals() throws {
        // Mirrored in x and stretched along z, so that normals do not transform like positions.
        let mirror: [Double] = [-1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 5, 0, 0, 0, 0, 1]
        var writer = cube()
        writer.nodes = [
            .init(kind: .group([1, 2])),
            .init(kind: .part(mesh: 0)),
            .init(kind: .instance(of: 1), transform: mirror),
        ]
        let model = try load(writer)
        XCTAssertEqual(model.parts.count, 2)
        XCTAssertEqual(model.boundsMin, [-1000, 0, 0])
        for part in model.parts {
            XCTAssertEqual(part.indices.count, 36)
            for i in stride(from: 0, to: part.indices.count, by: 3) {
                let corners = part.indices[i..<i + 3].map { Int($0) }
                let (a, b, c) = (part.positions[corners[0]], part.positions[corners[1]], part.positions[corners[2]])
                let faceNormal = simd_cross(b - a, c - a)
                for corner in corners {
                    XCTAssertGreaterThan(simd_dot(faceNormal, part.normals[corner]), 0)
                    XCTAssertEqual(simd_length(part.normals[corner]), 1, accuracy: 1e-5)
                }
            }
        }
    }

    /// Segments that continue each other become one polyline, others stay apart.
    func testEdgesAreSegmentPairs() throws {
        var writer = cube()
        writer.meshes[0].edgeVertices = [
            [0, 0, 0], [1, 0, 0], [1, 0, 0], [1, 1, 0],
            [0, 0, 1], [1, 0, 1],
        ]
        XCTAssertEqual(try load(writer).parts.first?.edges, [
            [[0, 0, 0], [1000, 0, 0], [1000, 1000, 0]],
            [[0, 0, 1000], [1000, 0, 1000]],
        ])
    }

    func testEdgeOutOfRangeIsDropped() throws {
        var writer = cube()
        writer.meshes[0].edgeVertices = [[0, 0, 0], [1e36, 0, 0], [0, 0, 0], [1, 0, 0]]
        XCTAssertEqual(try load(writer).parts.first?.edges, [[[0, 0, 0], [1000, 0, 0]]])
    }

    /// 1e36 metres fit `Float`, the same in millimetres do not.
    func testPartOutOfRangeIsUnread() throws {
        var writer = cube()
        writer.nodes = [
            .init(kind: .group([1, 2])),
            .init(kind: .part(mesh: 0)),
            .init(kind: .instance(of: 1), transform: [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 1e36, 0, 0, 1]),
        ]
        let model = try load(writer)
        XCTAssertEqual(model.partCount, 1)
        XCTAssertEqual(model.unreadPartCount, 1)
        XCTAssertEqual(model.boundsMax, [1000, 1000, 1000])
    }

    /// An instance of a group with a part in it, each of the three moved along its own axis.
    func testNestedTransformsAreScaledOnce() throws {
        func moved(_ x: Double, _ y: Double, _ z: Double) -> [Double] {
            [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, x, y, z, 1]
        }
        var writer = cube()
        writer.nodes = [
            .init(kind: .group([1, 3])),
            .init(kind: .group([2]), transform: moved(2, 0, 0)),
            .init(kind: .part(mesh: 0), transform: moved(0, 3, 0)),
            .init(kind: .instance(of: 1), transform: moved(0, 0, 4)),
        ]
        let model = try load(writer)
        XCTAssertEqual(model.parts.map { $0.positions[0] }, [[2000, 3000, 0], [2000, 3000, 4000]])
        XCTAssertEqual(model.boundsMax, [3000, 4000, 5000])
    }

    // MARK: - Color, camera

    func testColorConvertedToSRGB() throws {
        var writer = cube()
        writer.nodes = [
            .init(kind: .group([1, 2])),
            .init(kind: .part(mesh: 0), material: 0),
            .init(kind: .part(mesh: 0)),
        ]
        // 63 and 160 of 255 in sRGB; the alpha is not used, transparency is not supported.
        writer.materials = [[0.0497066, 0.3515326, 1, 0.5]]
        let model = try load(writer)
        let color = try XCTUnwrap(model.parts[0].color)
        XCTAssertEqual(simd_distance(color, [63.0 / 255, 160.0 / 255, 1, 1]), 0, accuracy: 1e-4)
        XCTAssertNil(model.parts[1].color)
    }

    func testInitialViewFromCamera() throws {
        var writer = cube()
        // A quarter turn about X: the camera stands in front of the model and looks along +Y.
        // Twice the unit length, the file does not promise a normalized quaternion.
        let half = 2 * 0.5.squareRoot()
        writer.camera = .init(type: "perspective", translation: [0, -5, 0], rotation: [half, 0, 0, half], target: [0, 0, 0])
        let view = try XCTUnwrap(load(writer).initialView)
        XCTAssertEqual(simd_distance(view.direction, [0, 1, 0]), 0, accuracy: 1e-6)
        XCTAssertEqual(simd_distance(view.up, [0, 0, 1]), 0, accuracy: 1e-6)
    }

    // MARK: - Damaged files

    func testBrokenMeshesGiveFallbackImageAndNoParts() throws {
        var writer = cube()
        writer.replace("bufferViews", with: [Any]())
        XCTAssertThrowsError(try load(writer)) { XCTAssertEqual($0 as? ModelError, .damaged) }

        // Bytes that are not a picture are as good as none.
        writer.thumbnail = Data([0x89, 0x50, 0x4E, 0x47, 1, 2, 3])
        XCTAssertThrowsError(try load(writer)) { XCTAssertEqual($0 as? ModelError, .damaged) }

        // Plasticity saves a PNG with one picture.
        for other in [try picture(.jpeg), try picture(.png, frames: 2)] {
            writer.thumbnail = other
            XCTAssertThrowsError(try load(writer)) { XCTAssertEqual($0 as? ModelError, .damaged) }
        }

        writer.thumbnail = try png()
        let model = try load(writer)
        XCTAssertEqual(model.fallbackImage, writer.thumbnail)
        XCTAssertTrue(model.parts.isEmpty)
        XCTAssertEqual(model.partCount, 0)
        XCTAssertEqual(model.unreadPartCount, 1)
        XCTAssertEqual(model.fallbackReason, .damaged)
        XCTAssertEqual(model.boundsMin, .zero)
        XCTAssertEqual(model.boundsMax, .zero)
    }

    /// The picture is the last chunk, so a half-downloaded file never has it.
    func testFileCutInItsOnlyMeshIsDamaged() throws {
        var writer = cube()
        writer.thumbnail = try png()
        let output = try writer.build()
        for end in [output.binChunk.lowerBound + 20, output.meshEnds[0] - 300] {
            assertLoad(Writer.truncate(output.data, to: end), throws: .damaged)
        }
    }

    func testPartialFileReportsUnreadPartCount() throws {
        var writer = cube()
        writer.meshes.append(.cube)
        writer.nodes = [
            .init(kind: .group([1, 2])),
            .init(kind: .part(mesh: 0), name: "good"),
            .init(kind: .part(mesh: 1), name: "bad"),
        ]
        writer.replace("bufferViews", .index(writer.bufferView(mesh: 1, .positions)), "byteLength", with: 5)
        let model = try load(writer)
        XCTAssertEqual(model.parts.map(\.name), ["good"])
        XCTAssertEqual(model.partCount, 1)
        XCTAssertEqual(model.unreadPartCount, 1)
    }

    /// The part is drawn, only something about it or next to it is missing.
    func testOnlyPartsCountAsUnread() throws {
        let colored: [Writer.Node] = [.init(kind: .group([1])), .init(kind: .part(mesh: 0), material: 0)]
        var camera = cube()
        camera.camera = .init(type: "perspective", translation: [0, 0, 0], rotation: [0, 0, 0, 0], target: [0, 0, 0])
        var material = cube()
        material.nodes = colored
        material.materials = [[1, 1]]
        var missingMaterial = cube()
        missingMaterial.nodes = colored
        var edges = cube()
        edges.meshes[0].edgeVertices.removeLast()
        for (name, writer) in [
            ("camera", camera), ("material", material), ("missing material", missingMaterial), ("edges", edges),
        ] {
            let model = try load(writer)
            XCTAssertEqual(model.partCount, 1, name)
            XCTAssertEqual(model.unreadPartCount, 0, name)
        }

        var picture = camera
        picture.nodes = colored
        picture.thumbnail = try png()
        let output = try picture.build()
        let thumbnail = try XCTUnwrap(output.thumbnailChunk)
        // Without the picture, inside it, inside the header of its chunk.
        for end in [thumbnail.lowerBound, thumbnail.upperBound - 1, thumbnail.lowerBound + 3] {
            let model = try load(Writer.truncate(output.data, to: end))
            XCTAssertEqual(model.partCount, 1)
            XCTAssertEqual(model.unreadPartCount, 0, "\(end - thumbnail.lowerBound)")
        }
    }

    func testEveryInstanceOfABrokenMeshCounts() throws {
        var writer = cube()
        writer.meshes.append(.cube)
        writer.nodes = [
            .init(kind: .group([1, 2, 3, 4])), .init(kind: .part(mesh: 0)), .init(kind: .part(mesh: 1)),
            .init(kind: .instance(of: 2)), .init(kind: .instance(of: 2)),
        ]
        writer.replace("bufferViews", .index(writer.bufferView(mesh: 1, .positions)), "byteLength", with: 5)
        let model = try load(writer)
        XCTAssertEqual(model.partCount, 1)
        XCTAssertEqual(model.unreadPartCount, 3)
    }

    /// The truncated chunk itself is not a part, the mesh that was in it is.
    func testTruncatedMeshesCountOnce() throws {
        var writer = cube()
        writer.meshes.append(.cube)
        writer.nodes = [.init(kind: .group([1, 2])), .init(kind: .part(mesh: 0)), .init(kind: .part(mesh: 1))]
        let output = try writer.build()
        let model = try load(Writer.truncate(output.data, to: output.meshEnds[0]))
        XCTAssertEqual(model.partCount, 1)
        XCTAssertEqual(model.unreadPartCount, 1)
    }

    func testUnreadableNodesCountAsUnread() throws {
        for (key, value) in [("transform", [1, 2] as Any), ("item", 99), ("group", 99), ("empty", 99)] {
            var writer = cube()
            writer.nodes = [.init(kind: .group([1, 2])), .init(kind: .part(mesh: 0)), .init(kind: .part(mesh: 0))]
            writer.replace("nodes", 2, .key(key), with: value)
            let model = try load(writer)
            XCTAssertEqual(model.partCount, 1, key)
            XCTAssertEqual(model.unreadPartCount, 1, key)
        }
    }

    func testNotPlasticityMapsToModelErrorNotStep() throws {
        assertLoad(Data("ISO-10303-21;\nHEADER;\nENDSEC;\nEND-ISO-10303-21;\n".utf8), throws: .wrongFormat)
        let output = try cube().build()
        assertLoad(Writer.patch(output.data, at: 10, with: 2), throws: .wrongFormat)
    }

    func testOtherErrors() throws {
        let output = try cube().build()
        assertLoad(Data(), throws: .empty)
        assertLoad(Writer.truncate(output.data, to: output.jsonChunk.upperBound - 1), throws: .damaged)
        assertLoad(Writer.patch(output.data, at: output.jsonChunk.lowerBound + 8, with: 0), throws: .damaged)
        var options = MeshOptions.preview
        options.maxFileBytes = Int64(output.data.count) - 1
        assertLoad(output.data, options: options, throws: .tooLarge)
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("missing.plasticity")
        XCTAssertThrowsError(try PlasticityReader().load(missing, options: .preview, isCancelled: { false })) {
            XCTAssertEqual($0 as? ModelError, .damaged)
        }
        XCTAssertThrowsError(try load(cube(), isCancelled: { true })) {
            XCTAssertEqual($0 as? ModelError, .cancelled)
        }
    }

    // MARK: - Limits

    /// The mesh cannot be made coarser: it is drawn as it is up to the hard limit.
    func testTriangleLimits() throws {
        var options = MeshOptions.preview
        options.maxTriangles = 4
        let model = try load(cube(), options: options)
        XCTAssertEqual(model.triangleCount, 12)
        XCTAssertFalse(model.isApproximate)

        options.maxTriangles = 3
        XCTAssertThrowsError(try load(cube(), options: options)) { XCTAssertEqual($0 as? ModelError, .tooLarge) }
        var writer = cube()
        writer.thumbnail = try png()
        let picture = try load(writer, options: options)
        XCTAssertTrue(picture.parts.isEmpty)
        XCTAssertNotNil(picture.fallbackImage)
        XCTAssertEqual(picture.fallbackReason, .tooLarge)
    }

    /// Vertices take most of the memory, and a mesh may have three for every triangle.
    func testVertexLimit() throws {
        var writer = cube()
        writer.meshes[0].indices = [0, 1, 2]
        var options = MeshOptions.preview
        // The limit is three times this, the cube has 8 vertices.
        options.maxTriangles = 3
        XCTAssertEqual(try load(writer, options: options).triangleCount, 1)
        options.maxTriangles = 2
        XCTAssertThrowsError(try load(writer, options: options)) { XCTAssertEqual($0 as? ModelError, .tooLarge) }
    }

    func testTooManyPartsAreTooLarge() throws {
        var writer = cube()
        writer.nodes = [.init(kind: .group(Array(1...10_001))), .init(kind: .part(mesh: 0))]
        writer.nodes += [Writer.Node](repeating: .init(kind: .instance(of: 1)), count: 10_000)
        writer.thumbnail = try png()
        let model = try load(writer)
        XCTAssertTrue(model.parts.isEmpty)
        XCTAssertEqual(model.fallbackReason, .tooLarge)
    }

    /// Nothing is wrong with these files, there is just nothing to draw.
    func testCurvesOrNothingAreEmpty() throws {
        for nodes: [Writer.Node] in [
            [.init(kind: .group([1])), .init(kind: .curve)],
            [.init(kind: .group([]))],
            [.init(kind: .group([1])), .init(kind: .part(mesh: 0), isHidden: true)],
        ] {
            var writer = cube()
            writer.nodes = nodes
            writer.thumbnail = try png()
            let model = try load(writer)
            XCTAssertTrue(model.parts.isEmpty)
            XCTAssertEqual(model.fallbackReason, .empty)
            XCTAssertEqual(model.unreadPartCount, 0)
        }
        XCTAssertNil(try load(cube()).fallbackReason)
    }

    /// Every edge line is an array of its own and costs far more memory than a triangle.
    func testTooManyEdgesAreNotDrawn() throws {
        var writer = cube()
        writer.nodes = [.init(kind: .group([1, 2])), .init(kind: .part(mesh: 0)), .init(kind: .instance(of: 1))]
        var options = MeshOptions.preview
        options.maxTriangles = 48
        XCTAssertEqual(try load(writer, options: options).parts.map(\.edges.isEmpty), [false, false])
        options.maxTriangles = 47
        let model = try load(writer, options: options)
        XCTAssertEqual(model.parts.map(\.edges.isEmpty), [true, true])
        XCTAssertEqual(model.triangleCount, 24)
    }

    /// A file of a few kilobytes with 2^levels occurrences of one cube.
    func testExponentialSceneIsRefusedQuickly() throws {
        // The reader itself refuses the second scene.
        for levels in [17, 20] {
            var writer = cube()
            // Node 1 is the cube; each group then holds the previous one and an instance of it.
            writer.nodes = [.init(kind: .group([1 + 2 * levels])), .init(kind: .part(mesh: 0))]
            for level in 0..<levels {
                let previous = 1 + 2 * level
                writer.nodes.append(.init(kind: .instance(of: previous)))
                writer.nodes.append(.init(kind: .group([previous, previous + 1])))
            }
            let start = Date()
            XCTAssertThrowsError(try load(writer)) { XCTAssertEqual($0 as? ModelError, .tooLarge) }
            XCTAssertLessThan(Date().timeIntervalSince(start), 10)
        }
    }

    // MARK: - Badge

    func testInfoLinesIncludeSourceAndUnread() throws {
        var model = try load(cube())
        XCTAssertEqual(model.sourceLine, "Plasticity 26.2.10")
        XCTAssertEqual(ModelInfo.lines(model), [
            "1,000 × 1,000 × 1,000 mm", "Parts: 1", "Triangles: 12", "Plasticity 26.2.10",
        ])
        model.unreadPartCount = 2
        XCTAssertEqual(ModelInfo.lines(model), [
            "1,000 × 1,000 × 1,000 mm", "Parts: 1", "Triangles: 12", "Parts not read: 2", "Plasticity 26.2.10",
        ])
        XCTAssertEqual(ModelInfo.lines(model, .russian)[3], "Не прочитано деталей: 2")
        model.unreadPartCount = 1
        XCTAssertEqual(ModelInfo.lines(model)[3], "Parts not read: 1")
        XCTAssertEqual(ModelInfo.lines(model, .russian)[3], "Не прочитано деталей: 1")
    }

    func testSourceLineIsOneShortLine() throws {
        let long = String(repeating: "x", count: 100_000)
        for (generator, expected) in [("", nil), (" A 1\nB", "A 1"), (long, String(long.prefix(60)))] {
            var writer = cube()
            writer.generator = generator
            XCTAssertEqual(try load(writer).sourceLine, expected)
        }
    }

    func testDimensionsInDocumentUnits() throws {
        let cases = [
            ("millimeter", "1,000 × 1,000 × 1,000 mm"), ("centimeter", "100 × 100 × 100 cm"),
            ("meter", "1 × 1 × 1 m"), ("inch", "39.37 × 39.37 × 39.37 in"),
            ("foot", "1,000 × 1,000 × 1,000 mm"), ("", "1,000 × 1,000 × 1,000 mm"),
        ]
        for (unit, expected) in cases {
            var writer = cube()
            writer.lengthUnit = unit
            XCTAssertEqual(ModelInfo.dimensions(try load(writer)), expected, unit)
        }
    }

    func testFormat() {
        XCTAssertEqual(ModelFormat.plasticity.contentTypes, ["com.plasticity.document"])
        XCTAssertEqual(ModelFormat.plasticity.fileExtensions, ["plasticity"])
        XCTAssertFalse(ModelFormat.plasticity.providesThumbnails)
        XCTAssertTrue(ModelFormat.plasticity.enabledByDefault)
    }

    // MARK: - Helpers

    /// One cube with a side of a metre.
    private func cube() -> Writer {
        Writer(meshes: [.cube], nodes: [
            .init(kind: .group([1]), name: "root"),
            .init(kind: .part(mesh: 0), name: "cube"),
        ])
    }

    private func load(
        _ writer: Writer, options: MeshOptions = .preview, isCancelled: @Sendable () -> Bool = { false }
    ) throws -> Model {
        try load(writer.build().data, options: options, isCancelled: isCancelled)
    }

    private func load(
        _ data: Data, options: MeshOptions = .preview, isCancelled: @Sendable () -> Bool = { false }
    ) throws -> Model {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).plasticity")
        try data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        return try PlasticityReader().load(url, options: options, isCancelled: isCancelled)
    }

    private func assertLoad(
        _ data: Data, options: MeshOptions = .preview, throws expected: ModelError, line: UInt = #line
    ) {
        XCTAssertThrowsError(try load(data, options: options), line: line) {
            XCTAssertEqual($0 as? ModelError, expected, line: line)
        }
    }

    private func png() throws -> Data { try picture(.png) }

    private func picture(_ type: UTType, frames: Int = 1) throws -> Data {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(
            data, type.identifier as CFString, frames, nil))
        for _ in 0..<frames {
            CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), nil)
        }
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return data as Data
    }
}

private extension PlasticityWriter.Mesh {
    /// One metre: 8 vertices, 12 triangles, 12 edge segments, normals away from the center.
    static let cube: PlasticityWriter.Mesh = {
        let corners: [SIMD3<Float>] = (0..<8).map { [Float($0 & 1), Float(($0 >> 1) & 1), Float(($0 >> 2) & 1)] }
        let edges = [0, 1, 2, 3, 4, 5, 6, 7, 0, 2, 1, 3, 4, 6, 5, 7, 0, 4, 1, 5, 2, 6, 3, 7]
        return PlasticityWriter.Mesh(
            positions: corners,
            normals: corners.map { simd_normalize($0 - 0.5) },
            indices: [
                0, 2, 1, 1, 2, 3, 4, 5, 6, 5, 7, 6, 0, 1, 4, 1, 5, 4,
                2, 6, 3, 3, 6, 7, 0, 4, 2, 2, 4, 6, 1, 3, 5, 3, 7, 5,
            ],
            edgeVertices: edges.map { corners[$0] })
    }()
}
