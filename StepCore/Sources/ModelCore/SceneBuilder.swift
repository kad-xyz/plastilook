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
    /// or isometric; the model fits a square frame with a 10 % margin, see `fitCamera` for other frames.
    public static func makeScene(_ model: Model, appearance: SceneAppearance) -> SCNScene {
        let scene = SCNScene()
        let shift = Float(diagonal(model) * 0.001)
        let darkEdges = makeEdgeMaterial(color(0.15, 0.15, 0.15), shift: shift)
        let lightEdges = makeEdgeMaterial(color(0.85, 0.85, 0.85), shift: shift)
        let parts = SCNNode()
        parts.name = partsNodeName
        for part in model.parts {
            let surfaceColor = part.color ?? defaultColor
            let node = SCNNode(geometry: surface(part, surfaceColor))
            node.name = part.name
            if let lines = lines(part.edges) {
                lines.firstMaterial = isDark(surfaceColor) ? lightEdges : darkEdges
                let edges = SCNNode(geometry: lines)
                edges.name = edgesNodeName
                node.addChildNode(edges)
            }
            parts.addChildNode(node)
        }
        scene.rootNode.addChildNode(parts)
        scene.rootNode.addChildNode(makeCamera(model))
        addLights(to: scene.rootNode)
        fitCamera(in: scene, to: model, aspect: 1)
        apply(appearance, to: scene)
        return scene
    }

    /// Changes the background of a scene made by `makeScene`. Edges are drawn over their own part,
    /// so their color depends on the part and suits any background.
    public static func apply(_ appearance: SceneAppearance, to scene: SCNScene) {
        switch appearance {
        case .light:
            scene.background.contents = color(0.96, 0.96, 0.97)
        case .dark:
            scene.background.contents = color(0.13, 0.13, 0.14)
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

    // MARK: - Geometry

    private static let defaultColor = SIMD4<Float>(0.72, 0.74, 0.78, 1)

    /// Whether light edges stand out better than dark ones. Both have the same contrast
    /// at a relative luminance of about 0.18, as defined by WCAG.
    private static func isDark(_ rgba: SIMD4<Float>) -> Bool {
        func linear(_ value: Float) -> Float {
            value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(rgba.x) + 0.7152 * linear(rgba.y) + 0.0722 * linear(rgba.z) < 0.18
    }

    private static func surface(_ part: Part, _ rgba: SIMD4<Float>) -> SCNGeometry {
        let geometry = SCNGeometry(
            sources: [source(part.positions, .vertex), source(part.normals, .normal)],
            elements: [element(part.indices, .triangles, count: part.indices.count / 3)])
        let material = SCNMaterial()
        material.lightingModel = .lambert
        material.shaderModifiers = [.lightingModel: cameraLight]
        material.diffuse.contents = color(Double(rgba.x), Double(rgba.y), Double(rgba.z))
        material.transparency = CGFloat(rgba.w)
        // Open surfaces are seen from both sides.
        material.isDoubleSided = true
        geometry.materials = [material]
        return geometry
    }

    /// One geometry for all polylines; nil when there is nothing to draw.
    private static func lines(_ polylines: [[SIMD3<Float>]]) -> SCNGeometry? {
        let total = polylines.reduce(0) { $0 + $1.count }
        var points: [SIMD3<Float>] = []
        var indices: [UInt32] = []
        points.reserveCapacity(total)
        indices.reserveCapacity(total * 2)
        for line in polylines where line.count > 1 {
            let first = UInt32(points.count)
            points.append(contentsOf: line)
            for i in first..<UInt32(points.count) - 1 {
                indices.append(i)
                indices.append(i + 1)
            }
        }
        guard !indices.isEmpty else { return nil }
        return SCNGeometry(
            sources: [source(points, .vertex)],
            elements: [element(indices, .line, count: indices.count / 2)])
    }

    private static func source(_ vectors: [SIMD3<Float>], _ semantic: SCNGeometrySource.Semantic) -> SCNGeometrySource {
        SCNGeometrySource(
            data: vectors.withUnsafeBytes { Data($0) },
            semantic: semantic,
            vectorCount: vectors.count,
            usesFloatComponents: true,
            componentsPerVector: 3,
            bytesPerComponent: MemoryLayout<Float>.size,
            dataOffset: 0,
            dataStride: MemoryLayout<SIMD3<Float>>.stride)
    }

    private static func element(_ indices: [UInt32], _ type: SCNGeometryPrimitiveType, count: Int) -> SCNGeometryElement {
        SCNGeometryElement(
            data: indices.withUnsafeBytes { Data($0) },
            primitiveType: type,
            primitiveCount: count,
            bytesPerIndex: MemoryLayout<UInt32>.size)
    }

    /// Lines lie exactly on the surfaces, so they are drawn a little closer to the camera.
    /// In an orthographic projection this does not move them on the screen.
    private static func makeEdgeMaterial(_ color: NSColor, shift: Float) -> SCNMaterial {
        let material = SCNMaterial()
        material.lightingModel = .constant
        material.diffuse.contents = color
        material.shaderModifiers = [.geometry: """
            #pragma arguments
            float edgeShift;
            #pragma body
            float3 toCamera = normalize((scn_node.inverseModelViewTransform * float4(0.0, 0.0, 1.0, 0.0)).xyz);
            _geometry.position.xyz += toCamera * edgeShift;
            """]
        material.setValue(NSNumber(value: shift), forKey: "edgeShift")
        return material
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
        let view = usableView(model.initialView) ?? defaultView
        let back = -simd_normalize(view.direction)
        let right = simd_normalize(simd_cross(view.up, back))
        node.simdOrientation = simd_quatf(simd_float3x3(right, simd_cross(back, right), back))
        node.simdPosition = SIMD3<Float>(center + SIMD3<Double>(back) * size * 3)
        return node
    }

    /// From the front (-Y), the right and above.
    private static let defaultView = InitialView(direction: SIMD3(-1, 1, -1), up: SIMD3(0, 0, 1))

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
