import AppKit
import SceneKit
import XCTest
import simd
import ModelCore

/// The scene and the thumbnail of a model built by hand, without a file reader.
/// `SceneBuilderTests` in `StepFormatTests` covers the details on real files.
final class SceneTests: XCTestCase {
    func testSceneHasPartsAndCameraNodes() throws {
        let root = SceneBuilder.makeScene(twoTetrahedra, appearance: .light).rootNode
        XCTAssertNotNil(root.childNode(withName: "parts", recursively: false))
        let camera = try XCTUnwrap(root.childNode(withName: "camera", recursively: false))
        XCTAssertNotNil(camera.camera)
    }

    func testSceneHasOneGeometryPerPart() throws {
        let root = SceneBuilder.makeScene(twoTetrahedra, appearance: .light).rootNode
        let parts = try XCTUnwrap(root.childNode(withName: "parts", recursively: false)).childNodes
        XCTAssertEqual(parts.map(\.name), ["red", "plain"])
        XCTAssertEqual(parts.map { $0.geometry?.elements.map(\.primitiveCount) }, [[4], [4]])
        XCTAssertFalse(try XCTUnwrap(parts[0].geometry) === parts[1].geometry)
        // Only the first part has edges: three segments of one polyline.
        XCTAssertEqual(parts.map(\.childNodes.count), [1, 0])
        XCTAssertEqual(parts[0].childNodes.first?.geometry?.elements.map(\.primitiveCount), [3])
    }

    func testCameraStartsFromInitialView() throws {
        var model = twoTetrahedra
        // From the right, slightly rolled; then straight down; then a view without a direction.
        let rolled = InitialView(direction: [-1, 0, 0], up: simd_normalize([0, 0.2, 1]))
        let fromAbove = InitialView(direction: [0, 0, -2], up: [0, 3, 0])
        for view in [rolled, fromAbove] {
            model.initialView = view
            let scene = SceneBuilder.makeScene(model, appearance: .light)
            let camera = try XCTUnwrap(scene.rootNode.childNode(withName: "camera", recursively: false))
            XCTAssertEqual(simd_distance(camera.simdWorldFront, simd_normalize(view.direction)), 0, accuracy: 1e-4)
            XCTAssertEqual(simd_distance(camera.simdWorldUp, simd_normalize(view.up)), 0, accuracy: 1e-4)
            // On the axis through the center, with the whole model in front of it.
            let center = camera.simdConvertPosition([15, 5, 5], from: nil)
            XCTAssertEqual(center.x, 0, accuracy: 1e-3)
            XCTAssertEqual(center.y, 0, accuracy: 1e-3)
            XCTAssertLessThan(Double(center.z), -(camera.camera?.zNear ?? 0))
        }

        model.initialView = nil
        let usual = try cameraFront(model)
        for broken in [InitialView(direction: .zero, up: [0, 0, 1]), InitialView(direction: [0, 0, 1], up: [0, 0, 1])] {
            model.initialView = broken
            XCTAssertEqual(try cameraFront(model), usual)
        }
    }

    /// The color of edges follows the part they are drawn on, not the background.
    func testEdgesContrastWithTheirPart() throws {
        var model = twoTetrahedra
        let part = model.parts[0]
        let cases: [(color: SIMD4<Float>?, edge: Double)] = [
            ([1, 1, 1, 1], 0.15), (nil, 0.15), ([1, 0, 0, 1], 0.15),
            ([0, 0, 0, 1], 0.85), ([0.25, 0.25, 0.25, 1], 0.85),
        ]
        model.parts = cases.map { item in
            var copy = part
            copy.color = item.color
            return copy
        }
        for appearance in [SceneAppearance.light, .dark] {
            let scene = SceneBuilder.makeScene(model, appearance: .light)
            SceneBuilder.apply(appearance, to: scene)
            let parts = try XCTUnwrap(scene.rootNode.childNode(withName: "parts", recursively: false))
            for (node, item) in zip(parts.childNodes, cases) {
                let edges = try XCTUnwrap(node.childNodes.first?.geometry?.firstMaterial)
                let color = try XCTUnwrap((edges.diffuse.contents as? NSColor)?.usingColorSpace(.sRGB))
                XCTAssertEqual(color.redComponent, item.edge, accuracy: 1e-3, "\(String(describing: item.color))")
            }
        }
    }

    func testThumbnailHasRequestedSizeAndShowsModel() throws {
        let size = CGSize(width: 96, height: 64)
        let image = try XCTUnwrap(ThumbnailRenderer.render(twoTetrahedra, size: size, scale: 2))
        XCTAssertEqual(image.width, 192)
        XCTAssertEqual(image.height, 128)

        let bitmap = NSBitmapImageRep(cgImage: image)
        XCTAssertEqual(try XCTUnwrap(bitmap.colorAt(x: 0, y: 0)).alphaComponent, 0)
        var opaque = 0
        for y in 0..<image.height {
            for x in 0..<image.width where (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.9 { opaque += 1 }
        }
        XCTAssertGreaterThan(opaque, 500)
    }

    func testThumbnailOfModelWithoutPartsIsTheSavedPicture() throws {
        var model = twoTetrahedra
        let size = CGSize(width: 32, height: 32)
        XCTAssertEqual(ThumbnailRenderer.image(of: model, size: size, scale: 2)?.width, 64)

        model.parts = []
        XCTAssertNil(ThumbnailRenderer.image(of: model, size: size, scale: 2))
        model.fallbackImage = Data("not a picture".utf8)
        XCTAssertNil(ThumbnailRenderer.image(of: model, size: size, scale: 2))

        let context = try XCTUnwrap(CGContext(
            data: nil, width: 200, height: 100, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 200, height: 100))
        let picture = NSBitmapImageRep(cgImage: try XCTUnwrap(context.makeImage()))
        model.fallbackImage = picture.representation(using: .png, properties: [:])
        let image = try XCTUnwrap(ThumbnailRenderer.image(of: model, size: size, scale: 2))
        XCTAssertEqual([image.width, image.height], [64, 32])
        let color = try XCTUnwrap(NSBitmapImageRep(cgImage: image).colorAt(x: 32, y: 16))
        XCTAssertGreaterThan(color.redComponent, 0.9)
    }

    /// The new fields change nothing without `Model.drawing`, not even when a line color is given.
    func testModelsWithoutDrawingAreUnchanged() throws {
        var model = twoTetrahedra
        XCTAssertNil(model.drawing)
        model.parts[0].edgeColor = [0, 1, 0, 1]
        for appearance in [SceneAppearance.light, .dark] {
            let scene = SceneBuilder.makeScene(model, appearance: .light)
            SceneBuilder.apply(appearance, to: scene)
            let nodes = try XCTUnwrap(scene.rootNode.childNode(withName: "parts", recursively: false)).childNodes
            let red = try XCTUnwrap(nodes[0].geometry?.firstMaterial)
            let plain = try XCTUnwrap(nodes[1].geometry?.firstMaterial)
            let edges = try XCTUnwrap(nodes[0].childNodes.first?.geometry?.firstMaterial)
            let colors: [(SCNMaterial, [CGFloat])] = [
                (red, [1, 0, 0]), (plain, [0.72, 0.74, 0.78]), (edges, [0.15, 0.15, 0.15]),
            ]
            for (material, rgb) in colors {
                let color = try XCTUnwrap((material.diffuse.contents as? NSColor)?.usingColorSpace(.sRGB))
                XCTAssertEqual(color.redComponent, rgb[0], accuracy: 1e-3)
                XCTAssertEqual(color.greenComponent, rgb[1], accuracy: 1e-3)
                XCTAssertEqual(color.blueComponent, rgb[2], accuracy: 1e-3)
                XCTAssertTrue(material.readsFromDepthBuffer)
                XCTAssertTrue(material.writesToDepthBuffer)
            }
            XCTAssertEqual(red.lightingModel, .lambert)
            XCTAssertEqual(edges.lightingModel, .constant)
            XCTAssertNotNil(edges.value(forKey: "edgeShift"))
            XCTAssertEqual(nodes.map(\.renderingOrder), [0, 0])
            XCTAssertEqual(scene.rootNode.childNodes.filter { $0.light != nil }.count, 2)
        }
        let isometric = simd_normalize(SIMD3<Float>(-1, 1, -1))
        XCTAssertEqual(simd_distance(try cameraFront(model), isometric), 0, accuracy: 1e-4)
    }

    // MARK: - Helpers

    private func cameraFront(_ model: Model) throws -> SIMD3<Float> {
        let scene = SceneBuilder.makeScene(model, appearance: .light)
        return try XCTUnwrap(scene.rootNode.childNode(withName: "camera", recursively: false)).simdWorldFront
    }

    private var twoTetrahedra: Model {
        Model(
            parts: [
                tetrahedron("red", color: [1, 0, 0, 1], x: 0, edges: [[[0, 0, 0], [10, 0, 0], [0, 10, 0], [0, 0, 10]]]),
                tetrahedron("plain", color: nil, x: 20, edges: []),
            ],
            boundsMin: [0, 0, 0], boundsMax: [30, 10, 10], partCount: 2, isApproximate: false)
    }

    private func tetrahedron(
        _ name: String, color: SIMD4<Float>?, x: Float, edges: [[SIMD3<Float>]]
    ) -> Part {
        let corners: [SIMD3<Float>] = [[x, 0, 0], [x + 10, 0, 0], [x, 10, 0], [x, 0, 10]]
        let faces: [([Int], SIMD3<Float>)] = [
            ([0, 2, 1], [0, 0, -1]), ([0, 1, 3], [0, -1, 0]), ([0, 3, 2], [-1, 0, 0]),
            ([1, 2, 3], SIMD3(repeating: 1 / Float(3).squareRoot())),
        ]
        return Part(
            name: name,
            color: color,
            positions: faces.flatMap { face in face.0.map { corners[$0] } },
            normals: faces.flatMap { Array(repeating: $0.1, count: 3) },
            indices: Array(0..<12),
            edges: edges)
    }
}
