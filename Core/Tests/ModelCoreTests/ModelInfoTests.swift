import XCTest
import ModelCore

final class ModelInfoTests: XCTestCase {
    func testDimensionsTrimZerosOneDecimal() {
        let m = model(min: .init(0, 0, 0), max: .init(120, 80.04, 35.5))
        XCTAssertEqual(ModelInfo.dimensions(m), "120 × 80 × 35.5 mm")
    }

    func testDimensionsInOtherUnits() {
        var m = model(min: .init(0, 0, 0), max: .init(1313.19, 254, 0.5))
        m.displayUnit = .meter
        XCTAssertEqual(ModelInfo.dimensions(m), "1.313 × 0.254 × 0.001 m")
        m.displayUnit = .centimeter
        XCTAssertEqual(ModelInfo.dimensions(m), "131.32 × 25.4 × 0.05 cm")
        m.displayUnit = .inch
        XCTAssertEqual(ModelInfo.dimensions(m), "51.7 × 10 × 0.02 in")
        XCTAssertEqual(ModelInfo.dimensions(m, .russian), "51.7 × 10 × 0.02 дюйм")
    }

    func testSavedPreviewNote() {
        let notes: [(FallbackReason, String, String)] = [
            (.damaged, "Saved preview image — geometry could not be read",
             "Сохранённая картинка — геометрию прочитать не удалось"),
            (.empty, "Saved preview image — no geometry in file",
             "Сохранённая картинка — в файле нет геометрии"),
            (.tooLarge, "Saved preview image — model is too large to draw",
             "Сохранённая картинка — модель слишком велика для отрисовки"),
        ]
        for (reason, english, russian) in notes {
            XCTAssertEqual(UIStrings.english.savedPreviewNote(reason), english)
            XCTAssertEqual(UIStrings.russian.savedPreviewNote(reason), russian)
        }
    }

    /// Shown when there is no picture, or it cannot be decoded.
    func testFallbackReasonAsError() {
        XCTAssertEqual(FallbackReason.damaged.error, .damaged)
        XCTAssertEqual(FallbackReason.empty.error, .empty)
        XCTAssertEqual(FallbackReason.tooLarge.error, .tooLarge)
    }

    func testDimensionsGroupThousandsAndRoundUp() {
        let m = model(min: .init(-1000, 0, 0), max: .init(234.5, 99.96, 0.04))
        XCTAssertEqual(ModelInfo.dimensions(m), "1,234.5 × 100 × 0 mm")
    }

    func testPartsAndTrianglesGrouping() {
        let m = model(parts: 12, triangles: 48210)
        XCTAssertEqual(ModelInfo.parts(m), "Parts: 12")
        XCTAssertEqual(ModelInfo.triangles(m), "Triangles: 48,210")
    }

    func testGroupingKeepsInnerZeros() {
        XCTAssertEqual(ModelInfo.triangles(model(triangles: 999)), "Triangles: 999")
        XCTAssertEqual(ModelInfo.triangles(model(triangles: 1_000_005)), "Triangles: 1,000,005")
    }

    func testApproximateMarksTriangles() {
        var m = model(parts: 1, triangles: 1500); m.isApproximate = true
        XCTAssertEqual(ModelInfo.triangles(m), "Triangles: ≈ 1,500")
    }

    func testPartCountIsIndependentOfParts() {
        var m = model(parts: 1, triangles: 3)
        m.parts.append(m.parts[0])
        XCTAssertEqual(ModelInfo.parts(m), "Parts: 1")
        XCTAssertEqual(m.triangleCount, 6)
    }

    func testDrawingBadgeFlat() {
        var m = model(max: .init(420, 297, 12), parts: 7, triangles: 5)
        m.drawing = DrawingInfo(objectCount: 1234, layerCount: 8, isFlat: true)
        m.sourceLine = "DXF AutoCAD 2013"
        XCTAssertEqual(ModelInfo.lines(m), ["420 × 297 mm", "Objects: 1,234", "Layers: 8", "DXF AutoCAD 2013"])
        XCTAssertEqual(
            ModelInfo.lines(m, .russian),
            ["420 × 297 мм", "Объектов: 1\u{00A0}234", "Слоёв: 8", "DXF AutoCAD 2013"])
    }

    func testDrawingBadgeSpatial() {
        var m = model(max: .init(420, 297, 12.5))
        m.drawing = DrawingInfo(objectCount: 3, layerCount: 1, isFlat: false)
        XCTAssertEqual(ModelInfo.lines(m), ["420 × 297 × 12.5 mm", "Objects: 3", "Layers: 1"])
        XCTAssertEqual(ModelInfo.lines(m, .russian), ["420 × 297 × 12.5 мм", "Объектов: 3", "Слоёв: 1"])
    }

    func testDrawingBadgeUnread() {
        var m = model(max: .init(10, 20, 0))
        m.drawing = DrawingInfo(objectCount: 3, layerCount: 1, isFlat: true)
        m.unreadPartCount = 1500
        m.sourceLine = "DXF"
        XCTAssertEqual(
            ModelInfo.lines(m), ["10 × 20 mm", "Objects: 3", "Layers: 1", "Objects not read: 1,500", "DXF"])
        XCTAssertEqual(
            ModelInfo.lines(m, .russian),
            ["10 × 20 мм", "Объектов: 3", "Слоёв: 1", "Не прочитано объектов: 1\u{00A0}500", "DXF"])
        m.drawing = nil
        XCTAssertEqual(ModelInfo.lines(m)[3], "Parts not read: 1,500")
    }

    func testErrorMessages() {
        XCTAssertEqual(ModelError.empty.message(), "No geometry in file")
        XCTAssertEqual(ModelError.wrongFormat.message(), "Not a valid file of this type")
        XCTAssertEqual(ModelError.damaged.message(), "File is damaged or incomplete")
        XCTAssertEqual(ModelError.tooLarge.message(), "File is too large to preview")
        XCTAssertEqual(ModelError.cancelled.message(), "")
    }

    func testFormatStrings() {
        XCTAssertEqual(UIStrings.english.formatsTitle, "Formats")
        XCTAssertEqual(UIStrings.russian.formatsTitle, "Форматы")
        XCTAssertEqual(UIStrings.english.formatsHint, "Finder keeps icons it has already drawn until the file changes.")
        XCTAssertEqual(UIStrings.russian.formatsHint, "Уже показанные значки Finder обновит, только когда файл изменится.")
    }

    func testShowInDockString() {
        XCTAssertEqual(UIStrings.english.showInDock, "Show in Dock and menu bar")
    }

    func testRussianStrings() {
        let m = model(min: .init(0, 0, 0), max: .init(120, 80.04, 35.5), parts: 12, triangles: 48210)
        XCTAssertEqual(ModelInfo.dimensions(m, .russian), "120 × 80 × 35.5 мм")
        XCTAssertEqual(ModelInfo.parts(m, .russian), "Деталей: 12")
        XCTAssertEqual(ModelInfo.triangles(m, .russian), "Треугольников: 48\u{00A0}210")
        XCTAssertEqual(ModelError.wrongFormat.message(.russian), "Содержимое файла не соответствует его типу")
        XCTAssertEqual(ModelError.damaged.message(.russian), "Файл повреждён или не дочитывается")
        XCTAssertEqual(UIStrings.russian.showInDock, "Показывать в Dock и строке меню")
    }

    func testStringsForLanguage() {
        XCTAssertEqual(UIStrings.forLanguage(.en).unit, "mm")
        XCTAssertEqual(UIStrings.forLanguage(.ru).unit, "мм")
    }

    /// One dummy part holds all the triangles; `parts` only sets the stored count.
    private func model(
        min: SIMD3<Double> = .zero,
        max: SIMD3<Double> = .one,
        parts: Int = 1,
        triangles: Int = 0
    ) -> Model {
        let part = Part(
            name: "part",
            color: nil,
            positions: [.zero],
            normals: [.zero],
            indices: [UInt32](repeating: 0, count: triangles * 3),
            edges: []
        )
        return Model(
            parts: [part],
            boundsMin: min,
            boundsMax: max,
            partCount: parts,
            isApproximate: false
        )
    }
}
