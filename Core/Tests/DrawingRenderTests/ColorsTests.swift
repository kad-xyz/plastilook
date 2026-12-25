import DrawingModel
@testable import DrawingRender
import XCTest

final class ColorsTests: XCTestCase {
    private let red = SIMD4<Float>(1, 0, 0, 1), blue = SIMD4<Float>(0, 0, 1, 1)

    func testAciColors() {
        let expected: [UInt8: SIMD3<Float>] = [
            1: SIMD3(255, 0, 0), 2: SIMD3(255, 255, 0), 3: SIMD3(0, 255, 0), 4: SIMD3(0, 255, 255),
            5: SIMD3(0, 0, 255), 6: SIMD3(255, 0, 255), 8: SIMD3(128, 128, 128), 9: SIMD3(192, 192, 192),
            10: SIMD3(255, 0, 0), 11: SIMD3(255, 170, 170), 19: SIMD3(79, 53, 53), 30: SIMD3(255, 127, 0),
            50: SIMD3(255, 255, 0), 90: SIMD3(0, 255, 0), 130: SIMD3(0, 255, 255), 170: SIMD3(0, 0, 255),
            210: SIMD3(255, 0, 255), 249: SIMD3(79, 53, 59), 250: SIMD3(51, 51, 51), 254: SIMD3(190, 190, 190),
            255: SIMD3(255, 255, 255),
        ]
        for (index, color) in expected { XCTAssertEqual(Colors.aci(index), color / 255, "\(index)") }
        for index in UInt8.min...UInt8.max {
            XCTAssertEqual(Colors.aci(index) == nil, index == 0 || index == 7, "\(index)")
        }
    }

    func testAciHuesAreSymmetric() {
        // 24 hues go around the circle: a third of it moves red to green and green to blue.
        for index in 10..<250 {
            let turned = 10 + (index - 10 + 80) % 240
            guard let a = Colors.aci(UInt8(index)), let b = Colors.aci(UInt8(turned)) else {
                return XCTFail("no color \(index)")
            }
            XCTAssertEqual(b, SIMD3(a.z, a.x, a.y), "\(index)")
        }
    }

    private func resolve(
        _ p: EntityProperties, layers: [String: Layer], insertColor: Colors.Resolved?
    ) -> Colors.Resolved {
        let looks = LookTable(layers: layers, lineTypes: [:]), look = looks.look(of: p)
        return Colors.resolve(look, layer: looks.layers[look.layer], insertColor: insertColor)
    }

    func testColorByLayerAndByBlock() {
        let layers = [
            "WALLS": Layer(name: "Walls", color: .index(1)), "PLAIN": Layer(name: "Plain"),
            "ODD": Layer(name: "Odd", color: .byLayer), "ODDER": Layer(name: "Odder", color: .byBlock),
        ]
        func resolve(_ color: EntityColor, layer: String = "walls", insert: Colors.Resolved? = nil) -> Colors.Resolved {
            self.resolve(EntityProperties(layer: layer, color: color), layers: layers, insertColor: insert)
        }
        XCTAssertEqual(resolve(.byLayer), .color(red))
        for layer in ["Plain", "Odd", "Odder", "Missing"] {
            XCTAssertEqual(resolve(.byLayer, layer: layer, insert: .color(blue)), .foreground(alpha: 1), layer)
        }
        XCTAssertEqual(resolve(.byBlock), .foreground(alpha: 1))
        XCTAssertEqual(resolve(.byBlock, insert: .color(blue)), .color(blue))
        XCTAssertEqual(resolve(.byBlock, insert: .foreground(alpha: 1)), .foreground(alpha: 1))
        XCTAssertEqual(resolve(.index(5), insert: .color(red)), .color(blue))
        XCTAssertEqual(resolve(.index(7)), .foreground(alpha: 1))
        XCTAssertEqual(resolve(.index(0)), .foreground(alpha: 1))
        XCTAssertEqual(resolve(.rgb(255, 51, 0)), .color(SIMD4(1, 0.2, 0, 1)))
    }

    func testTransparency() {
        let layers = ["GLASS": Layer(name: "Glass", color: .index(5), transparency: 0.25)]
        func resolve(
            _ transparency: Double?, layer: String = "Glass", color: EntityColor = .byLayer,
            insert: Colors.Resolved? = nil
        ) -> Colors.Resolved {
            self.resolve(
                EntityProperties(layer: layer, color: color, transparency: transparency),
                layers: layers, insertColor: insert)
        }
        XCTAssertEqual(resolve(nil), .color(SIMD4(0, 0, 1, 0.25)))
        XCTAssertEqual(resolve(0.5), .color(SIMD4(0, 0, 1, 0.5)))
        XCTAssertEqual(resolve(nil, color: .index(7)), .foreground(alpha: 0.25))
        XCTAssertEqual(resolve(0.5, layer: "0"), .foreground(alpha: 0.5))
        // Only the color comes from the insert.
        XCTAssertEqual(resolve(0.5, color: .byBlock, insert: .color(red)), .color(SIMD4(1, 0, 0, 0.5)))
        XCTAssertEqual(resolve(7), .color(SIMD4(0, 0, 1, 1)))
        XCTAssertEqual(resolve(-1), .color(SIMD4(0, 0, 1, 0)))
        XCTAssertEqual(resolve(.nan), .color(SIMD4(0, 0, 1, 1)))
    }
}
