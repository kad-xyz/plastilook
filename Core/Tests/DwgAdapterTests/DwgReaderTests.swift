@testable import DwgAdapter
@testable import DwgFormat
import DxfAdapter
import Foundation
import ImageIO
import ModelCore
import UniformTypeIdentifiers
import XCTest

/// No conversion here may be abandoned: that would take memory from the other tests of the process.
final class DwgReaderTests: XCTestCase {
    // MARK: - Drawings

    /// The same as from the DXF that the fixture was made from.
    func testEveryVersionIsTheSameAsItsDxf() throws {
        let names = try FileManager.default.contentsOfDirectory(atPath: Self.fixtures.path)
            .filter { $0.hasSuffix(".dwg") }.sorted()
        XCTAssertEqual(names.count, 18)
        for name in names {
            let source = name.hasPrefix("mesh") ? "mesh.dxf" : "drawing.dxf"
            for options in [MeshOptions.preview, ModelFormat.dwg.thumbnailOptions] {
                let expected = try DxfReader().load(
                    Self.fixtures.appendingPathComponent(source), options: options, isCancelled: { false })
                let model = try DwgReader().load(
                    Self.fixtures.appendingPathComponent(name), options: options, isCancelled: { false })
                XCTAssertFalse(model.parts.isEmpty, name)
                // R12 has a face for each side of the mesh.
                XCTAssertEqual(model.partCount, name == "mesh-AC1009.dwg" ? 5 : expected.partCount, name)
                XCTAssertEqual(model.displayUnit, expected.displayUnit, name)
                XCTAssertEqual(model.unreadPartCount, expected.unreadPartCount, name)
                for axis in 0..<3 {
                    XCTAssertEqual(model.boundsMin[axis], expected.boundsMin[axis], accuracy: 1e-6, name)
                    XCTAssertEqual(model.boundsMax[axis], expected.boundsMax[axis], accuracy: 1e-6, name)
                }
                XCTAssertNil(model.fallbackReason, name)
            }
        }
    }

    func testSourceLineNamesTheFormatOfTheFile() throws {
        XCTAssertEqual(try load(fixture("drawing-AC1027.dwg")).sourceLine, "DWG AutoCAD 2013")
        XCTAssertEqual(try load(fixture("drawing-AC1015.dwg")).sourceLine, "DWG AutoCAD 2000")
        // The DXF of this one says R13.
        XCTAssertEqual(try load(fixture("mesh-AC1009.dwg")).sourceLine, "DWG AutoCAD R12")
        XCTAssertEqual(DwgReader.version(of: Data("AD1009 and more".utf8)), "AC1009")
    }

    // MARK: - Files that are no DWG

    func testOtherFiles() throws {
        let calls = Calls()
        assertLoad(Data(), calls.reader, throws: .empty)
        assertLoad(Data("A text that is longer than a header.".utf8), calls.reader, throws: .wrongFormat)
        assertLoad(Data("AC".utf8), calls.reader, throws: .wrongFormat)
        assertLoad(try fixture("drawing.dxf"), calls.reader, throws: .wrongFormat)
        // Before the size.
        assertLoad(try fixture("drawing.dxf"), calls.reader, options: Self.nothingFits, throws: .wrongFormat)
        XCTAssertEqual(calls.failsafe, [])
        assertLoad(Data("AC1027".utf8), throws: .wrongFormat)
        let missing = URL(fileURLWithPath: "/nonexistent/a.dwg")
        XCTAssertThrowsError(try DwgReader().load(missing, options: .preview, isCancelled: { false })) {
            XCTAssertEqual($0 as? ModelError, .damaged)
        }
    }

    // MARK: - Limits

    func testLargeFileIsNotConverted() throws {
        let calls = Calls()
        let data = try fixture("drawing-AC1015.dwg")
        assertLoad(data, calls.reader, options: Self.nothingFits, throws: .tooLarge)
        try assertPicture(load(withPicture(data), calls.reader, options: Self.nothingFits), .tooLarge)
        XCTAssertEqual(calls.failsafe, [])
    }

    /// The options of a preview allow more, for the other formats.
    func testOwnFileLimitWins() throws {
        XCTAssertGreaterThan(MeshOptions.preview.maxFileBytes, DwgReader.maxFileBytes)
        let calls = Calls()
        var data = withPicture(try fixture("drawing-AC1015.dwg"))
        data.append(Data(count: Int(DwgReader.maxFileBytes) - data.count))
        XCTAssertNotNil(try load(data, calls.reader).drawing)
        XCTAssertEqual(calls.failsafe, [false])
        data.append(0)
        try assertPicture(load(data, calls.reader), .tooLarge)
        XCTAssertEqual(calls.failsafe, [false])
        // The smaller one of the options wins too.
        try assertPicture(load(data.dropLast(), calls.reader, options: ModelFormat.dwg.thumbnailOptions), .tooLarge)
        XCTAssertEqual(calls.failsafe, [false])
    }

    func testLimitsDependOnTheOptions() {
        XCTAssertEqual(DwgReader.limits(for: .preview).maxMemoryBytes, DwgLimits.preview.maxMemoryBytes)
        XCTAssertEqual(
            DwgReader.limits(for: ModelFormat.dwg.thumbnailOptions).maxMemoryBytes, DwgLimits.thumbnail.maxMemoryBytes)
    }

    /// The failsafe mode would take as much.
    func testTooLargeDrawingIsNotTriedAgain() throws {
        let calls = Calls { _ in throw DwgError.tooLarge }
        let data = try fixture("drawing-AC1015.dwg")
        assertLoad(data, calls.reader, throws: .tooLarge)
        try assertPicture(load(withPicture(data), calls.reader), .tooLarge)
        XCTAssertEqual(calls.failsafe, [false, false])
    }

    /// Otherwise a drawing made to be slow would take the time twice.
    func testBothModesShareTheTime() throws {
        let data = try fixture("drawing-AC1015.dwg")
        let options = ModelFormat.dwg.thumbnailOptions
        let whole = DwgReader.limits(for: options).maxMilliseconds
        let quick = Calls { _ in
            Thread.sleep(forTimeInterval: 0.1)
            throw DwgError.damaged
        }
        assertLoad(data, quick.reader, options: options, throws: .damaged)
        XCTAssertEqual(quick.failsafe, [false, true])
        XCTAssertEqual(quick.milliseconds.first, whole)
        XCTAssertLessThanOrEqual(try XCTUnwrap(quick.milliseconds.last), whole - 100)

        // There is not enough left for a second one.
        let slow = Calls { _ in
            Thread.sleep(forTimeInterval: Double(whole) / 2000 + 0.1)
            throw DwgError.damaged
        }
        assertLoad(data, slow.reader, options: options, throws: .damaged)
        XCTAssertEqual(slow.failsafe, [false])
    }

    /// A drawing that can be read in part would be called damaged only because others were read before it.
    func testWaitForOthersIsNotCounted() throws {
        let options = ModelFormat.dwg.thumbnailOptions
        let whole = DwgReader.limits(for: options).maxMilliseconds
        let calls = Calls(waits: Double(whole) / 2000 + 0.1) { _ in throw DwgError.damaged }
        assertLoad(try fixture("drawing-AC1015.dwg"), calls.reader, options: options, throws: .damaged)
        XCTAssertEqual(calls.failsafe, [false, true])
        XCTAssertGreaterThan(try XCTUnwrap(calls.milliseconds.last), whole - 1000)
    }

    /// The text may take 200 MB, and rendering needs memory too.
    func testTextIsFreedBeforeTheDrawingIsRendered() throws {
        let log = FreeLog()
        let data = try fixture("drawing-AC1015.dwg")
        let calls = Calls { _ in
            let real = try DwgConverter.dxf(from: data, limits: .preview, failsafe: false)
            let copy = UnsafeMutableRawPointer.allocate(byteCount: real.dxf.count, alignment: 1)
            real.dxf.copyBytes(to: UnsafeMutableRawBufferPointer(start: copy, count: real.dxf.count))
            let text = Data(bytesNoCopy: copy, count: real.dxf.count, deallocator: .custom { pointer, _ in
                pointer.deallocate()
                log.free()
            })
            return DwgConversion(dxf: text, entities: real.entities, skippedRecords: 0)
        }
        XCTAssertNotNil(try load(data, calls.reader, isCancelled: { log.ask() }).drawing)
        // The parser asks first, the renderer last.
        XCTAssertTrue(log.wasAskedAfterFreeing)
    }

    // MARK: - Damage

    func testLostRecordsAreUnread() throws {
        var data = try fixture("mesh-AC1015.dwg")
        // One of the two entities. See `DwgConverterTests.testLostRecordsAreCounted`.
        data[691] ^= 0xFF
        let calls = Calls()
        let model = try load(data, calls.reader)
        XCTAssertEqual(calls.failsafe, [false, true])
        XCTAssertFalse(model.parts.isEmpty)
        XCTAssertEqual(model.unreadPartCount, 1)
    }

    /// What is lost is told. The end of some versions has nothing of the drawing.
    func testCutFileIsNeverAnEmptyDrawing() throws {
        func size(_ model: Model) -> [Int] {
            [model.partCount, model.triangleCount, model.parts.reduce(0) { $0 + $1.edges.joined().count }]
        }
        for name in ["mesh-AC1009", "drawing-AC1012", "drawing-AC1015", "drawing-AC1021", "drawing-AC1032"] {
            let data = try fixture(name + ".dwg")
            let whole = try load(data)
            for tenths in 1...9 {
                let cut = "\(name) \(tenths)"
                do {
                    let model = try load(data.prefix(data.count * tenths / 10))
                    XCTAssertFalse(model.parts.isEmpty, cut)
                    if model.unreadPartCount == 0 { XCTAssertEqual(size(model), size(whole), cut) }
                } catch {
                    XCTAssertEqual(error as? ModelError, .damaged, cut)
                }
            }
        }
    }

    func testNothingButLostRecordsIsDamaged() throws {
        let calls = Calls { _ in DwgConversion(dxf: Self.emptyDxf, entities: 0, skippedRecords: 3) }
        let data = try fixture("drawing-AC1015.dwg")
        assertLoad(data, calls.reader, throws: .damaged)
        try assertPicture(load(withPicture(data), calls.reader), .damaged)

        // Entities of sheets are not drawn, so there may still be nothing.
        let sheets = Calls { _ in DwgConversion(dxf: Self.emptyDxf, entities: 5, skippedRecords: 3) }
        assertLoad(data, sheets.reader, throws: .damaged)
        let empty = Calls { _ in DwgConversion(dxf: Self.emptyDxf, entities: 0, skippedRecords: 0) }
        assertLoad(data, empty.reader, throws: .empty)
        try assertPicture(load(withPicture(data), empty.reader), .empty)
    }

    func testDamagedTwice() throws {
        let calls = Calls { _ in throw DwgError.damaged }
        let data = try fixture("drawing-AC1015.dwg")
        assertLoad(data, calls.reader, throws: .damaged)
        XCTAssertEqual(calls.failsafe, [false, true])
        try assertPicture(load(withPicture(data), calls.reader), .damaged)
    }

    func testUnknownVersionAndPassword() throws {
        var data = try fixture("drawing-AC1015.dwg")
        let encrypted = Calls { _ in throw DwgError.encrypted }
        assertLoad(data, encrypted.reader, throws: .damaged)
        try assertPicture(load(withPicture(data), encrypted.reader), .damaged)
        XCTAssertEqual(encrypted.failsafe, [false, false])

        data.replaceSubrange(0..<6, with: "AC1099".utf8)
        assertLoad(data, throws: .damaged)
        try assertPicture(load(withPicture(data)), .damaged)
    }

    // MARK: - The saved picture

    /// The converter returns a whole BMP file: a second header would make it unreadable.
    func testPictureIsUsedAsItIs() throws {
        let data = try fixture("drawing-AC1015.dwg")
        let bitmap = try load(withPicture(data), options: Self.nothingFits)
        XCTAssertEqual(bitmap.fallbackImage, Self.bitmapFile)
        let png = try load(withPicture(data, Self.png, kind: 6), options: Self.nothingFits)
        XCTAssertEqual(png.fallbackImage, Self.png)
        XCTAssertNil(try load(withPicture(data)).fallbackImage)
    }

    func testUnusablePictureIsNone() throws {
        let data = try fixture("drawing-AC1015.dwg")
        for (picture, kind) in [
            (Data("not a picture".utf8), UInt8(6)), (Self.bitmap.prefix(20), 2), (Self.png, 3),
            // More than the converter returns.
            (Self.png + Data(count: 16 << 20), 6),
        ] {
            assertLoad(withPicture(data, Data(picture), kind: kind), options: Self.nothingFits, throws: .tooLarge)
        }
    }

    // MARK: - Cancellation

    func testCancellation() throws {
        let data = withPicture(try fixture("drawing-AC1015.dwg"))
        let calls = Calls()
        assertLoad(data, calls.reader, isCancelled: { true }, throws: .cancelled)
        XCTAssertEqual(calls.failsafe, [])

        // Cancelled during a conversion, whatever comes of it: neither the picture nor a second try.
        let outcomes: [Calls.Outcome] = [
            { _ in DwgConversion(dxf: Self.emptyDxf, entities: 0, skippedRecords: 1) },
            { _ in throw DwgError.damaged },
            { _ in throw DwgError.tooLarge },
            { _ in throw CancellationError() },
        ]
        for outcome in outcomes {
            let calls = Calls(outcome)
            assertLoad(data, calls.reader, isCancelled: { !calls.failsafe.isEmpty }, throws: .cancelled)
            XCTAssertEqual(calls.failsafe, [false])
        }
    }

    func testThumbnailTimeLimitContract() throws {
        var format = ModelFormat.dwg
        let url = try write(withPicture(fixture("drawing-AC1015.dwg")))
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertNotNil(try format.loadForThumbnail(url, isCancelled: { false }).drawing)
        format.thumbnailTimeLimit = 0
        try assertPicture(format.loadForThumbnail(url, isCancelled: { false }), .tooLarge)
    }

    func testFormat() {
        let format = ModelFormat.dwg
        XCTAssertEqual(format.id, "dwg")
        XCTAssertEqual(format.displayName, "DWG (.dwg)")
        XCTAssertEqual(format.fileExtensions, ["dwg"])
        XCTAssertEqual(format.contentTypes, [
            "local.plastilook.dwg", "com.autodesk.autocad.dwg", "com.autodesk.dwg",
            "ai.storyteller.cadcraft.dwg",
        ])
        XCTAssertTrue(format.providesThumbnails)
        XCTAssertTrue(format.enabledByDefault)
        XCTAssertEqual(format.thumbnailOptions.relativeDeflection, 0.0005)
        XCTAssertEqual(format.thumbnailOptions.maxFileBytes, 4 << 20)
        XCTAssertEqual(format.thumbnailOptions.detailFloor, 1.0 / 1024)
        XCTAssertEqual(format.thumbnailTimeLimit, 5)
    }

    // MARK: - Helpers

    /// Notes each conversion, and does the real one if there is no `outcome`.
    private final class Calls: @unchecked Sendable {
        typealias Outcome = @Sendable (_ failsafe: Bool) throws -> DwgConversion

        private let lock = NSLock()
        private var noted: [(failsafe: Bool, milliseconds: Int)] = []
        private let waits: TimeInterval
        private let outcome: Outcome?

        /// Each call `waits` seconds for its turn.
        init(waits: TimeInterval = 0, _ outcome: Outcome? = nil) {
            self.waits = waits
            self.outcome = outcome
        }

        /// The mode of each call.
        var failsafe: [Bool] { lock.withLock { noted.map(\.failsafe) } }
        /// The time limit of each call.
        var milliseconds: [Int] { lock.withLock { noted.map(\.milliseconds) } }

        var reader: DwgReader {
            var reader = DwgReader()
            let real = reader.convert
            reader.convert = { [self] data, limits, failsafe, isCancelled, willStart in
                lock.withLock { noted.append((failsafe, limits.maxMilliseconds)) }
                Thread.sleep(forTimeInterval: waits)
                guard let outcome else { return try real(data, limits, failsafe, isCancelled, willStart) }
                willStart()
                return try outcome(failsafe)
            }
            return reader
        }
    }

    /// Whether anybody asked for a cancellation after the text was freed.
    private final class FreeLog: @unchecked Sendable {
        private let lock = NSLock()
        private var isFreed = false
        private var isAsked = false

        var wasAskedAfterFreeing: Bool { lock.withLock { isAsked } }

        func free() { lock.withLock { isFreed = true } }

        func ask() -> Bool {
            lock.withLock { isAsked = isAsked || isFreed }
            return false
        }
    }

    static let fixtures = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("DwgFormatTests/Fixtures")

    private static let nothingFits = {
        var options = MeshOptions.preview
        options.maxFileBytes = 0
        return options
    }()

    private static let emptyDxf = Data("0\nSECTION\n2\nENTITIES\n0\nENDSEC\n0\nEOF\n".utf8)

    /// 2 × 2 pixels of 24 bits, without the header of a file, as DWG has it.
    private static let bitmap: Data = {
        var data = Data()
        for value in [40, 2, 2] { data += littleEndian(value) }
        data += [1, 0, 24, 0]
        return data + Data(count: 24) + Data(repeating: 0x80, count: 16)
    }()

    private static let bitmapFile =
        Data("BM".utf8) + littleEndian(14 + bitmap.count) + Data(count: 4) + littleEndian(54) + bitmap

    /// 2 × 2 pixels.
    private static let png: Data = {
        let context = CGContext(
            data: nil, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        let data = NSMutableData()
        let file = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(file, context.makeImage()!, nil)
        CGImageDestinationFinalize(file)
        return data as Data
    }()

    private static func littleEndian(_ value: Int) -> Data {
        withUnsafeBytes(of: UInt32(value).littleEndian) { Data($0) }
    }

    /// The drawing with a saved picture at the end. `kind` is 2 for a bitmap, 3 for WMF, 6 for PNG.
    private func withPicture(_ drawing: Data, _ picture: Data = bitmap, kind: UInt8 = 2) -> Data {
        var data = drawing
        let address = data.count
        data.replaceSubrange(13..<17, with: Self.littleEndian(address))
        data += [0x1F, 0x25, 0x6D, 0x07, 0xD4, 0x36, 0x28, 0x28, 0x9D, 0x57, 0xCA, 0x3F, 0x9D, 0x44, 0x10, 0x2B]
        data += Self.littleEndian(10 + picture.count) + [1, kind]
        data += Self.littleEndian(address + 30) + Self.littleEndian(picture.count)
        return data + picture
    }

    private func fixture(_ name: String) throws -> Data {
        try Data(contentsOf: Self.fixtures.appendingPathComponent(name))
    }

    private func write(_ data: Data) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).dwg")
        try data.write(to: url)
        return url
    }

    private func load(
        _ data: Data, _ reader: DwgReader = DwgReader(), options: MeshOptions = .preview,
        isCancelled: @Sendable () -> Bool = { false }
    ) throws -> Model {
        let url = try write(data)
        defer { try? FileManager.default.removeItem(at: url) }
        return try reader.load(url, options: options, isCancelled: isCancelled)
    }

    private func assertLoad(
        _ data: Data, _ reader: DwgReader = DwgReader(), options: MeshOptions = .preview,
        isCancelled: @Sendable () -> Bool = { false }, throws expected: ModelError, line: UInt = #line
    ) {
        XCTAssertThrowsError(try load(data, reader, options: options, isCancelled: isCancelled), line: line) {
            XCTAssertEqual($0 as? ModelError, expected, line: line)
        }
    }

    private func assertPicture(_ model: Model, _ reason: FallbackReason, line: UInt = #line) throws {
        XCTAssertTrue(model.parts.isEmpty, line: line)
        XCTAssertEqual(model.fallbackReason, reason, line: line)
        let image = try XCTUnwrap(SavedPicture.image(XCTUnwrap(model.fallbackImage), maxSide: 100), line: line)
        XCTAssertEqual([image.width, image.height], [2, 2], line: line)
    }
}
