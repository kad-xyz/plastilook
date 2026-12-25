import AppKit
import ModelCore
import SceneKit
import XCTest

/// `ModelView.swift` is compiled into this bundle, see project.yml.
@MainActor
final class ModelViewTests: XCTestCase {
    /// The same at any size of the drawing, also after zooming and scrolling.
    func testDragMovesAFlatDrawingWithTheCursor() throws {
        for size in [0.01, 1, 1000] {
            let (window, view) = show(DrawingInfo(objectCount: 1, layerCount: 1, isFlat: true), size: size)
            try assertDragFollowsTheCursor(view, in: window)
            try XCTUnwrap(view.pointOfView?.camera).orthographicScale /= 7
            try assertDragFollowsTheCursor(view, in: window)
            let before = try camera(of: view)
            try scroll(view)
            XCTAssertNotEqual(try camera(of: view).position, before.position)
            try assertDragFollowsTheCursor(view, in: window)
        }
    }

    private func assertDragFollowsTheCursor(_ view: ModelView, in window: NSWindow, line: UInt = #line) throws {
        let before = try camera(of: view)
        let unitsPerPoint = 2 * before.scale / Double(view.bounds.height)
        try drag(view, in: window, by: CGSize(width: 100, height: 50))
        let after = try camera(of: view)
        // The camera goes the other way.
        let moved = (after.position - before.position) / Float(unitsPerPoint)
        XCTAssertEqual(moved.x, -100, accuracy: 0.1, line: line)
        XCTAssertEqual(moved.y, -50, accuracy: 0.1, line: line)
        XCTAssertEqual(moved.z, 0, accuracy: 0.1, line: line)
        XCTAssertEqual(after.front, [0, 0, -1], line: line)
        XCTAssertEqual(after.right, [1, 0, 0], line: line)
        XCTAssertEqual(after.scale, before.scale, line: line)
    }

    func testDragTurnsAModel() throws {
        for drawing in [nil, DrawingInfo(objectCount: 1, layerCount: 1, isFlat: false)] {
            let (window, view) = show(drawing)
            let before = try camera(of: view)
            try drag(view, in: window, by: CGSize(width: 100, height: 0))
            XCTAssertGreaterThan(simd_distance(try camera(of: view).front, before.front), 0.1)
        }
    }

    // MARK: - Helpers

    /// The window stays off the screen.
    private func show(_ drawing: DrawingInfo?, size: Double = 1) -> (NSWindow, ModelView) {
        let corners: [SIMD3<Double>] = [[10, 10, 0], [50, 10, 0], [50, 40, 0]].map { $0 * size }
        let part = Part(
            name: "", color: nil, positions: [], normals: [], indices: [],
            edges: [corners.map { SIMD3<Float>($0) }])
        let model = Model(
            parts: [part], boundsMin: corners[0], boundsMax: corners[2], partCount: 1, isApproximate: false,
            drawing: drawing)
        let frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let view = ModelView(frame: frame)
        window.contentView = view
        view.show(SceneBuilder.makeScene(model, appearance: .light), of: model)
        return (window, view)
    }

    private func camera(
        of view: SCNView
    ) throws -> (position: SIMD3<Float>, front: SIMD3<Float>, right: SIMD3<Float>, scale: Double) {
        let node = try XCTUnwrap(view.pointOfView)
        let camera = try XCTUnwrap(node.camera)
        return (node.simdWorldPosition, node.simdWorldFront, node.simdWorldRight, camera.orthographicScale)
    }

    /// The button stays down: once it is up, a model goes on turning for a while.
    private func drag(_ view: SCNView, in window: NSWindow, by distance: CGSize) throws {
        func event(_ type: NSEvent.EventType, _ progress: CGFloat) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(
                with: type,
                location: NSPoint(x: 400 + distance.width * progress, y: 300 + distance.height * progress),
                modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        view.mouseDown(with: try event(.leftMouseDown, 0))
        for step in 1...10 { view.mouseDragged(with: try event(.leftMouseDragged, CGFloat(step) / 10)) }
    }

    private func scroll(_ view: SCNView) throws {
        let event = try XCTUnwrap(CGEvent(
            scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: 10, wheel2: 20, wheel3: 0))
        view.scrollWheel(with: try XCTUnwrap(NSEvent(cgEvent: event)))
    }
}
