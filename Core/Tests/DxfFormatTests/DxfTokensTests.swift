import XCTest
@testable import DxfFormat

final class DxfTokensTests: XCTestCase {
    /// A pair with its text decoded, to compare.
    private struct ReadPair: Equatable {
        enum Value: Equatable {
            case text(String), integer(Int64), real(Double), binary(Data), invalid
        }

        var code: Int
        var value: Value

        init(_ code: Int, _ value: Value) {
            self.code = code
            self.value = value
        }
    }

    private func readAll(_ data: Data) throws -> [ReadPair] {
        var tokens = try DxfTokens(data)
        var pairs: [ReadPair] = []
        while let pair = try tokens.next() {
            switch pair.value {
            case .text(let range):
                pairs.append(ReadPair(pair.code, .text(String(decoding: tokens.data[range], as: UTF8.self))))
            case .integer(let number): pairs.append(ReadPair(pair.code, .integer(number)))
            case .real(let number): pairs.append(ReadPair(pair.code, .real(number)))
            case .binary(let chunk): pairs.append(ReadPair(pair.code, .binary(chunk)))
            case .invalid: pairs.append(ReadPair(pair.code, .invalid))
            }
        }
        return pairs
    }

    // MARK: Text

    func testReadsPairs() throws {
        let data = dxf([
            (999, "a comment"), (0, "SECTION"), (5, "1F"), (10, "-12.5"), (62, "-7"), (90, "70000"),
            (160, "5000000000"), (290, "1"), (310, "00fFA5"), (330, "2A"), (1004, "01"), (1000, ""),
            (1040, "1e-3"), (1071, "-70000"), (999, "another"), (0, "EOF"),
        ])
        XCTAssertFalse(try DxfTokens(data).isBinary)
        XCTAssertEqual(try readAll(data), [
            ReadPair(0, .text("SECTION")), ReadPair(5, .text("1F")), ReadPair(10, .real(-12.5)),
            ReadPair(62, .integer(-7)), ReadPair(90, .integer(70000)), ReadPair(160, .integer(5_000_000_000)),
            ReadPair(290, .integer(1)), ReadPair(310, .binary(Data([0x00, 0xFF, 0xA5]))),
            ReadPair(330, .text("2A")), ReadPair(1004, .binary(Data([1]))), ReadPair(1000, .text("")),
            ReadPair(1040, .real(0.001)), ReadPair(1071, .integer(-70000)), ReadPair(0, .text("EOF")),
        ])
    }

    func testLineEndings() throws {
        let pairs = [(0, "LINE"), (8, "Layer 1"), (10, "1.5"), (70, "3"), (6, ""), (0, "EOF")]
        let expected = [
            ReadPair(0, .text("LINE")), ReadPair(8, .text("Layer 1")), ReadPair(10, .real(1.5)),
            ReadPair(70, .integer(3)), ReadPair(6, .text("")), ReadPair(0, .text("EOF")),
        ]
        for lineEnding in ["\r\n", "\n", "\r"] {
            XCTAssertEqual(try readAll(dxf(pairs, lineEnding: lineEnding)), expected)
        }
        let mixed = "  0\r\nLINE  \r  8\n\t Layer 1\r\n 10 \r 1.5 \n 70\r\n     3\r6\r\n\r\n  0\nEOF"
        XCTAssertEqual(try readAll(Data(mixed.utf8)), expected)
    }

    func testKeepsSpacesInTextContent() throws {
        // A long MTEXT is split into chunks anywhere, also next to a space.
        XCTAssertEqual(
            try readAll(dxf([(3, "two "), (1, " words")])),
            [ReadPair(3, .text("two ")), ReadPair(1, .text(" words"))])
    }

    func testTruncatedPairEndsStream() throws {
        let expected = [ReadPair(0, .text("LINE")), ReadPair(10, .real(1))]
        for tail in ["", "20", "20\r", "20\r\n", "\r\n\r\n", "\u{1A}"] {
            let data = dxf([(0, "LINE"), (10, "1")]) + Data(tail.utf8)
            XCTAssertEqual(try readAll(data), expected, tail.debugDescription)
        }
    }

    func testDamagedGroupCode() throws {
        var tokens = try DxfTokens(dxf([(0, "LINE")]) + Data("what\r\n1\r\n".utf8))
        XCTAssertNotNil(try tokens.next())
        XCTAssertThrowsError(try tokens.next()) { XCTAssertEqual($0 as? DxfError, .damaged) }
        XCTAssertNil(try tokens.next())
    }

    func testNotDxf() {
        for text in ["ISO-10303-21;", "", "\r\n\r\n", "5000\r\nA\r\n", "AutoCAD Binary DXF"] {
            XCTAssertThrowsError(try DxfTokens(Data(text.utf8)), text) {
                XCTAssertEqual($0 as? DxfError, .wrongFormat)
            }
        }
    }

    func testByteOrderMark() throws {
        XCTAssertEqual(
            try readAll(Data([0xEF, 0xBB, 0xBF]) + dxf([(0, "SECTION")])), [ReadPair(0, .text("SECTION"))])
    }

    func testDataThatDoesNotStartAtZero() throws {
        let slice = (Data(count: 7) + dxf([(0, "SECTION"), (8, "A")])).dropFirst(7)
        XCTAssertEqual(slice.startIndex, 7)
        XCTAssertEqual(try readAll(slice), [ReadPair(0, .text("SECTION")), ReadPair(8, .text("A"))])
    }

    func testHugeNumbers() throws {
        let bad = [
            (10, "1e400"), (10, "abc"), (10, ""), (10, "nan"), (10, "inf"), (10, "0x10"), (10, "1.2.3"),
            (10, "1e"), (10, "."), (10, "-"), (70, "99999999999999999999"), (70, "x"), (70, ""), (310, "ABC"),
            (310, "GG"),
        ]
        let read = try readAll(dxf(bad + [(0, "EOF")]))
        XCTAssertEqual(read, bad.map { ReadPair($0.0, .invalid) } + [ReadPair(0, .text("EOF"))])
    }

    func testRealNumbers() throws {
        let numbers = [
            "0", "-0.0", "+1.", ".5", "1E3", "1e+22", "0.1", "123456.789012345678", "9007199254740993",
            "3.141592653589793238462643", "1e-320", "1.7976931348623157e308", "0.00000000000000000000001",
        ]
        XCTAssertEqual(
            try readAll(dxf(numbers.map { (10, $0) })),
            try numbers.map { ReadPair(10, .real(try XCTUnwrap(Double($0)))) })
    }

    // MARK: Binary

    func testBinaryPairs() throws {
        let pairs: [(Int, DxfTestValue)] = [
            (0, .text("SECTION")), (70, .int16(-2)), (90, .int32(70000)), (160, .int64(-5_000_000_000)),
            (10, .real(12.5)), (290, .bool(true)), (310, .chunk(Data([1, 0, 255]))), (1071, .int32(-1)),
            (1000, .text("")), (20, .real(.infinity)), (0, .text("EOF")),
        ]
        let expected = [
            ReadPair(0, .text("SECTION")), ReadPair(70, .integer(-2)), ReadPair(90, .integer(70000)),
            ReadPair(160, .integer(-5_000_000_000)), ReadPair(10, .real(12.5)), ReadPair(290, .integer(1)),
            ReadPair(310, .binary(Data([1, 0, 255]))), ReadPair(1071, .integer(-1)), ReadPair(1000, .text("")),
            ReadPair(20, .invalid), ReadPair(0, .text("EOF")),
        ]
        XCTAssertTrue(try DxfTokens(binaryDxf(pairs)).isBinary)
        XCTAssertEqual(try readAll(binaryDxf(pairs)), expected)
        XCTAssertEqual(try readAll(binaryDxf(pairs, oneByteCodes: true)), expected)
    }

    func testTruncatedBinaryPairEndsStream() throws {
        let start: [(Int, DxfTestValue)] = [(0, .text("SECTION"))]
        let values: [(Int, DxfTestValue)] = [
            (8, .text("A")), (290, .bool(true)), (70, .int16(1)), (90, .int32(1)), (160, .int64(1)),
            (10, .real(1)), (310, .chunk(Data([1, 2]))),
        ]
        for oneByteCodes in [false, true] {
            let complete = binaryDxf(start, oneByteCodes: oneByteCodes).count
            for value in values {
                let data = binaryDxf(start + [value], oneByteCodes: oneByteCodes)
                for count in complete..<data.count {
                    XCTAssertEqual(try readAll(data.prefix(count)), [ReadPair(0, .text("SECTION"))], "\(value)")
                }
            }
        }
    }

    // MARK: Encodings

    private let cyrillic1251: [UInt8] = [0xCF, 0xF0, 0xE8, 0xE2, 0xE5, 0xF2]

    func testCyrillicCodePage() {
        for name in ["ANSI_1251", "ansi_1251", " ANSI_1251 "] {
            XCTAssertEqual(DxfEncoding(formatVersion: "AC1015", codePage: name).string(cyrillic1251), "Привет")
        }
        XCTAssertEqual(
            DxfEncoding(formatVersion: "AC1009", codePage: "DOS866").string([0x8F, 0xE0, 0xA8] as [UInt8]), "При")
    }

    func testUndefinedByteDoesNotSpoilTheRest() {
        let text = DxfEncoding(formatVersion: "AC1015", codePage: "ANSI_1251").string([0xCF, 0x98, 0xF0] as [UInt8])
        XCTAssertTrue(text.hasPrefix("П") && text.hasSuffix("р"), text)
    }

    func testUnknownCodePage() {
        // The code pages with names, each with a character of its own.
        for (name, bytes, text) in [
            ("BIG5", [0xA4, 0xA4], "中"), ("GB2312", [0xD6, 0xD0], "中"), ("ksc5601", [0xB0, 0xA1], "가"),
        ] as [(String, [UInt8], String)] {
            XCTAssertEqual(DxfEncoding(formatVersion: "AC1015", codePage: name).string(bytes), text, name)
        }
        for name in ["", "ANSI_", "ANSI_99999", "ANSI_1200", "nonsense"] {
            XCTAssertEqual(DxfEncoding(formatVersion: "AC1015", codePage: name).string([0x41, 0xE9] as [UInt8]), "Aé")
        }
    }

    func testUtf8InNewFiles() {
        let encoding = DxfEncoding(formatVersion: "AC1027", codePage: "ANSI_1251")
        XCTAssertEqual(encoding.string(Array("Привет".utf8)), "Привет")
        // Some writers raise the version and go on writing in the code page.
        XCTAssertEqual(encoding.string(cyrillic1251), "Привет")
        XCTAssertNotEqual(
            DxfEncoding(formatVersion: "AC1018", codePage: "ANSI_1251").string(Array("Привет".utf8)), "Привет")
    }

    func testNoCodePage() {
        let encoding = DxfEncoding(formatVersion: nil, codePage: nil)
        XCTAssertEqual(encoding.string(Array("Привет".utf8)), "Привет")
        XCTAssertEqual(encoding.string([0xE9] as [UInt8]), "é")
        XCTAssertEqual(encoding.string([] as [UInt8]), "")
    }

    func testUnicodeEscapes() {
        let encoding = DxfEncoding(formatVersion: "AC1015", codePage: "ANSI_1252")
        func read(_ text: String) -> String { encoding.string(Array(text.utf8)) }
        XCTAssertEqual(read(#"\U+0416"#), "Ж")
        XCTAssertEqual(read(#"a\U+0416\U+0436b"#), "aЖжb")
        XCTAssertEqual(read(#"\U+D83D\U+DE00"#), "😀")
        // Shift JIS has Cyrillic letters too.
        XCTAssertEqual(read(#"\M+18447\M+18440"#), "ЖА")
        XCTAssertEqual(read(#"\M+5C4E3"#), "你")
        for text in [#"\U+04"#, #"\U+04G6"#, #"\M+98447"#, #"\M+1844"#, #"\"#, #"\P\U"#, #"C:\Users"#] {
            XCTAssertEqual(read(text), text)
        }
    }
}
