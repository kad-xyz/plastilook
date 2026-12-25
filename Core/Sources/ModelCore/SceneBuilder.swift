import AppKit
import SceneKit
import simd

public enum SceneAppearance: Sendable { case light, dark }

/// Scene coordinates are the model's own: millimetres, Z up.
public enum SceneBuilder {
    public static let partsNodeName = "parts"
    public static let cameraNodeName = "camera"
    private static let edgesNodeName = "edges"

    /// Empty space on each side of the model, as a fraction of the frame.
    private static let margin = 0.1

    /// The Z axis of the model points up. The camera is orthographic and looks as the model asks,
    /// or from above for a flat drawing and isometric for the rest; the model fits a square frame
    /// with a 10 % margin, see `fitCamera` for other frames.
    public static func makeScene(_ model: Model, appearance: SceneAppearance) -> SCNScene {
        let scene = SCNScene()
        scene.rootNode.addChildNode(model.drawing.map { makeDrawing(model, $0) } ?? makeParts(model))
        scene.rootNode.addChildNode(makeCamera(model))
        addLights(to: scene.rootNode)
        fitCamera(in: scene, to: model, aspect: 1)
        apply(appearance, to: scene)
        return scene
    }

    private static func makeParts(_ model: Model) -> SCNNode {
        let shift = edgeShift(model)
        let darkEdges = makeEdgeMaterial(color(0.15, 0.15, 0.15), shift: shift)
        let lightEdges = makeEdgeMaterial(color(0.85, 0.85, 0.85), shift: shift)
        let parts = SCNNode()
        parts.name = partsNodeName
        for part in model.parts {
            let surfaceColor = part.color ?? defaultColor
            let node = SCNNode(geometry: surface(part, makeSurfaceMaterial(surfaceColor)))
            node.name = part.name
            if let lines = lines(part.edges) {
                lines.firstMaterial = isDark(surfaceColor) ? lightEdges : darkEdges
                let edges = SCNNode(geometry: lines)
                edges.name = edgesNodeName
                node.addChildNode(edges)
            }
            parts.addChildNode(node)
        }
        return parts
    }

    /// Changes the background of a scene made by `makeScene`, and the colors of a drawing with it.
    /// Edges of a model are drawn over their own part, so their color depends on the part
    /// and suits any background.
    public static func apply(_ appearance: SceneAppearance, to scene: SCNScene) {
        let rgb = background(appearance)
        scene.background.contents = color(rgb.x, rgb.y, rgb.z)
        scene.rootNode.childNode(withName: partsNodeName, recursively: false)?.enumerateHierarchy { node, _ in
            (node.geometry?.firstMaterial as? DrawingMaterial)?.setColor(on: appearance)
        }
    }

    private static func background(_ appearance: SceneAppearance) -> SIMD3<Double> {
        switch appearance {
        case .light: SIMD3(0.96, 0.96, 0.97)
        case .dark: SIMD3(0.13, 0.13, 0.14)
        }
    }

    /// Sets the zoom so that the model fits a frame with the given width to height ratio.
    public static func fitCamera(in scene: SCNScene, to model: Model, aspect: Double) {
        guard aspect > 0, aspect.isFinite,
              let node = scene.rootNode.childNode(withName: cameraNodeName, recursively: false)
        else { return }
        // The camera looks at the center of the box, so half sizes are enough.
        let half = (model.boundsMax - model.boundsMin) / 2
        let width = simd_dot(simd_abs(SIMD3<Double>(node.simdWorldRight)), half)
        let height = simd_dot(simd_abs(SIMD3<Double>(node.simdWorldUp)), half)
        // The scale is half the height of the frame.
        node.camera?.orthographicScale = max(height, width / aspect, 1e-6) / (1 - 2 * margin)
    }

    // MARK: - Drawings

    /// Keeps the color from the file: the one drawn depends on the background.
    private final class DrawingMaterial: SCNMaterial {
        /// nil is the foreground color.
        var fileColor: SIMD4<Float>?
        var isArea = false

        func setColor(on appearance: SceneAppearance) {
            let rgba = fileColor.map { SceneBuilder.displayColor($0, isArea: isArea, on: appearance) }
                ?? SceneBuilder.foregroundColor(on: appearance)
            diffuse.contents = SceneBuilder.color(Double(rgba.x), Double(rgba.y), Double(rgba.z))
            transparency = CGFloat(rgba.w)
        }
    }

    /// The colors are set by `apply`.
    private static func makeDrawing(_ model: Model, _ drawing: DrawingInfo) -> SCNNode {
        let shift = edgeShift(model)
        let parts = SCNNode()
        parts.name = partsNodeName
        for (i, part) in model.parts.enumerated() {
            let node = SCNNode()
            node.name = part.name
            if !part.indices.isEmpty {
                let material = DrawingMaterial()
                material.fileColor = part.color
                material.isArea = part.isArea
                if drawing.isFlat { makeFlat(material) } else { makeLit(material) }
                node.geometry = surface(part, material)
                // Without depth only the order decides what is on top.
                if drawing.isFlat { node.renderingOrder = i }
            }
            if let lines = lines(part.edges) {
                let material = DrawingMaterial()
                material.fileColor = part.edgeColor
                if drawing.isFlat { makeFlat(material) } else { makeShifted(material, shift) }
                lines.firstMaterial = material
                let edges = SCNNode(geometry: lines)
                edges.name = edgesNodeName
                if drawing.isFlat { edges.renderingOrder = part.indices.isEmpty ? i : model.parts.count }
                node.addChildNode(edges)
            }
            parts.addChildNode(node)
        }
        return parts
    }

    /// The color as it is, over everything drawn before.
    private static func makeFlat(_ material: SCNMaterial) {
        material.lightingModel = .constant
        material.isDoubleSided = true
        material.readsFromDepthBuffer = false
        material.writesToDepthBuffer = false
    }

    /// The color as drawn on this background: unchanged if its WCAG contrast with the background
    /// is at least 2, or 1.1 for a filled area, otherwise moved towards black (light) or white (dark)
    /// until it is.
    public static func displayColor(
        _ rgba: SIMD4<Float>, isArea: Bool = false, on appearance: SceneAppearance
    ) -> SIMD4<Float> {
        let least: Float = isArea ? 1.1 : 2
        let behind = luminance(SIMD4(SIMD3<Float>(background(appearance)), 1))
        func standsOut(_ color: SIMD4<Float>) -> Bool {
            let own = luminance(color)
            return (max(own, behind) + 0.05) / (min(own, behind) + 0.05) >= least
        }
        guard !standsOut(rgba) else { return rgba }
        let end: SIMD4<Float> = appearance == .light ? SIMD4(0, 0, 0, rgba.w) : SIMD4(1, 1, 1, rgba.w)
        // Halves the range between a color too close to the background and one that is not.
        var near: Float = 0
        var far: Float = 1
        for _ in 0..<12 {
            let middle = (near + far) / 2
            if standsOut(simd_mix(rgba, end, SIMD4(repeating: middle))) { far = middle } else { near = middle }
        }
        return simd_mix(rgba, end, SIMD4(repeating: far))
    }

    /// Dark on light, light on dark.
    public static func foregroundColor(on appearance: SceneAppearance) -> SIMD4<Float> {
        switch appearance {
        case .light: SIMD4(0.1, 0.1, 0.1, 1)
        case .dark: SIMD4(0.9, 0.9, 0.9, 1)
        }
    }

    // MARK: - Geometry

    private static let defaultColor = SIMD4<Float>(0.72, 0.74, 0.78, 1)

    /// Whether light edges stand out better than dark ones. Both have the same contrast
    /// at a relative luminance of about 0.18, as defined by WCAG.
    private static func isDark(_ rgba: SIMD4<Float>) -> Bool {
        luminance(rgba) < 0.18
    }

    /// Relative luminance as defined by WCAG.
    private static func luminance(_ rgba: SIMD4<Float>) -> Float {
        func linear(_ value: Float) -> Float {
            value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(rgba.x) + 0.7152 * linear(rgba.y) + 0.0722 * linear(rgba.z)
    }

    private static func surface(_ part: Part, _ material: SCNMaterial) -> SCNGeometry {
        let geometry = SCNGeometry(
            sources: [source(part.positions, .vertex), source(part.normals, .normal)],
            elements: [element(part.indices, .triangles, count: part.indices.count / 3)])
        geometry.materials = [material]
        return geometry
    }

    private static func makeSurfaceMaterial(_ rgba: SIMD4<Float>) -> SCNMaterial {
        let material = SCNMaterial()
        makeLit(material)
        material.diffuse.contents = color(Double(rgba.x), Double(rgba.y), Double(rgba.z))
        material.transparency = CGFloat(rgba.w)
        return material
    }

    private static func makeLit(_ material: SCNMaterial) {
        material.lightingModel = .lambert
        material.shaderModifiers = [.lightingModel: cameraLight]
        // Open surfaces are seen from both sides.
        material.isDoubleSided = true
    }

    /// One geometry for all polylines; nil when there is nothing to draw.
    private static func lines(_ polylines: [[SIMD3<Float>]]) -> SCNGeometry? {
        var pointCount = 0, segmentCount = 0
        for line in polylines where line.count > 1 {
            pointCount += line.count
            segmentCount += line.count - 1
        }
        guard segmentCount > 0 else { return nil }
        // Written in place, without the gap that `SIMD3` has after its numbers: arrays to copy from
        // would double the memory for millions of lines. The memory is not bound to a type, as that of
        // very small data need not be aligned for one.
        let stride = 3 * MemoryLayout<Float>.size
        var points = Data(count: pointCount * stride)
        var indices = Data(count: segmentCount * 2 * MemoryLayout<UInt32>.stride)
        points.withUnsafeMutableBytes { points in
            indices.withUnsafeMutableBytes { indices in
                let indexSize = MemoryLayout<UInt32>.size
                var point = 0, index = 0
                for line in polylines where line.count > 1 {
                    for (i, position) in line.enumerated() {
                        for axis in 0..<3 {
                            points.storeBytes(
                                of: position[axis], toByteOffset: point * stride + axis * MemoryLayout<Float>.size,
                                as: Float.self)
                        }
                        if i > 0 {
                            indices.storeBytes(of: UInt32(point - 1), toByteOffset: index, as: UInt32.self)
                            indices.storeBytes(of: UInt32(point), toByteOffset: index + indexSize, as: UInt32.self)
                            index += 2 * indexSize
                        }
                        point += 1
                    }
                }
            }
        }
        return SCNGeometry(
            sources: [source(points, .vertex, count: pointCount, stride: stride)],
            elements: [element(indices, .line, count: segmentCount)])
    }

    private static func source(_ vectors: [SIMD3<Float>], _ semantic: SCNGeometrySource.Semantic) -> SCNGeometrySource {
        source(
            vectors.withUnsafeBytes { Data($0) }, semantic, count: vectors.count,
            stride: MemoryLayout<SIMD3<Float>>.stride)
    }

    /// `data` has three numbers for each vector, and possibly a gap after them.
    private static func source(
        _ data: Data, _ semantic: SCNGeometrySource.Semantic, count: Int, stride: Int
    ) -> SCNGeometrySource {
        SCNGeometrySource(
            data: data,
            semantic: semantic,
            vectorCount: count,
            usesFloatComponents: true,
            componentsPerVector: 3,
            bytesPerComponent: MemoryLayout<Float>.size,
            dataOffset: 0,
            dataStride: stride)
    }

    private static func element(_ indices: [UInt32], _ type: SCNGeometryPrimitiveType, count: Int) -> SCNGeometryElement {
        element(indices.withUnsafeBytes { Data($0) }, type, count: count)
    }

    /// `data` has indices of `UInt32`.
    private static func element(_ data: Data, _ type: SCNGeometryPrimitiveType, count: Int) -> SCNGeometryElement {
        SCNGeometryElement(
            data: data,
            primitiveType: type,
            primitiveCount: count,
            bytesPerIndex: MemoryLayout<UInt32>.size)
    }

    private static func makeEdgeMaterial(_ color: NSColor, shift: Float) -> SCNMaterial {
        let material = SCNMaterial()
        material.diffuse.contents = color
        makeShifted(material, shift)
        return material
    }

    private static func edgeShift(_ model: Model) -> Float {
        Float(diagonal(model) * 0.001)
    }

    /// Lines lie exactly on the surfaces, so they are drawn a little closer to the camera.
    /// In an orthographic projection this does not move them on the screen.
    private static func makeShifted(_ material: SCNMaterial, _ shift: Float) {
        material.lightingModel = .constant
        material.shaderModifiers = [.geometry: """
            #pragma arguments
            float edgeShift;
            #pragma body
            float3 toCamera = normalize((scn_node.inverseModelViewTransform * float4(0.0, 0.0, 1.0, 0.0)).xyz);
            _geometry.position.xyz += toCamera * edgeShift;
            """]
        material.setValue(NSNumber(value: shift), forKey: "edgeShift")
    }

    // MARK: - Camera

    private static func makeCamera(_ model: Model) -> SCNNode {
        let size = diagonal(model)
        let camera = SCNCamera()
        camera.usesOrthographicProjection = true
        // The camera orbits the center, so the model stays within this range.
        camera.zNear = size
        camera.zFar = size * 5
        let node = SCNNode()
        node.name = cameraNodeName
        node.camera = camera
        let center = (model.boundsMin + model.boundsMax) / 2
        let view = usableView(model.initialView) ?? (model.drawing?.isFlat == true ? fromAbove : defaultView)
        let back = -simd_normalize(view.direction)
        let right = simd_normalize(simd_cross(view.up, back))
        node.simdOrientation = simd_quatf(simd_float3x3(right, simd_cross(back, right), back))
        node.simdPosition = SIMD3<Float>(center + SIMD3<Double>(back) * size * 3)
        return node
    }

    /// From the front (-Y), the right and above.
    private static let defaultView = InitialView(direction: SIMD3(-1, 1, -1), up: SIMD3(0, 0, 1))
    /// Y points up, as on paper.
    private static let fromAbove = InitialView(direction: SIMD3(0, 0, -1), up: SIMD3(0, 1, 0))

    /// nil if the vectors do not define a camera.
    private static func usableView(_ view: InitialView?) -> InitialView? {
        guard let view else { return nil }
        let sine = simd_length(simd_cross(simd_normalize(view.direction), simd_normalize(view.up)))
        // Also false for NaN, which is what a zero vector gives.
        return sine > 1e-3 ? view : nil
    }

    // MARK: - Light

    private static func addLights(to root: SCNNode) {
        let kinds: [(SCNLight.LightType, CGFloat)] = [(.ambient, 400), (.directional, 600)]
        for (type, intensity) in kinds {
            let node = SCNNode()
            node.light = SCNLight()
            node.light?.type = type
            node.light?.intensity = intensity
            root.addChildNode(node)
        }
    }

    /// Lambert shading with the light fixed relative to the camera: from the left and above.
    /// A light on the camera node is not enough: once the user turns the model, `SCNView` draws
    /// with its own copy of the camera, without child nodes. The light is off the view axis,
    /// otherwise all three visible sides of a box would have the same shade.
    /// `_surface.normal` is in view space.
    private static let cameraLight = """
        float3 toLight = normalize(float3(-0.25, 0.4, 0.9));
        _lightingContribution.diffuse += saturate(dot(_surface.normal, toLight)) * _light.intensity.rgb;
        """

    /// Never zero, even if the model is a single point.
    private static func diagonal(_ model: Model) -> Double {
        max(simd_distance(model.boundsMin, model.boundsMax), 1e-6)
    }

    private static func color(_ red: Double, _ green: Double, _ blue: Double) -> NSColor {
        NSColor(srgbRed: red, green: green, blue: blue, alpha: 1)
    }
}
