import Foundation
import ModelCore
import simd
import ThreeMFFormat
import XCTest

final class ThreeMFReaderTests: XCTestCase {
    private typealias Writer = ThreeMFWriter

    private static let red = SIMD4<Float>(1, 0, 0, 1)
    private static let green = SIMD4<Float>(0, 1, 0, 1)
    private static let blue = SIMD4<Float>(0, 0, 1, 1)

    // MARK: - Geometry

    func testCubeInMillimetres() throws {
        let model = try load(cube())
        XCTAssertEqual(model.boundsMin, [0, 0, 0])
        XCTAssertEqual(model.boundsMax, [10, 10, 10])
        XCTAssertEqual(model.partCount, 1)
        XCTAssertEqual(model.triangleCount, 12)
        XCTAssertEqual(model.parts.map(\.name), ["body"])
        XCTAssertNil(model.parts[0].color)
        XCTAssertEqual(model.unreadPartCount, 0)
        XCTAssertFalse(model.isApproximate)
        XCTAssertNil(model.initialView)
        XCTAssertNil(model.sourceLine)
        XCTAssertNil(model.fallbackReason)
        assertNormalsFaceOutwards(model)
    }

    func testUnitsScaleToMillimetres() throws {
        let cases: [(unit: String?, side: Double)] = [
            ("micron", 0.01), ("millimeter", 10), ("centimeter", 100), ("inch", 254), ("foot", 3048),
            ("meter", 10_000), (nil, 10),
        ]
        for (unit, side) in cases {
            var writer = cube()
            writer.root.unit = unit
            // The shift is in the same units.
            writer.root.items = [.init(1, transform: moved(1, 0, 0))]
            let model = try load(writer)
            XCTAssertEqual(model.boundsMax.y, side, accuracy: side * 1e-6, unit ?? "nil")
            XCTAssertEqual(model.boundsMin.x, side / 10, accuracy: side * 1e-6, unit ?? "nil")
            XCTAssertEqual(model.displayUnit, .millimeter)
        }
    }

    func testBuildAndComponentTransformsCompose() throws {
        // A quarter turn about Z (x becomes y), then 100 along x.
        let turned: [Double] = [0, 1, 0, -1, 0, 0, 0, 0, 1, 100, 0, 0]
        var writer = cube()
        writer.root.objects.append(.init(id: 2, content: .components([
            .init(1), .init(1, transform: moved(20, 0, 0)),
        ])))
        writer.root.items = [.init(2, transform: turned)]
        let model = try load(writer)
        XCTAssertEqual(model.partCount, 2)
        XCTAssertEqual(model.triangleCount, 24)
        // The second cube is moved along its own x first, and that is y after the turn.
        XCTAssertEqual(model.boundsMin, [90, 0, 0])
        XCTAssertEqual(model.boundsMax, [100, 30, 10])
        let second = bounds(model.parts[1])
        XCTAssertEqual(second.low, [90, 20, 0])
        XCTAssertEqual(second.high, [100, 30, 10])
        assertNormalsFaceOutwards(model)
    }

    func testMirroredItemKeepsOutwardNormals() throws {
        var writer = cube()
        // Mirrored in x and stretched along z.
        writer.root.items = [.init(1, transform: [-1, 0, 0, 0, 1, 0, 0, 0, 5, 0, 0, 0])]
        let model = try load(writer)
        XCTAssertEqual(model.boundsMin, [-10, 0, 0])
        XCTAssertEqual(model.boundsMax, [0, 10, 50])
        assertNormalsFaceOutwards(model)
    }

    func testBadTransformIsUnread() throws {
        var writer = cube()
        writer.root.items = [.init(1), .init(1, transform: [1, 0, 0])]
        let model = try load(writer)
        XCTAssertEqual(model.partCount, 1)
        XCTAssertEqual(model.unreadPartCount, 1)
    }

    // MARK: - Other parts of the archive

    func testProductionPathToAnotherPart() throws {
        for path in ["/3D/Objects/object_1.model", "3D/Objects/object_1.model", "/3d/OBJECTS/Object_1.MODEL"] {
            var writer = Writer()
            // The same identifier means another object in each of the files.
            writer.otherParts["3D/Objects/object_1.model"] = Writer(.cube(side: 5)).root
            writer.root.objects = [.init(id: 1, content: .components([
                .init(1, path: path, transform: moved(0, 0, 7)),
            ]))]
            writer.root.items = [.init(1), .init(1, path: path)]
            let model = try load(writer)
            XCTAssertEqual(model.partCount, 2, path)
            XCTAssertEqual(model.unreadPartCount, 0, path)
            XCTAssertEqual(model.boundsMax, [5, 5, 12], path)
        }
    }

    func testPathOutsideArchiveIsRejected() throws {
        for path in ["/../secret.model", "../../etc/passwd", "/3D/../../secret.model", "/3D/missing.model", ""] {
            var writer = cube()
            writer.root.items.append(.init(1, path: path))
            let model = try load(writer)
            XCTAssertEqual(model.partCount, 1, path)
            XCTAssertEqual(model.unreadPartCount, 1, path)
        }
    }

    func testBrokenOtherPartIsUnread() throws {
        var writer = cube()
        writer.otherParts["3D/broken.model"] = .init(raw: "<model")
        writer.root.items += [.init(1, path: "/3D/broken.model"), .init(2, path: "/3D/broken.model")]
        let model = try load(writer)
        XCTAssertEqual(model.partCount, 1)
        XCTAssertEqual(model.unreadPartCount, 2)
    }

    func testRootPartIsFoundByRelationship() throws {
        var writer = cube()
        writer.rootPath = "Model/main.model"
        writer.rootTarget = "/Model/main.model"
        XCTAssertEqual(try load(writer).partCount, 1)

        // Without a usable relationship the model is looked for in its usual place.
        for target in [nil, "/missing.model", "/../3D/3dmodel.model"] {
            writer = cube()
            writer.rootTarget = target
            XCTAssertEqual(try load(writer).partCount, 1, target ?? "nil")
        }
    }

    // MARK: - Broken references

    func testComponentCycleIsSkipped() throws {
        var writer = cube()
        writer.root.objects += [
            .init(id: 2, content: .components([.init(1), .init(3)])),
            .init(id: 3, content: .components([.init(2)])),
        ]
        writer.root.items = [.init(2)]
        let model = try load(writer)
        XCTAssertEqual(model.partCount, 1)
        XCTAssertEqual(model.unreadPartCount, 1)
    }

    func testTooDeepComponentsAreSkipped() throws {
        // The cube is on the last allowed level, then one below it.
        for (levels, isRead) in [(31, true), (32, false)] {
            var writer = cube()
            for level in 0..<levels {
                writer.root.objects.append(.init(id: level + 2, content: .components([.init(level + 1)])))
            }
            writer.root.items = [.init(1), .init(levels + 1)]
            let model = try load(writer)
            XCTAssertEqual(model.partCount, isRead ? 2 : 1)
            XCTAssertEqual(model.unreadPartCount, isRead ? 0 : 1)
        }
    }

    func testMissingObjectIsSkipped() throws {
        var writer = cube()
        writer.root.items.append(.init(99))
        let model = try load(writer)
        XCTAssertEqual(model.partCount, 1)
        XCTAssertEqual(model.unreadPartCount, 1)
    }

    /// A file of a few kilobytes with 2^25 occurrences of one cube, or of nothing.
    func testExponentialModelIsRefusedQuickly() throws {
        for type in ["model", "support"] {
            var writer = cube()
            writer.root.objects[0].type = type
            for level in 1...25 {
                writer.root.objects.append(.init(id: level + 1, content: .components([.init(level), .init(level)])))
            }
            writer.root.items = [.init(26)]
            let start = Date()
            assertLoad(writer.build(), throws: .tooLarge)
            XCTAssertLessThan(Date().timeIntervalSince(start), 10)
        }
    }

    // MARK: - Colors

    func testObjectColorFromBaseMaterials() throws {
        var writer = cube()
        writer.root.resources = """
            <basematerials id="5"><base name="a" displaycolor="#00FF00"/>\
            <base name="b" displaycolor="#FF000080"/></basematerials>
            """
        writer.root.objects[0].pid = 5
        writer.root.objects[0].pindex = 1
        XCTAssertEqual(try load(writer).parts.map(\.color), [Self.red])

        // A color that is not there is no reason to hide the part.
        writer.root.objects[0].pindex = 2
        let model = try load(writer)
        XCTAssertEqual(model.parts.map(\.color), [nil])
        XCTAssertEqual(model.unreadPartCount, 0)
    }

    func testTriangleColorsSplitIntoParts() throws {
        var writer = cube()
        writer.root.resources = """
            <basematerials id="5"><base name="a" displaycolor="#0000FF"/></basematerials>
            <basematerials id="6"><base name="b" displaycolor="#00FF00"/>\
            <base name="c" displaycolor="#FF0000"/></basematerials>
            """
        writer.root.objects[0].pid = 5
        writer.root.objects[0].pindex = 0
        writer.editMesh {
            // The bottom; the rest has the color of the object.
            for i in 0..<2 {
                $0.triangles[i].pid = 6
                $0.triangles[i].p1 = 1
            }
        }
        let model = try load(writer)
        XCTAssertEqual(model.parts.map(\.color), [Self.red, Self.blue])
        XCTAssertEqual(model.parts.map(\.name), ["body", "body"])
        XCTAssertEqual(model.parts.map { $0.indices.count / 3 }, [2, 10])
        // Still one part for the user.
        XCTAssertEqual(model.partCount, 1)
        XCTAssertEqual(bounds(model.parts[0]).high, [10, 10, 0])
        XCTAssertEqual(model.parts.reduce(0) { $0 + $1.edges.count }, 12)
        assertNormalsFaceOutwards(model)
    }

    func testColorGroupOfMaterialsExtension() throws {
        var writer = cube()
        writer.root.resources = """
            <m:colorgroup id="5"><m:color color="#FF0000"/><m:color color="#00FF00FF"/></m:colorgroup>
            """
        writer.root.objects[0].pid = 5
        writer.root.objects[0].pindex = 0
        // The group is the one of the object.
        writer.editMesh { $0.triangles[11].p1 = 1 }
        let model = try load(writer)
        XCTAssertEqual(model.parts.map(\.color), [Self.red, Self.green])
        XCTAssertEqual(model.parts.map { $0.indices.count / 3 }, [11, 1])
    }

    /// Different references to the same color do not split the part.
    func testEqualColorsStayOnePart() throws {
        var writer = cube()
        writer.root.resources = """
            <m:colorgroup id="5"><m:color color="#FF0000"/><m:color color="#ff0000"/></m:colorgroup>
            """
        writer.root.objects[0].pid = 5
        writer.root.objects[0].pindex = 0
        writer.editMesh { $0.triangles[3].p1 = 1 }
        XCTAssertEqual(try load(writer).parts.map(\.color), [Self.red])
    }

    func testSupportObjectsAreNotDrawn() throws {
        var writer = cube()
        for (i, type) in ["support", "solidsupport", "other", "model", "surface"].enumerated() {
            writer.root.objects.append(.init(id: 10 + i, type: type, content: .mesh(.cube(side: 50))))
        }
        writer.root.items += [.init(10), .init(11), .init(12)]
        var model = try load(writer)
        XCTAssertEqual(model.partCount, 1)
        XCTAssertEqual(model.unreadPartCount, 0)
        XCTAssertEqual(model.boundsMax, [10, 10, 10])

        writer.root.items += [.init(13), .init(14)]
        model = try load(writer)
        XCTAssertEqual(model.partCount, 3)

        // The type of an object made of components does not count, only theirs do.
        writer.root.objects.append(.init(id: 20, type: "support", content: .components([.init(1), .init(10)])))
        writer.root.items = [.init(20)]
        XCTAssertEqual(try load(writer).partCount, 1)
    }

    // MARK: - Normals and edges

    func testSmoothAndSharpEdges() throws {
        let sharp = try load(cube()).parts[0]
        XCTAssertEqual(sharp.edges.count, 12)
        XCTAssertTrue(sharp.edges.allSatisfy { $0.count == 2 && simd_distance($0[0], $0[1]) == 10 })
        // Every vertex once for each of its three faces.
        XCTAssertEqual(sharp.positions.count, 24)

        let segments = 24
        let model = try load(Writer(.cylinder(segments: segments)))
        let round = model.parts[0]
        XCTAssertEqual(round.edges.count, 2 * segments)
        XCTAssertTrue(round.edges.allSatisfy { $0[0].z == $0[1].z }, "only the two circles")
        // The rings belong to the side and to the ends, the centers only to the ends.
        XCTAssertEqual(round.positions.count, 4 * segments + 2)
        for (position, normal) in zip(round.positions, round.normals) {
            if abs(normal.z) > 0.5 {
                XCTAssertEqual(abs(normal.z), 1, accuracy: 1e-5)
            } else {
                XCTAssertEqual(normal.z, 0, accuracy: 1e-5)
                // Between the normals of the two faces next to it, 15 degrees apart.
                let outwards = simd_normalize(SIMD3(position.x, position.y, 0))
                XCTAssertGreaterThan(simd_dot(normal, outwards), 0.99)
            }
        }
        assertNormalsFaceOutwards(model)
    }

    func testCoarseCylinderHasSharpSides() throws {
        // 45 degrees between the faces.
        let part = try load(Writer(.cylinder(segments: 8))).parts[0]
        XCTAssertEqual(part.edges.count, 3 * 8)
    }

    func testOpenBoundaryIsAnEdge() throws {
        let square = Writer.Mesh(
            vertices: [[0, 0, 0], [10, 0, 0], [10, 10, 0], [0, 10, 0]], triangles: [[0, 1, 2], [0, 2, 3]])
        let part = try load(Writer(square)).parts[0]
        XCTAssertEqual(part.edges.count, 4)
        XCTAssertTrue(part.edges.allSatisfy { simd_distance($0[0], $0[1]) == 10 }, "not the diagonal")
        XCTAssertEqual(part.positions.count, 4)
    }

    /// Three faces at one edge: two of them continue each other, but which ones is not clear.
    func testEdgeOfThreeTrianglesIsSharp() throws {
        let fan = Writer.Mesh(
            vertices: [[0, 0, 0], [0, 0, 10], [10, 0, 0], [-10, 0, 0], [0, 10, 0]],
            triangles: [[0, 1, 2], [1, 0, 3], [0, 1, 4]])
        let part = try load(Writer(fan)).parts[0]
        XCTAssertEqual(part.edges.count, 7)
        XCTAssertEqual(part.positions.count, 9)
    }

    func testTooManyEdgesAreNotDrawn() throws {
        var writer = cube()
        writer.root.items = [.init(1), .init(1, transform: moved(20, 0, 0))]
        var options = MeshOptions.preview
        // 12 lines of two points for each cube.
        options.maxTriangles = 48
        XCTAssertEqual(try load(writer, options: options).parts.map(\.edges.count), [12, 12])
        options.maxTriangles = 47
        let model = try load(writer, options: options)
        XCTAssertEqual(model.parts.map(\.edges.count), [0, 0])
        XCTAssertEqual(model.triangleCount, 24)
    }

    // MARK: - Damaged meshes

    func testBadTrianglesAreSkipped() throws {
        var writer = cube()
        writer.editMesh {
            $0.vertices += [["nan", "0", "0"], ["1e39", "0", "0"], ["oops", "0", "0"], ["20", "20", "20"]]
            for corners in [[0, 1, 99], [0, 0, 1], [0, 1, 8], [0, 1, 9], [0, 1, 10], [-1, 0, 1]] {
                $0.triangles.append(.init(corners: corners))
            }
        }
        let model = try load(writer)
        XCTAssertEqual(model.triangleCount, 12)
        XCTAssertEqual(model.unreadPartCount, 0)
        // Vertices without triangles do not count either.
        XCTAssertEqual(model.boundsMax, [10, 10, 10])
        XCTAssertEqual(model.parts[0].edges.count, 12)
    }

    func testObjectWithoutGoodTrianglesCountsAsUnread() throws {
        var writer = cube()
        let flat = Writer.Mesh(vertices: [[0, 0, 0], [1, 0, 0], [2, 0, 0]], triangles: [[0, 1, 2]])
        writer.root.objects += [
            .init(id: 2, content: .mesh(flat)),
            .init(id: 3, content: .mesh(.init(vertices: [], triangles: []))),
        ]
        writer.root.items += [.init(2), .init(3)]
        let model = try load(writer)
        XCTAssertEqual(model.partCount, 1)
        XCTAssertEqual(model.unreadPartCount, 2)

        writer.root.items = [.init(2)]
        assertLoad(writer.build(), throws: .damaged)
    }

    // MARK: - Errors and the saved picture

    func testNotZipIsWrongFormat() throws {
        assertLoad(Data("ISO-10303-21;\nHEADER;\nENDSEC;\nEND-ISO-10303-21;\n".utf8), throws: .wrongFormat)
        // An archive of something else, even with a picture.
        var writer = cube()
        writer.rootPath = "word/document.xml"
        writer.thumbnail = Writer.picture()
        assertLoad(writer.build(), throws: .wrongFormat)
    }

    func testBrokenXmlIsDamagedOrShowsSavedPicture() throws {
        var writer = cube()
        writer.root.raw = String(cube().root.xml.dropLast(20))
        assertLoad(writer.build(), throws: .damaged)

        // Not a single PNG picture.
        for other in [Data([0x89, 0x50, 0x4E, 0x47, 1, 2, 3]), Writer.picture(.jpeg), Writer.picture(frames: 2)] {
            writer.thumbnail = other
            assertLoad(writer.build(), throws: .damaged)
        }

        writer.thumbnail = Writer.picture()
        let model = try load(writer)
        XCTAssertEqual(model.fallbackImage, writer.thumbnail)
        XCTAssertEqual(model.fallbackReason, .damaged)
        XCTAssertTrue(model.parts.isEmpty)
        XCTAssertEqual(model.partCount, 0)
        XCTAssertEqual(model.boundsMin, .zero)
        XCTAssertEqual(model.boundsMax, .zero)
    }

    func testTooManyTrianglesShowsSavedPictureOrTooLarge() throws {
        var writer = cube()
        var options = MeshOptions.preview
        // The hard limit is three times this. The cube has 12 triangles and 24 vertices with normals.
        options.maxTriangles = 8
        XCTAssertEqual(try load(writer, options: options).triangleCount, 12)
        for maxTriangles in [7, 3] {
            options.maxTriangles = maxTriangles
            assertLoad(writer.build(), options: options, throws: .tooLarge)
        }
        writer.thumbnail = Writer.picture()
        let model = try load(writer, options: options)
        XCTAssertTrue(model.parts.isEmpty)
        XCTAssertEqual(model.fallbackImage, writer.thumbnail)
        XCTAssertEqual(model.fallbackReason, .tooLarge)
    }

    /// The file has the triangles once, the model has them for every item.
    func testEveryOccurrenceCountsTowardsTheLimit() throws {
        var writer = cube()
        writer.root.items = (0..<4).map { .init(1, transform: moved(Double($0) * 20, 0, 0)) }
        var options = MeshOptions.preview
        options.maxTriangles = 32
        XCTAssertEqual(try load(writer, options: options).partCount, 4)
        options.maxTriangles = 15
        assertLoad(writer.build(), options: options, throws: .tooLarge)
    }

    func testTooManyPartsAreTooLarge() throws {
        var writer = cube()
        writer.root.items = Array(repeating: .init(1), count: 10_001)
        assertLoad(writer.build(), throws: .tooLarge)
    }

    func testEmptyBuildIsEmpty() throws {
        var writer = cube()
        writer.root.items = []
        assertLoad(writer.build(), throws: .empty)
        writer.plate = Writer.picture()
        let model = try load(writer)
        XCTAssertEqual(model.fallbackImage, writer.plate)
        XCTAssertEqual(model.fallbackReason, .empty)
        XCTAssertEqual(model.unreadPartCount, 0)
    }

    func testSavedPicturePrefersStandardThumbnail() throws {
        var writer = cube()
        writer.root.items = []
        writer.thumbnail = Writer.picture(gray: 1)
        writer.plate = Writer.picture(gray: 0.5)
        XCTAssertNotEqual(writer.thumbnail, writer.plate)
        XCTAssertEqual(try load(writer).fallbackImage, writer.thumbnail)
        // One that cannot be shown does not hide the other.
        writer.thumbnail = Data("not a picture".utf8)
        XCTAssertEqual(try load(writer).fallbackImage, writer.plate)
    }

    func testOtherErrors() throws {
        let data = cube().build()
        assertLoad(Data(), throws: .empty)
        var options = MeshOptions.preview
        options.maxFileBytes = Int64(data.count) - 1
        assertLoad(data, options: options, throws: .tooLarge)
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("missing.3mf")
        XCTAssertThrowsError(try ThreeMFReader().load(missing, options: .preview, isCancelled: { false })) {
            XCTAssertEqual($0 as? ModelError, .damaged)
        }
    }

    func testExternalEntityIsNotResolved() throws {
        let secret = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).txt")
        try Data("secret".utf8).write(to: secret)
        defer { try? FileManager.default.removeItem(at: secret) }
        var writer = cube()
        writer.root.application = "&file;"
        let xml = writer.root.xml
        writer.root.raw = xml.replacingOccurrences(
            of: "<model", with: "<!DOCTYPE model [<!ENTITY file SYSTEM \"\(secret.absoluteString)\">]>\n<model")
        assertLoad(writer.build(), throws: .damaged)
    }

    // MARK: - Source, cancellation, format

    func testSourceLineFromApplicationMetadata() throws {
        let long = String(repeating: "x", count: 100_000)
        for (application, expected) in [
            ("BambuStudio-01.10.02.76", "BambuStudio-01.10.02.76"), ("A &amp; B", "A & B"), (" A 1\nB", "A 1"),
            ("", nil), (long, String(long.prefix(80))),
        ] {
            var writer = cube()
            writer.root.application = application
            XCTAssertEqual(try load(writer).sourceLine, expected)
        }
    }

    func testCancellationStopsReading() throws {
        var writer = cube()
        writer.otherParts["3D/other.model"] = Writer(.cube()).root
        writer.root.items.append(.init(1, path: "/3D/other.model"))
        // A cancelled load must not end with the picture.
        writer.thumbnail = Writer.picture()

        let counter = Counter(limit: .max)
        _ = try load(writer, isCancelled: { counter.isReached() })
        let checks = counter.count
        XCTAssertGreaterThan(checks, 5)
        for limit in 0..<checks {
            let counter = Counter(limit: limit)
            XCTAssertThrowsError(try load(writer, isCancelled: { counter.isReached() }), "\(limit)") {
                XCTAssertEqual($0 as? ModelError, .cancelled, "\(limit)")
            }
            // Nothing goes on after the first positive answer.
            XCTAssertLessThanOrEqual(counter.count, limit + 1)
        }
    }

    func testFormat() {
        XCTAssertEqual(ModelFormat.threeMF.id, "3mf")
        XCTAssertEqual(ModelFormat.threeMF.displayName, "3MF (.3mf)")
        XCTAssertEqual(ModelFormat.threeMF.fileExtensions, ["3mf"])
        XCTAssertTrue(ModelFormat.threeMF.providesThumbnails)
        XCTAssertTrue(ModelFormat.threeMF.enabledByDefault)
    }

    // MARK: - Helpers

    /// Says yes after `limit` questions.
    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private let limit: Int
        private var asked = 0

        init(limit: Int) {
            self.limit = limit
        }

        var count: Int { lock.withLock { asked } }

        func isReached() -> Bool {
            lock.withLock {
                asked += 1
                return asked > limit
            }
        }
    }

    /// One cube with a side of 10.
    private func cube() -> Writer { Writer(.cube()) }

    private func moved(_ x: Double, _ y: Double, _ z: Double) -> [Double] {
        [1, 0, 0, 0, 1, 0, 0, 0, 1, x, y, z]
    }

    private func bounds(_ part: Part) -> (low: SIMD3<Float>, high: SIMD3<Float>) {
        var low = SIMD3(repeating: Float.infinity), high = -low
        for point in part.positions {
            low = simd_min(low, point)
            high = simd_max(high, point)
        }
        return (low, high)
    }

    /// The normals agree with the order of the corners, and all faces are turned away from the
    /// middle. Only for convex bodies.
    private func assertNormalsFaceOutwards(_ model: Model, line: UInt = #line) {
        for part in model.parts {
            XCTAssertEqual(part.normals.count, part.positions.count, line: line)
            // A body of several colors has several parts.
            let whole = model.partCount == 1
                ? (low: SIMD3<Float>(model.boundsMin), high: SIMD3<Float>(model.boundsMax)) : bounds(part)
            let center = (whole.low + whole.high) / 2
            for i in stride(from: 0, to: part.indices.count, by: 3) {
                let corners = part.indices[i..<i + 3].map { Int($0) }
                let (a, b, c) = (part.positions[corners[0]], part.positions[corners[1]], part.positions[corners[2]])
                let faceNormal = simd_cross(b - a, c - a)
                XCTAssertGreaterThan(simd_dot(faceNormal, a - center), 0, line: line)
                for corner in corners {
                    XCTAssertGreaterThan(simd_dot(faceNormal, part.normals[corner]), 0, line: line)
                    XCTAssertEqual(simd_length(part.normals[corner]), 1, accuracy: 1e-5, line: line)
                }
            }
        }
    }

    private func load(
        _ writer: Writer, options: MeshOptions = .preview, isCancelled: @Sendable () -> Bool = { false }
    ) throws -> Model {
        try load(writer.build(), options: options, isCancelled: isCancelled)
    }

    private func load(
        _ data: Data, options: MeshOptions = .preview, isCancelled: @Sendable () -> Bool = { false }
    ) throws -> Model {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).3mf")
        try data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        return try ThreeMFReader().load(url, options: options, isCancelled: isCancelled)
    }

    private func assertLoad(
        _ data: Data, options: MeshOptions = .preview, throws expected: ModelError, line: UInt = #line
    ) {
        XCTAssertThrowsError(try load(data, options: options), line: line) {
            XCTAssertEqual($0 as? ModelError, expected, line: line)
        }
    }
}
