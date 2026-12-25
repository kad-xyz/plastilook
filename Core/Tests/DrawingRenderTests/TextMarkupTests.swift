import DrawingModel
@testable import DrawingRender
import XCTest

final class TextMarkupTests: XCTestCase {
    private func runs(_ string: String, height: Double = 1) -> [TextRun] {
        TextMarkup.parse(multiline: string, baseHeight: height).flatMap { $0 }
    }

    /// Lines without their look.
    private func lines(_ string: String) -> [String] {
        TextMarkup.parse(multiline: string, baseHeight: 1).map { $0.map(\.string).joined() }
    }

    func testParagraphs() {
        XCTAssertEqual(lines("one\\Ptwo^Jthree\\Xfour\nfive"), ["one", "two", "three", "four", "five"])
        XCTAssertEqual(lines("a\\P\\Pb\\P"), ["a", "", "b", ""])
        XCTAssertEqual(lines(""), [""])
        XCTAssertEqual(lines("a^M^Jb\r\nc"), ["a", "b", "c"])
        XCTAssertEqual(lines("a^Ib"), ["a    b"])
        XCTAssertEqual(lines("x^2 ^ y"), ["x^2 ^y"])
    }

    func testFontAndHeight() throws {
        let result = runs("{\\fArial|b1|i0;\\H2x;Текст}", height: 2.5)
        XCTAssertEqual(result.count, 1)
        let run = try XCTUnwrap(result.first)
        XCTAssertEqual(run.string, "Текст")
        XCTAssertEqual(run.fontFamily, "Arial")
        XCTAssertTrue(run.isBold)
        XCTAssertFalse(run.isItalic)
        XCTAssertEqual(run.height, 5)

        XCTAssertEqual(runs("\\H7.5;a", height: 2.5).first?.height, 7.5)
        XCTAssertEqual(runs("\\H.5x;\\H.5x;a", height: 4).first?.height, 1)
        XCTAssertEqual(runs("\\fTimes New Roman|b0|i1|c204|p18;a").first?.fontFamily, "Times New Roman")
        XCTAssertEqual(runs("\\fTimes New Roman|b0|i1|c204|p18;a").first?.isItalic, true)
        XCTAssertEqual(runs("\\Ftxt.shx;a").first?.fontFamily, "txt.shx")
        // Not heights.
        XCTAssertEqual(runs("\\H0;a\\H-2;b", height: 3).map(\.height), [3])
    }

    func testColorCodes() {
        let result = runs("a\\C1;b\\c16711680;c\\c255;d\\C256;e\\C0;f")
        XCTAssertEqual(result.map(\.string), ["a", "b", "c", "d", "e", "f"])
        // Red is in the lowest byte.
        XCTAssertEqual(result.map(\.color), [nil, .index(1), .rgb(0, 0, 255), .rgb(255, 0, 0), .byLayer, .byBlock])
        // Not colors.
        XCTAssertEqual(runs("\\C999;a\\C1.5;b\\c-1;c").map(\.color), [nil])
    }

    func testWidthObliqueTracking() throws {
        let run = try XCTUnwrap(runs("\\W0.8;\\Q15;\\T2;a").first)
        XCTAssertEqual(run.widthFactor, 0.8)
        XCTAssertEqual(run.oblique, .pi / 12, accuracy: 1e-12)
        XCTAssertEqual(run.tracking, 2)
        XCTAssertEqual(try XCTUnwrap(runs("\\Q-15;a").first).oblique, -.pi / 12, accuracy: 1e-12)

        let styled = TextMarkup.paragraphs("a\\W0.5x;b", baseHeight: 1, widthFactor: 3, oblique: 0.1)
        XCTAssertEqual(styled.first?.runs.map(\.widthFactor), [3, 1.5])
        XCTAssertEqual(styled.first?.runs.map(\.oblique), [0.1, 0.1])
    }

    func testStacked() {
        XCTAssertEqual(lines("\\S1/2;"), ["1/2"])
        XCTAssertEqual(lines("\\S1#2; x"), ["1/2 x"])
        XCTAssertEqual(lines("\\S+0.1^ -0.2;"), ["+0.1/-0.2"])
        XCTAssertEqual(lines("m\\S2^ ;"), ["m2"])
        XCTAssertEqual(lines("m\\S^ 2;"), ["m2"])
        XCTAssertEqual(lines("\\S%%c5/a\\;b;"), ["Ø5/a;b"])
        // Not "31/2".
        XCTAssertEqual(lines("3{\\H0.7x;\\S1/2;}\""), ["3\u{A0}1/2\""])
        XCTAssertEqual(lines("\\S1/2\\Pnext"), ["1/2", "next"])
        XCTAssertEqual(lines("\\S1\\~2;"), ["1\u{A0}2"])
    }

    func testUnderlineOverlineStrike() {
        let result = runs("a\\Lb\\l\\Oc\\o\\Kd\\ke")
        XCTAssertEqual(result.map(\.string), ["a", "b", "c", "d", "e"])
        XCTAssertEqual(result.map(\.isUnderlined), [false, true, false, false, false])
        XCTAssertEqual(result.map(\.isOverlined), [false, false, true, false, false])
        XCTAssertEqual(result.map(\.isStruckThrough), [false, false, false, true, false])
    }

    func testBracesScope() {
        let result = runs("a{\\C1;b{\\H3;c}d}e")
        XCTAssertEqual(result.map(\.string), ["a", "b", "c", "d", "e"])
        XCTAssertEqual(result.map(\.color), [nil, .index(1), .index(1), .index(1), nil])
        XCTAssertEqual(result.map(\.height), [1, 1, 3, 1, 1])
        // Paragraphs do not end it.
        XCTAssertEqual(runs("{\\C1;a\\Pb}c").map(\.color), [.index(1), .index(1), nil])
        // Nothing changes: still one run.
        XCTAssertEqual(runs("a{b}c").map(\.string), ["abc"])
    }

    func testEscapes() {
        XCTAssertEqual(lines("\\\\ \\{\\} a\\~b"), ["\\ {} a\u{A0}b"])
        XCTAssertEqual(lines("%%c20%%d %%p1 100%%%"), ["Ø20° ±1 100%"])
    }

    func testUnknownCodeIsDropped() {
        XCTAssertEqual(lines("\\Zfoo;bar"), ["bar"])
        XCTAssertEqual(lines("\\Zfoo bar; x"), ["foo bar; x"])
        XCTAssertEqual(lines("\\A1;a"), ["a"])
        XCTAssertEqual(lines("\\A1text \\A150"), ["text 50"])
        XCTAssertEqual(lines("\\C1red"), ["red"])
    }

    func testParagraphAlignment() {
        let paragraphs = TextMarkup.paragraphs(
            "a\\P\\pxi-3,l4,qc,t4;b\\Pc\\P\\pqr;d\\P\\pql;e", baseHeight: 1)
        XCTAssertEqual(paragraphs.map { $0.runs.map(\.string).joined() }, ["a", "b", "c", "d", "e"])
        XCTAssertEqual(paragraphs.map(\.alignment), [nil, .center, .center, .right, .left])
    }

    func testUnbalancedBraces() {
        XCTAssertEqual(lines("}a}{b{"), ["ab"])
        XCTAssertEqual(lines("a\\"), ["a"])
        for string in ["\\", "\\f", "\\H", "\\S", "\\S\\", "\\p", "%%", "%", "^", "\\c", "{\\C", "\\Sa/"] {
            _ = lines(string)
            _ = TextMarkup.parse(singleLine: string)
            _ = TextMarkup.toleranceCells(string)
        }
    }

    func testDeepBraces() {
        let string = String(repeating: "{", count: 1000) + "\\C1;a" + String(repeating: "}", count: 1000) + "b"
        XCTAssertEqual(runs(string).map(\.string), ["a", "b"])
        XCTAssertEqual(runs(string).map(\.color), [.index(1), nil])
    }

    func testLettersAndParagraphsAreLimited() {
        let limit = TextLayout.maxLetters
        XCTAssertEqual(lines(String(repeating: "\\P", count: 3 * limit)).count, limit + 1)
        XCTAssertEqual(lines(String(repeating: "a", count: 3 * limit)).map(\.count), [limit])
    }

    func testLongStrings() {
        for piece in ["\\f", "{", "}", "\\S", "{\\C1;a}", "\\Za", "%%", "^", "a ", "\\P"] {
            let string = String(repeating: piece, count: 1_000_000 / piece.count)
            _ = TextMarkup.parse(multiline: string, baseHeight: 1)
            _ = TextMarkup.parse(singleLine: string)
        }
    }

    func testSingleLineCodes() {
        func parse(_ string: String) -> String { TextMarkup.parse(singleLine: string).string }
        XCTAssertEqual(parse("%%c20%%d"), "Ø20°")
        XCTAssertEqual(parse("%%C1%%P0.5 5%%%"), "Ø1±0.5 5%")
        XCTAssertEqual(parse("%%065%%176"), "A°")
        XCTAssertEqual(parse("%%007a"), "a")
        XCTAssertEqual(parse("50% 100%%"), "50% 100%%")
        // Markup of several lines means nothing here.
        XCTAssertEqual(parse("C:\\Projects\\{a}"), "C:\\Projects\\{a}")

        let underlined = TextMarkup.parse(singleLine: "%%uПлан%%u")
        XCTAssertEqual(underlined.string, "План")
        XCTAssertTrue(underlined.isUnderlined)
        XCTAssertFalse(underlined.isOverlined)
        XCTAssertTrue(TextMarkup.parse(singleLine: "%%Oa").isOverlined)
    }

    func testToleranceCells() {
        XCTAssertEqual(
            TextMarkup.toleranceCells("{\\Fgdt;j}%%v{\\Fgdt;n}0.1{\\Fgdt;m}%%vA%%v%%vB%%v%%v^J"),
            [["⌖", "⌀0.1Ⓜ", "A", "", "B"]])
        XCTAssertEqual(TextMarkup.toleranceCells("{\\Fgdt;f}%%v0.2^J%%v%%p1"), [["∥", "0.2"], ["", "±1"]])
        XCTAssertEqual(TextMarkup.toleranceCells(""), [])
    }
}
