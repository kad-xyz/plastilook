import XCTest
@testable import ThreeMFFormat

final class ZipArchiveTests: XCTestCase {
    private let text = Data("hello hello hello hello hello".utf8)

    // MARK: Reading

    func testCrcOfKnownValue() {
        XCTAssertEqual(Crc32.checksum(Data("123456789".utf8)), 0xCBF4_3926)
        XCTAssertEqual(Crc32.checksum(Data()), 0)
    }

    func testReadsStoredAndDeflatedEntries() throws {
        // Several blocks of deflate, and more than one step of the decoder.
        let long = Data((0..<300_000).map { UInt8(truncatingIfNeeded: $0 &* $0 >> 7) })
        var archive = try ZipArchive(data: ZipWriter()
            .add(name: "stored.txt", data: text, method: .stored)
            .add(name: "dir/deflated.txt", data: text)
            .add(name: "long.bin", data: long)
            .add(name: "empty stored", data: Data(), method: .stored)
            .add(name: "empty deflated", data: Data())
            .build())

        XCTAssertEqual(
            archive.entryNames, ["stored.txt", "dir/deflated.txt", "long.bin", "empty stored", "empty deflated"])
        XCTAssertEqual(try archive.read("stored.txt"), text)
        XCTAssertEqual(try archive.read("dir/deflated.txt"), text)
        XCTAssertEqual(try archive.read("long.bin"), long)
        XCTAssertEqual(try archive.read("empty stored"), Data())
        XCTAssertEqual(try archive.read("empty deflated"), Data())
    }

    func testReadsDataThatDoesNotStartAtZero() throws {
        let slice = (Data(count: 7) + twoEntries()).dropFirst(7)
        XCTAssertEqual(slice.startIndex, 7)
        var archive = try ZipArchive(data: slice)
        XCTAssertEqual(try archive.read("a"), text)
        XCTAssertEqual(try archive.read("b"), text)
    }

    func testLocalHeaderHasAnExtraFieldOfItsOwn() throws {
        var archive = try ZipArchive(data: ZipWriter()
            .add(name: "a", data: text, overrides: .init(localExtra: Data(count: 9)))
            .build())
        XCTAssertEqual(try archive.read("a"), text)
    }

    func testCommentIsIgnored() throws {
        // With the signature of the end record inside, far enough from the end to be tried.
        let comment = Data([0x50, 0x4B, 0x05, 0x06]) + Data(repeating: 0xFF, count: 60_000)
        var archive = try ZipArchive(data: ZipWriter(comment: comment).add(name: "a", data: text).build())
        XCTAssertEqual(try archive.read("a"), text)
    }

    // MARK: Names

    func testNameLookupIgnoresCaseAndLeadingSlash() throws {
        var archive = try ZipArchive(data: ZipWriter()
            .add(name: "/3D/Model.model", data: text)
            .add(name: "Meta\\Image.png", data: text)
            .build())
        XCTAssertEqual(archive.entryNames, ["3D/Model.model", "Meta/Image.png"])
        XCTAssertTrue(archive.contains("3d/MODEL.model"))
        XCTAssertTrue(archive.contains("/3D/Model.model"))
        XCTAssertEqual(try archive.read("/3d/model.MODEL"), text)
        XCTAssertEqual(try archive.read("meta/image.png"), text)
        XCTAssertFalse(archive.contains("Model.model"))
        XCTAssertThrowsError(try archive.read("other")) { XCTAssertEqual($0 as? ZipError, .missing("other")) }
    }

    func testFirstOfDuplicateNamesWinsAndFoldersAreLeftOut() throws {
        var archive = try ZipArchive(data: ZipWriter()
            .add(name: "dir/", data: Data(), method: .stored)
            .add(name: "dir/a", data: text)
            .add(name: "DIR/A", data: Data("other".utf8))
            .build())
        XCTAssertEqual(archive.entryNames, ["dir/a"])
        XCTAssertFalse(archive.contains("dir/"))
        XCTAssertEqual(try archive.read("DIR/A"), text)
    }

    func testNameThatIsNotUTF8() throws {
        let archive = try ZipArchive(data: ZipWriter()
            .add(name: "", data: text, overrides: .init(name: [0x61, 0xE9], flags: 0))
            .add(name: "деталь", data: text, overrides: .init(flags: 0))
            .build())
        XCTAssertEqual(archive.entryNames, ["a\u{E9}", "деталь"])
    }

    func testVeryLongNameIsLeftOut() throws {
        let longest = String(repeating: "a", count: 4096)
        let archive = try ZipArchive(data: ZipWriter()
            .add(name: longest, data: text)
            .add(name: longest + "a", data: text)
            .add(name: "b", data: text)
            .build())
        XCTAssertEqual(archive.entryNames, [longest, "b"])
    }

    func testPathTraversalNameIsRejected() throws {
        // The last but one: a combining mark sticks to the separator.
        let names = [
            "../a", "/../a", "a/../../b", "a\\..\\b", "a/..", "..", "//a", "", "/", "..\u{2F}\u{301}a", "a\0b",
        ]
        var writer = ZipWriter()
        for name in names { writer = writer.add(name: name, data: text) }
        var archive = try ZipArchive(data: writer.add(name: "a..b/...", data: text).build())
        XCTAssertEqual(archive.entryNames, ["a..b/..."])
        for name in names {
            XCTAssertFalse(archive.contains(name), name)
            XCTAssertThrowsError(try archive.read(name), name) { XCTAssertEqual($0 as? ZipError, .missing(name)) }
        }
    }

    // MARK: Broken archives

    func testNotZip() {
        let archive = twoEntries()
        for data in [Data(), Data("PK".utf8), Data(count: 100_000), archive.dropLast(), archive.prefix(40)] {
            XCTAssertThrowsError(try ZipArchive(data: data)) { XCTAssertEqual($0 as? ZipError, .notZip) }
        }
    }

    func testTruncatedCentralDirectory() {
        // Ten bytes are missing right before the end record.
        let whole = twoEntries()
        assertCorrupt(try ZipArchive(data: whole.prefix(whole.count - 32) + whole.suffix(22)))
        // The directory ends before all the declared entries, or goes on after them.
        for count in [UInt16(1), 3] {
            assertCorrupt(try ZipArchive(data: twoEntries(ZipWriter(entryCount: count))))
        }
        // An entry is cut short, or is not an entry.
        for bytes in [Data([0x50, 0x4B, 0x01, 0x02]), Data(count: 46)] {
            assertCorrupt(try ZipArchive(data: ZipWriter()
                .add(name: "a", data: text, overrides: .init(directoryEntry: bytes))
                .build()))
        }
        // The name is longer than what is left.
        var entry = Data([0x50, 0x4B, 0x01, 0x02]) + Data(count: 42)
        entry[28] = 200
        assertCorrupt(try ZipArchive(data: ZipWriter()
            .add(name: "a", data: text, overrides: .init(directoryEntry: entry))
            .build()))
    }

    func testEntryOffsetOutsideFile() throws {
        // Past the end, just before it, and inside but not at a local header.
        let size = UInt32(dataWithGoodEntry(.init(), data: text, method: .deflated).count)
        for offset in [0xFFFF_FFFE, size, size - 4, 1] as [UInt32] {
            try assertCorruptEntry(.init(headerOffset: offset), offset == 1 ? "bad local header" : "entry outside the file")
        }
        // The header is fine, but the content goes past the end.
        try assertCorruptEntry(.init(compressedSize: 0xFFFF_FFFE), "entry outside the file")
        try assertCorruptEntry(.init(compressedSize: size), "entry outside the file")
    }

    func testInflatedSizeLargerThanDeclared() throws {
        let bomb = Data(count: 1024 * 1024)
        for size in [0, 1, 100, UInt32(bomb.count - 1)] {
            // The checksum of what fits is right, so only the size gives the entry away.
            let crc = Crc32.checksum(bomb.prefix(Int(size)))
            // One byte too many still fits into the spare one, and the stream ends there.
            let reason = Int(size) == bomb.count - 1 ? "entry size differs from declared" : "entry larger than declared"
            try assertCorruptEntry(.init(crc: crc, size: size), reason, data: bomb)
        }
    }

    /// Deflate cannot pack anything that well, so nothing is allocated for it.
    func testSizeThatDeflateCannotReachIsRefused() throws {
        // The compressed size is overridden too, to know the limit.
        try assertCorruptEntry(
            .init(compressedSize: 5, size: 5 * 1032 + 1033), "size too large for the compressed data")
        try assertCorruptEntry(.init(compressedSize: 5, size: 5 * 1032 + 1032), "bad deflate stream")
        // The best real ratio passes.
        let zeros = Data(count: 32 * 1024 * 1024)
        var archive = try ZipArchive(data: ZipWriter().add(name: "a", data: zeros).build())
        XCTAssertEqual(try archive.read("a"), zeros)
    }

    func testSizeSmallerThanDeclared() throws {
        let size = UInt32(text.count + 1)
        try assertCorruptEntry(.init(size: size), "entry size differs from declared")
        try assertCorruptEntry(.init(size: size), "sizes of a stored entry differ", method: .stored)
        // The stream is cut short.
        try assertCorruptEntry(.init(compressedSize: 5), "bad deflate stream")
        try assertCorruptEntry(.init(compressedSize: 0), "bad deflate stream")
    }

    func testCrcMismatch() throws {
        try assertCorruptEntry(.init(crc: 1), "checksum mismatch")
        try assertCorruptEntry(.init(crc: 1), "checksum mismatch", method: .stored)
    }

    // MARK: Limits

    func testDeclaredSizeAboveLimitIsRefusedBeforeAllocating() throws {
        // If the limit were checked after unpacking, the error would be another one: the content
        // is far smaller than declared.
        var archive = try ZipArchive(data: ZipWriter()
            .add(name: "a", data: text, overrides: .init(size: 0xFFFF_FFFE))
            .build())
        assertLimitExceeded(try archive.read("a"))

        let limits = ZipLimits(maxEntryBytes: text.count - 1)
        archive = try ZipArchive(data: twoEntries(), limits: limits)
        assertLimitExceeded(try archive.read("a"))
        assertLimitExceeded(try archive.read("b"))
    }

    func testTotalBudgetAcrossEntries() throws {
        var archive = try ZipArchive(data: twoEntries(), limits: ZipLimits(maxTotalBytes: 2 * text.count))
        XCTAssertEqual(try archive.read("a"), text)
        XCTAssertEqual(try archive.read("b"), text)
        assertLimitExceeded(try archive.read("a"))

        archive = try ZipArchive(data: twoEntries(), limits: ZipLimits(maxTotalBytes: 2 * text.count - 1))
        XCTAssertEqual(try archive.read("a"), text)
        assertLimitExceeded(try archive.read("b"))
    }

    func testTooManyEntries() throws {
        XCTAssertNoThrow(try ZipArchive(data: twoEntries(), limits: ZipLimits(maxEntries: 2)))
        assertLimitExceeded(try ZipArchive(data: twoEntries(), limits: ZipLimits(maxEntries: 1)))
        // The declared number alone is enough.
        assertLimitExceeded(try ZipArchive(data: twoEntries(ZipWriter(entryCount: .max))))
    }

    // MARK: Unsupported

    func testEncryptedEntryIsUnsupported() throws {
        try assertUnsupportedEntry(.init(flags: 0x0801))
    }

    func testOtherMethodsAreUnsupported() throws {
        try assertUnsupportedEntry(.init(method: 14))
    }

    // MARK: Zip64

    func testReadsZip64() throws {
        let zeros = Data(count: 3_000_000)
        for (comment, isEndAllMarked) in [("", false), ("comment", false), ("", true), ("comment", true)] {
            let writer = ZipWriter(comment: Data(comment.utf8), isZip64: true, isEndAllMarked: isEndAllMarked)
            var archive = try ZipArchive(data: twoEntries(writer))
            XCTAssertEqual(archive.entryNames, ["a", "b"])
            XCTAssertEqual(try archive.read("a"), text)
            XCTAssertEqual(try archive.read("b"), text)
        }
        var archive = try ZipArchive(data: ZipWriter(isZip64: true)
            .add(name: "empty", data: Data(), method: .stored)
            .add(name: "zeros", data: zeros)
            .build())
        XCTAssertEqual(try archive.read("empty"), Data())
        XCTAssertEqual(try archive.read("zeros"), zeros)
    }

    /// Only the values with a mark are in the extra field, and other fields may come before it.
    func testZip64ExtraFieldHasOnlyTheMarkedValues() throws {
        let count = UInt64(text.count)
        // The first entry starts at zero.
        for (overrides, values) in [
            (ZipWriter.Overrides(compressedSize: UInt32(count), headerOffset: 0), [count]),
            (.init(size: UInt32(count), headerOffset: 0), [count]),
            (.init(compressedSize: UInt32(count), size: UInt32(count)), [0]),
            (.init(size: UInt32(count)), [count, 0]),
        ] {
            var overrides = overrides
            overrides.directoryExtra = field(0x55, Data(count: 5)) + field(1, words(values))
            var archive = try ZipArchive(data: ZipWriter(isZip64: true)
                .add(name: "a", data: text, method: .stored, overrides: overrides)
                .build())
            XCTAssertEqual(try archive.read("a"), text)
        }
    }

    /// A locator is only looked at when the end record asks for it.
    func testLocatorWithoutMarksIsIgnored() throws {
        let whole = twoEntries()
        let locator = Data([0x50, 0x4B, 0x06, 0x07]) + Data(repeating: 0xFF, count: 16)
        var archive = try ZipArchive(data: whole.dropLast(22) + locator + whole.suffix(22))
        XCTAssertEqual(try archive.read("a"), text)
    }

    func testBrokenZip64EndRecord() throws {
        let whole = twoEntries(ZipWriter(isZip64: true))
        let size = UInt64(whole.count)
        for offset in [0, size - 98 + 1, size - 42, size, UInt64(Int.max), 1 << 63, .max] as [UInt64] {
            var writer = ZipWriter(isZip64: true)
            writer.recordOffset64 = offset
            assertCorrupt(try ZipArchive(data: twoEntries(writer)))
        }
        for value in [size, UInt64(Int.max), 1 << 63, .max] as [UInt64] {
            var writer = ZipWriter(isZip64: true)
            writer.directoryOffset64 = value
            assertCorrupt(try ZipArchive(data: twoEntries(writer)))
            writer = ZipWriter(isZip64: true, isEndAllMarked: true)
            writer.directorySize64 = value
            assertCorrupt(try ZipArchive(data: twoEntries(writer)))
        }
        // Marks without a locator.
        assertCorrupt(try ZipArchive(data: whole.dropLast(42) + whole.suffix(22)))
        for (count, isLimit) in [(1, false), (3, false), (10_001, true), (UInt64(Int.max), true)] as [(UInt64, Bool)] {
            var writer = ZipWriter(isZip64: true, isEndAllMarked: true)
            writer.entryCount64 = count
            if isLimit {
                assertLimitExceeded(try ZipArchive(data: twoEntries(writer)))
            } else {
                assertCorrupt(try ZipArchive(data: twoEntries(writer)))
            }
        }
        var writer = ZipWriter(isZip64: true, isEndAllMarked: true)
        writer.entryCount64 = .max
        assertCorrupt(try ZipArchive(data: twoEntries(writer)))
        writer = ZipWriter(isZip64: true)
        writer.volumes = 2
        XCTAssertThrowsError(try ZipArchive(data: twoEntries(writer))) {
            XCTAssertEqual($0 as? ZipError, .unsupported("multiple volumes"))
        }
    }

    func testBrokenZip64Entry() throws {
        let outside = "entry outside the file", bad = "bad zip64 field"
        let count = UInt64(text.count)
        for (overrides, reason) in [
            (ZipWriter.Overrides(headerOffset64: 1_000_000), outside),
            (.init(headerOffset64: UInt64(Int.max)), outside), (.init(headerOffset64: 1 << 63), bad),
            (.init(compressedSize64: UInt64(Int.max)), outside), (.init(compressedSize64: .max), bad),
            (.init(size64: 1 << 63), bad), (.init(size64: .max), bad),
            (.init(size64: 100_000), "size too large for the compressed data"),
            (.init(directoryExtra: Data()), bad),
            // Another field only, one value of three, a length past the end, half a header.
            (.init(directoryExtra: field(2, words([count, count, 0]))), bad),
            (.init(directoryExtra: field(1, words([count]))), bad),
            (.init(directoryExtra: field(1, words([count, count, 0])).dropLast()), bad),
            (.init(directoryExtra: Data([1, 0, 24])), bad),
        ] {
            var archive = try ZipArchive(data: ZipWriter(isZip64: true)
                .add(name: "a", data: text, overrides: overrides)
                .add(name: "good", data: text)
                .build())
            XCTAssertThrowsError(try archive.read("a")) { XCTAssertEqual($0 as? ZipError, .corrupt(reason)) }
            XCTAssertEqual(try archive.read("good"), text)
        }
        // Refused before anything is allocated: otherwise the content would be found too short.
        for size in [(512 << 20) + 1, UInt64(Int.max)] as [UInt64] {
            var archive = try ZipArchive(data: ZipWriter(isZip64: true)
                .add(name: "a", data: text, overrides: .init(size64: size))
                .build())
            assertLimitExceeded(try archive.read("a"))
        }
    }

    // MARK: Helpers

    private func field(_ id: UInt8, _ content: Data) -> Data {
        Data([id, 0, UInt8(content.count), 0]) + content
    }

    private func words(_ values: [UInt64]) -> Data {
        values.reduce(into: Data()) { data, value in withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
    }

    private func twoEntries(_ writer: ZipWriter = ZipWriter()) -> Data {
        writer
            .add(name: "a", data: text, method: .stored)
            .add(name: "b", data: text)
            .build()
    }

    /// The archive opens, its good entry can be read, and the one with `overrides` is corrupt for
    /// this very reason: most broken entries would fail a later check too.
    private func assertCorruptEntry(
        _ overrides: ZipWriter.Overrides, _ reason: String, data: Data? = nil,
        method: ZipWriter.Method = .deflated, line: UInt = #line
    ) throws {
        var archive = try ZipArchive(data: dataWithGoodEntry(overrides, data: data ?? text, method: method))
        XCTAssertThrowsError(try archive.read("a"), line: line) {
            XCTAssertEqual($0 as? ZipError, .corrupt(reason), line: line)
        }
        XCTAssertEqual(try archive.read("good"), text, line: line)
    }

    private func assertUnsupportedEntry(_ overrides: ZipWriter.Overrides, line: UInt = #line) throws {
        var archive = try ZipArchive(data: dataWithGoodEntry(overrides, data: text, method: .deflated))
        XCTAssertThrowsError(try archive.read("a"), line: line) { error in
            guard case ZipError.unsupported = error else { return XCTFail("\(error)", line: line) }
        }
        XCTAssertEqual(try archive.read("good"), text, line: line)
    }

    private func dataWithGoodEntry(
        _ overrides: ZipWriter.Overrides, data: Data, method: ZipWriter.Method
    ) -> Data {
        ZipWriter()
            .add(name: "a", data: data, method: method, overrides: overrides)
            .add(name: "good", data: text)
            .build()
    }

    private func assertCorrupt<T>(_ body: @autoclosure () throws -> T, line: UInt = #line) {
        XCTAssertThrowsError(try body(), line: line) { error in
            guard case ZipError.corrupt = error else { return XCTFail("\(error)", line: line) }
        }
    }

    private func assertLimitExceeded<T>(_ body: @autoclosure () throws -> T, line: UInt = #line) {
        XCTAssertThrowsError(try body(), line: line) { error in
            guard case ZipError.limitExceeded = error else { return XCTFail("\(error)", line: line) }
        }
    }
}
