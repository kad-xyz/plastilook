import CoreText
import DrawingModel
@testable import DrawingRender
import Foundation
import ModelCore
import simd
import XCTest

final class TextLayoutTests: XCTestCase {
    private let style = TextStyle(name: "Standard", fontFamily: "Arial")
    private var meshes = GlyphMeshes()

    override func setUpWithError() throws {
        meshes = GlyphMeshes()
        let font = CTFontCreateWithName("Arial" as CFString, 12, nil)
        guard CTFontCopyFamilyName(font) as String == "Arial" else { throw XCTSkip("Arial is not installed") }
    }

    private func place(_ text: Text, _ quality: GlyphQuality = .fine) -> [PlacedText] {
        TextLayout.place(text, style: style, quality: quality, meshes: meshes)
    }

    private func place(_ text: MultilineText) -> [PlacedText] {
        TextLayout.place(text, style: style, quality: .fine, meshes: meshes)
    }

    private func bounds(_ points: [SIMD3<Double>]) -> (low: SIMD3<Double>, high: SIMD3<Double>) {
        points.reduce((SIMD3(repeating: .infinity), SIMD3(repeating: -.infinity))) {
            (simd_min($0.0, $1), simd_max($0.1, $1))
        }
    }

    private func letterBounds(_ placed: [PlacedText]) -> (low: SIMD3<Double>, high: SIMD3<Double>) {
        bounds(placed.flatMap { text in text.triangles.indices.map { text.triangles.positions[Int($0)] } })
    }

    private func boxBounds(_ placed: [PlacedText]) -> (low: SIMD3<Double>, high: SIMD3<Double>) {
        bounds(placed.flatMap(\.box))
    }

    /// Positive if the triangles are counter-clockwise as seen from above.
    private func area(_ placed: PlacedText) -> Double {
        let (points, indices) = placed.triangles
        return stride(from: 0, to: indices.count, by: 3).reduce(0) { sum, i in
            let a = points[Int(indices[i])], b = points[Int(indices[i + 1])], c = points[Int(indices[i + 2])]
            return sum + simd_cross(b - a, c - a).z / 2
        }
    }

    private func assertEqual(
        _ point: SIMD3<Double>?, _ expected: SIMD3<Double>, accuracy: Double = 1e-9, line: UInt = #line
    ) {
        guard let point else { return XCTFail("No point", line: line) }
        XCTAssertLessThan(simd_distance(point, expected), accuracy, "\(point) \(expected)", line: line)
    }

    // MARK: - One line

    func testCapHeightEqualsTextHeight() throws {
        let placed = place(Text(string: "Н", position: SIMD3(5, 7, 3), height: 10))
        let (low, high) = letterBounds(placed)
        XCTAssertEqual(low.y, 7, accuracy: 0.2)
        XCTAssertEqual(high.y, 17, accuracy: 0.2)
        XCTAssertGreaterThan(low.x, 5)
        XCTAssertEqual(low.z, 3)
        XCTAssertEqual(high.z, 3)
        assertEqual(placed.first?.box.first, SIMD3(5, 7, 3))
        XCTAssertGreaterThan(area(try XCTUnwrap(placed.first)), 0)
    }

    func testCyrillicHasGlyphs() {
        let placed = place(Text(string: "Жёлтый", position: .zero, height: 1))
        XCTAssertEqual(placed.count, 1)
        XCTAssertGreaterThan(placed.first?.triangles.indices.count ?? 0, 0)
        let face = meshes.face(for: style, family: nil, isBold: false, isItalic: false)
        for scalar in "Жёлтый".unicodeScalars {
            let letter = face.letter(scalar)
            XCTAssertNotEqual(letter.glyph, 0)
            XCTAssertEqual(letter.fontName, CTFontCopyPostScriptName(face.font) as String)
            XCTAssertFalse(meshes.mesh(letter, .fine).indices.isEmpty, "\(scalar)")
        }
    }

    func testHoleIsNotFilled() {
        // A square in the middle of "О" that no triangle may cover.
        let placed = place(Text(string: "О", position: .zero, height: 10))
        let (low, high) = letterBounds(placed)
        let center = (low + high) / 2
        for text in placed {
            let (points, indices) = text.triangles
            for i in stride(from: 0, to: indices.count, by: 3) {
                let corners = (0..<3).map { points[Int(indices[i + $0])] - center }
                let sides = (0..<3).map { simd_cross(corners[$0], corners[($0 + 1) % 3]).z }
                XCTAssertFalse(sides.allSatisfy { $0 > 1e-9 }, "The center is covered")
            }
        }
    }

    func testSymbolsMissingInTheFont() {
        let face = meshes.face(for: style, family: nil, isBold: false, isItalic: false)
        for scalar in "⌖⏥⌓⌭↗Ⓜ⌀Ⓟ◎⌰".unicodeScalars {
            let letter = face.letter(scalar)
            XCTAssertNotEqual(letter.glyph, 0, "\(scalar)")
            XCTAssertFalse(meshes.mesh(letter, .fine).indices.isEmpty, "\(scalar) in \(letter.fontName)")
        }
    }

    func testAlignments() {
        let anchor = SIMD3<Double>(100, 50, 0)
        func box(_ horizontal: TextHorizontal, _ vertical: TextVertical) -> (low: SIMD3<Double>, high: SIMD3<Double>) {
            boxBounds(
                place(
                    Text(
                        string: "Нора", position: .zero, alignmentPoint: anchor, height: 10,
                        horizontal: horizontal, vertical: vertical)))
        }
        // Only here the first point counts.
        XCTAssertEqual(box(.left, .baseline).low.x, 0, accuracy: 1e-9)
        XCTAssertEqual(box(.left, .baseline).low.y, 0, accuracy: 1e-9)

        XCTAssertEqual(box(.left, .top).low.x, 100, accuracy: 1e-9)
        XCTAssertEqual(box(.left, .top).high.y, 50, accuracy: 1e-9)
        let center = box(.center, .baseline)
        XCTAssertEqual((center.low.x + center.high.x) / 2, 100, accuracy: 1e-9)
        XCTAssertEqual(center.low.y, 50, accuracy: 1e-9)
        XCTAssertEqual(box(.right, .baseline).high.x, 100, accuracy: 1e-9)
        for middle in [box(.middle, .baseline), box(.center, .middle)] {
            XCTAssertEqual((middle.low.x + middle.high.x) / 2, 100, accuracy: 1e-9)
            XCTAssertEqual((middle.low.y + middle.high.y) / 2, 50, accuracy: 1e-9)
        }
        // There is room for the tail of "р".
        XCTAssertEqual(box(.left, .bottom).low.y, 53, accuracy: 1)

        // Without the second point the first one has to do.
        let alone = place(Text(string: "Н", position: anchor, height: 10, horizontal: .right))
        XCTAssertEqual(boxBounds(alone).high.x, 100, accuracy: 1e-9)
    }

    func testFitStretchesBetweenPoints() throws {
        let start = SIMD3<Double>(1, 2, 0), end = SIMD3<Double>(1, 102, 0)
        func text(_ horizontal: TextHorizontal) -> Text {
            Text(
                string: "Нос", position: start, alignmentPoint: end, height: 10, rotation: 1,
                horizontal: horizontal)
        }
        let fit = try XCTUnwrap(place(text(.fit)).first)
        assertEqual(fit.box[0], start)
        assertEqual(fit.box[1], end)
        XCTAssertEqual(simd_distance(fit.box[0], fit.box[3]), 10, accuracy: 1e-9)

        let natural = try XCTUnwrap(place(text(.left)).first)
        let width = simd_distance(natural.box[0], natural.box[1])
        let aligned = try XCTUnwrap(place(text(.aligned)).first)
        assertEqual(aligned.box[0], start)
        assertEqual(aligned.box[1], end)
        XCTAssertEqual(simd_distance(aligned.box[0], aligned.box[3]), 10 * 100 / width, accuracy: 1e-9)
        // The letters fill the box.
        for placed in [fit, aligned] {
            let (low, high) = letterBounds([placed])
            XCTAssertGreaterThan(high.y - low.y, 85)
            XCTAssertLessThan(high.y - low.y, 100)
        }

        // The points are the same: nothing to fit between.
        var same = text(.fit)
        same.alignmentPoint = start
        XCTAssertEqual(place(same).count, 1)
    }

    func testRotationAndWidthFactor() throws {
        var text = Text(string: "Нос", position: SIMD3(3, 4, 0), height: 10)
        let plain = try XCTUnwrap(place(text).first)
        let width = simd_distance(plain.box[0], plain.box[1])
        text.widthFactor = 0.5
        text.rotation = .pi / 2
        let turned = try XCTUnwrap(place(text).first)
        assertEqual(turned.box[0], SIMD3(3, 4, 0))
        assertEqual(turned.box[1], SIMD3(3, 4 + width / 2, 0))
        assertEqual(turned.box[3], SIMD3(-7, 4, 0))
        XCTAssertEqual(area(turned), area(plain) / 2, accuracy: 1e-6)
    }

    func testObliqueLeansForward() {
        var text = Text(string: "Н", position: .zero, height: 10)
        let plain = letterBounds(place(text))
        text.oblique = .pi / 4
        let slanted = letterBounds(place(text))
        XCTAssertEqual(slanted.low.x, plain.low.x, accuracy: 0.2)
        XCTAssertEqual(slanted.high.x, plain.high.x + 10, accuracy: 0.2)
    }

    func testObliqueJustBelowFullTurn() throws {
        let left = -Double.pi / 12, turned = 23 * Double.pi / 12
        func assertSame(_ a: [PlacedText], _ b: [PlacedText], line: UInt = #line) throws {
            let a = try XCTUnwrap(a.first, line: line).triangles.positions
            let b = try XCTUnwrap(b.first, line: line).triangles.positions
            XCTAssertEqual(a.count, b.count, line: line)
            for (p, q) in zip(a, b) { assertEqual(p, q, line: line) }
        }
        try assertSame(
            place(Text(string: "Н", position: .zero, height: 10, oblique: turned)),
            place(Text(string: "Н", position: .zero, height: 10, oblique: left)))

        func several(_ oblique: Double, _ string: String = "Н") -> [PlacedText] {
            TextLayout.place(
                MultilineText(string: string, position: .zero, height: 10),
                style: TextStyle(name: "A", fontFamily: "Arial", oblique: oblique), quality: .fine, meshes: meshes)
        }
        try assertSame(several(turned), several(left))
        try assertSame(several(0, "\\Q345;Н"), several(left))
        // To the left.
        XCTAssertLessThan(letterBounds(several(turned)).low.x, letterBounds(several(0)).low.x - 1)
    }

    func testBackwardAndUpsideDown() throws {
        let anchor = SIMD3<Double>(3, 4, 0)
        var text = Text(string: "Нос", position: anchor, height: 10)
        let plain = try XCTUnwrap(place(text).first)

        text.isBackward = true
        let backward = try XCTUnwrap(place(text).first)
        for (a, b) in zip(plain.triangles.positions, backward.triangles.positions) {
            assertEqual(b, SIMD3(6 - a.x, a.y, 0))
        }
        // Still seen from above.
        XCTAssertEqual(area(backward), area(plain), accuracy: 1e-6)

        text.isUpsideDown = true
        let both = try XCTUnwrap(place(text).first)
        assertEqual(both.box[2], 2 * anchor - plain.box[2])
        XCTAssertEqual(area(both), area(plain), accuracy: 1e-6)

        text.isBackward = false
        let upsideDown = try XCTUnwrap(place(text).first)
        assertEqual(upsideDown.box[2], SIMD3(plain.box[2].x, 8 - plain.box[2].y, 0))

        text.isBackward = true
        text.isUpsideDown = false
        text.horizontal = .fit
        text.alignmentPoint = anchor + SIMD3(50, 0, 0)
        let fit = try XCTUnwrap(place(text).first)
        assertEqual(fit.box[0], anchor + SIMD3(50, 0, 0))
        assertEqual(fit.box[1], anchor)
    }

    func testUnderline() throws {
        let placed = try XCTUnwrap(place(Text(string: "%%u%%oНос", position: .zero, height: 10)).first)
        XCTAssertEqual(placed.lines.count, 2)
        XCTAssertLessThan(try XCTUnwrap(placed.lines.first?.first).y, 0)
        XCTAssertGreaterThan(try XCTUnwrap(placed.lines.last?.first).y, 10)
        XCTAssertEqual(placed.lines.first?.last?.x, placed.box[1].x)
    }

    // MARK: - Several lines

    func testMtextWraps() {
        let string = "Белая страница со словами длинными одиннадцать"
        var text = MultilineText(string: string, position: .zero, height: 5, width: 50)
        let lines = place(text)
        XCTAssertGreaterThan(lines.count, 1)
        for line in lines {
            XCTAssertLessThanOrEqual(line.box[1].x, 50 + 1e-6)
            XCTAssertEqual(line.box[0].x, 0, accuracy: 1e-9)
        }
        for (i, line) in lines.enumerated() {
            XCTAssertEqual(line.box[0].y, -5 - Double(i) * 25 / 3, accuracy: 1e-9)
        }

        // Narrower than any word: one for each line.
        text.width = 0.001
        XCTAssertEqual(place(text).count, 6)
        text.width = 0
        XCTAssertEqual(place(text).count, 1)
        text.width = .nan
        XCTAssertEqual(place(text).count, 1)
        text.string = string.replacingOccurrences(of: " ", with: "\\~")
        text.width = 50
        XCTAssertEqual(place(text).count, 1)
    }

    func testMtextLineSpacing() {
        // The larger line needs more room above it.
        let text = MultilineText(
            string: "a\\P\\P{\\H20;b}\\Pc", position: .zero, height: 10, lineSpacing: 2)
        let baselines = place(text).map { $0.box[0].y }
        XCTAssertEqual(baselines.count, 3)
        for (baseline, expected) in zip(baselines, [-10, -110, -110 - 100.0 / 3]) {
            XCTAssertEqual(baseline, expected, accuracy: 1e-9)
        }
    }

    func testMtextAttachment() {
        let position = SIMD3<Double>(100, 200, 0)
        for attachment in 1...9 {
            let text = MultilineText(
                string: "Первая строка\\PНос", position: position, height: 10, attachment: attachment)
            let placed = place(text)
            XCTAssertEqual(placed.count, 2)
            let (low, high) = boxBounds(placed)
            let x = [low.x, (low.x + high.x) / 2, high.x][(attachment - 1) % 3]
            let y = [high.y, (low.y + high.y) / 2, low.y][(attachment - 1) / 3]
            XCTAssertEqual(x, 100, accuracy: 1e-9, "\(attachment)")
            XCTAssertEqual(y, 200, accuracy: 1e-9, "\(attachment)")
            // The short line is aligned like the whole text.
            let short = bounds(placed[1].box)
            let end = [short.low.x, (short.low.x + short.high.x) / 2, short.high.x][(attachment - 1) % 3]
            XCTAssertEqual(end, 100, accuracy: 1e-9, "\(attachment)")
        }
    }

    func testMtextParagraphAlignment() {
        let placed = place(
            MultilineText(string: "\\pqr;a\\P\\pqc;b", position: .zero, height: 1, width: 40))
        XCTAssertEqual(placed.count, 2)
        XCTAssertEqual(placed.first?.box[1].x ?? 0, 40, accuracy: 1e-9)
        let center = placed.last.map { ($0.box[0].x + $0.box[1].x) / 2 }
        XCTAssertEqual(center ?? 0, 20, accuracy: 1e-9)
    }

    func testMtextDirection() throws {
        var text = MultilineText(string: "Нос", position: SIMD3(1, 2, 3), height: 10, direction: SIMD3(0, 5, 0))
        let box = try XCTUnwrap(place(text).first).box
        assertEqual(box[3], SIMD3(1, 2, 3))
        assertEqual(box[0], SIMD3(11, 2, 3))
        XCTAssertGreaterThan(box[1].y, 12)

        // In the XZ plane.
        text.direction = SIMD3(1, 0, 0)
        let upright = TextLayout.place(
            text, style: style, quality: .fine, meshes: meshes, normal: SIMD3(0, -1, 0))
        assertEqual(upright.first?.box[0], SIMD3(1, 2, -7))

        for direction in [.zero, SIMD3(0, 0, 1), SIMD3(.nan, 0, 0)] as [SIMD3<Double>] {
            text.direction = direction
            assertEqual(place(text).first?.box[0], SIMD3(1, -8, 3))
        }
    }

    func testMtextWidthFactor() {
        func size(_ string: String, styleFactor: Double) -> (box: Double, letters: Double) {
            let style = TextStyle(name: "A", fontFamily: "Arial", widthFactor: styleFactor)
            let placed = TextLayout.place(
                MultilineText(string: string, position: .zero, height: 10), style: style, quality: .fine,
                meshes: meshes)
            let box = boxBounds(placed), letters = letterBounds(placed)
            return (box.high.x - box.low.x, letters.high.x - letters.low.x)
        }
        let plain = size("Нос", styleFactor: 1)
        // The markup replaces the factor of the style, or multiplies it.
        for (string, styleFactor, expected) in [
            ("Нос", 0.5, 0.5), ("\\W0.8;Нос", 0.5, 0.8), ("\\W3x;Нос", 0.5, 1.5),
        ] {
            let changed = size(string, styleFactor: styleFactor)
            XCTAssertEqual(changed.box, plain.box * expected, accuracy: 1e-6, string)
            XCTAssertEqual(changed.letters, plain.letters * expected, accuracy: 1e-6, string)
        }
    }

    func testRunsKeepTheirLook() {
        let placed = place(
            MultilineText(string: "a{\\C1;\\H2x;\\Lb}c", position: .zero, height: 10))
        XCTAssertEqual(placed.map(\.color), [nil, .index(1), nil])
        XCTAssertEqual(placed.map(\.lines.count), [0, 1, 0])
        XCTAssertEqual(placed.map { ($0.box[3].y - $0.box[0].y).rounded() }, [10, 20, 10])
        for (left, right) in zip(placed, placed.dropFirst()) {
            XCTAssertEqual(left.box[1].x, right.box[0].x, accuracy: 1e-9)
            XCTAssertEqual(left.box[1].y, right.box[0].y, accuracy: 1e-9)
        }
    }

    // MARK: - Bad input

    func testZeroHeightGivesNothing() {
        for height in [0, -1, .nan, .infinity] as [Double] {
            XCTAssertTrue(place(Text(string: "Нос", position: .zero, height: height)).isEmpty)
            XCTAssertTrue(place(MultilineText(string: "Нос", position: .zero, height: height)).isEmpty)
        }
        XCTAssertTrue(place(Text(string: "Нос", position: SIMD3(.nan, 0, 0), height: 1)).isEmpty)
        XCTAssertTrue(place(Text(string: "Нос", position: .zero, height: 1e308)).allSatisfy {
            $0.box.allSatisfy(\.isFinite)
        })
    }

    func testBadFactorsAreIgnored() {
        for value in [0, -1, .nan, .infinity] as [Double] {
            let text = Text(string: "Н", position: .zero, height: 1, rotation: .nan, widthFactor: value, oblique: .nan)
            let (low, high) = letterBounds(place(text))
            XCTAssertGreaterThan(high.x, low.x)
            XCTAssertTrue(low.isFinite && high.isFinite)
        }
    }

    func testEmptyString() {
        for string in ["", " ", "\\P", "{}", "\u{200B}"] {
            XCTAssertTrue(place(MultilineText(string: string, position: .zero, height: 1)).isEmpty, string)
        }
        for string in ["", " ", "%%u"] {
            XCTAssertTrue(place(Text(string: string, position: .zero, height: 1)).isEmpty, string)
        }
    }

    func testLongStringIsCut() {
        let string = String(repeating: "Нос ", count: 250_000)
        let placed = place(MultilineText(string: string, position: .zero, height: 1, width: 100))
        XCTAssertGreaterThan(placed.count, 100)
        XCTAssertEqual(place(Text(string: string, position: .zero, height: 1), .coarse).count, 1)
    }

    // MARK: - Letters

    func testCoarseHasFewerTriangles() throws {
        let text = Text(string: "Обзор", position: .zero, height: 1)
        let coarse = try XCTUnwrap(place(text, .coarse).first), fine = try XCTUnwrap(place(text, .fine).first)
        XCTAssertGreaterThan(coarse.triangles.indices.count, 0)
        XCTAssertLessThan(coarse.triangles.indices.count, fine.triangles.indices.count)
        XCTAssertEqual(area(coarse), area(fine), accuracy: 0.2 * area(fine))
    }

    func testTriangleCount() {
        let string = "%%uОбзор\\{1}"
        let single = place(Text(string: string, position: .zero, height: 3))
        XCTAssertEqual(
            TextLayout.triangleCount(string, style: style, quality: .fine, meshes: meshes, isSingleLine: true),
            single.reduce(0) { $0 + $1.triangles.indices.count / 3 })
        let markup = "{\\fArial|b1;Обзор}\\Pчертежа \\S1/2;"
        let several = place(MultilineText(string: markup, position: .zero, height: 3))
        XCTAssertEqual(
            TextLayout.triangleCount(markup, style: style, quality: .fine, meshes: meshes),
            several.reduce(0) { $0 + $1.triangles.indices.count / 3 })
    }

    func testGlyphCacheReuses() {
        _ = place(Text(string: "Нос", position: .zero, height: 1))
        XCTAssertEqual(meshes.count, 3)
        _ = place(Text(string: "сон Нос", position: .zero, height: 7))
        // Also "н" and the space.
        XCTAssertEqual(meshes.count, 5)
        _ = place(Text(string: "Нос", position: .zero, height: 1), .coarse)
        XCTAssertEqual(meshes.count, 8)
    }

    func testMeshesAreLimited() throws {
        meshes = GlyphMeshes(maxMeshes: 3)
        func draw(_ string: String) throws -> PlacedText {
            try XCTUnwrap(place(Text(string: string, position: .zero, height: 1)).first)
        }
        let first = try draw("Нос")
        XCTAssertFalse(first.triangles.indices.isEmpty)
        // A line as long as the text, and no part of its letters.
        let other = try draw("Носки")
        XCTAssertTrue(other.triangles.indices.isEmpty)
        XCTAssertEqual(other.lines.count, 1)
        XCTAssertEqual(other.lines[0][1].x, other.box[1].x)
        XCTAssertGreaterThan(other.box[1].x, first.box[1].x)
        XCTAssertEqual(meshes.count, 3)
        XCTAssertEqual(try draw("Нос").triangles.indices.count, first.triangles.indices.count)
    }

    func testLettersOfOtherFontsAreLimited() {
        meshes = GlyphMeshes(maxMeshes: 3)
        let string = String(String.UnicodeScalarView((0x4E00..<0x4E40).compactMap(Unicode.Scalar.init)))
        for _ in 0..<2 {
            XCTAssertEqual(place(Text(string: string, position: .zero, height: 1)).count, 1)
            XCTAssertEqual(meshes.letterLookupCount, 3)
        }
    }

    func testCancelInsideALongText() {
        var calls = 0
        let cancel = CancelCheck {
            calls += 1
            return calls >= 10
        }
        meshes = GlyphMeshes(cancel: cancel)
        let string = String(String.UnicodeScalarView((0x4E00..<0x5200).compactMap(Unicode.Scalar.init)))
        _ = TextLayout.triangleCount(string, style: style, quality: .fine, meshes: meshes, isSingleLine: true)
        // The search in other fonts is stopped too.
        XCTAssertEqual(meshes.letterLookupCount, 9)
        XCTAssertEqual(meshes.count, 0)
        XCTAssertEqual(calls, 10)
        XCTAssertThrowsError(try cancel.tick()) { XCTAssertEqual($0 as? ModelError, .cancelled) }
    }

    func testFontLookupsAreLimited() {
        let string = (0..<2000).map { "\\fNo Such Font \($0);x" }.joined()
        let text = MultilineText(string: string, position: .zero, height: 1)
        XCTAssertEqual(place(text).count, 2000)
        XCTAssertEqual(meshes.lookupCount, GlyphMeshes.maxLookups)
        _ = TextLayout.triangleCount(string, style: style, quality: .fine, meshes: meshes)
        XCTAssertEqual(meshes.lookupCount, GlyphMeshes.maxLookups)

        // Looked for or not, they all share one face.
        func face(_ family: String?, isBold: Bool = false) -> Face {
            meshes.face(for: nil, family: family, isBold: isBold, isItalic: false)
        }
        XCTAssertTrue(face("No Such Font 0") === face(nil))
        XCTAssertTrue(face("No Such Font 1999") === face(nil))
        XCTAssertTrue(face("No Such Font 1999", isBold: true) === face(nil, isBold: true))
        XCTAssertFalse(face(nil, isBold: true) === face(nil))
        XCTAssertTrue(face("GOST 1") === face("isocp.shx"))
        XCTAssertFalse(face("GOST 1") === face(nil))
    }

    func testLongFontNamesAreIgnored() {
        func names(_ style: TextStyle?, _ family: String? = nil) -> [String] {
            Fonts.request(for: style, family: family, isBold: false, isItalic: false).names
        }
        let limit = Fonts.maxNameLength
        let longest = String(repeating: "a", count: limit), long = longest + "a"
        XCTAssertEqual(names(nil, longest), [longest])
        XCTAssertEqual(names(nil, long), [])
        // Bytes count, not characters.
        XCTAssertEqual(names(nil, String(repeating: "я", count: limit / 2 + 1)), [])
        XCTAssertEqual(names(TextStyle(name: "A", fontFile: long + ".ttf", fontFamily: long)), [])
        XCTAssertEqual(names(TextStyle(name: "A", fontFile: "arial.ttf", fontFamily: long)), ["arial"])

        // Would take minutes if every run went over the name.
        let string = "\\f" + String(repeating: "a", count: 1_000_000) + ";" + String(repeating: "a\\P", count: 20_000)
        XCTAssertEqual(place(MultilineText(string: string, position: .zero, height: 1)).count, 20_000)
        XCTAssertEqual(meshes.lookupCount, 0)
    }

    func testFontsOfAutocadAreNotLookedFor() {
        for i in 0..<300 {
            let style = TextStyle(name: "A", fontFile: "font\(i).shx")
            _ = meshes.face(for: style, family: nil, isBold: false, isItalic: false)
        }
        XCTAssertEqual(meshes.lookupCount, 0)
    }

    func testWindowsFontFiles() {
        func request(_ file: String, family: String? = nil) -> Fonts.Request {
            Fonts.request(
                for: TextStyle(name: "A", fontFile: file, fontFamily: family), family: nil, isBold: false,
                isItalic: false)
        }
        XCTAssertEqual(request("ARIALBD.TTF"), Fonts.Request(names: ["Arial"], isBold: true, isItalic: false))
        XCTAssertEqual(
            request("timesi.ttf"), Fonts.Request(names: ["Times New Roman"], isBold: false, isItalic: true))
        XCTAssertEqual(
            request("arialbi.ttf", family: "Arial"), Fonts.Request(names: ["Arial"], isBold: true, isItalic: true))
        XCTAssertEqual(request("isocpeur.ttf").names, ["isocpeur"])
        // The markup has its own weight.
        XCTAssertFalse(
            Fonts.request(
                for: TextStyle(name: "A", fontFile: "arialbd.ttf"), family: "Arial", isBold: false, isItalic: false
            ).isBold)
    }

    func testFonts() {
        func family(_ style: TextStyle?, _ family: String? = nil, isBold: Bool = false) -> String {
            CTFontCopyFamilyName(Fonts.font(for: style, family: family, isBold: isBold, isItalic: false)) as String
        }
        XCTAssertEqual(family(nil), Fonts.fallbackFamily)
        XCTAssertEqual(family(TextStyle(name: "A", fontFile: "txt.shx")), Fonts.fallbackFamily)
        XCTAssertEqual(family(TextStyle(name: "A", fontFamily: "No Such Font")), Fonts.fallbackFamily)
        // Fonts of drafting standards are narrow.
        let narrow = Fonts.narrowFallbackFamily
        for file in ["isocpeur.shx", "ISOCP2.SHX", "cs_gost2304.shx", "GOST_NoSuch.TTF"] {
            XCTAssertEqual(family(TextStyle(name: "A", fontFile: file)), narrow, file)
        }
        XCTAssertEqual(family(nil, "ISOCTEUR No Such"), narrow)
        XCTAssertEqual(family(TextStyle(name: "A", fontFamily: "ГОСТ нет такого")), narrow)
        XCTAssertEqual(family(nil, "gost" + String(repeating: "a", count: 1_000)), Fonts.fallbackFamily)
        XCTAssertEqual(family(TextStyle(name: "A", fontFamily: "Courier New")), "Courier New")
        XCTAssertEqual(family(TextStyle(name: "A", fontFile: "C:\\Fonts\\helvetica.ttf")), "Helvetica")
        // The markup is stronger than the style, even with a font that is not there.
        XCTAssertEqual(family(TextStyle(name: "A", fontFamily: "Courier New"), "txt.shx"), Fonts.fallbackFamily)

        for name in [nil, "isocp.shx"] {
            let font = Fonts.font(for: nil, family: name, isBold: false, isItalic: false)
            for scalar in "ЖЩЯжщяЁё№°±".unicodeScalars {
                XCTAssertEqual(
                    Face(font).letter(scalar).fontName, CTFontCopyPostScriptName(font) as String, String(scalar))
            }
        }

        let bold = Fonts.font(for: style, family: nil, isBold: true, isItalic: false)
        XCTAssertTrue(CTFontGetSymbolicTraits(bold).contains(.traitBold))
    }
}
