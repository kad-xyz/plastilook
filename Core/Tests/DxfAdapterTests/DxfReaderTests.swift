import DrawingModel
import DrawingRender
@testable import DxfAdapter
import DxfFormat
import Foundation
import ModelCore
import XCTest

/// `DxfText.swift` is a link to the file in `DxfFormatTests`.
final class DxfReaderTests: XCTestCase {
    /// The two modules do not know each other.
    func testLimitsAgree() {
        XCTAssertEqual(DxfLimits().maxTrianglesPerMesh, DrawingRenderLimits().maxTriangles)
        XCTAssertEqual(DxfLimits().maxTextBytesPerEntity, DrawingRenderLimits().maxTextBytes)
    }

    /// Whatever the renderer can draw of one kind can be read.
    func testKeptBytesAreEnoughForTheRenderer() {
        let vertex = MemoryLayout<PolylineVertex>.stride, renderer = DrawingRenderLimits()
        XCTAssertEqual(vertex, 48)
        let preview = DxfReader.limits(for: .preview)
        let thumbnail = DxfReader.limits(for: ModelFormat.dxf.thumbnailOptions)
        XCTAssertGreaterThanOrEqual(preview.maxKeptBytes, renderer.maxLineVertices * vertex)
        XCTAssertGreaterThanOrEqual(thumbnail.maxKeptBytes, renderer.maxLineVertices / 2 * vertex)
        XCTAssertLessThanOrEqual(preview.maxKeptBytes, 200_000_000)
        XCTAssertLessThanOrEqual(thumbnail.maxKeptBytes, 100_000_000)
        // A triangle of a mesh, and a line with the entity it is.
        XCTAssertGreaterThanOrEqual(preview.maxKeptBytes, renderer.maxTriangles * 90)
        XCTAssertGreaterThanOrEqual(preview.maxKeptBytes, preview.maxEntities * (MemoryLayout<Entity>.stride + 80))
    }

    // MARK: - Drawings

    func testLineDrawing() throws {
        let model = try load(dxf(Self.drawing(Self.triangle)))
        XCTAssertEqual(model.drawing, DrawingInfo(objectCount: 3, layerCount: 1, isFlat: true))
        let size = model.boundsMax - model.boundsMin
        XCTAssertEqual(size.x, 40, accuracy: 1e-9)
        XCTAssertEqual(size.y, 30, accuracy: 1e-9)
        XCTAssertEqual(size.z, 0, accuracy: 1e-9)
        XCTAssertFalse(model.parts.isEmpty)
        XCTAssertEqual(model.unreadPartCount, 0)
        XCTAssertEqual(model.displayUnit, .millimeter)
        XCTAssertEqual(model.sourceLine, "DXF AutoCAD 2013")
        XCTAssertNil(model.fallbackReason)
        XCTAssertNil(model.fallbackImage)
    }

    func testBinaryDxf() throws {
        let line: [(Int, DxfTestValue)] = [
            (0, .text("LINE")), (8, .text("0")),
            (10, .real(0)), (20, .real(0)), (30, .real(0)), (11, .real(40)), (21, .real(30)), (31, .real(0)),
        ]
        let entities = [(0, .text("SECTION")), (2, .text("ENTITIES"))] + line + [(0, .text("ENDSEC"))]
        let model = try load(binaryDxf(entities + [(0, .text("EOF"))]))
        XCTAssertEqual(model.drawing?.objectCount, 1)
        XCTAssertEqual(model.boundsMax.x - model.boundsMin.x, 40, accuracy: 1e-9)

        // The picture is found in such a file too.
        let picture: [(Int, DxfTestValue)] = [
            (0, .text("SECTION")), (2, .text("THUMBNAILIMAGE")), (90, .int32(Int32(Self.dib.count))),
            (310, .chunk(Self.dib)), (0, .text("ENDSEC")), (0, .text("EOF")),
        ]
        try assertPicture(load(binaryDxf(entities + picture), options: Self.nothingFits), .tooLarge)
    }

    func testTruncatedFileShowsWhatWasRead() throws {
        // Cut in the last line, before its end point.
        let whole = Self.drawing(Self.triangle)
        let cut = Array(whole.dropLast(5))
        let model = try load(dxf(cut))
        XCTAssertEqual(model.drawing?.objectCount, 2)
        XCTAssertEqual(model.unreadPartCount, 1)
        XCTAssertNil(model.fallbackReason)
    }

    // MARK: - Errors and the saved picture

    func testNotDxf() {
        assertLoad(Data("not a drawing".utf8), throws: .wrongFormat)
        assertLoad(Data([0x89, 0x50, 0x4E, 0x47, 0, 1, 2, 3]), throws: .wrongFormat)
    }

    func testOtherErrors() {
        assertLoad(Data(), throws: .empty)
        // Pairs, but no section.
        assertLoad(dxf([(0, "LINE"), (8, "0")]), throws: .damaged)
        let missing = URL(fileURLWithPath: "/nonexistent/a.dxf")
        XCTAssertThrowsError(try DxfReader().load(missing, options: .preview, isCancelled: { false })) {
            XCTAssertEqual($0 as? ModelError, .damaged)
        }
    }

    func testTooLargeWithPicture() throws {
        try assertPicture(load(dxf(Self.drawing(Self.triangle, picture: Self.dib)), options: Self.nothingFits), .tooLarge)
    }

    func testTooLargeWithoutPicture() {
        assertLoad(dxf(Self.drawing(Self.triangle)), options: Self.nothingFits, throws: .tooLarge)
        // Not a picture.
        let other = Self.drawing(Self.triangle, picture: Data(repeating: 7, count: 60))
        assertLoad(dxf(other), options: Self.nothingFits, throws: .tooLarge)
    }

    /// Only the end of such a file is looked at.
    func testPictureOfAFileOfManyMegabytes() throws {
        let padding = [(999, String(repeating: "x", count: 20_000_000))]
        let drawing = Self.drawing(Self.triangle, picture: Self.dib)
        try assertPicture(load(dxf(padding + drawing), options: Self.nothingFits), .tooLarge)
        // Too far from the end.
        assertLoad(dxf(drawing.dropLast() + padding), options: Self.nothingFits, throws: .tooLarge)
    }

    /// The picture is looked for only when the drawing cannot be drawn.
    func testTooManyLinesWithPicture() throws {
        let rays = (0..<3).flatMap { [(0, "RAY"), (10, "\($0)"), (20, "0"), (11, "1"), (21, "1")] }
        XCTAssertNil(try load(dxf(Self.drawing(rays, picture: Self.dib))).fallbackImage)
        let few = MeshOptions(relativeDeflection: 0.001, maxTriangles: 0, maxFileBytes: 1 << 20)
        let face = [(0, "SOLID"), (10, "0"), (20, "0"), (11, "1"), (21, "0"), (12, "0"), (22, "1")]
        try assertPicture(load(dxf(Self.drawing(face, picture: Self.dib)), options: few), .tooLarge)
    }

    func testEmptyDrawingWithPicture() throws {
        assertLoad(dxf(Self.drawing([])), throws: .empty)
        try assertPicture(load(dxf(Self.drawing([], picture: Self.dib))), .empty)
    }

    func testOnlyPaperSpace() throws {
        let sheet = (0..<5).flatMap { Self.line((Double($0), 0), (9, 9), extra: [(67, "1")]) }
        assertLoad(dxf(Self.drawing(sheet)), throws: .empty)
        try assertPicture(load(dxf(Self.drawing(sheet, picture: Self.dib))), .empty)
    }

    /// There is something in the file, so it must not be called empty.
    func testNothingReadableIsDamaged() throws {
        let solid = [(0, "3DSOLID"), (8, "0")]
        assertLoad(dxf(Self.drawing(solid)), throws: .damaged)
        try assertPicture(load(dxf(Self.drawing(solid, picture: Self.dib))), .damaged)

        let block = [(0, "SECTION"), (2, "BLOCKS"), (0, "BLOCK"), (2, "A")] + solid + [(0, "ENDBLK"), (0, "ENDSEC")]
        let insert = [(0, "SECTION"), (2, "ENTITIES"), (0, "INSERT"), (2, "A"), (0, "ENDSEC"), (0, "EOF")]
        assertLoad(dxf(block + insert), throws: .damaged)
    }

    func testDibWithPaletteOrMasks() throws {
        // 2 × 2 pixels of one bit: two colors in the palette, rows of four bytes.
        let palette = Self.dibHeader(bits: 1) + Data([0, 0, 0, 0, 255, 255, 255, 0]) + Data(count: 8)
        // 16 bits with three masks after the header.
        var masks = Self.dibHeader(bits: 16, compression: 3)
        for mask: UInt32 in [0xF800, 0x07E0, 0x001F] { withUnsafeBytes(of: mask.littleEndian) { masks.append(contentsOf: $0) } }
        masks.append(Data(count: 8))
        for dib in [palette, masks] {
            try assertPicture(load(dxf(Self.drawing([], picture: dib))), .empty)
        }
    }

    func testBrokenDibIsNoPicture() {
        var hugeHeader = Self.dib
        hugeHeader.replaceSubrange(0..<4, with: [0xFF, 0xFF, 0xFF, 0xFF])
        var hugePalette = Self.dib
        hugePalette.replaceSubrange(32..<36, with: [0xFF, 0xFF, 0xFF, 0xFF])
        for dib in [hugeHeader, hugePalette, Self.dib.prefix(3), Self.dib.prefix(20), Self.dib.prefix(40)] {
            assertLoad(dxf(Self.drawing([], picture: Data(dib))), throws: .empty)
        }
    }

    // MARK: - Cancellation and the time limit

    func testCancellation() {
        // A cancelled load must not end with the picture.
        let data = dxf(Self.drawing(Self.triangle, picture: Self.dib))
        assertLoad(data, isCancelled: { true }, throws: .cancelled)
        let many = dxf(Self.drawing((0..<5000).flatMap { Self.line((0, 0), (Double($0), 1)) }, picture: Self.dib))
        let counter = Counter(limit: 3)
        assertLoad(many, isCancelled: { counter.isReached() }, throws: .cancelled)
    }

    /// A thumbnail that takes too long is the saved picture, if there is one.
    func testThumbnailTimeLimitContract() throws {
        var format = ModelFormat.dxf
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).dxf")
        defer { try? FileManager.default.removeItem(at: url) }
        try dxf(Self.drawing(Self.triangle, picture: Self.dib)).write(to: url)
        XCTAssertEqual(try format.loadForThumbnail(url, isCancelled: { false }).drawing?.objectCount, 3)
        format.thumbnailTimeLimit = 0
        try assertPicture(format.loadForThumbnail(url, isCancelled: { false }), .tooLarge)

        // Nobody waits for the picture any more.
        XCTAssertThrowsError(try format.loadForThumbnail(url, isCancelled: { true })) {
            XCTAssertEqual($0 as? ModelError, .cancelled)
        }
        try dxf(Self.drawing(Self.triangle)).write(to: url)
        XCTAssertThrowsError(try format.loadForThumbnail(url, isCancelled: { false })) {
            XCTAssertEqual($0 as? ModelError, .tooLarge)
        }
    }

    func testFormat() {
        let format = ModelFormat.dxf
        XCTAssertEqual(format.id, "dxf")
        XCTAssertEqual(format.displayName, "DXF (.dxf)")
        XCTAssertEqual(format.shortName, "DXF")
        XCTAssertEqual(format.fileExtensions, ["dxf"])
        XCTAssertTrue(format.providesThumbnails)
        XCTAssertTrue(format.enabledByDefault)
        XCTAssertEqual(format.thumbnailOptions.maxTriangles, MeshOptions.thumbnail.maxTriangles)
        XCTAssertEqual(format.thumbnailOptions.maxFileBytes, 40 << 20)
        XCTAssertEqual(format.thumbnailOptions.detailFloor, 1.0 / 1024)
        XCTAssertEqual(format.thumbnailTimeLimit, 5)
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

        func isReached() -> Bool {
            lock.withLock {
                asked += 1
                return asked > limit
            }
        }
    }

    private static let nothingFits = {
        var options = MeshOptions.preview
        options.maxFileBytes = 0
        return options
    }()

    /// 40 by 30.
    private static let triangle = line((10, 10), (50, 10)) + line((50, 10), (50, 40)) + line((50, 40), (10, 10))

    /// 2 × 2 pixels of 24 bits, without the header of a file, as DXF has it.
    private static let dib = dibHeader(bits: 24) + Data(repeating: 0x80, count: 16)

    private static func dibHeader(bits: UInt16, compression: UInt32 = 0) -> Data {
        var data = Data()
        func append(_ value: some FixedWidthInteger) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        for value: UInt32 in [40, 2, 2] { append(value) }
        append(UInt16(1))
        append(bits)
        for value: UInt32 in [compression, 0, 0, 0, 0, 0] { append(value) }
        return data
    }

    private static func line(
        _ from: (Double, Double), _ to: (Double, Double), extra: [(Int, String)] = []
    ) -> [(Int, String)] {
        [(0, "LINE"), (8, "0")] + extra
            + [(10, "\(from.0)"), (20, "\(from.1)"), (30, "0.0"), (11, "\(to.0)"), (21, "\(to.1)"), (31, "0.0")]
    }

    /// A drawing in millimeters.
    private static func drawing(_ entities: [(Int, String)], picture: Data? = nil) -> [(Int, String)] {
        var pairs = [
            (0, "SECTION"), (2, "HEADER"), (9, "$ACADVER"), (1, "AC1027"), (9, "$INSUNITS"), (70, "4"),
            (0, "ENDSEC"), (0, "SECTION"), (2, "ENTITIES"),
        ]
        pairs += entities + [(0, "ENDSEC")]
        if let picture {
            pairs += [(0, "SECTION"), (2, "THUMBNAILIMAGE"), (90, "\(picture.count)")]
            pairs.append((310, picture.map { String(format: "%02X", $0) }.joined()))
            pairs.append((0, "ENDSEC"))
        }
        return pairs + [(0, "EOF")]
    }

    private func assertPicture(_ model: Model, _ reason: FallbackReason, line: UInt = #line) throws {
        XCTAssertTrue(model.parts.isEmpty, line: line)
        XCTAssertNil(model.drawing, line: line)
        XCTAssertEqual(model.fallbackReason, reason, line: line)
        let picture = try XCTUnwrap(model.fallbackImage, line: line)
        XCTAssertTrue(SavedPicture.isUsable(picture), line: line)
        let image = try XCTUnwrap(SavedPicture.image(picture, maxSide: 100), line: line)
        XCTAssertEqual(image.width, 2, line: line)
        XCTAssertEqual(image.height, 2, line: line)
    }

    private func load(
        _ data: Data, options: MeshOptions = .preview, isCancelled: @Sendable () -> Bool = { false }
    ) throws -> Model {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).dxf")
        try data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        return try DxfReader().load(url, options: options, isCancelled: isCancelled)
    }

    private func assertLoad(
        _ data: Data, options: MeshOptions = .preview, isCancelled: @Sendable () -> Bool = { false },
        throws expected: ModelError, line: UInt = #line
    ) {
        XCTAssertThrowsError(try load(data, options: options, isCancelled: isCancelled), line: line) {
            XCTAssertEqual($0 as? ModelError, expected, line: line)
        }
    }
}
