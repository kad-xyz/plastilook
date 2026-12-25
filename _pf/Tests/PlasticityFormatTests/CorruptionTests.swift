import Foundation
import XCTest
@testable import PlasticityFormat

final class CorruptionTests: XCTestCase {
    private typealias Writer = PlasticityWriter

    // MARK: - Container

    func testNotPlasticity() throws {
        assertRead(Data("glTF, certainly not the right format".utf8), throws: .notPlasticity)
        assertRead(Data("PK".utf8), throws: .notPlasticity)
        var data = try Fixtures.cube().build().data
        data[0] = 0x50
        assertRead(data, throws: .notPlasticity)
    }

    func testUnsupportedContainerVersion() throws {
        let data = Writer.patch(try Fixtures.cube().build().data, at: 10, with: 2)
        assertRead(data, throws: .unsupportedContainerVersion(2))
    }

    func testMissingJSONChunk() {
        var data = Data("plasticity".utf8)
        data.append(contentsOf: [1, 0, 0, 0, 18, 0, 0, 0])
        assertRead(data, throws: .corrupt("there is no JSON chunk"))
    }

    func testUnparsableJSON() throws {
        let output = try Fixtures.cube().build()
        var data = output.data
        data[output.jsonChunk.lowerBound + 8] = 0x21
        assertRead(data, throws: .corrupt("the JSON chunk cannot be parsed"))
    }

    func testTruncatedAtEveryChunkBoundaryNeverCrashes() throws {
        let output = try Fixtures.twoParts().build()
        let thumbnailChunk = try XCTUnwrap(output.thumbnailChunk)
        func cut(_ count: Int) -> Data { Writer.truncate(output.data, to: count) }

        // Header, chunk header and body of the JSON chunk.
        for count in [0, 5, 10, 17, 18, 22, 26, output.jsonChunk.upperBound - 1] {
            assertRead(cut(count), throws: .truncated)
        }

        // Nothing but JSON.
        var document = try PlasticityFile.read(cut(output.jsonChunk.upperBound))
        XCTAssertEqual(document.instances.count, 0)
        XCTAssertNil(document.thumbnailPNG)
        XCTAssertEqual(document.skipped.map(\.name), [nil, "a", "b"])

        // Inside the data of the second mesh.
        document = try PlasticityFile.read(cut(output.meshEnds[0] + 5))
        XCTAssertEqual(document.instances.map(\.name), ["a"])
        XCTAssertEqual(document.meshes.first?.positions, Writer.Mesh.cube.positions)
        XCTAssertNil(document.thumbnailPNG)
        XCTAssertEqual(document.skipped, [
            PlasticitySkipped(name: nil, reason: "the BIN chunk is truncated"),
            PlasticitySkipped(name: "b", reason: "the POSITION buffer view is out of range", missingParts: 1)
        ])

        // Right before the thumbnail, then inside it.
        document = try PlasticityFile.read(cut(thumbnailChunk.lowerBound))
        XCTAssertEqual(document.instances.map(\.name), ["a", "b"])
        XCTAssertNil(document.thumbnailPNG)
        XCTAssertEqual(document.skipped, [
            PlasticitySkipped(
                name: nil,
                reason: "the header declares \(output.data.count) bytes, the file has \(thumbnailChunk.lowerBound)"
            )
        ])
        document = try PlasticityFile.read(cut(thumbnailChunk.upperBound - 1))
        XCTAssertEqual(document.instances.map(\.name), ["a", "b"])
        XCTAssertNil(document.thumbnailPNG)
        XCTAssertEqual(document.skipped, [
            PlasticitySkipped(name: nil, reason: "the THMB chunk is truncated")
        ])
    }

    func testTruncationAtEveryByteOfSmallFileNeverCrashes() throws {
        let output = try Fixtures.cube().build()
        for count in 0..<output.data.count {
            let data = Writer.truncate(output.data, to: count)
            if count < output.jsonChunk.upperBound {
                assertRead(data, throws: .truncated)
                continue
            }
            let document = try PlasticityFile.read(data)
            XCTAssertLessThanOrEqual(document.instances.count, 1)
            XCTAssertNil(document.thumbnailPNG)
            XCTAssertFalse(document.skipped.isEmpty, "\(count) bytes")
            if count >= output.binChunk.upperBound {
                XCTAssertEqual(document.instances.count, 1)
            }
        }
        XCTAssertEqual(try PlasticityFile.read(output.data).skipped, [])
    }

    func testChunkLengthBeyondFile() throws {
        let output = try Fixtures.cube().build()
        for length: UInt32 in [UInt32(output.data.count), .max] {
            let data = Writer.patch(output.data, at: output.jsonChunk.lowerBound, with: length)
            assertRead(data, throws: .truncated)
        }

        // The rest of the file still serves as the binary buffer.
        let data = Writer.patch(output.data, at: output.binChunk.lowerBound, with: .max)
        let document = try PlasticityFile.read(data)
        XCTAssertEqual(document.instances.count, 1)
        XCTAssertNil(document.thumbnailPNG)
        XCTAssertEqual(document.skipped, [
            PlasticitySkipped(name: nil, reason: "the BIN chunk is truncated")
        ])
    }

    // MARK: - Meshes

    func testBufferViewBeyondBin() throws {
        var writer = Fixtures.twoParts()
        writer.replace("bufferViews", .index(writer.bufferView(mesh: 0, .normals)), "byteOffset", with: 1_000_000)
        let document = try PlasticityFile.read(writer.build().data)

        XCTAssertEqual(document.instances.map(\.name), ["b"])
        XCTAssertEqual(document.instances.map(\.meshIndex), [0])
        XCTAssertEqual(document.meshes.count, 1)
        XCTAssertEqual(document.meshes.first?.positions, Writer.Mesh.triangle.positions)
        XCTAssertEqual(document.skipped, [
            PlasticitySkipped(name: "a", reason: "the NORMAL buffer view is out of range", missingParts: 1)
        ])
    }

    func testBrokenEdgeLinesKeepTheMesh() throws {
        var writer = Fixtures.cube()
        writer.replace("bufferViews", .index(writer.bufferView(mesh: 0, .edgeVertices)), "byteLength", with: 13)
        let document = try PlasticityFile.read(writer.build().data)

        XCTAssertEqual(document.instances.count, 1)
        XCTAssertEqual(document.meshes.first?.indices.count, 36)
        XCTAssertEqual(document.meshes.first?.edgeVertices, [])
        XCTAssertEqual(document.skipped, [
            PlasticitySkipped(
                name: "cube",
                reason: "edge lines: the length of POSITION is not a whole number of vertices"
            )
        ])
    }

    /// Edge lines are pairs of vertices.
    func testOddNumberOfEdgeVertices() throws {
        var writer = Fixtures.cube()
        writer.meshes[0].edgeVertices.removeLast()
        let document = try PlasticityFile.read(writer.build().data)
        XCTAssertEqual(document.instances.count, 1)
        XCTAssertEqual(document.meshes.first?.edgeVertices, [])
        XCTAssertEqual(document.skipped, [
            PlasticitySkipped(name: "cube", reason: "edge lines: the number of vertices is odd")
        ])
    }

    func testUnknownIndexType() throws {
        for type: Any in ["uint8", 5] {
            var writer = Fixtures.twoParts()
            writer.replace("bufferViews", .index(writer.bufferView(mesh: 0, .indices)), "type", with: type)
            let document = try PlasticityFile.read(writer.build().data)
            XCTAssertEqual(document.instances.map(\.name), ["b"])
            XCTAssertEqual(document.skipped, [
                PlasticitySkipped(name: "a", reason: "the type of the indices is unknown", missingParts: 1)
            ])
        }
    }

    /// Read as `uint32`, the 16-bit data gives indices far out of range, or a length that does not fit.
    func testWideTypeDeclaredOnNarrowIndices() throws {
        let cases = [
            (mesh: 0, bad: "a", good: "b", reason: "index 458758 is out of range for 8 vertices"),
            (mesh: 1, bad: "b", good: "a", reason: "the length of indices is not a whole number of triangles")
        ]
        for (mesh, bad, good, reason) in cases {
            var writer = Fixtures.twoParts()
            writer.replace("bufferViews", .index(writer.bufferView(mesh: mesh, .indices)), "type", with: "uint32")
            let document = try PlasticityFile.read(writer.build().data)
            XCTAssertEqual(document.instances.map(\.name), [good])
            XCTAssertEqual(document.skipped, [PlasticitySkipped(name: bad, reason: reason, missingParts: 1)])
        }
    }

    /// A triangle takes 12 bytes, so 20 are not a whole number of triangles.
    func testWideIndicesWithPartOfATriangle() throws {
        var writer = Fixtures.twoParts()
        writer.meshes[0].hasWideIndices = true
        writer.replace("bufferViews", .index(writer.bufferView(mesh: 0, .indices)), "byteLength", with: 20)
        let document = try PlasticityFile.read(writer.build().data)
        XCTAssertEqual(document.instances.map(\.name), ["b"])
        XCTAssertEqual(document.skipped, [
            PlasticitySkipped(name: "a", reason: "the length of indices is not a whole number of triangles", missingParts: 1)
        ])
    }

    func testNonFiniteNormalsBecomeZero() throws {
        var writer = Fixtures.cube()
        writer.meshes[0].normals[1].y = .nan
        writer.meshes[0].normals[6].z = -.infinity
        let document = try PlasticityFile.read(writer.build().data)

        var expected = Writer.Mesh.cube.normals
        expected[1] = .zero
        expected[6] = .zero
        XCTAssertEqual(document.instances.count, 1)
        XCTAssertEqual(document.meshes.first?.normals, expected)
        XCTAssertEqual(document.skipped, [])
    }

    func testUnreadableCamera() throws {
        let cases: [(key: String, value: Any)] = [
            ("rotation", [0, 0, 0, 0]),
            ("rotation", [0, 0, 1]),
            ("translation", "origin")
        ]
        for (key, value) in cases {
            var writer = Fixtures.cube()
            writer.camera = .init(
                type: "perspective", translation: [1, 2, 3], rotation: [0, 0, 0, 1], target: [0, 0, 0]
            )
            writer.replace("viewports", 0, "camera", .key(key), with: value)
            let document = try PlasticityFile.read(writer.build().data)
            XCTAssertNil(document.camera)
            XCTAssertEqual(document.instances.count, 1)
            XCTAssertEqual(document.thumbnailPNG, Fixtures.thumbnail)
            XCTAssertEqual(document.skipped, [PlasticitySkipped(name: nil, reason: "the camera is unreadable")])
        }
    }

    func testIndexBeyondVertexCount() throws {
        var writer = Fixtures.twoParts()
        writer.meshes[0].indices[35] = 8
        let document = try PlasticityFile.read(writer.build().data)
        XCTAssertEqual(document.instances.map(\.name), ["b"])
        XCTAssertEqual(document.skipped, [
            PlasticitySkipped(name: "a", reason: "index 8 is out of range for 8 vertices", missingParts: 1)
        ])
    }

    func testMismatchedLengthsAndNonFinitePositions() throws {
        var writer = Fixtures.twoParts()
        writer.meshes[0].normals.removeLast()
        writer.meshes[1].positions[1].y = .nan
        var document = try PlasticityFile.read(writer.build().data)
        XCTAssertEqual(document.instances.count, 0)
        XCTAssertEqual(document.skipped, [
            PlasticitySkipped(name: "a", reason: "POSITION and NORMAL differ in length", missingParts: 1),
            PlasticitySkipped(name: "b", reason: "a vertex position is not finite", missingParts: 1)
        ])

        writer = Fixtures.cube()
        writer.meshes[0].indices.removeLast()
        document = try PlasticityFile.read(writer.build().data)
        XCTAssertEqual(document.skipped, [
            PlasticitySkipped(name: "cube", reason: "the length of indices is not a whole number of triangles", missingParts: 1)
        ])
    }

    func testDeclaredSizesBeyondFileAreRejected() throws {
        let outOfRange = "the POSITION buffer view is out of range"
        let unreadable = "the POSITION buffer view is unreadable"
        let cases: [(key: String, value: Any, reason: String)] = [
            ("byteLength", 4_294_967_296, outOfRange),
            ("byteLength", 9_000_000_000_000_000, outOfRange),
            ("byteOffset", 9_000_000_000_000_000, outOfRange),
            ("byteLength", Int.max, unreadable),
            ("byteLength", 1e300, unreadable),
            ("byteLength", -12, unreadable),
            ("byteOffset", -1, unreadable),
            ("byteLength", 12.5, unreadable),
            ("byteLength", "96", unreadable),
            ("byteLength", true, unreadable),
            ("byteLength", NSNull(), unreadable)
        ]
        let start = Date()
        for (key, value, reason) in cases {
            var writer = Fixtures.cube()
            writer.replace("bufferViews", .index(writer.bufferView(mesh: 0, .positions)), .key(key), with: value)
            let document = try PlasticityFile.read(writer.build().data)
            XCTAssertEqual(document.instances.count, 0)
            XCTAssertEqual(document.skipped, [PlasticitySkipped(name: "cube", reason: reason, missingParts: 1)], "\(key) \(value)")
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 1)
    }

    func testEveryMissingOccurrenceIsCounted() throws {
        var writer = Fixtures.twoParts()
        writer.nodes = [
            .init(kind: .group([1, 2, 3, 4])),
            .init(kind: .part(mesh: 0), name: "a"),
            .init(kind: .part(mesh: 1), name: "b"),
            .init(kind: .instance(of: 1)),
            .init(kind: .instance(of: 1))
        ]
        writer.replace("bufferViews", .index(writer.bufferView(mesh: 0, .normals)), "byteOffset", with: 1_000_000)
        var document = try PlasticityFile.read(writer.build().data)
        XCTAssertEqual(document.instances.map(\.name), ["b"])
        XCTAssertEqual(document.skipped, [
            PlasticitySkipped(name: "a", reason: "the NORMAL buffer view is out of range", missingParts: 3)
        ])

        // The same for a node that cannot be used.
        writer = Fixtures.twoParts()
        writer.nodes = [
            .init(kind: .group([1, 2, 3])),
            .init(kind: .part(mesh: 0), name: "a"),
            .init(kind: .part(mesh: 1), name: "b"),
            .init(kind: .instance(of: 1))
        ]
        writer.replace("nodes", 1, "item", with: 50)
        document = try PlasticityFile.read(writer.build().data)
        XCTAssertEqual(document.instances.map(\.name), ["b"])
        XCTAssertEqual(document.skipped, [
            PlasticitySkipped(name: "a", reason: "the item is unreadable", missingParts: 2)
        ])
    }

    /// The material is reported once, and both parts are drawn.
    func testBrokenMaterialMissesNoPart() throws {
        var writer = Fixtures.cube()
        writer.nodes = [
            .init(kind: .group([1, 2])),
            .init(kind: .part(mesh: 0), name: "a", material: 9),
            .init(kind: .instance(of: 1))
        ]
        let document = try PlasticityFile.read(writer.build().data)
        XCTAssertEqual(document.instances.count, 2)
        XCTAssertEqual(document.skipped, [PlasticitySkipped(name: "a", reason: "the material is unreadable")])
    }

    func testBrokenMeshesButIntactThumbnail() throws {
        var writer = Fixtures.twoParts()
        writer.replace("bufferViews", with: [Any]())
        let document = try PlasticityFile.read(writer.build().data)
        XCTAssertEqual(document.instances.count, 0)
        XCTAssertEqual(document.meshes.count, 0)
        XCTAssertEqual(document.thumbnailPNG, Fixtures.thumbnail)
        XCTAssertEqual(document.skipped.map(\.name), ["a", "b"])
    }

    // MARK: - Scene

    func testNoSceneRoot() throws {
        let noRoot = PlasticityError.corrupt("there is no scene root")
        assertRead(try PlasticityWriter().build().data, throws: noRoot)

        let loop = PlasticityWriter(nodes: [.init(kind: .group([0]))])
        assertRead(try loop.build().data, throws: noRoot)
    }

    func testBrokenReferencesAreSkipped() throws {
        var writer = PlasticityWriter(meshes: [.triangle], nodes: [
            .init(kind: .group([1, 2, 3, 4, 5, 99, -1]), name: "root"),
            .init(kind: .part(mesh: 0), name: "good"),
            .init(kind: .part(mesh: 7), name: "no mesh"),
            .init(kind: .part(mesh: 0), name: "no item"),
            .init(kind: .instance(of: 1), name: "bad matrix", transform: [1, 2, 3]),
            .init(kind: .group([]), name: "no group")
        ])
        writer.replace("nodes", 3, "item", with: 50)
        writer.replace("nodes", 5, "group", with: "x")
        let document = try PlasticityFile.read(writer.build().data)

        XCTAssertEqual(document.instances.map(\.name), ["good"])
        // Scene problems come first, mesh problems after them.
        XCTAssertEqual(document.skipped, [
            PlasticitySkipped(name: "no item", reason: "the item is unreadable", missingParts: 1),
            PlasticitySkipped(name: "bad matrix", reason: "the transform is unreadable", missingParts: 1),
            PlasticitySkipped(name: "no group", reason: "the group is unreadable", missingParts: 1),
            PlasticitySkipped(name: "root", reason: "a child node index is out of range", missingParts: 2),
            PlasticitySkipped(name: "no mesh", reason: "the mesh index is out of range", missingParts: 1)
        ])
    }

    func testCyclesAreSkippedNotFollowed() throws {
        let part = Writer.Node(kind: .part(mesh: 0), name: "part")

        let groupInItself = PlasticityWriter(meshes: [.cube], nodes: [
            .init(kind: .group([1, 2]), name: "root"),
            .init(kind: .group([1]), name: "loop"),
            part
        ])
        var document = try PlasticityFile.read(groupInItself.build().data)
        XCTAssertEqual(document.instances.map(\.name), ["part"])
        XCTAssertEqual(document.skipped, [PlasticitySkipped(name: "loop", reason: "cycle", missingParts: 1)])

        let instanceOfItself = PlasticityWriter(meshes: [.cube], nodes: [
            .init(kind: .group([1, 2]), name: "root"),
            .init(kind: .instance(of: 1), name: "self"),
            part
        ])
        document = try PlasticityFile.read(instanceOfItself.build().data)
        XCTAssertEqual(document.instances.map(\.name), ["part"])
        XCTAssertEqual(document.skipped, [PlasticitySkipped(name: "self", reason: "cycle", missingParts: 1)])

        let instanceOfAncestor = PlasticityWriter(meshes: [.cube], nodes: [
            .init(kind: .group([1, 2]), name: "root"),
            .init(kind: .instance(of: 0), name: "up"),
            part
        ])
        document = try PlasticityFile.read(instanceOfAncestor.build().data)
        XCTAssertEqual(document.instances.map(\.name), ["part"])
        XCTAssertEqual(document.skipped, [PlasticitySkipped(name: "root", reason: "cycle", missingParts: 1)])
    }

    func testDeepNestingIsSkipped() throws {
        // Node n is at depth n; the part is the last one.
        func chain(groups: Int) throws -> Data {
            var nodes = (0..<groups).map { Writer.Node(kind: .group([$0 + 1]), name: "group \($0)") }
            nodes.append(Writer.Node(kind: .part(mesh: 0), name: "part"))
            return try PlasticityWriter(meshes: [.cube], nodes: nodes).build().data
        }

        var document = try PlasticityFile.read(chain(groups: 64))
        XCTAssertEqual(document.instances.count, 1)
        XCTAssertEqual(document.skipped, [])

        document = try PlasticityFile.read(chain(groups: 70))
        XCTAssertEqual(document.instances.count, 0)
        XCTAssertEqual(document.skipped, [PlasticitySkipped(name: "group 65", reason: "too deep", missingParts: 1)])
    }

    /// Thirty levels of two instances each: a billion paths that never reach a part.
    func testExponentialSceneIsBounded() throws {
        var nodes: [Writer.Node] = []
        for level in 0..<30 {
            let next = (level + 1) * 3
            nodes.append(.init(kind: .group([level * 3 + 1, level * 3 + 2])))
            nodes.append(.init(kind: .instance(of: next)))
            nodes.append(.init(kind: .instance(of: next)))
        }
        nodes.append(.init(kind: .group([])))
        let data = try PlasticityWriter(nodes: nodes).build().data
        assertRead(
            data,
            limits: PlasticityLimits(maxNodes: 100, maxInstances: 1000),
            throws: .limitExceeded("the scene expands to too many nodes")
        )
    }

    // MARK: - Limits and cancellation

    func testLimitsAreEnforced() throws {
        let data = try Fixtures.twoParts().build().data
        assertRead(data, limits: PlasticityLimits(maxNodes: 2), throws: .limitExceeded("more than 2 nodes"))
        assertRead(data, limits: PlasticityLimits(maxInstances: 1), throws: .limitExceeded("more than 1 instances"))
        assertRead(data, limits: PlasticityLimits(maxTotalTriangles: 12), throws: .limitExceeded("too many triangles"))
        assertRead(data, limits: PlasticityLimits(maxFileBytes: 100), throws: .limitExceeded("the file is larger than 100 bytes"))

        let exact = PlasticityLimits(
            maxFileBytes: Int64(data.count), maxNodes: 3, maxDepth: 1, maxInstances: 2, maxTotalTriangles: 13
        )
        XCTAssertEqual(try PlasticityFile.read(data, limits: exact).instances.count, 2)
    }

    func testJSONSizeLimitIsEnforced() throws {
        let output = try Fixtures.cube().build()
        let size = output.jsonChunk.count - 8
        XCTAssertEqual(PlasticityLimits.default.maxJSONBytes, 256 * 1024 * 1024)
        XCTAssertEqual(
            try PlasticityFile.read(output.data, limits: PlasticityLimits(maxJSONBytes: size)).instances.count, 1
        )
        assertRead(
            output.data,
            limits: PlasticityLimits(maxJSONBytes: size - 1),
            throws: .limitExceeded("the JSON chunk is larger than \(size - 1) bytes")
        )
    }

    func testVertexBudgetFollowsTriangleLimit() throws {
        let limits = PlasticityLimits(maxTotalTriangles: 1)
        var writer = PlasticityWriter(meshes: [.triangle], nodes: [
            .init(kind: .group([1])),
            .init(kind: .part(mesh: 0))
        ])
        XCTAssertEqual(try PlasticityFile.read(writer.build().data, limits: limits).instances.count, 1)

        // A fourth vertex that no triangle uses.
        writer.meshes[0].positions.append(SIMD3<Float>(1, 1, 0))
        writer.meshes[0].normals.append(SIMD3<Float>(0, 0, 1))
        assertRead(try writer.build().data, limits: limits, throws: .limitExceeded("too many vertices"))
    }

    func testEdgeVertexBudgetFollowsTriangleLimit() throws {
        let limits = PlasticityLimits(maxTotalTriangles: 1)
        var writer = PlasticityWriter(meshes: [.triangle], nodes: [
            .init(kind: .group([1])),
            .init(kind: .part(mesh: 0))
        ])
        writer.meshes[0].edgeVertices = [SIMD3<Float>](repeating: SIMD3<Float>(1, 0, 0), count: 6)
        let document = try PlasticityFile.read(writer.build().data, limits: limits)
        XCTAssertEqual(document.meshes.first?.edgeVertices.count, 6)

        // An odd number of vertices is not decoded, so it does not count.
        writer.meshes[0].edgeVertices.append(SIMD3<Float>(0, 1, 0))
        XCTAssertEqual(try PlasticityFile.read(writer.build().data, limits: limits).skipped, [
            PlasticitySkipped(name: nil, reason: "edge lines: the number of vertices is odd")
        ])

        writer.meshes[0].edgeVertices.append(SIMD3<Float>(0, 1, 0))
        assertRead(try writer.build().data, limits: limits, throws: .limitExceeded("too many edge vertices"))
    }

    /// The cube decodes to 784 bytes from a buffer of 570.
    func testDecodedBytesLimitIsEnforced() throws {
        let data = try Fixtures.cube().build().data
        assertRead(data, limits: PlasticityLimits(maxDecodedBytesPerBufferByte: 1), throws: Self.tooManyBytes)
        let limits = PlasticityLimits(maxDecodedBytesPerBufferByte: 2)
        XCTAssertEqual(try PlasticityFile.read(data, limits: limits).instances.count, 1)
    }

    /// 600 KB of edge lines used by 10 000 primitives would decode to 8 GB.
    func testManyEdgePrimitivesSharingOneViewAreRejected() throws {
        var writer = Fixtures.cube()
        writer.meshes[0].edgeVertices = [SIMD3<Float>](repeating: SIMD3<Float>(1, 0, 0), count: 50_000)
        let lines: [String: Any] = [
            "mode": 1,
            "attributes": ["POSITION": writer.bufferView(mesh: 0, .edgeVertices)]
        ]
        writer.replace("meshes", 0, "primitives", with: [[String: Any]](repeating: lines, count: 10_000))
        try assertRejectedQuickly(writer)
    }

    func testManyTrianglePrimitivesSharingViewsAreRejected() throws {
        var writer = Fixtures.cube()
        writer.replace("meshes", 0, "primitives", with: [[String: Any]](
            repeating: Self.triangles(of: 0, in: writer), count: 10_000
        ))
        try assertRejectedQuickly(writer)
    }

    /// The budget is for the whole file, not for each mesh.
    func testManyMeshesSharingViewsAreRejected() throws {
        let count = 1000
        var nodes = [Writer.Node(kind: .group(Array(1...count)))]
        nodes += (0..<count).map { Writer.Node(kind: .part(mesh: $0)) }
        var writer = PlasticityWriter(meshes: [.cube], nodes: nodes)
        let mesh: [String: Any] = ["primitives": [Self.triangles(of: 0, in: writer)]]
        writer.replace("meshes", with: [[String: Any]](repeating: mesh, count: count))
        try assertRejectedQuickly(writer)
    }

    func testViewsSharedByTwoMeshesAreRead() throws {
        var writer = Fixtures.twoParts()
        writer.replace("meshes", 1, "primitives", with: [Self.triangles(of: 0, in: writer)])
        let document = try PlasticityFile.read(writer.build().data)

        XCTAssertEqual(document.skipped, [])
        XCTAssertEqual(document.instances.map(\.meshIndex), [0, 1])
        XCTAssertEqual(document.meshes.map(\.positions), [Writer.Mesh.cube.positions, Writer.Mesh.cube.positions])
        XCTAssertEqual(document.meshes.map(\.indices), [Writer.Mesh.cube.indices, Writer.Mesh.cube.indices])
    }

    private static let tooManyBytes = PlasticityError.limitExceeded("too many decoded bytes for the size of the BIN chunk")

    /// A triangle primitive that refers to the buffer views of `mesh`.
    private static func triangles(of mesh: Int, in writer: PlasticityWriter) -> [String: Any] {
        [
            "mode": 4,
            "indices": writer.bufferView(mesh: mesh, .indices),
            "attributes": [
                "POSITION": writer.bufferView(mesh: mesh, .positions),
                "NORMAL": writer.bufferView(mesh: mesh, .normals)
            ]
        ]
    }

    private func assertRejectedQuickly(
        _ writer: PlasticityWriter,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        let data = try writer.build().data
        let start = Date()
        assertRead(data, throws: Self.tooManyBytes, file: file, line: line)
        XCTAssertLessThan(Date().timeIntervalSince(start), 5, file: file, line: line)
    }

    func testCancelled() throws {
        let data = try Fixtures.twoParts().build().data
        XCTAssertThrowsError(try PlasticityFile.read(data, isCancelled: { true })) { error in
            XCTAssertEqual(error as? PlasticityError, .cancelled)
        }

        // Cancelling later, at any poll, has the same effect.
        var polls = 0
        _ = try PlasticityFile.read(data, isCancelled: { polls += 1; return false })
        XCTAssertGreaterThanOrEqual(polls, 5)
        for last in 1..<polls {
            var count = 0
            XCTAssertThrowsError(try PlasticityFile.read(data, isCancelled: { count += 1; return count > last })) { error in
                XCTAssertEqual(error as? PlasticityError, .cancelled)
            }
        }
    }
}
