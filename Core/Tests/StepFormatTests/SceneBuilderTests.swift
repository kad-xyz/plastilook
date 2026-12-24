import SceneKit
import XCTest
import simd
import ModelCore
import StepFormat

final class SceneBuilderTests: XCTestCase {
    func testSceneHasNodePerPartWithColors() throws {
        let m = try StepLoader.load(fixture("assembly"), options: .preview)
        let s = SceneBuilder.makeScene(m, appearance: .light)
        let parts = try partsNode(s)
        XCTAssertEqual(parts.childNodes.count, 4)
        XCTAssertEqual(parts.childNodes.filter { $0.name == "pin" }.count, 3)
        assertColor(try surface(parts, "plate").diffuse.contents, (1, 0, 0))
        assertColor(try surface(parts, "pin").diffuse.contents, (0, 0, 1))
    }

    func testPartWithoutColorIsGrey() throws {
        let m = try StepLoader.load(fixture("box"), options: .preview)
        let s = SceneBuilder.makeScene(m, appearance: .dark)
        assertColor(try surface(partsNode(s), "box 1").diffuse.contents, (0.72, 0.74, 0.78))
    }

    func testAlphaBecomesMaterialTransparency() throws {
        var m = try StepLoader.load(fixture("box"), options: .preview)
        m.parts[0].color = .init(1, 0.5, 0, 0.25)
        let material = try surface(partsNode(SceneBuilder.makeScene(m, appearance: .light)), "box 1")
        assertColor(material.diffuse.contents, (1, 0.5, 0))
        XCTAssertEqual(material.transparency, 0.25, accuracy: 1e-6)
    }

    /// SceneKit reads the points back from the buffers: catches a wrong stride or index size.
    func testGeometryMatchesPart() throws {
        let m = try StepLoader.load(fixture("box"), options: .preview)
        let node = try partsNode(SceneBuilder.makeScene(m, appearance: .light)).childNodes[0]
        let edges = try XCTUnwrap(node.childNodes.first?.geometry)
        XCTAssertEqual(node.childNodes.count, 1)
        XCTAssertEqual(node.geometry?.elements.map(\.primitiveCount), [12])
        XCTAssertEqual(edges.elements.map(\.primitiveCount), [12])
        XCTAssertEqual(edges.elements.map(\.primitiveType), [.line])
        for box in [try XCTUnwrap(node.geometry).boundingBox, edges.boundingBox] {
            XCTAssertEqual(simd_distance(SIMD3<Double>(box.min), m.boundsMin), 0, accuracy: 1e-3)
            XCTAssertEqual(simd_distance(SIMD3<Double>(box.max), m.boundsMax), 0, accuracy: 1e-3)
        }
    }

    /// Separate polylines must not be joined, and a polyline of one point has no lines.
    func testPolylinesAreNotJoined() throws {
        var m = try StepLoader.load(fixture("box"), options: .preview)
        m.parts[0].edges = [[.zero, .one, [2, 0, 0]], [[5, 5, 5]], [], [[7, 0, 0], [8, 0, 0]]]
        let node = try partsNode(SceneBuilder.makeScene(m, appearance: .light)).childNodes[0]
        XCTAssertEqual(node.childNodes[0].geometry?.elements.map(\.primitiveCount), [3])
        m.parts[0].edges = []
        XCTAssertTrue(try partsNode(SceneBuilder.makeScene(m, appearance: .light)).childNodes[0].childNodes.isEmpty)
    }

    func testCameraIsOrthographicAndSeesWholeModel() throws {
        let m = try StepLoader.load(fixture("assembly"), options: .preview)
        let s = SceneBuilder.makeScene(m, appearance: .dark)
        let cam = try cameraNode(s)
        XCTAssertTrue(cam.camera!.usesOrthographicProjection)
        let r = SCNRenderer(device: nil); r.scene = s; r.pointOfView = cam
        // Until a frame is drawn there is no viewport and `projectPoint` returns its argument.
        _ = r.snapshot(atTime: 0, with: CGSize(width: 100, height: 100), antialiasingMode: .none)
        for c in corners(of: m) {
            let p = r.projectPoint(c)
            XCTAssertTrue((0...1).contains(Double(p.z)))
        }
    }

    func testCameraIsIsometricWithZUpAndTenPercentMargin() throws {
        let m = try StepLoader.load(fixture("assembly"), options: .preview)
        let s = SceneBuilder.makeScene(m, appearance: .light)
        let cam = try cameraNode(s)
        let axes = [cam.simdWorldFront.x, cam.simdWorldFront.y, cam.simdWorldFront.z]
        for a in axes { XCTAssertEqual(abs(a), 1 / Float(3).squareRoot(), accuracy: 1e-4) }
        XCTAssertLessThan(cam.simdWorldFront.z, 0)
        XCTAssertGreaterThan(cam.simdWorldUp.z, 0.8)
        XCTAssertEqual(cam.simdWorldRight.z, 0, accuracy: 1e-4)

        for aspect in [1.0, 2.0, 0.5] {
            SceneBuilder.fitCamera(in: s, to: m, aspect: aspect)
            let scale = cam.camera!.orthographicScale
            let seen = corners(of: m).map { cam.convertPosition($0, from: nil) }
            let fill = max(seen.map { abs($0.x) / (scale * aspect) }.max()!, seen.map { abs($0.y) / scale }.max()!)
            XCTAssertEqual(fill, 0.8, accuracy: 1e-4, "aspect \(aspect)")
        }
    }

    /// `SCNView` turns its own copy of the camera, without child nodes. The light must follow it:
    /// the opposite sides of a grey box look the same after half a turn.
    func testLightFollowsAnyCamera() throws {
        var m = try StepLoader.load(fixture("box"), options: .preview)
        m.parts[0].edges = []
        let s = SceneBuilder.makeScene(m, appearance: .light)
        let original = try cameraNode(s)
        func shades(_ turn: simd_quatf) throws -> [Int] {
            let node = SCNNode()
            node.camera = original.camera
            node.simdTransform = original.simdTransform
            node.simdRotate(by: turn, aroundTarget: SIMD3<Float>((m.boundsMin + m.boundsMax) / 2))
            let r = SCNRenderer(device: nil); r.scene = s; r.pointOfView = node
            let image = r.snapshot(atTime: 0, with: CGSize(width: 200, height: 200), antialiasingMode: .none)
            let p = pixels(try XCTUnwrap(image.cgImage(forProposedRect: nil, context: nil, hints: nil)))
            // The top, the left side and the right side.
            return [(100, 40), (80, 120), (120, 120)].map { Int(p[($0.1 * 200 + $0.0) * 4]) }
        }
        let front = try shades(simd_quatf(angle: 0, axis: [0, 0, 1]))
        XCTAssertGreaterThan(front[0], front[1] + 10)
        XCTAssertGreaterThan(front[1], front[2] + 10)
        XCTAssertGreaterThan(front[2], 80)
        XCTAssertLessThan(front[0], 190)
        for (a, b) in zip(front, try shades(simd_quatf(angle: .pi, axis: [0, 0, 1]))) {
            XCTAssertEqual(a, b, accuracy: 2)
        }
    }

    /// The only face of the file is seen from its back side too, and equally bright.
    func testOpenSurfaceIsLitFromBothSides() throws {
        var m = try StepLoader.load(fixture("surface"), options: .thumbnail)
        let size = CGSize(width: 64, height: 64)
        let front = pixels(try XCTUnwrap(ThumbnailRenderer.render(m, size: size, scale: 1)))
        for i in stride(from: 0, to: m.parts[0].indices.count, by: 3) { m.parts[0].indices.swapAt(i, i + 1) }
        m.parts[0].normals = m.parts[0].normals.map { -$0 }
        let back = pixels(try XCTUnwrap(ThumbnailRenderer.render(m, size: size, scale: 1)))
        let center = (32 * 64 + 32) * 4
        XCTAssertGreaterThan(front[center], 100)
        XCTAssertEqual(Int(front[center]), Int(back[center]), accuracy: 2)
    }

    func testApplyChangesAppearanceInPlace() throws {
        let m = try StepLoader.load(fixture("assembly"), options: .preview)
        let s = SceneBuilder.makeScene(m, appearance: .light)
        let nodes = try partsNode(s).childNodes
        /// The edges keep their colors: dark on the red plate, light on the blue pins.
        func check(_ background: (Double, Double, Double)) {
            assertColor(s.background.contents, background)
            for node in nodes {
                let edge = node.name == "plate" ? 0.15 : 0.85
                assertColor(node.childNodes[0].geometry?.firstMaterial?.diffuse.contents, (edge, edge, edge))
            }
        }
        check((0.96, 0.96, 0.97))
        SceneBuilder.apply(.dark, to: s)
        check((0.13, 0.13, 0.14))
        XCTAssertEqual(try partsNode(s).childNodes, nodes)
        SceneBuilder.apply(.light, to: s)
        check((0.96, 0.96, 0.97))
    }

    func testThumbnailIsNotBlankAndHasTransparentCorner() throws {
        let m = try StepLoader.load(fixture("box"), options: .thumbnail)
        let img = try XCTUnwrap(ThumbnailRenderer.render(m, size: .init(width: 256, height: 256), scale: 1))
        XCTAssertEqual(img.width, 256)
        XCTAssertEqual(alpha(img, x: 0, y: 0), 0)
        XCTAssertGreaterThan(alpha(img, x: 128, y: 128), 0.9)
    }

    func testThumbnailSizeScaleAndFit() throws {
        let m = try StepLoader.load(fixture("assembly"), options: .thumbnail)
        for size in [CGSize(width: 128, height: 64), CGSize(width: 64, height: 128)] {
            let img = try XCTUnwrap(ThumbnailRenderer.render(m, size: size, scale: 2))
            XCTAssertEqual(img.width, Int(size.width) * 2)
            XCTAssertEqual(img.height, Int(size.height) * 2)
            let p = pixels(img)
            var opaque = 0
            for y in 0..<img.height {
                for x in 0..<img.width where p[(y * img.width + x) * 4 + 3] > 0 {
                    opaque += 1
                    // 10 % on each side, less a pixel for lines on the border.
                    XCTAssertTrue(Double(x) >= Double(img.width) * 0.1 - 2 && Double(x) <= Double(img.width) * 0.9 + 1)
                    XCTAssertTrue(Double(y) >= Double(img.height) * 0.1 - 2 && Double(y) <= Double(img.height) * 0.9 + 1)
                }
            }
            XCTAssertGreaterThan(opaque, 1000)
        }
        XCTAssertNil(ThumbnailRenderer.render(m, size: .zero, scale: 1))
    }

    /// The part is light grey, so dark pixels inside it can only be edges.
    func testThumbnailShowsEdges() throws {
        var m = try StepLoader.load(fixture("box"), options: .thumbnail)
        let with = try XCTUnwrap(ThumbnailRenderer.render(m, size: .init(width: 256, height: 256), scale: 1))
        m.parts[0].edges = []
        let without = try XCTUnwrap(ThumbnailRenderer.render(m, size: .init(width: 256, height: 256), scale: 1))
        XCTAssertGreaterThan(darkPixels(with), 200)
        XCTAssertEqual(darkPixels(without), 0)
    }

    func testThumbnailRendersOffMainThread() throws {
        let m = try StepLoader.load(fixture("box"), options: .thumbnail)
        let done = expectation(description: "rendered")
        DispatchQueue.global().async {
            XCTAssertFalse(Thread.isMainThread)
            XCTAssertNotNil(ThumbnailRenderer.render(m, size: .init(width: 64, height: 64), scale: 2))
            done.fulfill()
        }
        wait(for: [done], timeout: 30)   // blocks the main thread only through the run loop
    }

    // MARK: - Helpers

    private func fixture(_ name: String) -> URL {
        Bundle.module.url(forResource: name, withExtension: "step", subdirectory: "Fixtures")!
    }

    private func partsNode(_ s: SCNScene) throws -> SCNNode {
        try XCTUnwrap(s.rootNode.childNode(withName: SceneBuilder.partsNodeName, recursively: false))
    }

    private func cameraNode(_ s: SCNScene) throws -> SCNNode {
        try XCTUnwrap(s.rootNode.childNode(withName: SceneBuilder.cameraNodeName, recursively: true))
    }

    private func surface(_ parts: SCNNode, _ name: String) throws -> SCNMaterial {
        try XCTUnwrap(parts.childNodes.first { $0.name == name }?.geometry?.firstMaterial)
    }

    private func corners(of m: Model) -> [SCNVector3] {
        (0..<8).map { i in
            SCNVector3(
                i & 1 == 0 ? m.boundsMin.x : m.boundsMax.x,
                i & 2 == 0 ? m.boundsMin.y : m.boundsMax.y,
                i & 4 == 0 ? m.boundsMin.z : m.boundsMax.z)
        }
    }

    private func assertColor(_ contents: Any?, _ rgb: (Double, Double, Double), line: UInt = #line) {
        guard let c = (contents as? NSColor)?.usingColorSpace(.sRGB) else { return XCTFail("no color", line: line) }
        XCTAssertEqual(c.redComponent, rgb.0, accuracy: 1e-3, line: line)
        XCTAssertEqual(c.greenComponent, rgb.1, accuracy: 1e-3, line: line)
        XCTAssertEqual(c.blueComponent, rgb.2, accuracy: 1e-3, line: line)
    }

    /// RGBA, premultiplied, the top row first.
    private func pixels(_ img: CGImage) -> [UInt8] {
        var data = [UInt8](repeating: 0, count: img.width * img.height * 4)
        data.withUnsafeMutableBytes {
            let c = CGContext(
                data: $0.baseAddress, width: img.width, height: img.height, bitsPerComponent: 8,
                bytesPerRow: img.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            c.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
        }
        return data
    }

    private func alpha(_ img: CGImage, x: Int, y: Int) -> Double {
        Double(pixels(img)[(y * img.width + x) * 4 + 3]) / 255
    }

    private func darkPixels(_ img: CGImage) -> Int {
        let p = pixels(img)
        return stride(from: 0, to: p.count, by: 4).filter { p[$0 + 3] == 255 && p[$0] < 80 }.count
    }
}
