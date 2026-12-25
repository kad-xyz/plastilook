import DxfFormat
import XCTest
@testable import DwgFormat

/// No conversion here may be abandoned: that would take memory from the other tests of the process.
final class DwgConverterTests: XCTestCase {
    private func fixture(_ name: String) throws -> Data {
        let folder = try XCTUnwrap(Bundle.module.url(forResource: "Fixtures", withExtension: nil))
        return try Data(contentsOf: folder.appendingPathComponent(name))
    }

    private func convert(
        _ data: Data, limits: DwgLimits = .preview, failsafe: Bool = false
    ) throws -> DwgConversion {
        try DwgConverter.dxf(from: data, limits: limits, failsafe: failsafe)
    }

    private func assertFails(
        _ data: Data, _ expected: DwgError, limits: DwgLimits = .preview,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        for failsafe in [false, true] {
            XCTAssertThrowsError(
                try convert(data, limits: limits, failsafe: failsafe), file: file, line: line
            ) {
                XCTAssertEqual($0 as? DwgError, expected, file: file, line: line)
            }
        }
    }

    // MARK: - Drawings

    func testEveryVersionIsConverted() throws {
        let folder = try XCTUnwrap(Bundle.module.url(forResource: "Fixtures", withExtension: nil))
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
            .filter { $0.hasSuffix(".dwg") }
        XCTAssertEqual(names.count, 18)
        for name in names.sorted() {
            let data = try fixture(name)
            XCTAssertTrue(DwgConverter.isDwg(data), name)
            for (limits, failsafe) in [(DwgLimits.preview, false), (.thumbnail, true)] {
                let conversion = try convert(data, limits: limits, failsafe: failsafe)
                XCTAssertGreaterThan(conversion.entities, 0, name)
                XCTAssertEqual(conversion.skippedRecords, 0, name)
                let result = try DxfParser.read(conversion.dxf, isCancelled: { false })
                XCTAssertFalse(result.drawing.modelSpace.isEmpty, name)
                XCTAssertFalse(result.isTruncated, name)
            }
        }
        XCTAssertEqual(DwgConverter.abandonedBytes, 0)
    }

    func testSliceGivesTheSameAsItsCopy() throws {
        let data = try fixture("drawing-AC1027.dwg")
        let slice = (Data(repeating: 0x41, count: 10) + data)[10...]
        XCTAssertEqual(slice.startIndex, 10)
        XCTAssertTrue(DwgConverter.isDwg(slice))
        let (ofSlice, ofCopy) = (try convert(slice), try convert(Data(slice)))
        XCTAssertEqual(ofSlice.dxf, ofCopy.dxf)
        XCTAssertEqual(ofSlice.entities, ofCopy.entities)
    }

    /// The bytes belong to the `Data`, and to what is cut from it.
    func testTextOutlivesTheConversion() throws {
        let data = try fixture("mesh-AC1015.dwg")
        var conversion: DwgConversion? = try convert(data)
        let expected = try Data(XCTUnwrap(conversion).dxf.map { $0 })
        let end = try XCTUnwrap(conversion).dxf.suffix(100)
        var changed = try XCTUnwrap(conversion).dxf
        conversion = nil
        XCTAssertEqual(Data(end), Data(expected.suffix(100)))
        changed.append(0x0A)
        XCTAssertEqual(changed, expected + [0x0A])
    }

    // MARK: - Errors

    func testOtherFilesHaveTheWrongFormat() throws {
        for data in [Data(), Data("AC1027".utf8), Data("Some text, longer than a header.".utf8),
                     try fixture("drawing.dxf")] {
            assertFails(data, .wrongFormat)
            XCTAssertNil(DwgConverter.preview(in: data))
        }
    }

    func testUnknownVersionIsNotSupported() throws {
        assertFails(Data("AC1035".utf8) + (try fixture("drawing-AC1027.dwg")).dropFirst(6), .unsupportedVersion)
    }

    func testHalfOfAFileIsDamaged() throws {
        let data = try fixture("drawing-AC1015.dwg")
        XCTAssertThrowsError(try convert(data.prefix(data.count / 2))) {
            XCTAssertEqual($0 as? DwgError, .damaged)
        }
    }

    /// A changed byte in the record of one of the two entities.
    func testLostRecordsAreCounted() throws {
        var data = try fixture("mesh-AC1015.dwg")
        data[691] ^= 0xFF
        XCTAssertThrowsError(try convert(data)) { XCTAssertEqual($0 as? DwgError, .damaged) }
        let conversion = try convert(data, failsafe: true)
        XCTAssertEqual(conversion.entities, 1)
        XCTAssertEqual(conversion.skippedRecords, 1)
    }

    func testStatusesHaveTheirErrors() {
        let errors = (0...6).map { DwgError(status: $0) }
        XCTAssertEqual(
            errors, [nil, .wrongFormat, .unsupportedVersion, .encrypted, .damaged, .tooLarge, .damaged])
        XCTAssertEqual(DwgError(status: -1), .damaged)
    }

    // MARK: - Limits

    func testEachLimitRefuses() throws {
        let (drawing, mesh) = (try fixture("drawing-AC1027.dwg"), try fixture("mesh-AC1027.dwg"))
        let cases: [(WritableKeyPath<DwgLimits, Int>, Int, Data)] = [
            (\.maxOutputBytes, 100, drawing),
            (\.maxDecompressedBytes, 100, drawing),
            (\.maxSectionBytes, 100, drawing),
            (\.maxMeshFaces, 3, mesh),
            (\.maxMeshFaceIndices, 11, mesh),
            // Too little to start, so nothing is abandoned.
            (\.maxMemoryBytes, 1_000_000, drawing),
            (\.maxMemoryBytes, -1, drawing),
        ]
        for (path, value, data) in cases {
            var limits = DwgLimits()
            limits[keyPath: path] = value
            assertFails(data, .tooLarge, limits: limits)
        }
        XCTAssertEqual(DwgConverter.abandonedBytes, 0)
    }

    func testReadyLimits() {
        XCTAssertEqual(
            values(.preview),
            [200_000_000, 64_000_000, 64_000_000, 1_000_000, 4_000_000, 500_000_000, 10_000])
        XCTAssertEqual(
            values(.thumbnail),
            [56_000_000, 28_000_000, 28_000_000, 1_000_000, 4_000_000, 215_000_000, 5_000])
        XCTAssertEqual(values(DwgLimits()), values(.preview))
    }

    /// For the bridge 0 means no limit.
    func testThereIsAlwaysATimeLimit() {
        var limits = DwgLimits()
        for (value, expected) in [(Int.min, UInt32(1)), (-1, 1), (0, 1), (1, 1), (5000, 5000), (.max, .max)] {
            limits.maxMilliseconds = value
            XCTAssertEqual(limits.bridgeMilliseconds, expected)
        }
    }

    private func values(_ limits: DwgLimits) -> [Int] {
        [limits.maxOutputBytes, limits.maxDecompressedBytes, limits.maxSectionBytes, limits.maxMeshFaces,
         limits.maxMeshFaceIndices, limits.maxMemoryBytes, limits.maxMilliseconds]
    }

    // MARK: - Saved picture and signature

    func testNoSavedPicture() throws {
        XCTAssertNil(DwgConverter.preview(in: try fixture("drawing-AC1027.dwg")))
    }

    func testSavedPicture() throws {
        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A] + (0..<100))
        var data = try fixture("drawing-AC1015.dwg")
        let address = data.count
        data.replaceSubrange(13..<17, with: littleEndian(address))
        data += [0x1F, 0x25, 0x6D, 0x07, 0xD4, 0x36, 0x28, 0x28, 0x9D, 0x57, 0xCA, 0x3F, 0x9D, 0x44, 0x10, 0x2B]
        // The size of the rest, then one picture: its kind (PNG), address and size.
        data += littleEndian(10 + png.count) + [1, 6] + littleEndian(address + 30) + littleEndian(png.count)
        data += png
        XCTAssertEqual(DwgConverter.preview(in: data), png)
        XCTAssertEqual(DwgConverter.preview(in: ([1, 2, 3] + data)[3...]), png)
    }

    private func littleEndian(_ value: Int) -> Data {
        withUnsafeBytes(of: UInt32(value).littleEndian) { Data($0) }
    }

    func testSignature() {
        for text in ["AC1009", "AC1032 and more", "AD1009", "AD1009 and more"] {
            XCTAssertTrue(DwgConverter.isDwg(Data(text.utf8)), text)
        }
        for text in ["", "AC102", "AC10xx", "AC1127", "ac1027", " AC1027", "AD1027", "AD100"] {
            XCTAssertFalse(DwgConverter.isDwg(Data(text.utf8)), text)
        }
    }

    // MARK: - One at a time

    func testConversionWaitsForItsTurnAndThePictureDoesNot() throws {
        let data = try fixture("mesh-AC1015.dwg")
        let isDone = expectation(description: "converted")
        let isEarly = expectation(description: "converted without its turn")
        isEarly.isInverted = true
        DwgConverter.turn.lock()
        Thread.detachNewThread {
            let conversion = try? DwgConverter.dxf(from: data, limits: .preview, failsafe: false)
            XCTAssertNotNil(conversion)
            isEarly.fulfill()
            isDone.fulfill()
        }
        XCTAssertNil(DwgConverter.preview(in: data))
        wait(for: [isEarly], timeout: 0.3)
        DwgConverter.turn.unlock()
        wait(for: [isDone], timeout: 10)
    }

    func testStartIsReportedAfterTheWait() throws {
        let data = try fixture("mesh-AC1015.dwg")
        let (started, isDone) = (expectation(description: "started"), expectation(description: "converted"))
        let isEarly = expectation(description: "started without its turn")
        isEarly.isInverted = true
        DwgConverter.turn.lock()
        Thread.detachNewThread {
            _ = try? DwgConverter.dxf(from: data, limits: .preview, failsafe: false, willStart: {
                isEarly.fulfill()
                started.fulfill()
            })
            isDone.fulfill()
        }
        wait(for: [isEarly], timeout: 0.3)
        DwgConverter.turn.unlock()
        wait(for: [started, isDone], timeout: 10, enforceOrder: true)
    }

    func testCancelledCallerDoesNotWait() throws {
        let data = try fixture("mesh-AC1015.dwg")
        DwgConverter.turn.lock()
        let start = ContinuousClock.now
        XCTAssertThrowsError(
            try DwgConverter.dxf(
                from: data, limits: .preview, failsafe: false,
                isCancelled: { ContinuousClock.now - start > .milliseconds(100) })
        ) {
            XCTAssertTrue($0 is CancellationError)
        }
        DwgConverter.turn.unlock()
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(5))
        // The turn was not taken.
        XCTAssertNoThrow(try convert(data))
    }

    /// Asked once before the wait and once after it.
    func testCancelledWhileTheTurnCame() throws {
        let data = try fixture("mesh-AC1015.dwg")
        var asked = 0
        XCTAssertThrowsError(
            try DwgConverter.dxf(from: data, limits: .preview, failsafe: false, isCancelled: {
                asked += 1
                return asked > 1
            })
        ) {
            XCTAssertTrue($0 is CancellationError)
        }
        XCTAssertEqual(asked, 2)
        // The turn was given back.
        XCTAssertNoThrow(try convert(data))
    }

    func testManyCallersAllGetTheirDrawing() throws {
        let data = try fixture("mesh-AC1015.dwg")
        let expected = try convert(data).dxf
        DispatchQueue.concurrentPerform(iterations: 40) { index in
            // A failure must give the turn back too.
            let input = index % 4 == 0 ? Data() : data
            let conversion = try? DwgConverter.dxf(from: input, limits: .preview, failsafe: false)
            XCTAssertEqual(conversion?.dxf, index % 4 == 0 ? nil : expected)
        }
    }

    // MARK: - Memory

    func testBuffersAreFreed() throws {
        let data = try fixture("mesh-AC1015.dwg")
        var textBytes = 0
        func convertMany(_ count: Int) throws {
            for _ in 0..<count {
                try autoreleasepool { textBytes += try convert(data).dxf.count }
            }
        }
        // What is taken once and kept.
        try convertMany(50)
        textBytes = 0
        let before = try footprintBytes()
        try convertMany(3000)
        let growth = try footprintBytes() - before
        // Otherwise a leak would not be seen.
        XCTAssertGreaterThan(textBytes, 40_000_000)
        XCTAssertLessThan(growth, 20_000_000)
        print("3000 conversions: \(textBytes) bytes of text, footprint grew by \(growth)")
    }

    private func footprintBytes() throws -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        XCTAssertEqual(status, KERN_SUCCESS)
        return Int(info.phys_footprint)
    }
}
