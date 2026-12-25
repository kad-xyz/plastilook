import DrawingModel
import XCTest

final class DrawingTests: XCTestCase {
    func testKeyIgnoresCase() {
        XCTAssertEqual(Drawing.key("Контур"), Drawing.key("КОНТУР"))
        XCTAssertEqual(Drawing.key("Walls"), "WALLS")
        XCTAssertNotEqual(Drawing.key("Контур"), Drawing.key("Осевая"))
    }

    func testUnitsToMillimeters() {
        XCTAssertEqual(DrawingUnits.inches.millimeters, 25.4)
        XCTAssertEqual(DrawingUnits.feet.millimeters, 304.8)
        XCTAssertEqual(DrawingUnits.millimeters.millimeters, 1)
        XCTAssertEqual(DrawingUnits.meters.millimeters, 1000)
        XCTAssertNil(DrawingUnits.unitless.millimeters)
    }
}
