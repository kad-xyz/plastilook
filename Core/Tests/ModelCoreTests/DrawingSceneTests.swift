import AppKit
import SceneKit
import XCTest
import simd
import ModelCore

/// The scene, the colors and the thumbnail of drawings built by hand.
final class DrawingSceneTests: XCTestCase {
    func testPartWithOnlyEdgesMakesANode() throws {
        for isFlat in [true, false] {
            let nodes = try partNodes(SceneBuilder.makeScene(drawing([line()], isFlat: isFlat), appearance: .light))
            XCTAssertEqual(nodes.map(\.name), ["line"])
            XCTAssertNil(nodes[0].geometry)
            XCTAssertEqual(nodes[0].childNodes.map { $0.geometry?.elements.map(\.primitiveCount) }, [[1]])
        }
    }

    func testEdgeColorIsUsed() throws {
        for isFlat in [true, false] {
            let model = drawing([line([1, 0, 0, 0.5]), square([0, 0, 1, 1])], isFlat: isFlat)
            let nodes = try partNodes(SceneBuilder.makeScene(model, appearance: .light))
            let lines = try lineMaterial(nodes[0])
            assertColor(lines, [1, 0, 0, 1])
            XCTAssertEqual(lines.transparency, 0.5, accuracy: 1e-6)
            assertColor(try fillMaterial(nodes[1]), [0, 0, 1, 1])
        }
    }

    func testNilColorsFollowAppearance() throws {
        for isFlat in [true, false] {
            let model = drawing([square(nil), line(), line([1, 1, 0, 1])], isFlat: isFlat)
            let scene = SceneBuilder.makeScene(model, appearance: .light)
            let nodes = try partNodes(scene)
            for appearance in [SceneAppearance.light, .dark, .light] {
                SceneBuilder.apply(appearance, to: scene)
                let foreground = SceneBuilder.foregroundColor(on: appearance)
                XCTAssertEqual(foreground.x < 0.3, appearance == .light)
                XCTAssertEqual(foreground.x > 0.7, appearance == .dark)
                assertColor(try fillMaterial(nodes[0]), foreground)
                assertColor(try lineMaterial(nodes[1]), foreground)
                // Starts from the color of the file every time.
                assertColor(try lineMaterial(nodes[2]), SceneBuilder.displayColor([1, 1, 0, 1], on: appearance))
            }
        }
    }

    func testDisplayColor() {
        let yellow = SceneBuilder.displayColor([1, 1, 0, 0.5], on: .light)
        XCTAssertGreaterThanOrEqual(contrast(yellow, lightBackground), 1.999)
        XCTAssertLessThan(contrast(yellow, lightBackground), 2.05)
        XCTAssertEqual(yellow.x, yellow.y, accuracy: 1e-5)
        XCTAssertGreaterThan(yellow.x, 0.5)
        XCTAssertEqual(yellow.z, 0)
        XCTAssertEqual(yellow.w, 0.5)

        // Lighter than the background: becomes darker than it.
        let white = SceneBuilder.displayColor([1, 1, 1, 1], on: .light)
        XCTAssertGreaterThanOrEqual(contrast(white, lightBackground), 1.999)
        XCTAssertLessThan(white.x, 0.96)

        let black = SceneBuilder.displayColor([0, 0, 0, 1], on: .dark)
        XCTAssertGreaterThanOrEqual(contrast(black, darkBackground), 1.999)
        XCTAssertGreaterThan(black.x, 0.13)

        XCTAssertEqual(SceneBuilder.displayColor([1, 0, 0, 1], on: .light), [1, 0, 0, 1])
        XCTAssertEqual(SceneBuilder.displayColor([1, 1, 1, 1], on: .dark), [1, 1, 1, 1])
    }

    /// Light grays of filled areas stay apart, and white does not become gray.
    func testDisplayColorOfAreas() throws {
        let light: SIMD4<Float> = [0.91, 0.91, 0.91, 1]
        XCTAssertEqual(SceneBuilder.displayColor(light, isArea: true, on: .light), light)
        XCTAssertNotEqual(SceneBuilder.displayColor(light, on: .light), light)
        let white = SceneBuilder.displayColor([1, 1, 1, 1], isArea: true, on: .light)
        XCTAssertGreaterThanOrEqual(contrast(white, lightBackground), 1.099)
        XCTAssertGreaterThan(white.x, 0.9)

        // The same on dark: a dark gray stays, and black becomes only a little lighter.
        let dark: SIMD4<Float> = [0.2, 0.2, 0.2, 1]
        XCTAssertEqual(SceneBuilder.displayColor(dark, isArea: true, on: .dark), dark)
        XCTAssertNotEqual(SceneBuilder.displayColor(dark, on: .dark), dark)
        let background: SIMD4<Float> = [0.13, 0.13, 0.14, 1]
        let shifted = SceneBuilder.displayColor(background, isArea: true, on: .dark)
        XCTAssertGreaterThanOrEqual(contrast(shifted, darkBackground), 1.099)
        XCTAssertLessThan(contrast(shifted, darkBackground), 1.12)
        XCTAssertGreaterThan(shifted.x, background.x)
        XCTAssertLessThan(shifted.x, 0.2)
        // Black is dark enough to stand out from the background as it is.
        XCTAssertEqual(SceneBuilder.displayColor([0, 0, 0, 1], isArea: true, on: .dark), [0, 0, 0, 1])

        var area = square(light)
        area.isArea = true
        assertPixel(try pixel(drawing([area], isFlat: true), x: 32, y: 20), [232, 232, 232, 255])
    }

    func testFlatDrawingLooksFromAbove() throws {
        let camera = try cameraNode(drawing([line()], isFlat: true))
        XCTAssertEqual(simd_distance(camera.simdWorldFront, [0, 0, -1]), 0, accuracy: 1e-4)
        XCTAssertEqual(simd_distance(camera.simdWorldUp, [0, 1, 0]), 0, accuracy: 1e-4)

        let spatial = try cameraNode(drawing([line()], isFlat: false))
        XCTAssertEqual(simd_distance(spatial.simdWorldFront, simd_normalize([-1, 1, -1])), 0, accuracy: 1e-4)
    }

    func testInitialViewWinsOverFlat() throws {
        var model = drawing([line()], isFlat: true)
        model.initialView = InitialView(direction: [0, 1, 0], up: [0, 0, 1])
        let camera = try cameraNode(model)
        XCTAssertEqual(simd_distance(camera.simdWorldFront, [0, 1, 0]), 0, accuracy: 1e-4)
        XCTAssertEqual(simd_distance(camera.simdWorldUp, [0, 0, 1]), 0, accuracy: 1e-4)
    }

    func testFlatMaterialsIgnoreDepthAndLight() throws {
        let parts = [square([1, 0, 0, 1], edges: true), square([0, 0, 1, 1]), line()]
        let flat = try partNodes(SceneBuilder.makeScene(drawing(parts, isFlat: true), appearance: .light))
        let materials = try [fillMaterial(flat[0]), fillMaterial(flat[1]), lineMaterial(flat[0]), lineMaterial(flat[2])]
        for material in materials {
            XCTAssertEqual(material.lightingModel, .constant)
            XCTAssertFalse(material.readsFromDepthBuffer)
            XCTAssertFalse(material.writesToDepthBuffer)
        }
        // In the order of the parts, but the lines of a part with a surface come after all.
        XCTAssertLessThan(flat[0].renderingOrder, flat[1].renderingOrder)
        for node in [flat[0], flat[2]] {
            XCTAssertGreaterThan(try XCTUnwrap(node.childNodes.first).renderingOrder, flat[1].renderingOrder)
        }

        let spatial = try partNodes(SceneBuilder.makeScene(drawing(parts, isFlat: false), appearance: .light))
        XCTAssertEqual(try fillMaterial(spatial[0]).lightingModel, .lambert)
        XCTAssertNotNil(try lineMaterial(spatial[0]).value(forKey: "edgeShift"))
        for material in try [fillMaterial(spatial[0]), lineMaterial(spatial[0])] {
            XCTAssertTrue(material.readsFromDepthBuffer)
            XCTAssertTrue(material.writesToDepthBuffer)
        }
    }

    func testThumbnailOfDrawingHasWhiteBackground() throws {
        for isFlat in [true, false] {
            let corner = try pixel(drawing([line()], isFlat: isFlat), x: 0, y: 0)
            XCTAssertEqual(corner, [255, 255, 255, 255])
        }
    }

    /// The colors come out as given, and a later part covers an earlier one whatever their heights:
    /// a fill another fill or lines, which letters rely on, and lines a translucent fill.
    func testFlatDrawingIsPaintedInOrder() throws {
        let grey = square([0.5, 0.5, 0.5, 1], z: 5)
        let blue = square([0, 0, 1, 1], z: 0)
        let glass = square([0, 0, 1, 0.5], z: 9)
        assertPixel(try pixel(drawing([grey], isFlat: true), x: 32, y: 20), [128, 128, 128, 255])
        assertPixel(try pixel(drawing([grey, blue], isFlat: true), x: 32, y: 20), [0, 0, 255, 255])

        let mixed = try pixel(drawing([grey, glass], isFlat: true), x: 32, y: 20)
        XCTAssertLessThan(mixed[0], 110)
        XCTAssertGreaterThan(mixed[0], 20)
        XCTAssertGreaterThan(mixed[2], 160)

        // Red lines close to each other fill the middle, below the glass by height.
        var lines = line([1, 0, 0, 1])
        lines.edges = (0...200).map { i in
            let y = 4 + Float(i) / 100
            return [[0, y, 0], [10, y, 0]]
        }
        assertPixel(try pixel(drawing([grey, glass, lines], isFlat: true), x: 32, y: 32), [255, 0, 0, 255])
        assertPixel(try pixel(drawing([lines, blue], isFlat: true), x: 32, y: 32), [0, 0, 255, 255])
    }

    func testBmpPictureIsUsable() throws {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: 20, height: 10, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 20, height: 10))
        let picture = NSBitmapImageRep(cgImage: try XCTUnwrap(context.makeImage()))
        let bmp = try XCTUnwrap(picture.representation(using: .bmp, properties: [:]))
        XCTAssertTrue(SavedPicture.isUsable(bmp))
        XCTAssertEqual(SavedPicture.image(bmp, maxSide: 10)?.width, 10)
        XCTAssertTrue(SavedPicture.isUsable(try XCTUnwrap(picture.representation(using: .png, properties: [:]))))
        XCTAssertFalse(SavedPicture.isUsable(try XCTUnwrap(picture.representation(using: .jpeg, properties: [:]))))
    }

    /// What is written for SceneKit, which reads it as it is: points without a gap, and pairs of indices.
    func testDataOfLines() throws {
        var part = line()
        part.edges = [[[1, 2, 3], [4, 5, 6], [7, 8, 9]], [[90, 90, 90]], [[-1, 0.5, 2], [3, 4, 1e6]]]
        let root = try partNodes(SceneBuilder.makeScene(drawing([part], isFlat: false), appearance: .light))
        let all = root + root.flatMap(\.childNodes)
        let geometry = try XCTUnwrap(all.compactMap(\.geometry).first { $0.elements.first?.primitiveType == .line })
        let source = try XCTUnwrap(geometry.sources(for: .vertex).first)
        XCTAssertEqual(source.vectorCount, 5)
        XCTAssertEqual(source.componentsPerVector, 3)
        XCTAssertEqual(source.bytesPerComponent, 4)
        XCTAssertTrue(source.usesFloatComponents)
        XCTAssertEqual(source.dataOffset, 0)
        XCTAssertEqual(source.dataStride, 12)
        XCTAssertEqual(numbers(source.data), [1, 2, 3, 4, 5, 6, 7, 8, 9, -1, 0.5, 2, 3, 4, 1e6] as [Float])

        XCTAssertEqual(geometry.elements.count, 1)
        let element = geometry.elements[0]
        XCTAssertEqual(element.primitiveCount, 3)
        XCTAssertEqual(element.bytesPerIndex, 4)
        XCTAssertEqual(numbers(element.data), [0, 1, 1, 2, 3, 4] as [UInt32])
    }

    private func numbers<T: BitwiseCopyable>(_ data: Data) -> [T] {
        stride(from: 0, to: data.count, by: MemoryLayout<T>.size).map { offset in
            data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: T.self) }
        }
    }

    // MARK: - Helpers

    private let lightBackground = SIMD4<Float>(0.96, 0.96, 0.97, 1)
    private let darkBackground = SIMD4<Float>(0.13, 0.13, 0.14, 1)

    private func drawing(_ parts: [Part], isFlat: Bool) -> Model {
        Model(
            parts: parts, boundsMin: [0, 0, 0], boundsMax: [10, 10, 10], partCount: parts.count,
            isApproximate: false, drawing: DrawingInfo(objectCount: parts.count, layerCount: 1, isFlat: isFlat))
    }

    private func line(_ color: SIMD4<Float>? = nil) -> Part {
        Part(
            name: "line", color: nil, positions: [], normals: [], indices: [],
            edges: [[[0, 0, 0], [10, 10, 0]]], edgeColor: color)
    }

    private func square(_ color: SIMD4<Float>?, z: Float = 0, edges: Bool = false) -> Part {
        let corners: [SIMD3<Float>] = [[0, 0, z], [10, 0, z], [10, 10, z], [0, 10, z]]
        return Part(
            name: "square", color: color, positions: corners, normals: Array(repeating: [0, 0, 1], count: 4),
            indices: [0, 1, 2, 0, 2, 3], edges: edges ? [corners] : [])
    }

    private func partNodes(_ scene: SCNScene) throws -> [SCNNode] {
        try XCTUnwrap(scene.rootNode.childNode(withName: SceneBuilder.partsNodeName, recursively: false)).childNodes
    }

    private func cameraNode(_ model: Model) throws -> SCNNode {
        let scene = SceneBuilder.makeScene(model, appearance: .light)
        return try XCTUnwrap(scene.rootNode.childNode(withName: SceneBuilder.cameraNodeName, recursively: false))
    }

    private func fillMaterial(_ node: SCNNode) throws -> SCNMaterial {
        try XCTUnwrap(node.geometry?.firstMaterial)
    }

    private func lineMaterial(_ node: SCNNode) throws -> SCNMaterial {
        try XCTUnwrap(node.childNodes.first?.geometry?.firstMaterial)
    }

    /// Without alpha, which is the transparency of the material.
    private func assertColor(_ material: SCNMaterial, _ rgb: SIMD4<Float>, line: UInt = #line) {
        guard let color = (material.diffuse.contents as? NSColor)?.usingColorSpace(.sRGB) else {
            return XCTFail("no color", line: line)
        }
        XCTAssertEqual(Float(color.redComponent), rgb.x, accuracy: 1e-3, line: line)
        XCTAssertEqual(Float(color.greenComponent), rgb.y, accuracy: 1e-3, line: line)
        XCTAssertEqual(Float(color.blueComponent), rgb.z, accuracy: 1e-3, line: line)
    }

    private func assertPixel(_ pixel: [Int], _ expected: [Int], line: UInt = #line) {
        for (a, b) in zip(pixel, expected) { XCTAssertEqual(a, b, accuracy: 3, "\(pixel)", line: line) }
    }

    /// RGBA of one pixel of a 64 × 64 thumbnail; the first row is the top one.
    private func pixel(_ model: Model, x: Int, y: Int) throws -> [Int] {
        let size = CGSize(width: 64, height: 64)
        let image = try XCTUnwrap(ThumbnailRenderer.render(model, size: size, scale: 1))
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        var data = [UInt8](repeating: 0, count: 64 * 64 * 4)
        try data.withUnsafeMutableBytes {
            let context = try XCTUnwrap(CGContext(
                data: $0.baseAddress, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 64 * 4,
                space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(image, in: CGRect(origin: .zero, size: size))
        }
        return data[(y * 64 + x) * 4..<(y * 64 + x) * 4 + 4].map { Int($0) }
    }

    /// As defined by WCAG.
    private func contrast(_ a: SIMD4<Float>, _ b: SIMD4<Float>) -> Float {
        func luminance(_ color: SIMD4<Float>) -> Float {
            let linear: [Float] = [color.x, color.y, color.z].map { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
            return 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2]
        }
        let (first, second) = (luminance(a), luminance(b))
        return (max(first, second) + 0.05) / (min(first, second) + 0.05)
    }
}
